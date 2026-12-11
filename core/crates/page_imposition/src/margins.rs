use engine_lopdf::LopdfEditor;
use lopdf::Object;
use pdfapp_core::editor::EditError;

use crate::geometry::{checked_box, clamp_secondary_boxes, invalid, numbers, page_geometry};
use crate::MAX_MARGIN_ADJUST_PT;

/// Adjust page margins in display-oriented PDF points without moving page
/// content.
///
/// Positive values expand outward (growing `CropBox`, and expanding `MediaBox`
/// whenever the new `CropBox` extends beyond it). Negative values trim inward
/// (shrinking `CropBox` while leaving `MediaBox` intact). If any page's
/// resulting `CropBox` collapses or exceeds finite bounds, an error is returned
/// and the document is left unchanged.
pub fn adjust_margins(
    editor: &mut LopdfEditor,
    pages: &[usize],
    top_pt: f64,
    bottom_pt: f64,
    left_pt: f64,
    right_pt: f64,
) -> Result<(), EditError> {
    let deltas = [top_pt, bottom_pt, left_pt, right_pt];
    for delta in deltas {
        if !delta.is_finite() || delta.abs() > MAX_MARGIN_ADJUST_PT {
            return Err(EditError::InvalidSize);
        }
    }

    let page_ids = editor.select_page_ids(pages)?;
    if page_ids.is_empty() || deltas.iter().all(|&delta| delta == 0.0) {
        return Ok(());
    }
    let trims = deltas.iter().any(|&delta| delta < 0.0);

    editor.try_update_document(|document| {
        let mut updates = Vec::with_capacity(page_ids.len());
        for page_id in page_ids {
            let mut page = document.get_dictionary(page_id).map_err(invalid)?.clone();
            let geometry = page_geometry(document, &page)?;

            let dt = top_pt / geometry.user_unit;
            let db = bottom_pt / geometry.user_unit;
            let dl = left_pt / geometry.user_unit;
            let dr = right_pt / geometry.user_unit;
            if ![dt, db, dl, dr].iter().all(|v| v.is_finite()) {
                return Err(EditError::InvalidSize);
            }

            // Map display outward deltas (left, bottom, right, top) to PDF box
            // outward deltas (pdf_left, pdf_bottom, pdf_right, pdf_top).
            let (d_l, d_b, d_r, d_t) = match geometry.rotate {
                90 => (dt, dl, db, dr),
                180 => (dr, dt, dl, db),
                270 => (db, dr, dt, dl),
                _ => (dl, db, dr, dt),
            };

            let [cl, cb, cr, ct] = geometry.crop_box;
            let new_crop = checked_box([cl - d_l, cb - d_b, cr + d_r, ct + d_t])?;

            let [ml, mb, mr, mt] = geometry.media_box;
            let new_media = checked_box([
                ml.min(new_crop[0]),
                mb.min(new_crop[1]),
                mr.max(new_crop[2]),
                mt.max(new_crop[3]),
            ])?;

            if new_media != geometry.media_box {
                page.set("MediaBox", numbers(new_media)?);
            }
            page.set("CropBox", numbers(new_crop)?);
            if trims {
                clamp_secondary_boxes(document, &mut page, new_crop)?;
            }

            updates.push((page_id, Object::Dictionary(page)));
        }
        Ok(((), updates))
    })
}
