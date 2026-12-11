//! Annotation creation, `/NM`-keyed update, and reference-cleaning deletion.

use std::collections::HashSet;

use lopdf::{dictionary, Dictionary, Document, Object, ObjectId};

use crate::appearance::{add_object, ap_dict, generate_normal_appearance};
use crate::encoding::{
    encode_pdf_text_string, format_default_appearance, format_default_style, needs_cid_font,
    ASCII_FONT_NAME, JAPANESE_FONT_NAME,
};
use crate::history::Edit;
use crate::model::{Annotation, AnnotationError, AnnotationKind, RgbColor};
use crate::read::{collect_pages, dict_get_deref, read_stamp_preset, read_text_string, safe_deref};

/// PDF annotation flag bit 3 (`Print`): display and print the annotation across viewers.
const ANNOT_FLAG_PRINT: i64 = 4;
const ANNOT_FLAG_NO_ZOOM: i64 = 8;
const ANNOT_FLAG_NO_ROTATE: i64 = 16;

const MAX_DEREF_DEPTH: usize = 32;

/// Keys managed by `Annotation` (excluding `/Type` and `/F`, which are preserved if present).
const MANAGED_KEYS: &[&[u8]] = &[
    b"Subtype",
    b"Rect",
    b"P",
    b"NM",
    b"M",
    b"T",
    b"C",
    b"IC",
    b"CA",
    b"Contents",
    b"AP",
    b"BS",
    b"Border",
    b"QuadPoints",
    b"InkList",
    b"Name",
    b"Open",
    b"DA",
    b"DS",
    b"IT",
    b"L",
    b"LE",
];

fn is_supported_subtype(subtype: &[u8]) -> bool {
    matches!(
        subtype,
        b"Highlight"
            | b"Underline"
            | b"StrikeOut"
            | b"Ink"
            | b"Text"
            | b"FreeText"
            | b"Square"
            | b"Circle"
            | b"Line"
    )
}

fn ensure_editable_existing_dict(
    document: &Document,
    dict: &Dictionary,
) -> Result<(), AnnotationError> {
    let Some((_, subtype_obj)) = dict_get_deref(document, dict, b"Subtype") else {
        return Err(AnnotationError::UnsupportedKind("<missing>".to_owned()));
    };
    let Ok(subtype) = subtype_obj.as_name() else {
        return Err(AnnotationError::UnsupportedKind("<invalid>".to_owned()));
    };
    let supported = if subtype == b"Stamp" {
        read_stamp_preset(document, dict).is_some()
    } else {
        is_supported_subtype(subtype)
    };
    if !supported {
        return Err(AnnotationError::UnsupportedKind(
            String::from_utf8_lossy(subtype).into_owned(),
        ));
    }
    Ok(())
}

fn effective_annotation_rect(
    annotation: &Annotation,
) -> Result<crate::model::Rect, AnnotationError> {
    let mut rect = annotation.rect.normalized();
    match &annotation.kind {
        AnnotationKind::Highlight { quad_points }
        | AnnotationKind::Underline { quad_points, .. }
        | AnnotationKind::StrikeOut { quad_points, .. } => {
            for qp in quad_points {
                rect = rect.union(qp.bounding_rect());
            }
        }
        AnnotationKind::Ink {
            strokes,
            border_width,
        } => {
            if let Some(bounds) = Annotation::suggested_ink_rect(strokes, *border_width) {
                rect = rect.union(bounds);
            }
        }
        AnnotationKind::Line {
            start,
            end,
            line_endings,
            border_width,
            ..
        } => {
            let bounds = Annotation::suggested_line_rect(*start, *end, *border_width, line_endings);
            rect = rect.union(bounds);
        }
        _ => {}
    }
    if !rect.is_finite() || rect.width() <= 0.0 || rect.height() <= 0.0 {
        return Err(AnnotationError::InvalidGeometry(
            "computed annotation rect is non-finite or degenerate".to_owned(),
        ));
    }
    Ok(rect)
}

/// Add a new annotation to `document` and attach its generated `/AP /N` appearance stream.
///
/// If `annotation.id` is empty, a unique `/NM` identifier is generated automatically.
/// Returns the assigned `/NM` identifier.
pub fn add_annotation(
    document: &mut Document,
    annotation: &Annotation,
) -> Result<String, AnnotationError> {
    Edit::run(document, |doc, edit| {
        add_annotation_impl(doc, edit, annotation, None, false)
    })
    .map(|(id, _)| id)
}

pub(crate) fn add_annotation_impl(
    document: &mut Document,
    edit: &mut Edit,
    annotation: &Annotation,
    text_font: Option<&[u8]>,
    simplify_ink: bool,
) -> Result<String, AnnotationError> {
    annotation.validate()?;
    let pages = collect_pages(document);
    let &page_id = pages
        .get(annotation.page)
        .ok_or(AnnotationError::PageOutOfRange {
            index: annotation.page,
            page_count: pages.len(),
        })?;

    let existing_nms = collect_existing_nms(document, &pages);
    let id = if annotation.id.is_empty() {
        generate_unique_nm(&existing_nms)
    } else {
        if existing_nms.contains(&annotation.id) {
            return Err(AnnotationError::DuplicateId(annotation.id.clone()));
        }
        annotation.id.clone()
    };

    let mut resolved = annotation.clone();
    resolved.id = id.clone();
    resolved.rect = effective_annotation_rect(&resolved)?;

    if let (true, AnnotationKind::Ink { strokes, .. }) = (simplify_ink, &mut resolved.kind) {
        for stroke in strokes {
            crate::signature::simplify(stroke);
        }
    }

    let ap_id = generate_normal_appearance(document, &resolved, text_font)?;
    let annot_dict = build_annotation_dict(&resolved, page_id, ap_id, None);
    let annot_id = add_object(document, Object::Dictionary(annot_dict))?;

    append_annot_to_page(document, edit, page_id, annot_id)?;
    Ok(id)
}

/// Update an existing annotation identified by `annotation.id` (`/NM`), regenerating
/// its `/AP /N` appearance stream and moving it across pages if `annotation.page` changed.
///
/// Returns [`AnnotationError::AmbiguousId`] if multiple annotations share `/NM`.
pub fn update_annotation(
    document: &mut Document,
    annotation: &Annotation,
) -> Result<(), AnnotationError> {
    Edit::run(document, |doc, edit| {
        update_annotation_impl(doc, edit, None, annotation, None)
    })
    .map(|((), _)| ())
}

/// Update an existing annotation located on `source_page` identified by
/// `annotation.id` (`/NM`), moving it to `annotation.page` if different.
pub fn update_annotation_on_page(
    document: &mut Document,
    source_page: usize,
    annotation: &Annotation,
) -> Result<(), AnnotationError> {
    Edit::run(document, |doc, edit| {
        update_annotation_impl(doc, edit, Some(source_page), annotation, None)
    })
    .map(|((), _)| ())
}

pub(crate) fn update_annotation_impl(
    document: &mut Document,
    edit: &mut Edit,
    source_page: Option<usize>,
    annotation: &Annotation,
    text_font: Option<&[u8]>,
) -> Result<(), AnnotationError> {
    if annotation.id.is_empty() {
        return Err(AnnotationError::EmptyId);
    }
    annotation.validate()?;

    let pages = collect_pages(document);
    let &new_page_id = pages
        .get(annotation.page)
        .ok_or(AnnotationError::PageOutOfRange {
            index: annotation.page,
            page_count: pages.len(),
        })?;

    let located = find_annotation_by_nm(document, &pages, &annotation.id, source_page)?;

    let existing_dict = match located.annot_id {
        Some(oid) => document
            .objects
            .get(&oid)
            .and_then(|o| o.as_dict().ok())
            .cloned(),
        None => get_inline_annot_dict(document, located.page_id, located.slot_index),
    };
    let Some(mut existing_dict) = existing_dict else {
        return Err(AnnotationError::NotFound(annotation.id.clone()));
    };
    ensure_editable_existing_dict(document, &existing_dict)?;
    if dict_get_deref(document, &existing_dict, b"Subtype")
        .and_then(|(_, value)| value.as_name().ok())
        == Some(b"Stamp".as_slice())
    {
        // The preset is stored in either /Name or /Subj; drop both so the new
        // preset's key is the only one left (otherwise /Name would win on read).
        existing_dict.remove(b"Name");
        existing_dict.remove(b"Subj");
    }

    // Validate destination (and source) /Annots arrays before mutating objects.
    let _ = validate_page_annots_for_write(document, located.page_id)?;
    if located.page_id != new_page_id {
        let _ = validate_page_annots_for_write(document, new_page_id)?;
    }

    edit.before_pruning_edit(document);
    let mut resolved = annotation.clone();
    resolved.rect = effective_annotation_rect(&resolved)?;

    let ap_id = generate_normal_appearance(document, &resolved, text_font)?;
    let updated_dict = build_annotation_dict(&resolved, new_page_id, ap_id, Some(existing_dict));

    match located.annot_id {
        Some(annot_id) => {
            edit.remember(document, annot_id);
            document
                .objects
                .insert(annot_id, Object::Dictionary(updated_dict));
            if located.page_id != new_page_id {
                let mut to_remove = HashSet::new();
                to_remove.insert(annot_id);
                remove_ids_from_page_annots(document, edit, located.page_id, &to_remove)?;
                append_annot_to_page(document, edit, new_page_id, annot_id)?;
            }
        }
        None => {
            let new_annot_id = add_object(document, Object::Dictionary(updated_dict))?;
            if located.page_id == new_page_id {
                replace_inline_annot_slot(
                    document,
                    edit,
                    located.page_id,
                    located.slot_index,
                    new_annot_id,
                )?;
            } else {
                remove_inline_annot_slot(document, edit, located.page_id, located.slot_index)?;
                append_annot_to_page(document, edit, new_page_id, new_annot_id)?;
            }
        }
    }

    edit.prune(document);
    Ok(())
}

/// Delete an annotation identified by `/NM`, removing it from its page's `/Annots`
/// array and cleaning up associated `/Popup` and `/IRT` references across the document.
///
/// Returns [`AnnotationError::AmbiguousId`] if multiple annotations share `/NM`.
pub fn delete_annotation(document: &mut Document, id: &str) -> Result<(), AnnotationError> {
    Edit::run(document, |doc, edit| {
        delete_annotation_impl(doc, edit, None, id)
    })
    .map(|((), _)| ())
}

/// Delete an annotation on a specific zero-based `page` identified by `/NM`.
pub fn delete_annotation_on_page(
    document: &mut Document,
    page: usize,
    id: &str,
) -> Result<(), AnnotationError> {
    Edit::run(document, |doc, edit| {
        delete_annotation_impl(doc, edit, Some(page), id)
    })
    .map(|((), _)| ())
}

pub(crate) fn delete_annotation_impl(
    document: &mut Document,
    edit: &mut Edit,
    page: Option<usize>,
    id: &str,
) -> Result<(), AnnotationError> {
    if id.is_empty() {
        return Err(AnnotationError::EmptyId);
    }

    let pages = collect_pages(document);
    let located = find_annotation_by_nm(document, &pages, id, page)?;

    let existing_dict = match located.annot_id {
        Some(oid) => document
            .objects
            .get(&oid)
            .and_then(|o| o.as_dict().ok())
            .cloned(),
        None => get_inline_annot_dict(document, located.page_id, located.slot_index),
    };
    let Some(existing_dict) = existing_dict else {
        return Err(AnnotationError::NotFound(id.to_owned()));
    };
    ensure_editable_existing_dict(document, &existing_dict)?;
    let _ = validate_page_annots_for_write(document, located.page_id)?;

    edit.before_pruning_edit(document);
    let Some(target_id) = located.annot_id else {
        remove_inline_annot_slot(document, edit, located.page_id, located.slot_index)?;
        edit.prune(document);
        return Ok(());
    };

    // Remove from the located page's /Annots first (copy-on-write).
    let mut target_only = HashSet::new();
    target_only.insert(target_id);
    remove_ids_from_page_annots(document, edit, located.page_id, &target_only)?;

    // If the same indirect annotation object is still referenced on another page
    // (e.g. via a shared /Annots array), keep the object alive and only detach it
    // from the requested page.
    let still_referenced_elsewhere = pages.iter().any(|&pid| {
        if pid == located.page_id {
            return false;
        }
        let Some(Object::Dictionary(page_dict)) = document.objects.get(&pid) else {
            return false;
        };
        let Some((_, Object::Array(annots))) = dict_get_deref(document, page_dict, b"Annots")
        else {
            return false;
        };
        annots
            .iter()
            .any(|entry| entry_resolves_to_any(document, entry, &target_only))
    });
    if still_referenced_elsewhere {
        edit.prune(document);
        return Ok(());
    }

    // Collect the target annotation and any /Popup annotations attached to it
    // (verifying both /Subtype /Popup and /Parent pointing to a removed annotation).
    let mut removed = HashSet::new();
    removed.insert(target_id);
    loop {
        let prev_len = removed.len();
        let mut to_add = Vec::new();
        for &rid in &removed {
            if let Some(Object::Dictionary(dict)) = document.objects.get(&rid) {
                if let Some((Some(popup_id), Object::Dictionary(popup_dict))) =
                    dict_get_deref(document, dict, b"Popup")
                {
                    let is_popup = matches!(
                        dict_get_deref(document, popup_dict, b"Subtype")
                            .and_then(|(_, o)| o.as_name().ok()),
                        Some(b"Popup")
                    );
                    let parent_matches = dict_get_deref(document, popup_dict, b"Parent")
                        .and_then(|(oid, _)| oid)
                        .is_some_and(|pid| removed.contains(&pid));
                    if is_popup && parent_matches {
                        to_add.push(popup_id);
                    }
                }
            }
        }
        for (&oid, obj) in &document.objects {
            if removed.contains(&oid) {
                continue;
            }
            let Ok(dict) = obj.as_dict() else {
                continue;
            };
            let is_popup = matches!(
                dict_get_deref(document, dict, b"Subtype").and_then(|(_, o)| o.as_name().ok()),
                Some(b"Popup")
            );
            if is_popup {
                if let Some((Some(parent_id), _)) = dict_get_deref(document, dict, b"Parent") {
                    if removed.contains(&parent_id) {
                        to_add.push(oid);
                    }
                }
            }
        }
        for oid in to_add {
            removed.insert(oid);
        }
        if removed.len() == prev_len {
            break;
        }
    }

    // Remove deleted IDs from every page's /Annots array (copy-on-write on each page).
    for &page_id in &pages {
        if validate_page_annots_for_write(document, page_id).is_ok() {
            let _ = remove_ids_from_page_annots(document, edit, page_id, &removed);
        }
    }

    // Clean /Popup, /IRT (+ /RT), /Parent in remaining objects.
    let remaining_ids: Vec<ObjectId> = document
        .objects
        .keys()
        .copied()
        .filter(|oid| !removed.contains(oid))
        .collect();

    // First compute which references resolve to removed objects (read-only borrow).
    let mut dict_keys_to_remove: Vec<(ObjectId, Vec<&'static [u8]>)> = Vec::new();
    for &oid in &remaining_ids {
        let Some(obj) = document.objects.get(&oid) else {
            continue;
        };
        let dict = match obj {
            Object::Dictionary(d) => d,
            Object::Stream(stream) => &stream.dict,
            _ => continue,
        };
        let mut keys = Vec::new();
        if points_to_removed(document, dict, b"Popup", &removed) {
            keys.push(b"Popup".as_slice());
        }
        if points_to_removed(document, dict, b"IRT", &removed) {
            keys.push(b"IRT".as_slice());
            if dict.has(b"RT") {
                keys.push(b"RT".as_slice());
            }
        }
        if points_to_removed(document, dict, b"Parent", &removed) {
            keys.push(b"Parent".as_slice());
        }
        if !keys.is_empty() {
            dict_keys_to_remove.push((oid, keys));
        }
    }

    for (oid, keys) in dict_keys_to_remove {
        edit.remember(document, oid);
        if let Some(obj) = document.objects.get_mut(&oid) {
            let dict = match obj {
                Object::Dictionary(d) => Some(d),
                Object::Stream(stream) => Some(&mut stream.dict),
                _ => None,
            };
            if let Some(dict) = dict {
                for key in keys {
                    dict.remove(key);
                }
            }
        }
    }

    for rid in &removed {
        edit.remove(document, *rid);
    }

    edit.prune(document);
    Ok(())
}

fn points_to_removed(
    document: &Document,
    dict: &Dictionary,
    key: &[u8],
    removed: &HashSet<ObjectId>,
) -> bool {
    let Ok(raw) = dict.get(key) else {
        return false;
    };
    entry_resolves_to_any(document, raw, removed)
}

fn entry_resolves_to_any<'a>(
    document: &'a Document,
    mut obj: &'a Object,
    targets: &HashSet<ObjectId>,
) -> bool {
    let mut visited = HashSet::new();
    for _ in 0..MAX_DEREF_DEPTH {
        let Object::Reference(id) = *obj else {
            return false;
        };
        if targets.contains(&id) {
            return true;
        }
        if !visited.insert(id) {
            return false;
        }
        let Some(next) = document.objects.get(&id) else {
            return false;
        };
        obj = next;
    }
    false
}

struct LocatedAnnotation {
    page_id: ObjectId,
    slot_index: usize,
    annot_id: Option<ObjectId>,
}

fn find_annotation_by_nm(
    document: &Document,
    pages: &[ObjectId],
    target_nm: &str,
    page_filter: Option<usize>,
) -> Result<LocatedAnnotation, AnnotationError> {
    let search_pages: Vec<ObjectId> = match page_filter {
        Some(page_idx) => {
            let &pid = pages.get(page_idx).ok_or(AnnotationError::PageOutOfRange {
                index: page_idx,
                page_count: pages.len(),
            })?;
            vec![pid]
        }
        None => pages.to_vec(),
    };

    let mut matches = Vec::new();
    for page_id in search_pages {
        let Some(Object::Dictionary(page_dict)) = document.objects.get(&page_id) else {
            continue;
        };
        let Some((_, Object::Array(annots))) = dict_get_deref(document, page_dict, b"Annots")
        else {
            continue;
        };
        let mut seen_ids = HashSet::new();
        for (slot_index, entry) in annots.iter().enumerate() {
            let Some((annot_id, Object::Dictionary(dict))) = safe_deref(document, entry) else {
                continue;
            };
            if let Some(oid) = annot_id {
                if !seen_ids.insert(oid) {
                    continue;
                }
            }
            if read_text_string(document, dict, b"NM").as_deref() == Some(target_nm) {
                matches.push(LocatedAnnotation {
                    page_id,
                    slot_index,
                    annot_id,
                });
            }
        }
    }

    match matches.len() {
        0 => Err(AnnotationError::NotFound(target_nm.to_owned())),
        1 => Ok(matches.remove(0)),
        _ => Err(AnnotationError::AmbiguousId(target_nm.to_owned())),
    }
}

fn collect_existing_nms(document: &Document, pages: &[ObjectId]) -> HashSet<String> {
    let mut nms = HashSet::new();
    for &page_id in pages {
        let Some(Object::Dictionary(page_dict)) = document.objects.get(&page_id) else {
            continue;
        };
        let Some((_, Object::Array(annots))) = dict_get_deref(document, page_dict, b"Annots")
        else {
            continue;
        };
        for entry in annots {
            let Some((_, Object::Dictionary(dict))) = safe_deref(document, entry) else {
                continue;
            };
            if let Some(nm) = read_text_string(document, dict, b"NM") {
                if !nm.is_empty() {
                    nms.insert(nm);
                }
            }
        }
    }
    nms
}

fn generate_unique_nm(existing: &HashSet<String>) -> String {
    let mut counter: u64 = 1;
    loop {
        let candidate = format!("pdfapp-annot-{counter:06}");
        if !existing.contains(&candidate) {
            return candidate;
        }
        counter = counter.saturating_add(1);
    }
}

fn rgb_object(color: RgbColor) -> Object {
    Object::Array(vec![
        Object::Real(f64::from(color.r)),
        Object::Real(f64::from(color.g)),
        Object::Real(f64::from(color.b)),
    ])
}

fn border_style_dict(width: f32) -> Dictionary {
    dictionary! {
        "Type" => "Border",
        "W" => width,
        "S" => "S",
    }
}

fn build_annotation_dict(
    annotation: &Annotation,
    page_id: ObjectId,
    ap_id: ObjectId,
    existing: Option<Dictionary>,
) -> Dictionary {
    let is_new = existing.is_none();
    let mut dict = existing.unwrap_or_default();
    for &key in MANAGED_KEYS {
        dict.remove(key);
    }

    let rect = annotation.rect.normalized();
    if !dict.has(b"Type") {
        dict.set("Type", "Annot");
    }
    dict.set("Subtype", annotation.kind.subtype_name());
    dict.set(
        "Rect",
        vec![
            Object::Real(f64::from(rect.x1)),
            Object::Real(f64::from(rect.y1)),
            Object::Real(f64::from(rect.x2)),
            Object::Real(f64::from(rect.y2)),
        ],
    );
    dict.set("P", page_id);
    let is_text = matches!(annotation.kind, AnnotationKind::Text { .. });
    if is_new && is_text {
        dict.set(
            "F",
            ANNOT_FLAG_PRINT | ANNOT_FLAG_NO_ZOOM | ANNOT_FLAG_NO_ROTATE,
        );
    } else if !is_text && !dict.has(b"F") {
        dict.set("F", ANNOT_FLAG_PRINT);
    }
    dict.set("NM", encode_pdf_text_string(&annotation.id));
    dict.set("CA", annotation.opacity);
    dict.set("AP", ap_dict(ap_id));

    if let Some(color) = annotation.color {
        dict.set("C", rgb_object(color));
    }
    if let Some(author) = &annotation.author {
        dict.set("T", encode_pdf_text_string(author));
    }
    if let Some(modified) = &annotation.modified {
        dict.set("M", encode_pdf_text_string(modified));
    }
    if let Some(contents) = &annotation.contents {
        dict.set("Contents", encode_pdf_text_string(contents));
    }

    match &annotation.kind {
        AnnotationKind::Highlight { quad_points }
        | AnnotationKind::Underline { quad_points, .. }
        | AnnotationKind::StrikeOut { quad_points, .. } => {
            let mut flat = Vec::with_capacity(quad_points.len() * 8);
            for qp in quad_points {
                for v in qp.to_array() {
                    flat.push(Object::Real(f64::from(v)));
                }
            }
            dict.set("QuadPoints", flat);
            match &annotation.kind {
                AnnotationKind::Underline { border_width, .. }
                | AnnotationKind::StrikeOut { border_width, .. } => {
                    dict.set("BS", border_style_dict(*border_width));
                }
                _ => {}
            }
        }
        AnnotationKind::Ink {
            strokes,
            border_width,
        } => {
            let ink_list: Vec<Object> = strokes
                .iter()
                .map(|stroke| {
                    let mut coords = Vec::with_capacity(stroke.len() * 2);
                    for pt in stroke {
                        coords.push(Object::Real(f64::from(pt.x)));
                        coords.push(Object::Real(f64::from(pt.y)));
                    }
                    Object::Array(coords)
                })
                .collect();
            dict.set("InkList", ink_list);
            dict.set("BS", border_style_dict(*border_width));
        }
        AnnotationKind::Text { icon, open } => {
            dict.set("Name", Object::Name(icon.as_pdf_name().as_bytes().to_vec()));
            dict.set("Open", *open);
        }
        AnnotationKind::FreeText {
            text,
            font_size,
            text_color,
            border_color,
            border_width,
        } => {
            let use_cid = needs_cid_font(text);
            let font_name = if use_cid {
                JAPANESE_FONT_NAME
            } else {
                ASCII_FONT_NAME
            };
            let font_family = if use_cid {
                JAPANESE_FONT_NAME
            } else {
                "Helvetica"
            };
            let da = format_default_appearance(font_name, *font_size, *text_color, *border_color);
            let ds = format_default_style(font_family, *font_size, *text_color);
            dict.set("IT", "FreeText");
            dict.set("Contents", encode_pdf_text_string(text));
            dict.set("DA", encode_pdf_text_string(&da));
            dict.set("DS", encode_pdf_text_string(&ds));
            dict.set("BS", border_style_dict(*border_width));
            dict.set(
                "Border",
                vec![
                    Object::Integer(0),
                    Object::Integer(0),
                    Object::Real(f64::from(*border_width)),
                ],
            );
        }
        AnnotationKind::Square {
            border_width,
            interior_color,
        }
        | AnnotationKind::Circle {
            border_width,
            interior_color,
        } => {
            dict.set("BS", border_style_dict(*border_width));
            if let Some(ic) = interior_color {
                dict.set("IC", rgb_object(*ic));
            }
        }
        AnnotationKind::Line {
            start,
            end,
            line_endings,
            border_width,
            interior_color,
        } => {
            dict.set(
                "L",
                vec![
                    Object::Real(f64::from(start.x)),
                    Object::Real(f64::from(start.y)),
                    Object::Real(f64::from(end.x)),
                    Object::Real(f64::from(end.y)),
                ],
            );
            dict.set(
                "LE",
                vec![
                    Object::Name(line_endings.0.as_pdf_name().as_bytes().to_vec()),
                    Object::Name(line_endings.1.as_pdf_name().as_bytes().to_vec()),
                ],
            );
            dict.set("BS", border_style_dict(*border_width));
            if let Some(ic) = interior_color {
                dict.set("IC", rgb_object(*ic));
            }
        }
        AnnotationKind::Stamp { preset } => {
            if let Some(name) = preset.pdf_name() {
                dict.set("Name", name);
            } else {
                dict.set("Subj", encode_pdf_text_string(preset.label()));
            }
        }
        AnnotationKind::Unsupported { .. } => {}
    }

    dict
}

fn validate_page_annots_for_write(
    document: &Document,
    page_id: ObjectId,
) -> Result<Option<Vec<Object>>, AnnotationError> {
    let page_dict = document
        .objects
        .get(&page_id)
        .and_then(|o| o.as_dict().ok())
        .ok_or_else(|| AnnotationError::InvalidPdf("missing page dictionary".to_owned()))?;

    let Ok(raw_annots) = page_dict.get(b"Annots") else {
        return Ok(None);
    };
    let Some((_, resolved)) = safe_deref(document, raw_annots) else {
        return Err(AnnotationError::InvalidPdf(
            "malformed or circular /Annots reference".to_owned(),
        ));
    };
    let Object::Array(items) = resolved else {
        return Err(AnnotationError::InvalidPdf(
            "/Annots is not an array".to_owned(),
        ));
    };
    Ok(Some(items.clone()))
}

fn append_annot_to_page(
    document: &mut Document,
    edit: &mut Edit,
    page_id: ObjectId,
    annot_id: ObjectId,
) -> Result<(), AnnotationError> {
    let mut items = validate_page_annots_for_write(document, page_id)?.unwrap_or_default();
    items.push(Object::Reference(annot_id));
    edit.remember(document, page_id);
    let page_dict = document
        .get_dictionary_mut(page_id)
        .map_err(|err| AnnotationError::InvalidPdf(err.to_string()))?;
    page_dict.set("Annots", Object::Array(items));
    Ok(())
}

fn remove_ids_from_page_annots(
    document: &mut Document,
    edit: &mut Edit,
    page_id: ObjectId,
    removed: &HashSet<ObjectId>,
) -> Result<(), AnnotationError> {
    let Some(mut items) = validate_page_annots_for_write(document, page_id)? else {
        return Ok(());
    };
    let orig_len = items.len();
    items.retain(|item| !entry_resolves_to_any(document, item, removed));
    if items.len() == orig_len {
        return Ok(());
    }
    edit.remember(document, page_id);
    let page_dict = document
        .get_dictionary_mut(page_id)
        .map_err(|err| AnnotationError::InvalidPdf(err.to_string()))?;
    if items.is_empty() {
        page_dict.remove(b"Annots");
    } else {
        page_dict.set("Annots", Object::Array(items));
    }
    Ok(())
}

fn get_inline_annot_dict(
    document: &Document,
    page_id: ObjectId,
    slot_index: usize,
) -> Option<Dictionary> {
    let page = document.objects.get(&page_id)?.as_dict().ok()?;
    let (_, Object::Array(annots)) = dict_get_deref(document, page, b"Annots")? else {
        return None;
    };
    annots.get(slot_index)?.as_dict().ok().cloned()
}

fn replace_inline_annot_slot(
    document: &mut Document,
    edit: &mut Edit,
    page_id: ObjectId,
    slot_index: usize,
    new_id: ObjectId,
) -> Result<(), AnnotationError> {
    let Some(mut items) = validate_page_annots_for_write(document, page_id)? else {
        return Ok(());
    };
    if let Some(slot) = items.get_mut(slot_index) {
        *slot = Object::Reference(new_id);
    }
    edit.remember(document, page_id);
    let page_dict = document
        .get_dictionary_mut(page_id)
        .map_err(|err| AnnotationError::InvalidPdf(err.to_string()))?;
    page_dict.set("Annots", Object::Array(items));
    Ok(())
}

fn remove_inline_annot_slot(
    document: &mut Document,
    edit: &mut Edit,
    page_id: ObjectId,
    slot_index: usize,
) -> Result<(), AnnotationError> {
    let Some(mut items) = validate_page_annots_for_write(document, page_id)? else {
        return Ok(());
    };
    if slot_index < items.len() {
        items.remove(slot_index);
    }
    edit.remember(document, page_id);
    let page_dict = document
        .get_dictionary_mut(page_id)
        .map_err(|err| AnnotationError::InvalidPdf(err.to_string()))?;
    if items.is_empty() {
        page_dict.remove(b"Annots");
    } else {
        page_dict.set("Annots", Object::Array(items));
    }
    Ok(())
}
