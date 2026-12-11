//! N-up page imposition, saddle-stitch booklets, and page margin adjustment.
//!
//! # Imposition architecture
//! `n_up` and `booklet` produce a brand-new `LopdfEditor` document without
//! mutating the input document. Each selected source page is imported as a PDF
//! Form XObject whose `/BBox` is the page's effective `CropBox`, whose
//! `/Matrix` normalizes `/Rotate`, `CropBox` origin offset, and `/UserUnit`
//! into upright display points `[0, 0, disp_w_pt, disp_h_pt]`, and whose
//! `/Resources` references the source page's inheritance-resolved resources
//! (sharing indirect objects across the output document).
//!
//! # Annotation and navigation policy
//! - Outlines (bookmarks), named destinations, AcroForm, and document-level
//!   navigation metadata are not carried into newly imposed documents.
//! - `/Subtype /Link`, `/Subtype /Widget`, `/Subtype /Popup`, and hidden
//!   annotations are never carried into imposed sheets and are counted in
//!   [`ImpositionResult::excluded_annotations`].
//! - Other visible annotations (e.g., Highlight, FreeText, Ink, Stamp, Sticky
//!   Note) are **flattened** onto the imposed sheet using their normal
//!   appearance stream (`/AP /N`), transformed into the source page's `/Rect`
//!   and clipped to the source page's `CropBox`. Annotations lacking a valid
//!   `/AP /N` Form XObject are excluded and counted in
//!   [`ImpositionResult::excluded_annotations`].

mod geometry;
mod margins;
mod xobject;

use engine_lopdf::LopdfEditor;
use pdfapp_core::editor::EditError;

use crate::geometry::{invalid, page_geometry, A3_PORTRAIT_PT, A4_PORTRAIT_PT, LETTER_PORTRAIT_PT};
use crate::xobject::{ImpositionBuilder, SheetPlacement};

pub use crate::margins::adjust_margins;

/// Maximum number of output pages allowed for `n_up` and `booklet`.
pub const MAX_OUTPUT_PAGES: usize = 10_000;
/// Maximum outer sheet margin in PDF points for `n_up`.
pub const MAX_MARGIN_PT: f64 = 10_000.0;
/// Maximum inter-cell gap in PDF points for `n_up`.
pub const MAX_GAP_PT: f64 = 10_000.0;
/// Maximum absolute margin adjustment delta in PDF points for `adjust_margins`.
pub const MAX_MARGIN_ADJUST_PT: f64 = 10_000.0;

/// Supported page counts per output sheet for N-up imposition.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PagesPerSheet {
    Two = 2,
    Four = 4,
    Six = 6,
    Nine = 9,
    Sixteen = 16,
}

impl PagesPerSheet {
    /// Parse an integer count (`2 | 4 | 6 | 9 | 16`), rejecting all other values.
    pub fn from_count(count: u8) -> Result<Self, EditError> {
        match count {
            2 => Ok(Self::Two),
            4 => Ok(Self::Four),
            6 => Ok(Self::Six),
            9 => Ok(Self::Nine),
            16 => Ok(Self::Sixteen),
            _ => Err(invalid("per_sheet must be one of 2, 4, 6, 9, or 16")),
        }
    }

    pub const fn count(self) -> usize {
        self as usize
    }

    const fn grid(self, landscape: bool) -> (usize, usize) {
        match (self, landscape) {
            (Self::Two, true) => (2, 1),
            (Self::Two, false) => (1, 2),
            (Self::Four, _) => (2, 2),
            (Self::Six, true) => (3, 2),
            (Self::Six, false) => (2, 3),
            (Self::Nine, _) => (3, 3),
            (Self::Sixteen, _) => (4, 4),
        }
    }
}

impl TryFrom<u8> for PagesPerSheet {
    type Error = EditError;

    fn try_from(value: u8) -> Result<Self, Self::Error> {
        Self::from_count(value)
    }
}

/// Target output sheet paper size.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SheetSize {
    A4,
    A3,
    Letter,
    /// Match the physical displayed dimensions of the first selected source page.
    Source,
}

/// Target output sheet orientation for `n_up`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SheetOrientation {
    /// Choose portrait or landscape to maximize the scale of the first page.
    Auto,
    Portrait,
    Landscape,
}

/// Placement order of source pages within each N-up sheet.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PageOrder {
    LeftToRightTopToBottom,
    RightToLeftTopToBottom,
    TopToBottomLeftToRight,
}

/// Binding edge for saddle-stitch booklets.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum BookletBinding {
    /// Spine on the left (western reading order).
    Left,
    /// Spine on the right (Japanese vertical / manga reading order).
    Right,
}

/// Output of `n_up` or `booklet`.
pub struct ImpositionResult {
    /// Newly created PDF document containing the imposed sheets.
    pub editor: LopdfEditor,
    /// Number of source annotations excluded from the output.
    pub excluded_annotations: usize,
    /// Number of source annotations flattened via `/AP /N` into the output.
    pub flattened_annotations: usize,
}

/// Impose selected zero-based pages onto new sheets with `per_sheet` pages per
/// sheet, preserving aspect ratio and centering each page inside its grid cell.
///
/// The input `editor` is never modified.
#[allow(clippy::too_many_arguments)]
pub fn n_up(
    editor: &LopdfEditor,
    pages: &[usize],
    per_sheet: PagesPerSheet,
    sheet: SheetSize,
    orientation: SheetOrientation,
    order: PageOrder,
    margin_pt: f64,
    gap_pt: f64,
    border: bool,
) -> Result<ImpositionResult, EditError> {
    if !margin_pt.is_finite() || !(0.0..=MAX_MARGIN_PT).contains(&margin_pt) {
        return Err(EditError::InvalidSize);
    }
    if !gap_pt.is_finite() || !(0.0..=MAX_GAP_PT).contains(&gap_pt) {
        return Err(EditError::InvalidSize);
    }

    let page_ids = editor.select_page_ids(pages)?;
    if page_ids.is_empty() {
        return Err(EditError::EmptyDocument);
    }

    let slots_per_sheet = per_sheet.count();
    let sheet_count = page_ids.len().div_ceil(slots_per_sheet);
    if sheet_count > MAX_OUTPUT_PAGES {
        return Err(invalid(format!(
            "output page count {sheet_count} exceeds maximum {MAX_OUTPUT_PAGES}"
        )));
    }

    let source = editor.document();
    let first_page = source.get_dictionary(page_ids[0]).map_err(invalid)?;
    let first_geo = page_geometry(source, first_page)?;

    let (sheet_w, sheet_h, cols, rows, cell_w, cell_h) = resolve_nup_layout(
        sheet,
        orientation,
        per_sheet,
        (first_geo.disp_w_pt, first_geo.disp_h_pt),
        margin_pt,
        gap_pt,
    )?;

    let mut builder = ImpositionBuilder::new(source)?;
    let mut prepared = Vec::with_capacity(page_ids.len());
    for page_id in page_ids {
        prepared.push(builder.prepare_source_page(source, page_id)?);
    }

    for chunk in prepared.chunks(slots_per_sheet) {
        let mut placements = Vec::with_capacity(chunk.len());
        for (slot_idx, page) in chunk.iter().enumerate() {
            let (col, row) = slot_position(order, cols, rows, slot_idx);
            let cell_x = margin_pt + col as f64 * (cell_w + gap_pt);
            let row_from_bottom = (rows - 1) - row;
            let cell_y = margin_pt + row_from_bottom as f64 * (cell_h + gap_pt);
            placements.push(SheetPlacement {
                page,
                cell_x,
                cell_y,
                cell_w,
                cell_h,
            });
        }
        builder.add_sheet_page(sheet_w, sheet_h, &placements, border)?;
    }

    let excluded_annotations = builder.excluded_annotations;
    let flattened_annotations = builder.flattened_annotations;
    let out_editor = builder.finish(source, editor.workspace())?;

    Ok(ImpositionResult {
        editor: out_editor,
        excluded_annotations,
        flattened_annotations,
    })
}

/// Impose selected zero-based pages as a saddle-stitch booklet.
///
/// The page count is padded to a multiple of 4 with trailing blank pages. Each
/// physical sheet produces two landscape output pages (front and back), each
/// holding two source pages side-by-side. With [`BookletBinding::Right`], the
/// left/right half assignment on every sheet side is mirrored relative to
/// [`BookletBinding::Left`].
///
/// The input `editor` is never modified.
pub fn booklet(
    editor: &LopdfEditor,
    pages: &[usize],
    sheet: SheetSize,
    binding: BookletBinding,
) -> Result<ImpositionResult, EditError> {
    let page_ids = editor.select_page_ids(pages)?;
    if page_ids.is_empty() {
        return Err(EditError::EmptyDocument);
    }

    let physical_sheets = page_ids.len().div_ceil(4);
    let total_slots = physical_sheets
        .checked_mul(4)
        .ok_or_else(|| invalid("booklet page count overflow"))?;
    let output_pages = total_slots / 2;
    if output_pages > MAX_OUTPUT_PAGES {
        return Err(invalid(format!(
            "output page count {output_pages} exceeds maximum {MAX_OUTPUT_PAGES}"
        )));
    }

    let source = editor.document();
    let first_page = source.get_dictionary(page_ids[0]).map_err(invalid)?;
    let first_geo = page_geometry(source, first_page)?;

    let (base_short, base_long) =
        base_sheet_portrait(sheet, (first_geo.disp_w_pt, first_geo.disp_h_pt))?;
    // Booklet sheets are always landscape (two half-pages side-by-side).
    let sheet_w = base_long;
    let sheet_h = base_short;
    let half_w = sheet_w * 0.5;
    if !half_w.is_finite() || half_w <= 0.0 || !sheet_h.is_finite() || sheet_h <= 0.0 {
        return Err(EditError::InvalidSize);
    }

    let mut builder = ImpositionBuilder::new(source)?;
    let mut prepared = Vec::with_capacity(page_ids.len());
    for page_id in page_ids {
        prepared.push(builder.prepare_source_page(source, page_id)?);
    }

    let pairs = booklet_page_pairs(prepared.len(), binding);
    for (left_idx, right_idx) in pairs {
        let mut placements = Vec::with_capacity(2);
        if let Some(idx) = left_idx {
            placements.push(SheetPlacement {
                page: &prepared[idx],
                cell_x: 0.0,
                cell_y: 0.0,
                cell_w: half_w,
                cell_h: sheet_h,
            });
        }
        if let Some(idx) = right_idx {
            placements.push(SheetPlacement {
                page: &prepared[idx],
                cell_x: half_w,
                cell_y: 0.0,
                cell_w: half_w,
                cell_h: sheet_h,
            });
        }
        builder.add_sheet_page(sheet_w, sheet_h, &placements, false)?;
    }

    let excluded_annotations = builder.excluded_annotations;
    let flattened_annotations = builder.flattened_annotations;
    let out_editor = builder.finish(source, editor.workspace())?;

    Ok(ImpositionResult {
        editor: out_editor,
        excluded_annotations,
        flattened_annotations,
    })
}

/// Compute `(left_page_index, right_page_index)` for each output PDF page of a
/// saddle-stitch booklet with `page_count` source pages.
///
/// Indices are zero-based into the selected source page list; `None` denotes a
/// blank padding slot.
pub fn booklet_page_pairs(
    page_count: usize,
    binding: BookletBinding,
) -> Vec<(Option<usize>, Option<usize>)> {
    if page_count == 0 {
        return Vec::new();
    }
    let physical_sheets = page_count.div_ceil(4);
    let total = physical_sheets * 4;
    let lookup = |slot: usize| (slot < page_count).then_some(slot);
    let mut pairs = Vec::with_capacity(physical_sheets * 2);

    for k in 0..physical_sheets {
        let front_high = lookup(total - 1 - 2 * k);
        let front_low = lookup(2 * k);
        let back_low = lookup(2 * k + 1);
        let back_high = lookup(total - 2 - 2 * k);

        match binding {
            BookletBinding::Left => {
                pairs.push((front_high, front_low));
                pairs.push((back_low, back_high));
            }
            BookletBinding::Right => {
                pairs.push((front_low, front_high));
                pairs.push((back_high, back_low));
            }
        }
    }
    pairs
}

fn base_sheet_portrait(
    sheet: SheetSize,
    first_page_pt: (f64, f64),
) -> Result<(f64, f64), EditError> {
    let (w, h) = match sheet {
        SheetSize::A4 => A4_PORTRAIT_PT,
        SheetSize::A3 => A3_PORTRAIT_PT,
        SheetSize::Letter => LETTER_PORTRAIT_PT,
        SheetSize::Source => first_page_pt,
    };
    if !w.is_finite() || !h.is_finite() || w <= 0.0 || h <= 0.0 {
        return Err(EditError::InvalidSize);
    }
    Ok((w.min(h), w.max(h)))
}

fn resolve_nup_layout(
    sheet: SheetSize,
    orientation: SheetOrientation,
    per_sheet: PagesPerSheet,
    first_page_pt: (f64, f64),
    margin_pt: f64,
    gap_pt: f64,
) -> Result<(f64, f64, usize, usize, f64, f64), EditError> {
    let (short_side, long_side) = base_sheet_portrait(sheet, first_page_pt)?;

    let evaluate = |landscape: bool| -> Option<(f64, f64, usize, usize, f64, f64, f64)> {
        let (sheet_w, sheet_h) = if landscape {
            (long_side, short_side)
        } else {
            (short_side, long_side)
        };
        let (cols, rows) = per_sheet.grid(landscape);
        let usable_w = sheet_w - 2.0 * margin_pt - (cols - 1) as f64 * gap_pt;
        let usable_h = sheet_h - 2.0 * margin_pt - (rows - 1) as f64 * gap_pt;
        if !usable_w.is_finite() || !usable_h.is_finite() || usable_w <= 0.0 || usable_h <= 0.0 {
            return None;
        }
        let cell_w = usable_w / cols as f64;
        let cell_h = usable_h / rows as f64;
        if !cell_w.is_finite() || !cell_h.is_finite() || cell_w <= 0.0 || cell_h <= 0.0 {
            return None;
        }
        let scale = (cell_w / first_page_pt.0).min(cell_h / first_page_pt.1);
        if !scale.is_finite() || scale <= 0.0 {
            return None;
        }
        Some((sheet_w, sheet_h, cols, rows, cell_w, cell_h, scale))
    };

    let chosen = match orientation {
        SheetOrientation::Portrait => evaluate(false),
        SheetOrientation::Landscape => evaluate(true),
        SheetOrientation::Auto => {
            let portrait = evaluate(false);
            let landscape = evaluate(true);
            match (portrait, landscape) {
                (Some(p), Some(l)) => {
                    let first_is_landscape = first_page_pt.0 > first_page_pt.1;
                    if (l.6 - p.6).abs() <= 1e-9 {
                        if first_is_landscape {
                            Some(l)
                        } else {
                            Some(p)
                        }
                    } else if l.6 > p.6 {
                        Some(l)
                    } else {
                        Some(p)
                    }
                }
                (Some(p), None) => Some(p),
                (None, Some(l)) => Some(l),
                (None, None) => None,
            }
        }
    };

    let (sheet_w, sheet_h, cols, rows, cell_w, cell_h, _) = chosen.ok_or(EditError::InvalidSize)?;
    Ok((sheet_w, sheet_h, cols, rows, cell_w, cell_h))
}

fn slot_position(order: PageOrder, cols: usize, rows: usize, slot: usize) -> (usize, usize) {
    match order {
        PageOrder::LeftToRightTopToBottom => (slot % cols, slot / cols),
        PageOrder::RightToLeftTopToBottom => ((cols - 1) - (slot % cols), slot / cols),
        PageOrder::TopToBottomLeftToRight => (slot / rows, slot % rows),
    }
}
