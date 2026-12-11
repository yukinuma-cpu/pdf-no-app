use lopdf::{Dictionary, Document, Object, ObjectId};
use pdfapp_core::editor::EditError;

const MAX_PARENT_DEPTH: usize = 64;

pub(crate) const A4_PORTRAIT_PT: (f64, f64) = (595.28, 841.89);
pub(crate) const A3_PORTRAIT_PT: (f64, f64) = (841.89, 1190.55);
pub(crate) const LETTER_PORTRAIT_PT: (f64, f64) = (612.0, 792.0);

#[derive(Debug, Clone, Copy)]
pub(crate) struct PageGeometry {
    pub(crate) media_box: [f64; 4],
    pub(crate) crop_box: [f64; 4],
    pub(crate) rotate: i64,
    pub(crate) user_unit: f64,
    /// Displayed width in PDF points (`disp_w * user_unit`).
    pub(crate) disp_w_pt: f64,
    /// Displayed height in PDF points (`disp_h * user_unit`).
    pub(crate) disp_h_pt: f64,
    /// Affine matrix mapping source PDF coordinates inside `crop_box` to upright
    /// display coordinates `[0, 0, disp_w_pt, disp_h_pt]` in PDF points.
    pub(crate) pdf_to_disp_pt: [f64; 6],
}

pub(crate) fn page_geometry(
    document: &Document,
    page: &Dictionary,
) -> Result<PageGeometry, EditError> {
    let media_box = read_inherited_box(document, page, b"MediaBox")?
        .ok_or(EditError::InvalidSize)
        .and_then(checked_box)?;
    let crop_box = match read_inherited_box(document, page, b"CropBox")? {
        Some(raw) => checked_box(clamp_box(checked_box(raw)?, media_box))?,
        None => media_box,
    };
    let rotate = read_inherited_rotation(document, page)?;
    let user_unit = read_user_unit(document, page)?;

    let [l, b, r, t] = crop_box;
    let pdf_w = r - l;
    let pdf_h = t - b;
    let (disp_w, disp_h, pdf_to_disp_pt) = match rotate {
        90 => (
            pdf_h,
            pdf_w,
            [
                0.0,
                -user_unit,
                user_unit,
                0.0,
                -user_unit * b,
                user_unit * r,
            ],
        ),
        180 => (
            pdf_w,
            pdf_h,
            [
                -user_unit,
                0.0,
                0.0,
                -user_unit,
                user_unit * r,
                user_unit * t,
            ],
        ),
        270 => (
            pdf_h,
            pdf_w,
            [
                0.0,
                user_unit,
                -user_unit,
                0.0,
                user_unit * t,
                -user_unit * l,
            ],
        ),
        _ => (
            pdf_w,
            pdf_h,
            [
                user_unit,
                0.0,
                0.0,
                user_unit,
                -user_unit * l,
                -user_unit * b,
            ],
        ),
    };

    let disp_w_pt = disp_w * user_unit;
    let disp_h_pt = disp_h * user_unit;
    if !disp_w_pt.is_finite()
        || !disp_h_pt.is_finite()
        || disp_w_pt <= 0.0
        || disp_h_pt <= 0.0
        || !(disp_w_pt as f32).is_finite()
        || !(disp_h_pt as f32).is_finite()
        || !pdf_to_disp_pt.iter().all(|v| v.is_finite())
    {
        return Err(EditError::InvalidSize);
    }

    Ok(PageGeometry {
        media_box,
        crop_box,
        rotate,
        user_unit,
        disp_w_pt,
        disp_h_pt,
        pdf_to_disp_pt,
    })
}

/// Resolve a page attribute through `/Parent` without losing an indirect
/// reference (so callers can preserve shared references such as `/Resources`).
pub(crate) fn resolve_inherited_raw<'a>(
    document: &'a Document,
    page: &'a Dictionary,
    key: &[u8],
) -> Result<Option<&'a Object>, EditError> {
    let mut current = page;
    for _ in 0..MAX_PARENT_DEPTH {
        if let Ok(raw) = current.get(key) {
            let (_, object) = document.dereference(raw).map_err(invalid)?;
            if !object.is_null() {
                return Ok(Some(raw));
            }
        }
        let Ok(parent_ref) = current.get(b"Parent") else {
            return Ok(None);
        };
        let (_, parent_obj) = document.dereference(parent_ref).map_err(invalid)?;
        if parent_obj.is_null() {
            return Ok(None);
        }
        current = parent_obj.as_dict().map_err(invalid)?;
    }
    Err(invalid("page parent chain exceeds depth limit"))
}

pub(crate) fn resolve_inherited<'a>(
    document: &'a Document,
    page: &'a Dictionary,
    key: &[u8],
) -> Result<Option<&'a Object>, EditError> {
    match resolve_inherited_raw(document, page, key)? {
        Some(raw) => Ok(Some(document.dereference(raw).map_err(invalid)?.1)),
        None => Ok(None),
    }
}

pub(crate) fn optional<'a>(
    document: &'a Document,
    dict: &'a Dictionary,
    key: &[u8],
) -> Result<Option<&'a Object>, EditError> {
    match dict.get(key) {
        Ok(raw) => {
            let (_, obj) = document.dereference(raw).map_err(invalid)?;
            Ok((!obj.is_null()).then_some(obj))
        }
        Err(_) => Ok(None),
    }
}

pub(crate) fn read_box_from_object(
    document: &Document,
    object: &Object,
) -> Result<[f64; 4], EditError> {
    let array = object.as_array().map_err(invalid)?;
    if array.len() != 4 {
        return Err(EditError::InvalidSize);
    }
    let mut coords = [0.0; 4];
    for (slot, item) in coords.iter_mut().zip(array) {
        let (_, val) = document.dereference(item).map_err(invalid)?;
        *slot = match val {
            Object::Integer(v) => *v as f64,
            Object::Real(v) if v.is_finite() => *v,
            _ => return Err(EditError::InvalidSize),
        };
    }
    Ok([
        coords[0].min(coords[2]),
        coords[1].min(coords[3]),
        coords[0].max(coords[2]),
        coords[1].max(coords[3]),
    ])
}

pub(crate) fn read_inherited_box(
    document: &Document,
    page: &Dictionary,
    key: &[u8],
) -> Result<Option<[f64; 4]>, EditError> {
    let Some(object) = resolve_inherited(document, page, key)? else {
        return Ok(None);
    };
    Ok(Some(read_box_from_object(document, object)?))
}

pub(crate) fn read_box(
    document: &Document,
    dict: &Dictionary,
    key: &[u8],
) -> Result<Option<[f64; 4]>, EditError> {
    let Some(object) = optional(document, dict, key)? else {
        return Ok(None);
    };
    Ok(Some(read_box_from_object(document, object)?))
}

pub(crate) fn read_matrix(
    document: &Document,
    dict: &Dictionary,
    key: &[u8],
) -> Result<Option<[f64; 6]>, EditError> {
    let Some(object) = optional(document, dict, key)? else {
        return Ok(None);
    };
    let array = object.as_array().map_err(invalid)?;
    if array.len() != 6 {
        return Err(EditError::InvalidSize);
    }
    let mut values = [0.0; 6];
    for (slot, item) in values.iter_mut().zip(array) {
        let (_, val) = document.dereference(item).map_err(invalid)?;
        *slot = match val {
            Object::Integer(v) => *v as f64,
            Object::Real(v) if v.is_finite() => *v,
            _ => return Err(EditError::InvalidSize),
        };
    }
    Ok(Some(values))
}

pub(crate) fn checked_box(rect: [f64; 4]) -> Result<[f64; 4], EditError> {
    if rect
        .iter()
        .all(|v| v.is_finite() && (*v as f32).is_finite())
        && (rect[0] as f32) < (rect[2] as f32)
        && (rect[1] as f32) < (rect[3] as f32)
    {
        Ok(rect)
    } else {
        Err(EditError::InvalidSize)
    }
}

pub(crate) fn clamp_box([l, b, r, t]: [f64; 4], bounds: [f64; 4]) -> [f64; 4] {
    [
        l.clamp(bounds[0], bounds[2]),
        b.clamp(bounds[1], bounds[3]),
        r.clamp(bounds[0], bounds[2]),
        t.clamp(bounds[1], bounds[3]),
    ]
}

pub(crate) fn clamp_secondary_boxes(
    document: &Document,
    page: &mut Dictionary,
    bounds: [f64; 4],
) -> Result<(), EditError> {
    for key in [b"TrimBox".as_slice(), b"BleedBox", b"ArtBox"] {
        if let Some(rect) = read_box(document, page, key)? {
            let clamped = clamp_box(rect, bounds);
            if clamped == rect {
                continue;
            }
            if checked_box(clamped).is_ok() {
                page.set(key.to_vec(), numbers(clamped)?);
            } else {
                page.remove(key);
            }
        }
    }
    Ok(())
}

pub(crate) fn read_inherited_rotation(
    document: &Document,
    page: &Dictionary,
) -> Result<i64, EditError> {
    let Some(object) = resolve_inherited(document, page, b"Rotate")? else {
        return Ok(0);
    };
    let degrees = object.as_i64().map_err(invalid)?;
    if degrees % 90 != 0 {
        return Err(invalid("page Rotate is not a multiple of 90"));
    }
    Ok(degrees.rem_euclid(360))
}

pub(crate) fn read_user_unit(document: &Document, page: &Dictionary) -> Result<f64, EditError> {
    let Some(object) = optional(document, page, b"UserUnit")? else {
        return Ok(1.0);
    };
    let unit = match object {
        Object::Integer(v) => *v as f64,
        Object::Real(v) => *v,
        _ => return Err(EditError::InvalidSize),
    };
    if !unit.is_finite() || unit <= 0.0 || !(unit as f32).is_finite() {
        return Err(EditError::InvalidSize);
    }
    Ok(unit)
}

pub(crate) fn numbers(values: impl IntoIterator<Item = f64>) -> Result<Vec<Object>, EditError> {
    values
        .into_iter()
        .map(|value| {
            if value.is_finite() {
                Ok(Object::Real(if value == 0.0 { 0.0 } else { value }))
            } else {
                Err(EditError::InvalidSize)
            }
        })
        .collect()
}

pub(crate) fn push_matrix(out: &mut String, matrix: [f64; 6]) -> Result<(), EditError> {
    for (index, value) in matrix.into_iter().enumerate() {
        if index > 0 {
            out.push(' ');
        }
        push_pdf_num(out, value)?;
    }
    Ok(())
}

/// Format a finite floating-point number in fixed-point PDF syntax (no scientific
/// notation, no `-0`).
pub(crate) fn push_pdf_num(out: &mut String, value: f64) -> Result<(), EditError> {
    if !value.is_finite() || value.abs() >= 1e15 {
        return Err(EditError::InvalidSize);
    }
    let abs = value.abs();
    if abs < 1e-12 {
        out.push('0');
        return Ok(());
    }
    let precision = if abs < 0.01 {
        (6.0 - abs.log10().floor()).min(12.0) as usize
    } else {
        6
    };
    let formatted = format!("{value:.precision$}");
    let trimmed = formatted.trim_end_matches('0').trim_end_matches('.');
    if trimmed.is_empty() || trimmed == "-0" {
        out.push('0');
    } else {
        out.push_str(trimmed);
    }
    Ok(())
}

pub(crate) fn add_object(document: &mut Document, object: Object) -> Result<ObjectId, EditError> {
    // Reserve space for the xref stream and its Size entry.
    if document.max_id >= u32::MAX - 2 {
        return Err(invalid("PDF object number limit reached"));
    }
    Ok(document.add_object(object))
}

pub(crate) fn invalid(reason: impl std::fmt::Display) -> EditError {
    EditError::InvalidPdf(reason.to_string())
}
