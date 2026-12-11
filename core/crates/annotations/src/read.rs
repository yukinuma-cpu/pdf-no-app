//! Defensive, cycle-safe PDF page and annotation reader.

use std::collections::HashSet;

use lopdf::{Dictionary, Document, Object, ObjectId};

use crate::encoding::{decode_pdf_text_string, parse_default_appearance};
use crate::model::{
    Annotation, AnnotationError, AnnotationKind, LineEnding, PageGeometry, Point, QuadPoints, Rect,
    RgbColor, StampPreset, TextIcon,
};

const MAX_DEREF_DEPTH: usize = 32;

/// Safely resolve an object reference chain without risking infinite loops or panics.
pub fn safe_deref<'a>(
    document: &'a Document,
    mut object: &'a Object,
) -> Option<(Option<ObjectId>, &'a Object)> {
    let mut last_id = None;
    let mut visited = HashSet::new();
    for _ in 0..MAX_DEREF_DEPTH {
        match object {
            Object::Reference(id) => {
                if !visited.insert(*id) {
                    return None;
                }
                last_id = Some(*id);
                object = document.objects.get(id)?;
            }
            other => return Some((last_id, other)),
        }
    }
    None
}

/// Safely resolve an optional dictionary key.
pub(crate) fn dict_get_deref<'a>(
    document: &'a Document,
    dict: &'a Dictionary,
    key: &[u8],
) -> Option<(Option<ObjectId>, &'a Object)> {
    let raw = dict.get(key).ok()?;
    safe_deref(document, raw)
}

/// Collect page `ObjectId`s in document order using a cycle-safe iterative traversal.
pub fn collect_pages(document: &Document) -> Vec<ObjectId> {
    let mut pages = Vec::new();
    let Some(root_ref) = document.trailer.get(b"Root").ok() else {
        return pages;
    };
    let Some((_, Object::Dictionary(catalog))) = safe_deref(document, root_ref) else {
        return pages;
    };
    let Some(pages_ref) = catalog.get(b"Pages").ok() else {
        return pages;
    };
    let Some((Some(pages_root_id), _)) = safe_deref(document, pages_ref) else {
        return pages;
    };

    let mut visited = HashSet::new();
    let mut stack = vec![pages_root_id];
    while let Some(node_id) = stack.pop() {
        if !visited.insert(node_id) {
            continue;
        }
        let Some(Object::Dictionary(node)) = document.objects.get(&node_id) else {
            continue;
        };
        let node_type = dict_get_deref(document, node, b"Type").and_then(|(_, o)| o.as_name().ok());
        match node_type {
            Some(b"Pages") => {
                if let Some((_, Object::Array(kids))) = dict_get_deref(document, node, b"Kids") {
                    for kid in kids.iter().rev() {
                        if let Some((Some(kid_id), _)) = safe_deref(document, kid) {
                            stack.push(kid_id);
                        }
                    }
                }
            }
            Some(b"Page") => {
                pages.push(node_id);
            }
            _ => {
                // Tolerate malformed intermediate nodes that have /Kids without /Type.
                if let Some((_, Object::Array(kids))) = dict_get_deref(document, node, b"Kids") {
                    for kid in kids.iter().rev() {
                        if let Some((Some(kid_id), _)) = safe_deref(document, kid) {
                            stack.push(kid_id);
                        }
                    }
                }
            }
        }
    }
    pages
}

pub(crate) fn page_geometry(
    document: &Document,
    page_id: ObjectId,
) -> Result<PageGeometry, AnnotationError> {
    let mut node = document
        .objects
        .get(&page_id)
        .and_then(|obj| obj.as_dict().ok());
    let mut visited = HashSet::from([page_id]);
    let mut media_box = None;
    let mut crop_box = None;
    let mut rotation = None;
    while let Some(dict) = node {
        media_box = media_box.or_else(|| read_rect(document, dict, b"MediaBox"));
        crop_box = crop_box.or_else(|| read_rect(document, dict, b"CropBox"));
        rotation = rotation.or_else(|| {
            dict_get_deref(document, dict, b"Rotate").and_then(|(_, obj)| obj.as_i64().ok())
        });
        if media_box.is_some() && crop_box.is_some() && rotation.is_some() {
            break;
        }
        node = dict_get_deref(document, dict, b"Parent").and_then(|(id, obj)| {
            if id.is_some_and(|id| !visited.insert(id)) {
                return None;
            }
            obj.as_dict().ok()
        });
    }

    let media = media_box
        .ok_or_else(|| AnnotationError::InvalidPdf("page has no MediaBox".into()))?
        .normalized();
    let crop = crop_box.map_or(media, Rect::normalized);
    // PDFium's FPDF_GetPageBoundingBox uses the intersection of the two boxes.
    let crop_box = Rect::new(
        crop.x1.max(media.x1),
        crop.y1.max(media.y1),
        crop.x2.min(media.x2),
        crop.y2.min(media.y2),
    );
    if crop_box.x1 >= crop_box.x2 || crop_box.y1 >= crop_box.y2 {
        return Err(AnnotationError::InvalidPdf(
            "page has empty visible bounds".into(),
        ));
    }
    let degrees = rotation.unwrap_or_default();
    if degrees % 90 != 0 {
        return Err(AnnotationError::InvalidPdf(
            "page Rotate is not a multiple of 90".into(),
        ));
    }
    Ok(PageGeometry {
        crop_box,
        rotation: degrees.rem_euclid(360) as u32,
    })
}

/// Detect digital signatures, DocTimeStamps, signature field `/V` references,
/// and Catalog `/Perms` signature dictionaries (including when `/Type` is omitted).
pub(crate) fn has_digital_signature(document: &Document) -> bool {
    // 1. Check Catalog /Perms (DocMDP, UR, UR3, etc.).
    if let Ok(root_ref) = document.trailer.get(b"Root") {
        if let Some((_, Object::Dictionary(catalog))) = safe_deref(document, root_ref) {
            if let Some((_, Object::Dictionary(perms))) =
                dict_get_deref(document, catalog, b"Perms")
            {
                for (_, val) in perms.iter() {
                    if matches!(
                        safe_deref(document, val),
                        Some((_, Object::Dictionary(_) | Object::Stream(_)))
                    ) {
                        return true;
                    }
                }
            }
        }
    }

    // 2. Walk all objects and trailer entries for signature dictionaries or /FT /Sig + /V.
    let mut pending: Vec<&Object> = document
        .objects
        .values()
        .chain(document.trailer.iter().map(|(_, v)| v))
        .collect();
    while let Some(value) = pending.pop() {
        match value {
            Object::Array(items) => pending.extend(items),
            Object::Dictionary(dict) | Object::Stream(lopdf::Stream { dict, .. }) => {
                if is_signature_dict(document, dict) {
                    return true;
                }
                pending.extend(dict.iter().map(|(_, v)| v));
            }
            _ => {}
        }
    }
    false
}

fn is_signature_dict(document: &Document, dict: &Dictionary) -> bool {
    let type_name = dict_get_deref(document, dict, b"Type").and_then(|(_, o)| o.as_name().ok());
    if matches!(type_name, Some(b"Sig" | b"DocTimeStamp")) {
        return true;
    }
    if dict.has(b"ByteRange") {
        return true;
    }
    if dict.has(b"SubFilter") && dict.has(b"Contents") {
        return true;
    }
    let ft_name = dict_get_deref(document, dict, b"FT").and_then(|(_, o)| o.as_name().ok());
    matches!(ft_name, Some(b"Sig"))
        && matches!(
            dict_get_deref(document, dict, b"V"),
            Some((_, Object::Dictionary(_) | Object::Stream(_)))
        )
}

/// List all annotations across all pages of `document`.
///
/// Malformed `/Annots` entries (non-arrays, missing references, circular references)
/// are skipped gracefully without panicking. Unsupported annotation subtypes are
/// returned as [`AnnotationKind::Unsupported`] with their subtype name and rectangle.
pub fn list_annotations(document: &Document) -> Vec<Annotation> {
    let pages = collect_pages(document);
    let mut all = Vec::new();
    for (page_index, page_id) in pages.into_iter().enumerate() {
        collect_page_annotations_into(document, page_id, page_index, &mut all);
    }
    all
}

/// List all annotations on a single zero-based page.
pub fn list_page_annotations(
    document: &Document,
    page: usize,
) -> Result<Vec<Annotation>, AnnotationError> {
    let pages = collect_pages(document);
    let &page_id = pages.get(page).ok_or(AnnotationError::PageOutOfRange {
        index: page,
        page_count: pages.len(),
    })?;
    let mut out = Vec::new();
    collect_page_annotations_into(document, page_id, page, &mut out);
    Ok(out)
}

fn collect_page_annotations_into(
    document: &Document,
    page_id: ObjectId,
    page_index: usize,
    out: &mut Vec<Annotation>,
) {
    let Some(Object::Dictionary(page_dict)) = document.objects.get(&page_id) else {
        return;
    };
    let Some((_, Object::Array(annots))) = dict_get_deref(document, page_dict, b"Annots") else {
        return;
    };
    let mut seen_ids = HashSet::new();
    for entry in annots {
        let Some((annot_id, Object::Dictionary(annot_dict))) = safe_deref(document, entry) else {
            continue;
        };
        if let Some(id) = annot_id {
            if !seen_ids.insert(id) {
                continue;
            }
        }
        out.push(parse_annotation(document, annot_dict, page_index));
    }
}

fn parse_annotation(document: &Document, dict: &Dictionary, page: usize) -> Annotation {
    let id = read_text_string(document, dict, b"NM").unwrap_or_default();
    let rect = read_rect(document, dict, b"Rect").unwrap_or(Rect::new(0.0, 0.0, 0.0, 0.0));
    let color = read_color(document, dict, b"C");
    let opacity = read_number(document, dict, b"CA")
        .filter(|v| v.is_finite())
        .map(|v| v.clamp(0.0, 1.0))
        .unwrap_or(1.0);
    let author = read_text_string(document, dict, b"T");
    let modified = read_text_string(document, dict, b"M");
    let contents = read_text_string(document, dict, b"Contents");

    let subtype = dict_get_deref(document, dict, b"Subtype")
        .and_then(|(_, o)| o.as_name().ok())
        .map(|bytes| String::from_utf8_lossy(bytes).into_owned())
        .unwrap_or_default();

    let kind = match subtype.as_str() {
        "Highlight" => AnnotationKind::Highlight {
            quad_points: read_quad_points(document, dict),
        },
        "Underline" => {
            let quad_points = read_quad_points(document, dict);
            AnnotationKind::Underline {
                border_width: read_border_width(
                    document,
                    dict,
                    default_markup_border_width(&quad_points),
                ),
                quad_points,
            }
        }
        "StrikeOut" => {
            let quad_points = read_quad_points(document, dict);
            AnnotationKind::StrikeOut {
                border_width: read_border_width(
                    document,
                    dict,
                    default_markup_border_width(&quad_points),
                ),
                quad_points,
            }
        }
        "Ink" => AnnotationKind::Ink {
            strokes: read_ink_list(document, dict),
            border_width: read_border_width(document, dict, 1.0),
        },
        "Text" => {
            let icon = dict_get_deref(document, dict, b"Name")
                .and_then(|(_, o)| o.as_name().ok())
                .map(|bytes| TextIcon::from_pdf_name(&String::from_utf8_lossy(bytes)))
                .unwrap_or(TextIcon::Note);
            let open = dict_get_deref(document, dict, b"Open")
                .and_then(|(_, o)| o.as_bool().ok())
                .unwrap_or(false);
            AnnotationKind::Text { icon, open }
        }
        "FreeText" => {
            let da_raw = read_text_string(document, dict, b"DA").unwrap_or_default();
            let parsed_da = parse_default_appearance(&da_raw);
            let border_width = read_border_width(document, dict, 0.0);
            AnnotationKind::FreeText {
                text: contents.clone().unwrap_or_default(),
                font_size: parsed_da.font_size.unwrap_or(12.0),
                text_color: parsed_da.text_color.unwrap_or(RgbColor::BLACK),
                border_color: parsed_da.border_color,
                border_width,
            }
        }
        "Square" => AnnotationKind::Square {
            border_width: read_border_width(document, dict, 1.0),
            interior_color: read_color(document, dict, b"IC"),
        },
        "Circle" => AnnotationKind::Circle {
            border_width: read_border_width(document, dict, 1.0),
            interior_color: read_color(document, dict, b"IC"),
        },
        "Line" => {
            let (start, end) = read_line_endpoints(document, dict, rect);
            let line_endings = read_line_endings(document, dict);
            AnnotationKind::Line {
                start,
                end,
                line_endings,
                border_width: read_border_width(document, dict, 1.0),
                interior_color: read_color(document, dict, b"IC"),
            }
        }
        "Stamp" => match read_stamp_preset(document, dict) {
            Some(preset) => AnnotationKind::Stamp { preset },
            None => AnnotationKind::Unsupported { subtype },
        },
        _ => AnnotationKind::Unsupported { subtype },
    };

    Annotation {
        id,
        page,
        rect,
        color,
        opacity,
        author,
        modified,
        contents,
        kind,
    }
}

pub(crate) fn read_stamp_preset(document: &Document, dict: &Dictionary) -> Option<StampPreset> {
    if dict.has(b"Name") {
        let name = dict_get_deref(document, dict, b"Name")?.1.as_name().ok()?;
        return StampPreset::ALL.into_iter().find(|preset| {
            preset
                .pdf_name()
                .is_some_and(|standard| standard.as_bytes() == name)
        });
    }
    let subject = read_text_string(document, dict, b"Subj")?;
    StampPreset::ALL
        .into_iter()
        .find(|preset| preset.pdf_name().is_none() && preset.label() == subject)
}

pub(crate) fn read_text_string(
    document: &Document,
    dict: &Dictionary,
    key: &[u8],
) -> Option<String> {
    let (_, obj) = dict_get_deref(document, dict, key)?;
    match obj {
        Object::String(bytes, _) => Some(decode_pdf_text_string(bytes)),
        _ => None,
    }
}

fn read_number(document: &Document, dict: &Dictionary, key: &[u8]) -> Option<f32> {
    let (_, obj) = dict_get_deref(document, dict, key)?;
    object_as_f32(document, obj)
}

fn object_as_f32(document: &Document, obj: &Object) -> Option<f32> {
    let (_, resolved) = safe_deref(document, obj)?;
    let val = match *resolved {
        Object::Real(v) => v as f32,
        Object::Integer(v) => v as f32,
        _ => return None,
    };
    val.is_finite().then_some(val)
}

fn read_f32_array(document: &Document, dict: &Dictionary, key: &[u8]) -> Option<Vec<f32>> {
    let (_, Object::Array(items)) = dict_get_deref(document, dict, key)? else {
        return None;
    };
    let mut values = Vec::with_capacity(items.len());
    for item in items {
        values.push(object_as_f32(document, item)?);
    }
    Some(values)
}

fn read_rect(document: &Document, dict: &Dictionary, key: &[u8]) -> Option<Rect> {
    let values = read_f32_array(document, dict, key)?;
    if values.len() < 4 {
        return None;
    }
    Some(Rect::new(values[0], values[1], values[2], values[3]))
}

fn read_color(document: &Document, dict: &Dictionary, key: &[u8]) -> Option<RgbColor> {
    let values = read_f32_array(document, dict, key)?;
    match values.as_slice() {
        [] => None,
        [g] => {
            let g = g.clamp(0.0, 1.0);
            Some(RgbColor::new(g, g, g))
        }
        [r, g, b] => Some(RgbColor::new(
            r.clamp(0.0, 1.0),
            g.clamp(0.0, 1.0),
            b.clamp(0.0, 1.0),
        )),
        [c, m, y, k] => {
            let c = c.clamp(0.0, 1.0);
            let m = m.clamp(0.0, 1.0);
            let y = y.clamp(0.0, 1.0);
            let k = k.clamp(0.0, 1.0);
            Some(RgbColor::new(
                (1.0 - c) * (1.0 - k),
                (1.0 - m) * (1.0 - k),
                (1.0 - y) * (1.0 - k),
            ))
        }
        _ => None,
    }
}

fn read_quad_points(document: &Document, dict: &Dictionary) -> Vec<QuadPoints> {
    let Some(values) = read_f32_array(document, dict, b"QuadPoints") else {
        return Vec::new();
    };
    values
        .as_chunks::<8>()
        .0
        .iter()
        .filter_map(|chunk| QuadPoints::from_slice(chunk).map(QuadPoints::normalized_z_order))
        .collect()
}

fn read_ink_list(document: &Document, dict: &Dictionary) -> Vec<Vec<Point>> {
    let Some((_, Object::Array(stroke_objs))) = dict_get_deref(document, dict, b"InkList") else {
        return Vec::new();
    };
    let mut strokes = Vec::with_capacity(stroke_objs.len());
    for stroke_obj in stroke_objs {
        let Some((_, Object::Array(coords))) = safe_deref(document, stroke_obj) else {
            continue;
        };
        let mut points = Vec::with_capacity(coords.len() / 2);
        for [x_obj, y_obj] in coords.as_chunks::<2>().0 {
            if let (Some(x), Some(y)) = (
                object_as_f32(document, x_obj),
                object_as_f32(document, y_obj),
            ) {
                points.push(Point::new(x, y));
            }
        }
        if !points.is_empty() {
            strokes.push(points);
        }
    }
    strokes
}

fn default_markup_border_width(quad_points: &[QuadPoints]) -> f32 {
    let mut heights = quad_points.iter().map(|quad| {
        let [tl, tr, bl, br] = quad.normalized_z_order().points;
        ((tl.x - bl.x).hypot(tl.y - bl.y) + (tr.x - br.x).hypot(tr.y - br.y)) * 0.5
    });
    let Some(first) = heights.next() else {
        return 1.0;
    };
    let (sum, count) = heights.fold((first, 1usize), |(sum, count), height| {
        (sum + height, count + 1)
    });
    (sum / count as f32 * 0.08).clamp(0.8, 3.0)
}

fn read_border_width(document: &Document, dict: &Dictionary, default: f32) -> f32 {
    if let Some((_, Object::Dictionary(bs))) = dict_get_deref(document, dict, b"BS") {
        if let Some(w) = read_number(document, bs, b"W") {
            return w.max(0.0);
        }
    }
    if let Some(border) = read_f32_array(document, dict, b"Border") {
        if let Some(&w) = border.get(2) {
            return w.max(0.0);
        }
    }
    default
}

fn read_line_endpoints(
    document: &Document,
    dict: &Dictionary,
    fallback_rect: Rect,
) -> (Point, Point) {
    if let Some(values) = read_f32_array(document, dict, b"L") {
        if values.len() >= 4 {
            return (
                Point::new(values[0], values[1]),
                Point::new(values[2], values[3]),
            );
        }
    }
    (
        Point::new(fallback_rect.x1, fallback_rect.y1),
        Point::new(fallback_rect.x2, fallback_rect.y2),
    )
}

fn read_line_endings(document: &Document, dict: &Dictionary) -> (LineEnding, LineEnding) {
    let Some((_, Object::Array(items))) = dict_get_deref(document, dict, b"LE") else {
        return (LineEnding::None, LineEnding::None);
    };
    let start = items
        .first()
        .and_then(|o| safe_deref(document, o))
        .and_then(|(_, o)| o.as_name().ok())
        .map(|b| LineEnding::from_pdf_name(&String::from_utf8_lossy(b)))
        .unwrap_or(LineEnding::None);
    let end = items
        .get(1)
        .and_then(|o| safe_deref(document, o))
        .and_then(|(_, o)| o.as_name().ok())
        .map(|b| LineEnding::from_pdf_name(&String::from_utf8_lossy(b)))
        .unwrap_or(LineEnding::None);
    (start, end)
}
