//! Annotation creation, `/NM`-keyed update, and reference-cleaning deletion.

use std::collections::HashSet;

use lopdf::{dictionary, Dictionary, Document, Object, ObjectId};

use crate::appearance::{add_object, ap_dict, generate_normal_appearance};
use crate::encoding::{
    encode_pdf_text_string, format_default_appearance, format_default_style, needs_cid_font,
    ASCII_FONT_NAME, JAPANESE_FONT_NAME,
};
use crate::model::{Annotation, AnnotationError, AnnotationKind, RgbColor};
use crate::read::{collect_pages, dict_get_deref, read_text_string, safe_deref};

/// PDF annotation flag bit 3 (`Print`): display and print the annotation across viewers.
const ANNOT_FLAG_PRINT: i64 = 4;

/// Subtype-specific keys that are regenerated on update so changing subtype never
/// leaves stale entries behind.
const MANAGED_KEYS: &[&[u8]] = &[
    b"Type",
    b"Subtype",
    b"Rect",
    b"P",
    b"F",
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

/// Add a new annotation to `document` and attach its generated `/AP /N` appearance stream.
///
/// If `annotation.id` is empty, a unique `/NM` identifier is generated automatically.
/// Returns the assigned `/NM` identifier.
pub fn add_annotation(
    document: &mut Document,
    annotation: &Annotation,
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
    resolved.rect = resolved.rect.normalized();

    let ap_id = generate_normal_appearance(document, &resolved)?;
    let annot_dict = build_annotation_dict(&resolved, page_id, ap_id, None);
    let annot_id = add_object(document, Object::Dictionary(annot_dict))?;

    append_annot_to_page(document, page_id, annot_id)?;
    Ok(id)
}

/// Update an existing annotation identified by `annotation.id` (`/NM`), regenerating
/// its `/AP /N` appearance stream and moving it across pages if `annotation.page` changed.
pub fn update_annotation(
    document: &mut Document,
    annotation: &Annotation,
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

    let located = find_annotation_by_nm(document, &pages, &annotation.id)
        .ok_or_else(|| AnnotationError::NotFound(annotation.id.clone()))?;

    let mut resolved = annotation.clone();
    resolved.rect = resolved.rect.normalized();

    let existing_dict = match located.annot_id {
        Some(oid) => document
            .objects
            .get(&oid)
            .and_then(|o| o.as_dict().ok())
            .cloned(),
        None => get_inline_annot_dict(document, located.page_id, located.slot_index),
    };

    let ap_id = generate_normal_appearance(document, &resolved)?;
    let updated_dict = build_annotation_dict(&resolved, new_page_id, ap_id, existing_dict);

    match located.annot_id {
        Some(annot_id) => {
            document
                .objects
                .insert(annot_id, Object::Dictionary(updated_dict));
            if located.page_id != new_page_id {
                let mut to_remove = HashSet::new();
                to_remove.insert(annot_id);
                remove_ids_from_page_annots(document, located.page_id, &to_remove);
                append_annot_to_page(document, new_page_id, annot_id)?;
            }
        }
        None => {
            let new_annot_id = add_object(document, Object::Dictionary(updated_dict))?;
            if located.page_id == new_page_id {
                replace_inline_annot_slot(
                    document,
                    located.page_id,
                    located.slot_index,
                    new_annot_id,
                );
            } else {
                remove_inline_annot_slot(document, located.page_id, located.slot_index);
                append_annot_to_page(document, new_page_id, new_annot_id)?;
            }
        }
    }

    document.prune_objects();
    Ok(())
}

/// Delete an annotation identified by `/NM`, removing it from its page's `/Annots`
/// array and cleaning up associated `/Popup` and `/IRT` references across the document.
pub fn delete_annotation(document: &mut Document, id: &str) -> Result<(), AnnotationError> {
    if id.is_empty() {
        return Err(AnnotationError::EmptyId);
    }

    let pages = collect_pages(document);
    let located = find_annotation_by_nm(document, &pages, id)
        .ok_or_else(|| AnnotationError::NotFound(id.to_owned()))?;

    let Some(target_id) = located.annot_id else {
        remove_inline_annot_slot(document, located.page_id, located.slot_index);
        document.prune_objects();
        return Ok(());
    };

    // Collect the target annotation and any /Popup annotations attached to it
    // (either via target's /Popup or via a Popup's /Parent pointing to target).
    let mut removed = HashSet::new();
    removed.insert(target_id);
    loop {
        let prev_len = removed.len();
        let mut to_add = Vec::new();
        for &rid in &removed {
            if let Some(Object::Dictionary(dict)) = document.objects.get(&rid) {
                if let Some((Some(popup_id), _)) = dict_get_deref(document, dict, b"Popup") {
                    to_add.push(popup_id);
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

    // Remove deleted IDs from every page's /Annots array.
    for &page_id in &pages {
        remove_ids_from_page_annots(document, page_id, &removed);
    }

    // Clean /Popup, /IRT (+ /RT), /Parent, and array references in all remaining objects.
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

    // Strip any stray references to removed IDs inside AcroForm /Fields or indirect arrays.
    clean_remaining_arrays(document, &remaining_ids, &removed);

    for rid in &removed {
        document.objects.remove(rid);
    }

    document.prune_objects();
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
    if let Object::Reference(direct_id) = raw {
        if removed.contains(direct_id) {
            return true;
        }
    }
    dict_get_deref(document, dict, key)
        .and_then(|(oid, _)| oid)
        .is_some_and(|oid| removed.contains(&oid))
}

fn clean_remaining_arrays(
    document: &mut Document,
    remaining_ids: &[ObjectId],
    removed: &HashSet<ObjectId>,
) {
    for &oid in remaining_ids {
        let Some(obj) = document.objects.get_mut(&oid) else {
            continue;
        };
        match obj {
            Object::Dictionary(dict) => {
                for key in [b"Annots".as_slice(), b"Fields", b"Kids", b"CO"] {
                    if let Ok(Object::Array(items)) = dict.get_mut(key) {
                        items.retain(|item| !is_removed_ref(item, removed));
                    }
                }
            }
            Object::Array(items) => {
                items.retain(|item| !is_removed_ref(item, removed));
            }
            _ => {}
        }
    }
}

fn is_removed_ref(obj: &Object, removed: &HashSet<ObjectId>) -> bool {
    matches!(obj, Object::Reference(id) if removed.contains(id))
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
) -> Option<LocatedAnnotation> {
    for &page_id in pages {
        let Some(Object::Dictionary(page_dict)) = document.objects.get(&page_id) else {
            continue;
        };
        let Some((_, Object::Array(annots))) = dict_get_deref(document, page_dict, b"Annots")
        else {
            continue;
        };
        for (slot_index, entry) in annots.iter().enumerate() {
            let Some((annot_id, Object::Dictionary(dict))) = safe_deref(document, entry) else {
                continue;
            };
            if read_text_string(document, dict, b"NM").as_deref() == Some(target_nm) {
                return Some(LocatedAnnotation {
                    page_id,
                    slot_index,
                    annot_id,
                });
            }
        }
    }
    None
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
    let mut dict = existing.unwrap_or_default();
    for &key in MANAGED_KEYS {
        dict.remove(key);
    }

    let rect = annotation.rect.normalized();
    dict.set("Type", "Annot");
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
    dict.set("F", ANNOT_FLAG_PRINT);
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
        | AnnotationKind::Underline { quad_points }
        | AnnotationKind::StrikeOut { quad_points } => {
            let mut flat = Vec::with_capacity(quad_points.len() * 8);
            for qp in quad_points {
                for v in qp.to_array() {
                    flat.push(Object::Real(f64::from(v)));
                }
            }
            dict.set("QuadPoints", flat);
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
        AnnotationKind::Unsupported { .. } => {}
    }

    dict
}

fn append_annot_to_page(
    document: &mut Document,
    page_id: ObjectId,
    annot_id: ObjectId,
) -> Result<(), AnnotationError> {
    let indirect_array_id = document
        .objects
        .get(&page_id)
        .and_then(|o| o.as_dict().ok())
        .and_then(|page| dict_get_deref(document, page, b"Annots"))
        .and_then(|(oid, obj)| match (oid, obj) {
            (Some(id), Object::Array(_)) => Some(id),
            _ => None,
        });

    if let Some(array_id) = indirect_array_id {
        if let Some(Object::Array(items)) = document.objects.get_mut(&array_id) {
            items.push(Object::Reference(annot_id));
            return Ok(());
        }
    }

    let page_dict = document
        .get_dictionary_mut(page_id)
        .map_err(|err| AnnotationError::InvalidPdf(err.to_string()))?;
    match page_dict.get_mut(b"Annots") {
        Ok(Object::Array(items)) => {
            items.push(Object::Reference(annot_id));
        }
        _ => {
            page_dict.set("Annots", vec![Object::Reference(annot_id)]);
        }
    }
    Ok(())
}

fn remove_ids_from_page_annots(
    document: &mut Document,
    page_id: ObjectId,
    removed: &HashSet<ObjectId>,
) {
    let indirect_array_id = document
        .objects
        .get(&page_id)
        .and_then(|o| o.as_dict().ok())
        .and_then(|page| dict_get_deref(document, page, b"Annots"))
        .and_then(|(oid, obj)| match (oid, obj) {
            (Some(id), Object::Array(_)) => Some(id),
            _ => None,
        });

    if let Some(array_id) = indirect_array_id {
        let is_now_empty = if let Some(Object::Array(items)) = document.objects.get_mut(&array_id) {
            items.retain(|item| !is_removed_ref(item, removed));
            items.is_empty()
        } else {
            false
        };
        if is_now_empty {
            if let Ok(page_dict) = document.get_dictionary_mut(page_id) {
                page_dict.remove(b"Annots");
            }
        }
        return;
    }

    if let Ok(page_dict) = document.get_dictionary_mut(page_id) {
        let is_now_empty = match page_dict.get_mut(b"Annots") {
            Ok(Object::Array(items)) => {
                items.retain(|item| !is_removed_ref(item, removed));
                items.is_empty()
            }
            _ => false,
        };
        if is_now_empty {
            page_dict.remove(b"Annots");
        }
    }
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
    page_id: ObjectId,
    slot_index: usize,
    new_id: ObjectId,
) {
    let indirect_array_id = document
        .objects
        .get(&page_id)
        .and_then(|o| o.as_dict().ok())
        .and_then(|page| dict_get_deref(document, page, b"Annots"))
        .and_then(|(oid, obj)| match (oid, obj) {
            (Some(id), Object::Array(_)) => Some(id),
            _ => None,
        });

    if let Some(array_id) = indirect_array_id {
        if let Some(Object::Array(items)) = document.objects.get_mut(&array_id) {
            if let Some(slot) = items.get_mut(slot_index) {
                *slot = Object::Reference(new_id);
            }
        }
        return;
    }

    if let Ok(page_dict) = document.get_dictionary_mut(page_id) {
        if let Ok(Object::Array(items)) = page_dict.get_mut(b"Annots") {
            if let Some(slot) = items.get_mut(slot_index) {
                *slot = Object::Reference(new_id);
            }
        }
    }
}

fn remove_inline_annot_slot(document: &mut Document, page_id: ObjectId, slot_index: usize) {
    let indirect_array_id = document
        .objects
        .get(&page_id)
        .and_then(|o| o.as_dict().ok())
        .and_then(|page| dict_get_deref(document, page, b"Annots"))
        .and_then(|(oid, obj)| match (oid, obj) {
            (Some(id), Object::Array(_)) => Some(id),
            _ => None,
        });

    if let Some(array_id) = indirect_array_id {
        let is_now_empty = if let Some(Object::Array(items)) = document.objects.get_mut(&array_id) {
            if slot_index < items.len() {
                items.remove(slot_index);
            }
            items.is_empty()
        } else {
            false
        };
        if is_now_empty {
            if let Ok(page_dict) = document.get_dictionary_mut(page_id) {
                page_dict.remove(b"Annots");
            }
        }
        return;
    }

    if let Ok(page_dict) = document.get_dictionary_mut(page_id) {
        let is_now_empty = match page_dict.get_mut(b"Annots") {
            Ok(Object::Array(items)) => {
                if slot_index < items.len() {
                    items.remove(slot_index);
                }
                items.is_empty()
            }
            _ => false,
        };
        if is_now_empty {
            page_dict.remove(b"Annots");
        }
    }
}
