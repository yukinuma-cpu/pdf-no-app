//! Page numbers and text watermarks layered on top of existing PDF page content.
//!
//! # Crate placement rationale
//! `annotations` depends on `engine_lopdf` (for strict post-save validation via
//! `engine_lopdf::validate`), so `engine_lopdf` cannot depend on `annotations`
//! without introducing a cyclic dependency. Page numbers and text watermarks are
//! page content-stream overlays rather than `/Annots` entries, yet they reuse
//! `annotations::text_font::EmbeddedFont` (Noto Sans JP CFF subsetting +
//! Type0/Identity-H + ToUnicode) and operate directly on `engine_lopdf::LopdfEditor`.
//! Placing them in this sibling crate keeps the dependency graph acyclic
//! (`page_overlays -> {engine_lopdf, annotations}`) and mirrors `forms`.

use std::collections::HashSet;

use annotations::text_font::EmbeddedFont;
use engine_lopdf::LopdfEditor;
use lopdf::{dictionary, Dictionary, Document, Object, ObjectId, Stream};
use pdfapp_core::editor::EditError;

mod searchable_text;
pub use searchable_text::{add_searchable_text, SearchableLine, SearchablePage};

const DEFAULT_FONT: &[u8] =
    include_bytes!("../../../../app/rust/assets/fonts/NotoSansJP-Regular.otf");

const MAX_FONT_SIZE_PT: f64 = 1000.0;
const MAX_MARGIN_PT: f64 = 10_000.0;
const MAX_PARENT_DEPTH: usize = 64;
const MAX_TILES: usize = 2500;
const FONT_RESOURCE_PREFIX: &str = "PdfAppFont";
const GSTATE_RESOURCE_PREFIX: &str = "PdfAppGS";

/// Supported page number text templates.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PageNumberFormat {
    /// `"{n}"`
    NumberOnly,
    /// `"{n} / {total}"`
    NumberOfTotal,
    /// `"- {n} -"`
    Dashed,
}

impl PageNumberFormat {
    pub fn parse(value: &str) -> Result<Self, EditError> {
        match value {
            "{n}" => Ok(Self::NumberOnly),
            "{n} / {total}" => Ok(Self::NumberOfTotal),
            "- {n} -" => Ok(Self::Dashed),
            _ => Err(invalid("invalid page number format")),
        }
    }

    fn render(self, number: u64, total: u64) -> String {
        match self {
            Self::NumberOnly => format!("{number}"),
            Self::NumberOfTotal => format!("{number} / {total}"),
            Self::Dashed => format!("- {number} -"),
        }
    }
}

/// Six display-oriented placements (top/bottom x left/center/right).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PageNumberPosition {
    TopLeft,
    TopCenter,
    TopRight,
    BottomLeft,
    BottomCenter,
    BottomRight,
}

impl PageNumberPosition {
    pub fn parse(value: &str) -> Result<Self, EditError> {
        match value {
            "top_left" => Ok(Self::TopLeft),
            "top_center" => Ok(Self::TopCenter),
            "top_right" => Ok(Self::TopRight),
            "bottom_left" => Ok(Self::BottomLeft),
            "bottom_center" => Ok(Self::BottomCenter),
            "bottom_right" => Ok(Self::BottomRight),
            _ => Err(invalid("invalid page number position")),
        }
    }

    fn is_top(self) -> bool {
        matches!(self, Self::TopLeft | Self::TopCenter | Self::TopRight)
    }
}

/// Placement mode for text watermarks.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum WatermarkPosition {
    Center,
    Tiled,
}

impl WatermarkPosition {
    pub fn parse(value: &str) -> Result<Self, EditError> {
        match value {
            "center" => Ok(Self::Center),
            "tiled" => Ok(Self::Tiled),
            _ => Err(invalid("invalid watermark position")),
        }
    }
}

/// Add upright page numbers to the selected zero-based pages using the bundled
/// Noto Sans JP subset font.
pub fn add_page_numbers(
    editor: &mut LopdfEditor,
    pages: &[usize],
    format: &str,
    position: &str,
    font_size_pt: f64,
    margin_pt: f64,
    start_number: u32,
) -> Result<(), EditError> {
    add_page_numbers_with_font(
        editor,
        pages,
        format,
        position,
        font_size_pt,
        margin_pt,
        start_number,
        DEFAULT_FONT,
    )
}

/// Add upright page numbers using an explicit CFF OpenType font byte slice.
#[allow(clippy::too_many_arguments)]
pub fn add_page_numbers_with_font(
    editor: &mut LopdfEditor,
    pages: &[usize],
    format: &str,
    position: &str,
    font_size_pt: f64,
    margin_pt: f64,
    start_number: u32,
    font_bytes: &[u8],
) -> Result<(), EditError> {
    let format = PageNumberFormat::parse(format)?;
    let position = PageNumberPosition::parse(position)?;
    validate_font_size(font_size_pt)?;
    if !margin_pt.is_finite() || !(0.0..=MAX_MARGIN_PT).contains(&margin_pt) {
        return Err(EditError::InvalidSize);
    }
    if start_number == 0 {
        return Err(invalid("start number must be at least 1"));
    }

    let page_ids = editor.select_page_ids(pages)?;
    if page_ids.is_empty() {
        return Ok(());
    }

    let start = u64::from(start_number);
    let total = start
        .checked_add((page_ids.len() - 1) as u64)
        .ok_or_else(|| invalid("page number overflow"))?;
    let labels: Vec<String> = (0..page_ids.len())
        .map(|offset| format.render(start + offset as u64, total))
        .collect();
    let unique_chars = collect_unique_chars(labels.iter().map(String::as_str));
    let font = EmbeddedFont::prepare(font_bytes, &unique_chars).map_err(invalid)?;

    editor.try_update_document(|document| {
        reserve_object_headroom(document, 10)?;
        let font_id = font.embed(document).map_err(invalid)?;
        let mut prefix_q_id: Option<ObjectId> = None;
        let mut updates = Vec::with_capacity(page_ids.len());

        for (&page_id, label) in page_ids.iter().zip(&labels) {
            let mut page = document.get_dictionary(page_id).map_err(invalid)?.clone();
            let geometry = page_geometry(document, &page)?;
            let font_size_u = scaled_positive(font_size_pt, geometry.user_unit)?;
            let margin_u = scaled_non_negative(margin_pt, geometry.user_unit)?;
            let (font_res_name, _) = attach_resources(document, &mut page, font_id, None)?;

            let text_width = line_width(&font, label, font_size_u)?;
            let ascent = f64::from(font.ascent) * font_size_u;
            let descent = (f64::from(font.leading) - f64::from(font.ascent)) * font_size_u;

            let x = match position {
                PageNumberPosition::TopLeft | PageNumberPosition::BottomLeft => margin_u,
                PageNumberPosition::TopCenter | PageNumberPosition::BottomCenter => {
                    (geometry.disp_w - text_width) * 0.5
                }
                PageNumberPosition::TopRight | PageNumberPosition::BottomRight => {
                    geometry.disp_w - margin_u - text_width
                }
            };
            let y = if position.is_top() {
                geometry.disp_h - margin_u - ascent
            } else {
                margin_u + descent
            };

            let mut ops = String::with_capacity(192);
            ops.push_str("q\n");
            push_matrix(&mut ops, geometry.disp_to_pdf)?;
            ops.push_str(" cm\nBT\n/");
            ops.push_str(&font_res_name);
            ops.push(' ');
            push_pdf_num(&mut ops, font_size_u)?;
            ops.push_str(" Tf\n0 0 0 rg\n1 0 0 1 ");
            push_pdf_num(&mut ops, x)?;
            ops.push(' ');
            push_pdf_num(&mut ops, y)?;
            ops.push_str(" Tm\n");
            font.encode_line(label, &mut ops);
            ops.push_str("ET\nQ\n");

            append_isolated_overlay(document, &mut page, &ops, &mut prefix_q_id)?;
            updates.push((page_id, Object::Dictionary(page)));
        }

        Ok(((), updates))
    })
}

/// Add a text watermark over the selected zero-based pages using the bundled
/// Noto Sans JP subset font.
#[allow(clippy::too_many_arguments)]
pub fn add_text_watermark(
    editor: &mut LopdfEditor,
    pages: &[usize],
    text: &str,
    font_size_pt: f64,
    color_rgb: [f64; 3],
    opacity: f64,
    angle_deg: f64,
    position: &str,
) -> Result<(), EditError> {
    add_text_watermark_with_font(
        editor,
        pages,
        text,
        font_size_pt,
        color_rgb,
        opacity,
        angle_deg,
        position,
        DEFAULT_FONT,
    )
}

/// Add a text watermark using an explicit CFF OpenType font byte slice.
#[allow(clippy::too_many_arguments)]
pub fn add_text_watermark_with_font(
    editor: &mut LopdfEditor,
    pages: &[usize],
    text: &str,
    font_size_pt: f64,
    color_rgb: [f64; 3],
    opacity: f64,
    angle_deg: f64,
    position: &str,
    font_bytes: &[u8],
) -> Result<(), EditError> {
    let normalized = text.replace("\r\n", "\n").replace('\r', "\n");
    if normalized.trim().is_empty() {
        return Err(invalid("watermark text must not be empty"));
    }
    validate_font_size(font_size_pt)?;
    for channel in color_rgb {
        if !channel.is_finite() || !(0.0..=1.0).contains(&channel) {
            return Err(invalid("watermark RGB color must be in 0..=1"));
        }
    }
    if !opacity.is_finite() || !(0.0..=1.0).contains(&opacity) {
        return Err(invalid("watermark opacity must be in 0..=1"));
    }
    if !angle_deg.is_finite() {
        return Err(invalid("watermark angle must be finite"));
    }
    let position = WatermarkPosition::parse(position)?;

    let page_ids = editor.select_page_ids(pages)?;
    if page_ids.is_empty() {
        return Ok(());
    }

    let lines: Vec<&str> = normalized.split('\n').collect();
    let unique_chars = collect_unique_chars(lines.iter().copied());
    let font = EmbeddedFont::prepare(font_bytes, &unique_chars).map_err(invalid)?;

    let rounded_opacity = ((opacity * 10_000.0).round() / 10_000.0).clamp(0.0, 1.0);
    let radians = angle_deg.to_radians();
    let cos_t = radians.cos();
    let sin_t = radians.sin();
    if !cos_t.is_finite() || !sin_t.is_finite() {
        return Err(invalid("watermark angle produced non-finite transform"));
    }

    editor.try_update_document(|document| {
        reserve_object_headroom(document, 12)?;
        let font_id = font.embed(document).map_err(invalid)?;
        let gs_id = add_object(
            document,
            Object::Dictionary(dictionary! {
                "Type" => "ExtGState",
                "BM" => "Normal",
                "ca" => Object::Real(rounded_opacity),
                "CA" => Object::Real(rounded_opacity),
                "AIS" => false,
            }),
        )?;
        let mut prefix_q_id: Option<ObjectId> = None;
        let mut updates = Vec::with_capacity(page_ids.len());

        for &page_id in &page_ids {
            let mut page = document.get_dictionary(page_id).map_err(invalid)?.clone();
            let geometry = page_geometry(document, &page)?;
            let font_size_u = scaled_positive(font_size_pt, geometry.user_unit)?;
            let (font_res_name, gs_res_name) =
                attach_resources(document, &mut page, font_id, Some(gs_id))?;
            let gs_res_name = gs_res_name.ok_or_else(|| invalid("missing ExtGState resource"))?;

            let line_widths: Vec<f64> = lines
                .iter()
                .map(|line| line_width(&font, line, font_size_u))
                .collect::<Result<_, _>>()?;
            let max_line_w = line_widths.iter().copied().fold(0.0_f64, f64::max);
            let line_height = f64::from(font.leading) * font_size_u;
            let ascent = f64::from(font.ascent) * font_size_u;
            let total_h = lines.len() as f64 * line_height;
            let page_cx = geometry.disp_w * 0.5;
            let page_cy = geometry.disp_h * 0.5;

            let mut ops = String::with_capacity(512);
            ops.push_str("q\n");
            push_matrix(&mut ops, geometry.disp_to_pdf)?;
            ops.push_str(" cm\n");
            if matches!(position, WatermarkPosition::Tiled) {
                ops.push_str("0 0 ");
                push_pdf_num(&mut ops, geometry.disp_w)?;
                ops.push(' ');
                push_pdf_num(&mut ops, geometry.disp_h)?;
                ops.push_str(" re W n\n");
            }
            ops.push('/');
            ops.push_str(&gs_res_name);
            ops.push_str(" gs\n");
            push_pdf_num(&mut ops, color_rgb[0])?;
            ops.push(' ');
            push_pdf_num(&mut ops, color_rgb[1])?;
            ops.push(' ');
            push_pdf_num(&mut ops, color_rgb[2])?;
            ops.push_str(" rg\n");
            push_matrix(&mut ops, [cos_t, sin_t, -sin_t, cos_t, page_cx, page_cy])?;
            ops.push_str(" cm\nBT\n/");
            ops.push_str(&font_res_name);
            ops.push(' ');
            push_pdf_num(&mut ops, font_size_u)?;
            ops.push_str(" Tf\n");

            match position {
                WatermarkPosition::Center => {
                    draw_text_block(
                        &mut ops,
                        &font,
                        &lines,
                        &line_widths,
                        0.0,
                        0.0,
                        total_h,
                        line_height,
                        ascent,
                    )?;
                }
                WatermarkPosition::Tiled => {
                    let block_w = max_line_w.max(font_size_u);
                    let block_h = total_h.max(font_size_u);
                    let diag = geometry.disp_w.hypot(geometry.disp_h) * 0.5;
                    let radius = block_w.hypot(block_h) * 0.5;

                    let mut step_x = (block_w + font_size_u * 2.0).max(font_size_u * 4.0);
                    let mut step_y = (block_h + font_size_u * 3.0).max(font_size_u * 4.0);
                    let raw_nx = ((diag + block_w * 0.5) / step_x).ceil();
                    let raw_ny = ((diag + block_h * 0.5) / step_y).ceil();
                    let estimated = (2.0 * raw_nx + 1.0) * (2.0 * raw_ny + 1.0);
                    if estimated > MAX_TILES as f64 {
                        let scale = (estimated / MAX_TILES as f64).sqrt();
                        step_x *= scale;
                        step_y *= scale;
                    }
                    let nx = (((diag + block_w * 0.5) / step_x).ceil() as i32).min(50);
                    let ny = (((diag + block_h * 0.5) / step_y).ceil() as i32).min(50);

                    for row in -ny..=ny {
                        let stagger = if row.rem_euclid(2) == 1 {
                            step_x * 0.5
                        } else {
                            0.0
                        };
                        let ty = f64::from(row) * step_y;
                        for col in -nx..=nx {
                            let tx = f64::from(col) * step_x + stagger;
                            let disp_x = page_cx + cos_t * tx - sin_t * ty;
                            let disp_y = page_cy + sin_t * tx + cos_t * ty;
                            if disp_x + radius < 0.0
                                || disp_x - radius > geometry.disp_w
                                || disp_y + radius < 0.0
                                || disp_y - radius > geometry.disp_h
                            {
                                continue;
                            }
                            draw_text_block(
                                &mut ops,
                                &font,
                                &lines,
                                &line_widths,
                                tx,
                                ty,
                                total_h,
                                line_height,
                                ascent,
                            )?;
                        }
                    }
                }
            }

            ops.push_str("ET\nQ\n");

            append_isolated_overlay(document, &mut page, &ops, &mut prefix_q_id)?;
            updates.push((page_id, Object::Dictionary(page)));
        }

        Ok(((), updates))
    })
}

#[allow(clippy::too_many_arguments)]
fn draw_text_block(
    ops: &mut String,
    font: &EmbeddedFont,
    lines: &[&str],
    line_widths: &[f64],
    center_x: f64,
    center_y: f64,
    total_h: f64,
    line_height: f64,
    ascent: f64,
) -> Result<(), EditError> {
    for (index, (&line, &width)) in lines.iter().zip(line_widths).enumerate() {
        if line.is_empty() {
            continue;
        }
        let x = center_x - width * 0.5;
        let y = center_y + total_h * 0.5 - index as f64 * line_height - ascent;
        ops.push_str("1 0 0 1 ");
        push_pdf_num(ops, x)?;
        ops.push(' ');
        push_pdf_num(ops, y)?;
        ops.push_str(" Tm\n");
        font.encode_line(line, ops);
    }
    Ok(())
}

struct PageGeometry {
    disp_w: f64,
    disp_h: f64,
    disp_to_pdf: [f64; 6],
    user_unit: f64,
}

fn page_geometry(document: &Document, page: &Dictionary) -> Result<PageGeometry, EditError> {
    let media = read_inherited_box(document, page, b"MediaBox")?
        .ok_or(EditError::InvalidSize)
        .and_then(checked_box)?;
    let crop = match read_inherited_box(document, page, b"CropBox")? {
        Some(raw) => checked_box(clamp_box(checked_box(raw)?, media))?,
        None => media,
    };
    let rotate = read_inherited_rotation(document, page)?;
    let unit = read_user_unit(document, page)?;
    let [l, b, r, t] = crop;
    let pdf_w = r - l;
    let pdf_h = t - b;
    let (disp_w, disp_h, disp_to_pdf) = match rotate {
        90 => (pdf_h, pdf_w, [0.0, 1.0, -1.0, 0.0, r, b]),
        180 => (pdf_w, pdf_h, [-1.0, 0.0, 0.0, -1.0, r, t]),
        270 => (pdf_h, pdf_w, [0.0, -1.0, 1.0, 0.0, l, t]),
        _ => (pdf_w, pdf_h, [1.0, 0.0, 0.0, 1.0, l, b]),
    };
    Ok(PageGeometry {
        disp_w,
        disp_h,
        disp_to_pdf,
        user_unit: unit,
    })
}

fn resolve_inherited<'a>(
    document: &'a Document,
    page: &'a Dictionary,
    key: &[u8],
) -> Result<Option<&'a Object>, EditError> {
    let mut current = page;
    for _ in 0..MAX_PARENT_DEPTH {
        if let Ok(raw) = current.get(key) {
            let (_, object) = document.dereference(raw).map_err(invalid)?;
            if !object.is_null() {
                return Ok(Some(object));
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

fn read_inherited_box(
    document: &Document,
    page: &Dictionary,
    key: &[u8],
) -> Result<Option<[f64; 4]>, EditError> {
    let Some(object) = resolve_inherited(document, page, key)? else {
        return Ok(None);
    };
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
    Ok(Some([
        coords[0].min(coords[2]),
        coords[1].min(coords[3]),
        coords[0].max(coords[2]),
        coords[1].max(coords[3]),
    ]))
}

fn checked_box(rect: [f64; 4]) -> Result<[f64; 4], EditError> {
    if rect
        .iter()
        .all(|v| v.is_finite() && (*v as f32).is_finite())
        && rect[0] < rect[2]
        && rect[1] < rect[3]
    {
        Ok(rect)
    } else {
        Err(EditError::InvalidSize)
    }
}

fn clamp_box([l, b, r, t]: [f64; 4], bounds: [f64; 4]) -> [f64; 4] {
    [
        l.clamp(bounds[0], bounds[2]),
        b.clamp(bounds[1], bounds[3]),
        r.clamp(bounds[0], bounds[2]),
        t.clamp(bounds[1], bounds[3]),
    ]
}

fn read_inherited_rotation(document: &Document, page: &Dictionary) -> Result<i64, EditError> {
    let Some(object) = resolve_inherited(document, page, b"Rotate")? else {
        return Ok(0);
    };
    let degrees = object.as_i64().map_err(invalid)?;
    if degrees % 90 != 0 {
        return Err(invalid("page Rotate is not a multiple of 90"));
    }
    Ok(degrees.rem_euclid(360))
}

fn read_user_unit(document: &Document, page: &Dictionary) -> Result<f64, EditError> {
    let Ok(raw) = page.get(b"UserUnit") else {
        return Ok(1.0);
    };
    let (_, object) = document.dereference(raw).map_err(invalid)?;
    if object.is_null() {
        return Ok(1.0);
    }
    let unit = match object {
        Object::Integer(v) => *v as f64,
        Object::Real(v) => *v,
        _ => return Err(EditError::InvalidSize),
    };
    if !unit.is_finite() || unit <= 0.0 {
        return Err(EditError::InvalidSize);
    }
    Ok(unit)
}

/// Clone `/Resources` (including inherited or shared indirect dictionaries) into
/// a page-private dictionary and insert collision-free `/Font` and optional
/// `/ExtGState` entries without altering existing resource entries or shared
/// indirect objects.
fn attach_resources(
    document: &Document,
    page: &mut Dictionary,
    font_id: ObjectId,
    ext_gstate_id: Option<ObjectId>,
) -> Result<(String, Option<String>), EditError> {
    let mut resources = match resolve_inherited(document, page, b"Resources")? {
        Some(obj) => obj.as_dict().map_err(invalid)?.clone(),
        None => Dictionary::new(),
    };

    let mut font_dict = clone_sub_dict(document, &resources, b"Font")?;
    let font_name = unique_resource_name(&font_dict, FONT_RESOURCE_PREFIX)?;
    font_dict.set(font_name.as_str(), Object::Reference(font_id));
    resources.set("Font", Object::Dictionary(font_dict));

    let gs_name = if let Some(gs_id) = ext_gstate_id {
        let mut gs_dict = clone_sub_dict(document, &resources, b"ExtGState")?;
        let name = unique_resource_name(&gs_dict, GSTATE_RESOURCE_PREFIX)?;
        gs_dict.set(name.as_str(), Object::Reference(gs_id));
        resources.set("ExtGState", Object::Dictionary(gs_dict));
        Some(name)
    } else {
        None
    };

    page.set("Resources", Object::Dictionary(resources));
    Ok((font_name, gs_name))
}

fn clone_sub_dict(
    document: &Document,
    resources: &Dictionary,
    key: &[u8],
) -> Result<Dictionary, EditError> {
    let Ok(raw) = resources.get(key) else {
        return Ok(Dictionary::new());
    };
    let (_, object) = document.dereference(raw).map_err(invalid)?;
    if object.is_null() {
        return Ok(Dictionary::new());
    }
    Ok(object.as_dict().map_err(invalid)?.clone())
}

fn unique_resource_name(dict: &Dictionary, prefix: &str) -> Result<String, EditError> {
    for index in 0..=u32::MAX {
        let candidate = format!("{prefix}{index}");
        if !dict.has(candidate.as_bytes()) {
            return Ok(candidate);
        }
    }
    Err(invalid("resource name space exhausted"))
}

/// Isolate existing `/Contents` streams inside `q` / `Q` without mutating any
/// existing content stream, then append `overlay_ops` (which must already be
/// wrapped in `q ... Q`) on top.
fn append_isolated_overlay(
    document: &mut Document,
    page: &mut Dictionary,
    overlay_ops: &str,
    prefix_q_id: &mut Option<ObjectId>,
) -> Result<(), EditError> {
    let existing = match page.get(b"Contents").ok() {
        None => Vec::new(),
        Some(raw) => {
            let (_, object) = document.dereference(raw).map_err(invalid)?;
            match object {
                Object::Null => Vec::new(),
                Object::Stream(_) => vec![raw.clone()],
                Object::Array(items) => items.clone(),
                _ => return Err(invalid("invalid page Contents")),
            }
        }
    };

    if existing.is_empty() {
        let mut stream = Stream::new(Dictionary::new(), overlay_ops.as_bytes().to_vec());
        if stream.content.len() >= 512 {
            let _ = stream.compress();
        }
        let stream_id = add_object(document, Object::Stream(stream))?;
        page.set("Contents", vec![Object::Reference(stream_id)]);
        return Ok(());
    }

    let q_id = match *prefix_q_id {
        Some(id) => id,
        None => {
            let id = add_object(
                document,
                Object::Stream(Stream::new(Dictionary::new(), b"q\n".to_vec())),
            )?;
            *prefix_q_id = Some(id);
            id
        }
    };

    let mut suffix_bytes = Vec::with_capacity(3 + overlay_ops.len());
    suffix_bytes.extend_from_slice(b"\nQ\n");
    suffix_bytes.extend_from_slice(overlay_ops.as_bytes());
    let mut suffix_stream = Stream::new(Dictionary::new(), suffix_bytes);
    if suffix_stream.content.len() >= 512 {
        let _ = suffix_stream.compress();
    }
    let suffix_id = add_object(document, Object::Stream(suffix_stream))?;

    let mut contents = Vec::with_capacity(existing.len() + 2);
    contents.push(Object::Reference(q_id));
    for item in existing {
        contents.push(match item {
            Object::Reference(_) => item,
            other => Object::Reference(add_object(document, other)?),
        });
    }
    contents.push(Object::Reference(suffix_id));
    page.set("Contents", contents);
    Ok(())
}

fn collect_unique_chars<'a>(lines: impl IntoIterator<Item = &'a str>) -> String {
    let mut seen = HashSet::new();
    let mut out = String::new();
    for line in lines {
        for ch in line.chars() {
            if ch != '\n' && seen.insert(ch) {
                out.push(ch);
            }
        }
    }
    out
}

fn line_width(font: &EmbeddedFont, line: &str, font_size_u: f64) -> Result<f64, EditError> {
    let mut width = 0.0_f64;
    for ch in line.chars() {
        width += f64::from(font.advance(ch, font_size_u as f32));
    }
    if !width.is_finite() {
        return Err(EditError::InvalidSize);
    }
    Ok(width)
}

fn validate_font_size(font_size_pt: f64) -> Result<(), EditError> {
    if !font_size_pt.is_finite()
        || font_size_pt <= 0.0
        || font_size_pt > MAX_FONT_SIZE_PT
        || !(font_size_pt as f32).is_finite()
        || (font_size_pt as f32) <= 0.0
    {
        return Err(EditError::InvalidSize);
    }
    Ok(())
}

fn scaled_positive(value_pt: f64, user_unit: f64) -> Result<f64, EditError> {
    let scaled = value_pt / user_unit;
    if !scaled.is_finite()
        || scaled <= 0.0
        || !(scaled as f32).is_finite()
        || (scaled as f32) <= 0.0
    {
        return Err(EditError::InvalidSize);
    }
    Ok(scaled)
}

fn scaled_non_negative(value_pt: f64, user_unit: f64) -> Result<f64, EditError> {
    let scaled = value_pt / user_unit;
    if !scaled.is_finite() || scaled < 0.0 {
        return Err(EditError::InvalidSize);
    }
    Ok(scaled)
}

fn push_matrix(out: &mut String, matrix: [f64; 6]) -> Result<(), EditError> {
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
fn push_pdf_num(out: &mut String, value: f64) -> Result<(), EditError> {
    if !value.is_finite() || value.abs() >= 1e15 {
        return Err(EditError::InvalidSize);
    }
    if value.abs() < 1e-6 {
        out.push('0');
        return Ok(());
    }
    let formatted = format!("{value:.4}");
    let trimmed = formatted.trim_end_matches('0').trim_end_matches('.');
    if trimmed == "-0" || trimmed.is_empty() {
        out.push('0');
    } else {
        out.push_str(trimmed);
    }
    Ok(())
}

fn reserve_object_headroom(document: &Document, needed: u32) -> Result<(), EditError> {
    if document.max_id > u32::MAX - needed {
        return Err(invalid("PDF object number limit reached"));
    }
    Ok(())
}

fn add_object(document: &mut Document, object: Object) -> Result<ObjectId, EditError> {
    if document.max_id >= u32::MAX - 2 {
        return Err(invalid("PDF object number limit reached"));
    }
    Ok(document.add_object(object))
}

fn invalid(reason: impl std::fmt::Display) -> EditError {
    EditError::InvalidPdf(reason.to_string())
}
