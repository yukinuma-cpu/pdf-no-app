use std::collections::{BTreeMap, HashMap, HashSet};
use std::io;
use std::ops::Range;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};

use lopdf::{Dictionary, Document, Object, ObjectId, Stream};
use pdfapp_core::editor::{EditError, PdfEditor};

use crate::{add_object, invalid, page_labels, page_tree, verify_page_count, LopdfEditor};

const SPLIT_LIMIT: usize = 10_000;

impl LopdfEditor {
    /// Counts form widgets and non-link annotations omitted by page exports.
    pub fn omitted_page_annotations(
        &self,
        pages: &[usize],
    ) -> Result<BTreeMap<String, usize>, EditError> {
        let mut counts = BTreeMap::new();
        for id in self.selected(pages)? {
            let page = self.document.get_dictionary(id).map_err(invalid)?;
            for (_, annotation) in read_annotations(&self.document, page)? {
                let subtype = annotation
                    .get_deref(b"Subtype", &self.document)
                    .and_then(Object::as_name)
                    .unwrap_or_default();
                if subtype != b"Link" {
                    *counts
                        .entry(String::from_utf8_lossy(subtype).into_owned())
                        .or_default() += 1;
                }
            }
        }
        Ok(counts)
    }

    /// Returns the number of form widgets omitted from the copies.
    pub fn duplicate(&mut self, pages: &[usize]) -> Result<usize, EditError> {
        let selected = self.selected(pages)?;
        if selected.is_empty() {
            return Ok(0);
        }
        let (copies, excluded_widgets) = self.allocate(|document| {
            let mut copies = HashMap::new();
            let mut counterparts = HashMap::new();
            let mut annotations = Vec::new();
            let mut excluded_widgets = 0;
            for id in selected {
                let mut page = document.get_dictionary(id).map_err(invalid)?.clone();
                let new_id = add_object(document, Object::Null)?;
                let mut source_annotations = read_annotations(document, &page)?;
                source_annotations.extend(
                    hidden_popups(document, &source_annotations)?
                        .into_iter()
                        .map(|(id, popup)| (Some(id), popup)),
                );
                let source_annotations: Vec<_> = source_annotations
                    .into_iter()
                    .map(|(id, annotation)| (id, annotation.clone()))
                    .collect();
                let parents: HashSet<_> = source_annotations
                    .iter()
                    .filter(|(_, annotation)| {
                        !is_subtype(document, annotation, b"Widget")
                            && !is_subtype(document, annotation, b"Popup")
                    })
                    .filter_map(|(id, _)| *id)
                    .collect();

                let mut page_annotations = Vec::new();
                let mut local = HashMap::new();
                for (old, mut annotation) in source_annotations {
                    // Widgets belong to the original AcroForm field tree.
                    // Copying them here would break that relationship.
                    if is_subtype(document, &annotation, b"Widget") {
                        excluded_widgets += 1;
                        continue;
                    }
                    if is_subtype(document, &annotation, b"Popup")
                        && optional(document, &annotation, b"Parent")?.is_some()
                        && !annotation_reference(document, &annotation, b"Parent")?
                            .is_some_and(|parent| parents.contains(&parent))
                    {
                        continue;
                    }
                    annotation.set("P", new_id);
                    annotation.remove(b"StructParent");
                    let new = add_object(document, Object::Null)?;
                    if let Some(old) = old {
                        counterparts.insert(old, new);
                        local.insert(old, new);
                    }
                    page_annotations.push(Object::Reference(new));
                    annotations.push((id, new, annotation));
                }
                page.remove(b"StructParents");
                page.remove(b"B");
                page.remove(b"Annots");
                if !page_annotations.is_empty() {
                    page.set("Annots", page_annotations);
                }
                document.objects.insert(new_id, page.into());
                copies.insert(id, (new_id, local));
            }
            for (page, id, mut annotation) in annotations {
                remap_annotation(document, &mut annotation, &copies[&page].1, &counterparts)?;
                document.objects.insert(id, annotation.into());
            }
            Ok((copies, excluded_widgets))
        })?;

        let mut pages = Vec::with_capacity(self.pages.len() + copies.len());
        let mut order = Vec::with_capacity(pages.capacity());
        let count = self.pages.len();
        for (index, &id) in self.pages.iter().enumerate() {
            pages.push(id);
            order.push(index);
            if let Some((copy, _)) = copies.get(&id) {
                pages.push(*copy);
                order.push(index);
            }
        }
        self.set_pages(pages)?;
        page_labels::adjust_for_reorder(&mut self.document, count, &order);
        Ok(excluded_widgets)
    }

    /// Split into zero-based, end-exclusive ranges, publishing validated files
    /// without replacing an existing name.
    pub fn split(
        &self,
        ranges: &[Range<usize>],
        output_dir: &Path,
        base_name: &str,
    ) -> Result<Vec<PathBuf>, EditError> {
        if ranges.is_empty()
            || ranges.len() > SPLIT_LIMIT
            || ranges
                .iter()
                .any(|range| range.is_empty() || range.end > self.pages.len())
        {
            return Err(invalid("invalid split ranges"));
        }
        if base_name.trim().is_empty()
            || base_name.starts_with('.')
            || base_name.len() > 200
            || base_name.ends_with(['.', ' '])
            || base_name.contains(['/', '\\', ':', '*', '?', '"', '<', '>', '|'])
            || base_name.chars().any(char::is_control)
        {
            return Err(invalid("invalid split base name"));
        }
        let stage = SplitStage::new(output_dir)?;
        for (index, range) in ranges.iter().enumerate() {
            let pages: Vec<_> = range.clone().collect();
            let mut part = self.extract_pages(&pages)?;
            let path = stage.path(index);
            let mut file = std::fs::File::create_new(&path)?;
            part.document.save_to(&mut file)?;
            file.sync_all()?;
            drop(file);
            verify_page_count(&path, part.page_count()).map_err(invalid)?;
        }
        let mut outputs = Vec::new();
        let mut numbers = 1..=SPLIT_LIMIT;
        let result = (|| {
            for index in 0..ranges.len() {
                let source = stage.path(index);
                loop {
                    let number = numbers
                        .next()
                        .ok_or_else(|| invalid("split output number limit reached"))?;
                    let path = output_dir.join(format!("{base_name} ({number}).pdf"));
                    match publish_new(&source, &path) {
                        Ok(()) => {
                            outputs.push(path);
                            break;
                        }
                        Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {}
                        Err(error) => return Err(error.into()),
                    }
                }
            }
            Ok(())
        })();
        if let Err(error) = result {
            for output in outputs {
                let _ = std::fs::remove_file(output);
            }
            return Err(error);
        }
        Ok(outputs)
    }

    /// Apply the same top-left, y-down display rectangle in points to each page.
    pub fn set_crop_box(&mut self, pages: &[usize], rect: [f64; 4]) -> Result<(), EditError> {
        let rect = checked_box(rect)?;
        self.update_boxes(pages, Some(rect))
    }

    pub fn reset_crop_box(&mut self, pages: &[usize]) -> Result<(), EditError> {
        self.update_boxes(pages, None)
    }

    fn update_boxes(&mut self, pages: &[usize], rect: Option<[f64; 4]>) -> Result<(), EditError> {
        let updates = self
            .selected(pages)?
            .into_iter()
            .map(|id| {
                let document = &self.document;
                let mut page = document.get_dictionary(id).map_err(invalid)?.clone();
                let media = required_media_box(document, &page)?;
                if let Some(rect) = rect {
                    let crop = visible_box(document, &page, media)?;
                    let rotation = page_tree::rotation(document, &page)?;
                    let unit = user_unit(document, &page)?;
                    let [x1, y1, x2, y2] = finite_box(rect.map(|coordinate| coordinate / unit))?;
                    let [l, b, r, t] = crop;
                    let pdf_rect = match rotation {
                        90 => [l + y1, b + x1, l + y2, b + x2],
                        180 => [r - x2, b + y1, r - x1, b + y2],
                        270 => [r - y2, t - x2, r - y1, t - x1],
                        _ => [l + x1, t - y2, l + x2, t - y1],
                    };
                    let crop = checked_box(clamp_box(finite_box(pdf_rect)?, media))?;
                    page.set("CropBox", numbers(crop)?);
                    clamp_secondary_boxes(document, &mut page, crop, Transform::IDENTITY)?;
                } else {
                    page.remove(b"CropBox");
                }
                Ok((id, Object::Dictionary(page)))
            })
            .collect::<Result<Vec<_>, EditError>>()?;
        self.document.objects.extend(updates);
        Ok(())
    }

    /// Width and height are the displayed paper dimensions in points.
    pub fn resize_pages(
        &mut self,
        pages: &[usize],
        width_pt: f64,
        height_pt: f64,
        fit: &str,
    ) -> Result<(), EditError> {
        let contain = match fit {
            "contain" => true,
            "none" => false,
            _ => return Err(invalid("invalid resize fit")),
        };
        checked_box([0.0, 0.0, width_pt, height_pt])?;
        let ids = self.selected(pages)?;
        let shared = if contain && !ids.is_empty() {
            shared_annotations(&self.document, &self.pages)?
        } else {
            HashSet::new()
        };
        let updates = self.allocate(|document| {
            let mut updates = HashMap::new();
            for id in ids {
                let mut page = document.get_dictionary(id).map_err(invalid)?.clone();
                let media = required_media_box(document, &page)?;
                let [left, bottom, right, top] = media;
                let unit = user_unit(document, &page)?;
                let rotation = page_tree::rotation(document, &page)?;
                let (width, height) = match rotation {
                    90 | 270 => (height_pt / unit, width_pt / unit),
                    _ => (width_pt / unit, height_pt / unit),
                };
                let bounds = checked_box(if contain {
                    [left, bottom, left + width, bottom + height]
                } else {
                    // Keep the corner that maps to the display's lower-left fixed.
                    match rotation {
                        90 => [right - width, bottom, right, bottom + height],
                        180 => [right - width, top - height, right, top],
                        270 => [left, top - height, left + width, top],
                        _ => [left, bottom, left + width, bottom + height],
                    }
                })?;
                let old_crop = read_box(document, &page, b"CropBox")?
                    .map(checked_box)
                    .transpose()?;
                let transform = if contain {
                    let old_width = right - left;
                    let old_height = top - bottom;
                    let scale_x = width / old_width;
                    let scale_y = height / old_height;
                    let scale = scale_x.min(scale_y);
                    let (center_x, center_y) = if scale_x <= scale_y {
                        (0.0, (height - old_height * scale) / 2.0)
                    } else {
                        ((width - old_width * scale) / 2.0, 0.0)
                    };
                    let transform = Transform {
                        scale,
                        x: left * (1.0 - scale) + center_x,
                        y: bottom * (1.0 - scale) + center_y,
                    };
                    let (transform, matrix) = transform.fixed_matrix()?;
                    wrap_contents(document, &mut page, &matrix)?;
                    resize_annotations(document, id, &mut page, transform, &shared, &mut updates)?;
                    transform
                } else {
                    Transform::IDENTITY
                };
                let crop = match old_crop {
                    Some(rect) if rect != media => {
                        checked_box(clamp_box(finite_box(transform.rect(rect))?, bounds))?
                    }
                    _ => bounds,
                };
                page.set("MediaBox", numbers(bounds)?);
                page.set("CropBox", numbers(crop)?);
                clamp_secondary_boxes(document, &mut page, bounds, transform)?;
                updates.insert(id, page.into());
            }
            Ok(updates)
        })?;
        self.document.objects.extend(updates);
        Ok(())
    }

    // Prepare changes without mutating existing objects until all pages validate.
    pub(crate) fn allocate<T>(
        &mut self,
        action: impl FnOnce(&mut Document) -> Result<T, EditError>,
    ) -> Result<T, EditError> {
        let original_max = self.document.max_id;
        let result = action(&mut self.document);
        if result.is_err() {
            self.document.objects.retain(|id, _| id.0 <= original_max);
            self.document.max_id = original_max;
        }
        result
    }
}

struct SplitStage(PathBuf);

impl SplitStage {
    fn new(output: &Path) -> io::Result<Self> {
        static NEXT: AtomicUsize = AtomicUsize::new(0);
        for _ in 0..SPLIT_LIMIT {
            let number = NEXT.fetch_add(1, Ordering::Relaxed);
            let path = output.join(format!(".pdf-split-{}-{number}", std::process::id()));
            match std::fs::create_dir(&path) {
                Ok(()) => return Ok(Self(path)),
                Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {}
                Err(error) => return Err(error),
            }
        }
        Err(io::Error::other("split staging directory limit reached"))
    }

    fn path(&self, index: usize) -> PathBuf {
        self.0.join(format!("{index}.pdf"))
    }
}

impl Drop for SplitStage {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

type PageAnnotation<'a> = (Option<ObjectId>, &'a Dictionary);

fn read_annotations<'a>(
    document: &'a Document,
    page: &'a Dictionary,
) -> Result<Vec<PageAnnotation<'a>>, EditError> {
    let Some(array) = optional(document, page, b"Annots")? else {
        return Ok(Vec::new());
    };
    let mut annotations = Vec::new();
    for value in array.as_array().map_err(invalid)? {
        let (id, object) = document.dereference(value).map_err(invalid)?;
        if !object.is_null() {
            annotations.push((id, object.as_dict().map_err(invalid)?));
        }
    }
    Ok(annotations)
}

fn annotation_reference(
    document: &Document,
    annotation: &Dictionary,
    key: &[u8],
) -> Result<Option<ObjectId>, EditError> {
    let Ok(value) = annotation.get(key) else {
        return Ok(None);
    };
    let (id, object) = document.dereference(value).map_err(invalid)?;
    Ok(id.filter(|_| !object.is_null()))
}

fn hidden_popups<'a>(
    document: &'a Document,
    annotations: &[PageAnnotation<'_>],
) -> Result<Vec<(ObjectId, &'a Dictionary)>, EditError> {
    let mut seen: HashSet<_> = annotations.iter().filter_map(|(id, _)| *id).collect();
    let mut popups = Vec::new();
    for (_, annotation) in annotations {
        if let Some(id) =
            annotation_reference(document, annotation, b"Popup")?.filter(|id| seen.insert(*id))
        {
            let popup = document.get_dictionary(id).map_err(invalid)?;
            if is_subtype(document, popup, b"Popup") {
                popups.push((id, popup));
            }
        }
    }
    Ok(popups)
}

fn is_subtype(document: &Document, annotation: &Dictionary, name: &[u8]) -> bool {
    annotation
        .get_deref(b"Subtype", document)
        .and_then(Object::as_name)
        .is_ok_and(|subtype| subtype == name)
}

fn remap_annotation(
    document: &Document,
    annotation: &mut Dictionary,
    local: &HashMap<ObjectId, ObjectId>,
    counterparts: &HashMap<ObjectId, ObjectId>,
) -> Result<(), EditError> {
    for key in [b"Popup".as_slice(), b"IRT", b"Parent"] {
        if key == b"Parent" && !is_subtype(document, annotation, b"Popup") {
            continue;
        }
        if let Ok(value) = annotation.get(key) {
            let (old, _) = document.dereference(value).map_err(invalid)?;
            if let Some(new) = old.and_then(|old| {
                local.get(&old).or_else(|| {
                    if key == b"IRT" {
                        counterparts.get(&old)
                    } else {
                        None
                    }
                })
            }) {
                annotation.set(key.to_vec(), *new);
            } else if key != b"IRT" {
                annotation.remove(key);
            }
        }
    }
    Ok(())
}

fn optional<'a>(
    document: &'a Document,
    dict: &'a Dictionary,
    key: &[u8],
) -> Result<Option<&'a Object>, EditError> {
    match dict.get(key) {
        Ok(value) => {
            let (_, object) = document.dereference(value).map_err(invalid)?;
            Ok((!object.is_null()).then_some(object))
        }
        Err(_) => Ok(None),
    }
}

fn coordinates(document: &Document, object: &Object) -> Result<Vec<f64>, EditError> {
    object
        .as_array()
        .map_err(invalid)?
        .iter()
        .map(|value| {
            let (_, value) = document.dereference(value).map_err(invalid)?;
            match value {
                Object::Integer(value) => Ok(*value as f64),
                Object::Real(value) if value.is_finite() => Ok(*value),
                _ => Err(EditError::InvalidSize),
            }
        })
        .collect()
}

fn finite_box(rect: [f64; 4]) -> Result<[f64; 4], EditError> {
    if rect.iter().all(|value| value.is_finite()) {
        Ok(rect)
    } else {
        Err(EditError::InvalidSize)
    }
}

fn checked_box(rect: [f64; 4]) -> Result<[f64; 4], EditError> {
    if rect.iter().all(|value| (*value as f32).is_finite())
        && (rect[0] as f32) < (rect[2] as f32)
        && (rect[1] as f32) < (rect[3] as f32)
    {
        Ok(rect)
    } else {
        Err(EditError::InvalidSize)
    }
}

fn read_box(
    document: &Document,
    page: &Dictionary,
    key: &[u8],
) -> Result<Option<[f64; 4]>, EditError> {
    optional(document, page, key)?
        .map(|object| {
            let [x1, y1, x2, y2] = coordinates(document, object)?
                .try_into()
                .map_err(|_| EditError::InvalidSize)?;
            Ok([x1, y1, x2, y2])
        })
        .transpose()
}

fn required_media_box(document: &Document, page: &Dictionary) -> Result<[f64; 4], EditError> {
    checked_box(read_box(document, page, b"MediaBox")?.ok_or(EditError::InvalidSize)?)
}

fn visible_box(
    document: &Document,
    page: &Dictionary,
    media: [f64; 4],
) -> Result<[f64; 4], EditError> {
    checked_box(clamp_box(
        read_box(document, page, b"CropBox")?
            .map(checked_box)
            .transpose()?
            .unwrap_or(media),
        media,
    ))
}

fn clamp_box([l, b, r, t]: [f64; 4], bounds: [f64; 4]) -> [f64; 4] {
    [
        l.clamp(bounds[0], bounds[2]),
        b.clamp(bounds[1], bounds[3]),
        r.clamp(bounds[0], bounds[2]),
        t.clamp(bounds[1], bounds[3]),
    ]
}

fn numbers(values: impl IntoIterator<Item = f64>) -> Result<Vec<Object>, EditError> {
    values
        .into_iter()
        .map(|value| {
            if value.is_finite() {
                Ok(Object::Real(value))
            } else {
                Err(EditError::InvalidSize)
            }
        })
        .collect()
}

fn clamp_secondary_boxes(
    document: &Document,
    page: &mut Dictionary,
    bounds: [f64; 4],
    transform: Transform,
) -> Result<(), EditError> {
    for key in [b"TrimBox".as_slice(), b"BleedBox", b"ArtBox"] {
        if let Some([x1, y1, x2, y2]) = read_box(document, page, key)? {
            let rect = [x1.min(x2), y1.min(y2), x1.max(x2), y1.max(y2)];
            let rect = clamp_box(finite_box(transform.rect(rect))?, bounds);
            // A fully excluded box has no area. Its default is the CropBox.
            if checked_box(rect).is_ok() {
                page.set(key.to_vec(), numbers(rect)?);
            } else {
                page.remove(key);
            }
        }
    }
    Ok(())
}

fn user_unit(document: &Document, page: &Dictionary) -> Result<f64, EditError> {
    let Some(unit) = optional(document, page, b"UserUnit")? else {
        return Ok(1.0);
    };
    let unit = match unit {
        Object::Integer(value) => *value as f64,
        Object::Real(value) => *value,
        _ => return Err(EditError::InvalidSize),
    };
    if !unit.is_finite() || unit <= 0.0 {
        return Err(EditError::InvalidSize);
    }
    Ok(unit)
}

#[derive(Clone, Copy)]
struct Transform {
    scale: f64,
    x: f64,
    y: f64,
}

impl Transform {
    const IDENTITY: Self = Self {
        scale: 1.0,
        x: 0.0,
        y: 0.0,
    };

    fn fixed_matrix(self) -> Result<(Self, String), EditError> {
        // Bound the integer part and retain small scales without exponent notation.
        let fixed = |value: f64| -> Result<(f64, String), EditError> {
            let magnitude = value.abs();
            if !value.is_finite() || magnitude >= 1e90 {
                return Err(EditError::InvalidSize);
            }
            let precision = if magnitude > 0.0 && magnitude < 0.1 {
                (5.0 - magnitude.log10().floor()).min(90.0) as usize
            } else {
                6
            };
            let digits = format!("{value:.precision$}");
            let digits = digits.trim_end_matches('0').trim_end_matches('.');
            let parsed: f64 = digits.parse().map_err(invalid)?;
            Ok(if parsed == 0.0 {
                (0.0, "0".to_owned())
            } else {
                (parsed, digits.to_owned())
            })
        };
        let (scale, scale_text) = fixed(self.scale)?;
        let (x, x_text) = fixed(self.x)?;
        let (y, y_text) = fixed(self.y)?;
        if scale <= 0.0 {
            return Err(EditError::InvalidSize);
        }
        Ok((
            Self { scale, x, y },
            format!("q {scale_text} 0 0 {scale_text} {x_text} {y_text} cm\n"),
        ))
    }

    fn rect(self, [l, b, r, t]: [f64; 4]) -> [f64; 4] {
        [
            l * self.scale + self.x,
            b * self.scale + self.y,
            r * self.scale + self.x,
            t * self.scale + self.y,
        ]
    }

    fn points(self, document: &Document, object: &Object) -> Result<Vec<Object>, EditError> {
        let values = coordinates(document, object)?;
        let (pairs, remainder) = values.as_chunks::<2>();
        if !remainder.is_empty() {
            return Err(invalid("unpaired annotation coordinate"));
        }
        numbers(
            pairs
                .iter()
                .flat_map(|[x, y]| [x * self.scale + self.x, y * self.scale + self.y]),
        )
    }
}

fn wrap_contents(
    document: &mut Document,
    page: &mut Dictionary,
    prefix: &str,
) -> Result<(), EditError> {
    let Some(raw) = page.get(b"Contents").ok() else {
        return Ok(());
    };
    let (_, content) = document.dereference(raw).map_err(invalid)?;
    let original = match content {
        Object::Null => return Ok(()),
        Object::Array(items) => items.clone(),
        Object::Stream(_) => vec![raw.clone()],
        _ => return Err(invalid("invalid page contents")),
    };
    let start = add_object(
        document,
        Stream::new(Dictionary::new(), prefix.as_bytes().to_vec()).into(),
    )?;
    let end = add_object(
        document,
        Stream::new(Dictionary::new(), b"\nQ\n".to_vec()).into(),
    )?;
    let mut contents = vec![Object::Reference(start)];
    for item in original {
        contents.push(match item {
            Object::Reference(_) => item,
            _ => Object::Reference(add_object(document, item)?),
        });
    }
    contents.push(end.into());
    page.set("Contents", contents);
    Ok(())
}

fn shared_annotations(
    document: &Document,
    pages: &[ObjectId],
) -> Result<HashSet<ObjectId>, EditError> {
    let mut seen = HashSet::new();
    let mut shared = HashSet::new();
    for &page in pages {
        let annotations =
            read_annotations(document, document.get_dictionary(page).map_err(invalid)?)?;
        let mut ids: HashSet<_> = annotations.iter().filter_map(|(id, _)| *id).collect();
        ids.extend(
            hidden_popups(document, &annotations)?
                .into_iter()
                .map(|(id, _)| id),
        );
        for id in ids {
            if !seen.insert(id) {
                shared.insert(id);
            }
        }
    }
    Ok(shared)
}

fn resize_annotations(
    document: &mut Document,
    page_id: ObjectId,
    page: &mut Dictionary,
    transform: Transform,
    shared: &HashSet<ObjectId>,
    updates: &mut HashMap<ObjectId, Object>,
) -> Result<(), EditError> {
    let mut annotations = read_annotations(document, page)?;
    let listed = annotations.len();
    annotations.extend(
        hidden_popups(document, &annotations)?
            .into_iter()
            .map(|(id, popup)| (Some(id), popup)),
    );
    let annotations: Vec<_> = annotations
        .into_iter()
        .map(|(id, annotation)| (id, annotation.clone()))
        .collect();
    let mut copies = HashMap::new();
    for id in annotations
        .iter()
        .filter_map(|(id, _)| *id)
        .filter(|id| shared.contains(id))
    {
        if let std::collections::hash_map::Entry::Vacant(entry) = copies.entry(id) {
            entry.insert(add_object(document, Object::Null)?);
        }
    }
    let mut page_annotations = Vec::with_capacity(listed);
    for (index, (id, mut annotation)) in annotations.into_iter().enumerate() {
        let destination = id.map(|id| copies.get(&id).copied().unwrap_or(id));
        if destination != id {
            annotation.set("P", page_id);
        }
        for key in [b"Popup".as_slice(), b"Parent", b"IRT"] {
            if key == b"Parent" && !is_subtype(document, &annotation, b"Popup") {
                continue;
            }
            if let Some(copy) =
                annotation_reference(document, &annotation, key)?.and_then(|old| copies.get(&old))
            {
                annotation.set(key.to_vec(), *copy);
            }
        }
        if let Ok(Object::Dictionary(popup)) = annotation.get_mut(b"Popup") {
            transform_annotation(document, popup, transform)?;
        }
        transform_annotation(document, &mut annotation, transform)?;
        let object = annotation.into();
        let entry = if let Some(id) = destination {
            updates.insert(id, object);
            Object::Reference(id)
        } else {
            object
        };
        if index < listed {
            page_annotations.push(entry);
        }
    }
    if listed != 0 {
        page.set("Annots", page_annotations);
    }
    Ok(())
}

fn transform_annotation(
    document: &Document,
    annotation: &mut Dictionary,
    transform: Transform,
) -> Result<(), EditError> {
    for key in [b"Rect".as_slice(), b"QuadPoints", b"L", b"Vertices", b"CL"] {
        if let Some(value) = optional(document, annotation, key)? {
            annotation.set(key.to_vec(), transform.points(document, value)?);
        }
    }
    if let Some(value) = optional(document, annotation, b"RD")? {
        let differences = coordinates(document, value)?;
        annotation.set(
            "RD",
            numbers(differences.into_iter().map(|v| v * transform.scale))?,
        );
    }
    if let Some(ink) = optional(document, annotation, b"InkList")? {
        let strokes = ink
            .as_array()
            .map_err(invalid)?
            .iter()
            .map(|stroke| {
                let (_, stroke) = document.dereference(stroke).map_err(invalid)?;
                Ok(Object::Array(transform.points(document, stroke)?))
            })
            .collect::<Result<Vec<_>, EditError>>()?;
        annotation.set("InkList", strokes);
    }
    Ok(())
}

/// Publish `source` at `target` without overwriting an existing file.
///
/// Hard links are atomic, but some mobile storage (Android shared storage, exFAT SD cards,
/// cross-device paths) rejects them. In that case copy into a file opened with `create_new`,
/// which still refuses to replace an existing file, and remove the partial copy on failure.
fn publish_new(source: &std::path::Path, target: &std::path::Path) -> io::Result<()> {
    match std::fs::hard_link(source, target) {
        Ok(()) => Ok(()),
        Err(error) if error.kind() == io::ErrorKind::AlreadyExists => Err(error),
        Err(_) => {
            let mut output = std::fs::OpenOptions::new()
                .write(true)
                .create_new(true)
                .open(target)?;
            let copied = std::fs::File::open(source)
                .and_then(|mut input| io::copy(&mut input, &mut output))
                .and_then(|_| output.sync_all());
            if let Err(error) = copied {
                drop(output);
                let _ = std::fs::remove_file(target);
                return Err(error);
            }
            Ok(())
        }
    }
}
