use std::collections::{HashMap, HashSet};
use std::io;
use std::ops::Range;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};

use lopdf::{Dictionary, Document, Object, ObjectId, Stream};
use pdfapp_core::editor::{EditError, PdfEditor};

use crate::{add_object, invalid, page_labels, page_tree, verify_page_count, LopdfEditor};

impl LopdfEditor {
    pub fn duplicate(&mut self, pages: &[usize]) -> Result<(), EditError> {
        let selected = self.selected(pages)?;
        if selected.is_empty() {
            return Ok(());
        }
        let copies = self.allocate(|document| {
            let mut copies = HashMap::new();
            let mut counterparts = HashMap::new();
            let mut annotations = Vec::new();
            for id in selected {
                let mut page = document.get_dictionary(id).map_err(invalid)?.clone();
                let new_id = add_object(document, Object::Null)?;
                let mut source_annotations = read_annotations(document, &page)?;
                // Some producers reference a Popup only from its parent.
                let mut seen: HashSet<_> = source_annotations
                    .iter()
                    .filter_map(|(id, _)| *id)
                    .collect();
                let popups = source_annotations
                    .iter()
                    .filter_map(|(_, annotation)| annotation.get(b"Popup").ok())
                    .map(|popup| read_annotation(document, popup))
                    .collect::<Result<Vec<_>, _>>()?;
                source_annotations.extend(popups.into_iter().filter(|(id, popup)| {
                    is_subtype(document, popup, b"Popup") && id.is_some_and(|id| seen.insert(id))
                }));

                let mut page_annotations = Vec::new();
                for (old, mut annotation) in source_annotations {
                    // Widgets belong to the original AcroForm field tree.
                    // Copying them here would break that relationship.
                    if is_subtype(document, &annotation, b"Widget") {
                        continue;
                    }
                    annotation.set("P", new_id);
                    annotation.remove(b"StructParent");
                    let new = add_object(document, Object::Null)?;
                    if let Some(old) = old {
                        counterparts.insert(old, new);
                    }
                    page_annotations.push(Object::Reference(new));
                    annotations.push((new, annotation));
                }
                page.remove(b"StructParents");
                page.remove(b"Annots");
                if !page_annotations.is_empty() {
                    page.set("Annots", page_annotations);
                }
                document.objects.insert(new_id, page.into());
                copies.insert(id, new_id);
            }
            for (id, mut annotation) in annotations {
                remap_annotation(document, &mut annotation, &counterparts)?;
                document.objects.insert(id, annotation.into());
            }
            Ok(copies)
        })?;

        let mut pages = Vec::with_capacity(self.pages.len() + copies.len());
        let mut order = Vec::with_capacity(pages.capacity());
        let count = self.pages.len();
        for (index, &id) in self.pages.iter().enumerate() {
            pages.push(id);
            order.push(index);
            if let Some(&copy) = copies.get(&id) {
                pages.push(copy);
                order.push(index);
            }
        }
        self.set_pages(pages)?;
        page_labels::adjust_for_reorder(&mut self.document, count, &order);
        Ok(())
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
            || ranges
                .iter()
                .any(|range| range.is_empty() || range.end > self.pages.len())
        {
            return Err(invalid("invalid split ranges"));
        }
        if base_name.trim().is_empty()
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
        let mut number = 0;
        for index in 0..ranges.len() {
            loop {
                number += 1;
                let path = output_dir.join(format!("{base_name} ({number}).pdf"));
                match publish_new(&stage.path(index), &path) {
                    Ok(()) => {
                        outputs.push(path);
                        break;
                    }
                    Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {}
                    Err(error) => {
                        for output in outputs {
                            std::fs::remove_file(output)?;
                        }
                        return Err(error.into());
                    }
                }
            }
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
                let media =
                    read_box(document, &page, b"MediaBox")?.ok_or(EditError::InvalidSize)?;
                if let Some(rect) = rect {
                    let crop = visible_box(document, &page, media)?;
                    let rotation = page_tree::rotation(document, &page)?;
                    let unit = user_unit(document, &page)?;
                    let [x1, y1, x2, y2] = rect.map(|coordinate| coordinate / unit);
                    let [l, b, r, t] = crop;
                    let pdf_rect = match rotation {
                        90 => [l + y1, b + x1, l + y2, b + x2],
                        180 => [r - x2, b + y1, r - x1, b + y2],
                        270 => [r - y2, t - x2, r - y1, t - x1],
                        _ => [l + x1, t - y2, l + x2, t - y1],
                    };
                    let crop = checked_box(clamp_box(pdf_rect, media))?;
                    page.set("CropBox", numbers(crop)?);
                    clamp_secondary_boxes(document, &mut page, crop, Transform::IDENTITY)?;
                } else {
                    page.remove(b"CropBox");
                    clamp_secondary_boxes(document, &mut page, media, Transform::IDENTITY)?;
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
        let updates = self.allocate(|document| {
            let mut updates = HashMap::new();
            for id in ids {
                let mut page = document.get_dictionary(id).map_err(invalid)?.clone();
                let [left, bottom, right, top] =
                    read_box(document, &page, b"MediaBox")?.ok_or(EditError::InvalidSize)?;
                let unit = user_unit(document, &page)?;
                let (width, height) = match page_tree::rotation(document, &page)? {
                    90 | 270 => (height_pt / unit, width_pt / unit),
                    _ => (width_pt / unit, height_pt / unit),
                };
                let bounds = checked_box([left, bottom, left + width, bottom + height])?;
                let transform = if contain {
                    let scale = (width / (right - left)).min(height / (top - bottom));
                    let transform = Transform {
                        scale,
                        x: left + (width - (right - left) * scale) / 2.0 - left * scale,
                        y: bottom + (height - (top - bottom) * scale) / 2.0 - bottom * scale,
                    };
                    wrap_contents(document, &mut page, transform)?;
                    resize_annotations(document, &mut page, transform, &mut updates)?;
                    transform
                } else {
                    Transform::IDENTITY
                };
                page.set("MediaBox", numbers(bounds)?);
                page.set("CropBox", numbers(bounds)?);
                clamp_secondary_boxes(document, &mut page, bounds, transform)?;
                updates.insert(id, page.into());
            }
            Ok(updates)
        })?;
        self.document.objects.extend(updates);
        Ok(())
    }

    // Prepare changes without mutating existing objects until all pages validate.
    fn allocate<T>(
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
        loop {
            let number = NEXT.fetch_add(1, Ordering::Relaxed);
            let path = output.join(format!(".pdf-split-{}-{number}", std::process::id()));
            match std::fs::create_dir(&path) {
                Ok(()) => return Ok(Self(path)),
                Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {}
                Err(error) => return Err(error),
            }
        }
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

type PageAnnotation = (Option<ObjectId>, Dictionary);

fn read_annotation(document: &Document, object: &Object) -> Result<PageAnnotation, EditError> {
    let (id, object) = document.dereference(object).map_err(invalid)?;
    Ok((id, object.as_dict().map_err(invalid)?.clone()))
}

fn read_annotations(
    document: &Document,
    page: &Dictionary,
) -> Result<Vec<PageAnnotation>, EditError> {
    let Some(array) = optional(document, page, b"Annots")? else {
        return Ok(Vec::new());
    };
    array
        .as_array()
        .map_err(invalid)?
        .iter()
        .map(|value| read_annotation(document, value))
        .collect()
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
    counterparts: &HashMap<ObjectId, ObjectId>,
) -> Result<(), EditError> {
    for key in [b"Popup".as_slice(), b"IRT", b"Parent"] {
        if key == b"Parent" && !is_subtype(document, annotation, b"Popup") {
            continue;
        }
        if let Ok(value) = annotation.get(key) {
            let (old, _) = document.dereference(value).map_err(invalid)?;
            if let Some(new) = old.and_then(|old| counterparts.get(&old)) {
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
            Ok([x1.min(x2), y1.min(y2), x1.max(x2), y1.max(y2)])
        })
        .transpose()
}

fn visible_box(
    document: &Document,
    page: &Dictionary,
    media: [f64; 4],
) -> Result<[f64; 4], EditError> {
    checked_box(clamp_box(
        read_box(document, page, b"CropBox")?.unwrap_or(media),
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
        if let Some(rect) = read_box(document, page, key)? {
            let rect = clamp_box(transform.rect(rect), bounds);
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
    transform: Transform,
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
    let Transform { scale, x, y } = transform;
    let prefix = format!("q {scale} 0 0 {scale} {x} {y} cm\n");
    let start = add_object(
        document,
        Stream::new(Dictionary::new(), prefix.into_bytes()).into(),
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

fn resize_annotations(
    document: &Document,
    page: &mut Dictionary,
    transform: Transform,
    updates: &mut HashMap<ObjectId, Object>,
) -> Result<(), EditError> {
    let mut annotations = Vec::new();
    for (id, mut annotation) in read_annotations(document, page)? {
        for key in [b"Rect".as_slice(), b"QuadPoints"] {
            if let Some(value) = optional(document, &annotation, key)? {
                annotation.set(key.to_vec(), transform.points(document, value)?);
            }
        }
        if let Some(ink) = optional(document, &annotation, b"InkList")? {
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
        let object = Object::Dictionary(annotation);
        if let Some(id) = id {
            updates.insert(id, object);
            annotations.push(id.into());
        } else {
            annotations.push(object);
        }
    }
    if !annotations.is_empty() {
        page.set("Annots", annotations);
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
