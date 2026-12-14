//! Appearance stream (`/AP /N` Form XObject) generation for all supported annotation types.
//!
//! Every annotation receives a self-contained Form XObject with `/BBox [0 0 w h]`
//! so that Acrobat Reader, Apple Preview, Chrome (PDFium), and pdf.js render
//! identical visuals without relying on viewer-specific fallback synthesis.

use std::f32::consts::FRAC_PI_6;
use std::fmt::Write as _;

use lopdf::{dictionary, Dictionary, Document, Object, ObjectId, Stream, StringFormat};

use crate::embedded_font::{EmbeddedFont, RESOURCE_NAME};
use crate::encoding::{
    encode_ascii_literal, encode_utf16be_hex_string, needs_cid_font, push_f32, ASCII_FONT_NAME,
    JAPANESE_FONT_NAME,
};
use crate::model::{
    Annotation, AnnotationError, AnnotationKind, LineEnding, Point, QuadPoints, RgbColor,
};

const KAPPA: f32 = 0.552_284_8;

/// Allocate a PDF object safely, guarding against object-number overflow.
pub(crate) fn add_object(
    document: &mut Document,
    object: Object,
) -> Result<ObjectId, AnnotationError> {
    if document.max_id >= u32::MAX - 2 {
        return Err(AnnotationError::ObjectLimitReached);
    }
    Ok(document.add_object(object))
}

/// Generate a `/AP /N` Form XObject for `annotation`, add it (and its resources)
/// to `document`, and return the Form XObject's `ObjectId`.
pub(crate) fn generate_normal_appearance(
    document: &mut Document,
    annotation: &Annotation,
    text_font: Option<&[u8]>,
) -> Result<ObjectId, AnnotationError> {
    let rect = annotation.rect.normalized();
    let origin = Point::new(rect.x1, rect.y1);
    let width = rect.width();
    let height = rect.height();
    if !width.is_finite() || !height.is_finite() || width <= 0.0 || height <= 0.0 {
        return Err(AnnotationError::InvalidGeometry(
            "annotation /Rect must have finite positive width and height".to_owned(),
        ));
    }

    let embedded = match (&annotation.kind, text_font) {
        (AnnotationKind::FreeText { text, .. }, Some(bytes)) => Some((bytes, text.as_str())),
        (AnnotationKind::Stamp { preset }, bytes) => {
            let bytes = bytes.ok_or_else(|| {
                AnnotationError::InvalidProperty("Stamp requires a CFF OpenType text font".into())
            })?;
            Some((
                bytes,
                preset.appearance_label(annotation.contents.as_deref()),
            ))
        }
        _ => None,
    };
    let embedded = if let Some((bytes, text)) = embedded {
        // Reserve the five font objects, ExtGState, appearance, and annotation.
        if document.max_id > u32::MAX - 10 {
            return Err(AnnotationError::ObjectLimitReached);
        }
        Some(EmbeddedFont::prepare(bytes, text)?)
    } else {
        None
    };

    let blend_mode = match annotation.kind {
        AnnotationKind::Highlight { .. } => "Multiply",
        _ => "Normal",
    };

    let ext_gstate = dictionary! {
        "Type" => "ExtGState",
        "BM" => blend_mode,
        "ca" => annotation.opacity,
        "CA" => annotation.opacity,
        "AIS" => false,
    };
    let gs_id = add_object(document, Object::Dictionary(ext_gstate))?;

    let mut resources = dictionary! {
        "ExtGState" => dictionary! {
            "GS0" => gs_id,
        },
    };

    let content = match &annotation.kind {
        AnnotationKind::Highlight { quad_points } => {
            let color = annotation.color.unwrap_or(RgbColor::YELLOW);
            build_highlight_stream(origin, quad_points, color)
        }
        AnnotationKind::Underline {
            quad_points,
            border_width,
        } => {
            let color = annotation.color.unwrap_or(RgbColor::RED);
            build_underline_stream(origin, quad_points, color, *border_width)
        }
        AnnotationKind::StrikeOut {
            quad_points,
            border_width,
        } => {
            let color = annotation.color.unwrap_or(RgbColor::RED);
            build_strikeout_stream(origin, quad_points, color, *border_width)
        }
        AnnotationKind::Ink {
            strokes,
            border_width,
        } => {
            let color = annotation.color.unwrap_or(RgbColor::BLACK);
            build_ink_stream(origin, strokes, *border_width, color)
        }
        AnnotationKind::Text { .. } => {
            let color = annotation.color.unwrap_or(RgbColor::YELLOW);
            build_text_icon_stream(width, height, color)
        }
        AnnotationKind::FreeText {
            text,
            font_size,
            text_color,
            border_color,
            border_width,
        } => {
            let use_cid = needs_cid_font(text);
            let (font_res_name, font_id) = if let Some(font) = &embedded {
                (RESOURCE_NAME, font.embed(document)?)
            } else if use_cid {
                (JAPANESE_FONT_NAME, add_japanese_cid_font(document)?)
            } else {
                (ASCII_FONT_NAME, add_helvetica_font(document)?)
            };
            resources.set(
                "Font",
                dictionary! {
                    font_res_name => font_id,
                },
            );
            build_freetext_stream(
                width,
                height,
                text,
                font_res_name,
                use_cid,
                embedded.as_ref(),
                *font_size,
                *text_color,
                annotation.color,
                *border_color,
                *border_width,
            )
        }
        AnnotationKind::Square {
            border_width,
            interior_color,
        } => build_square_stream(
            width,
            height,
            annotation.color,
            *interior_color,
            *border_width,
        ),
        AnnotationKind::Circle {
            border_width,
            interior_color,
        } => build_circle_stream(
            width,
            height,
            annotation.color,
            *interior_color,
            *border_width,
        ),
        AnnotationKind::Line {
            start,
            end,
            line_endings,
            border_width,
            interior_color,
        } => {
            let stroke_color = annotation.color.unwrap_or(RgbColor::BLACK);
            build_line_stream(
                origin,
                *start,
                *end,
                line_endings,
                *border_width,
                stroke_color,
                *interior_color,
            )
        }
        AnnotationKind::Stamp { preset } => {
            let font = embedded.as_ref().ok_or_else(|| {
                AnnotationError::InvalidProperty("Stamp requires an embedded text font".into())
            })?;
            resources.set(
                "Font",
                dictionary! { RESOURCE_NAME => font.embed(document)? },
            );
            build_stamp_stream(
                width,
                height,
                preset.appearance_label(annotation.contents.as_deref()),
                annotation.color.unwrap_or(RgbColor::RED),
                font,
            )
        }
        AnnotationKind::Unsupported { subtype } => {
            return Err(AnnotationError::UnsupportedKind(subtype.clone()));
        }
    };

    let form_dict = dictionary! {
        "Type" => "XObject",
        "Subtype" => "Form",
        "FormType" => 1,
        "BBox" => vec![
            Object::Real(0.0),
            Object::Real(0.0),
            Object::Real(f64::from(width)),
            Object::Real(f64::from(height)),
        ],
        "Matrix" => vec![
            Object::Integer(1),
            Object::Integer(0),
            Object::Integer(0),
            Object::Integer(1),
            Object::Integer(0),
            Object::Integer(0),
        ],
        "Resources" => resources,
    };

    let mut stream = Stream::new(form_dict, content.into_bytes());
    if stream.content.len() >= 512 {
        let _ = stream.compress();
    }
    add_object(document, Object::Stream(stream))
}

/// Create an unembedded Adobe-Japan1-6 Type0 CIDFont (`KozMinPr6N-Regular`) using
/// `/Encoding /UniJIS-UTF16-H` for cross-viewer Japanese FreeText rendering.
fn add_japanese_cid_font(document: &mut Document) -> Result<ObjectId, AnnotationError> {
    let descriptor = dictionary! {
        "Type" => "FontDescriptor",
        "FontName" => JAPANESE_FONT_NAME,
        "Flags" => 6,
        "FontBBox" => vec![
            Object::Integer(-437),
            Object::Integer(-340),
            Object::Integer(1147),
            Object::Integer(1317),
        ],
        "ItalicAngle" => 0,
        "Ascent" => 880,
        "Descent" => -120,
        "CapHeight" => 742,
        "StemV" => 80,
    };
    let descriptor_id = add_object(document, Object::Dictionary(descriptor))?;

    let cid_system_info = dictionary! {
        "Registry" => Object::String(b"Adobe".to_vec(), StringFormat::Literal),
        "Ordering" => Object::String(b"Japan1".to_vec(), StringFormat::Literal),
        "Supplement" => 6,
    };

    // Half-width ASCII (CID 1..=95) and half-width Latin/Katakana (CID 231..=632)
    // use 500 em units; full-width Kana/Kanji inherit /DW 1000.
    let widths = vec![
        Object::Integer(1),
        Object::Integer(95),
        Object::Integer(500),
        Object::Integer(231),
        Object::Integer(632),
        Object::Integer(500),
    ];

    let cid_font = dictionary! {
        "Type" => "Font",
        "Subtype" => "CIDFontType0",
        "BaseFont" => JAPANESE_FONT_NAME,
        "CIDSystemInfo" => cid_system_info,
        "DW" => 1000,
        "W" => widths,
        "FontDescriptor" => descriptor_id,
    };
    let cid_font_id = add_object(document, Object::Dictionary(cid_font))?;

    let type0_font = dictionary! {
        "Type" => "Font",
        "Subtype" => "Type0",
        "BaseFont" => JAPANESE_FONT_NAME,
        "Encoding" => "UniJIS-UTF16-H",
        "DescendantFonts" => vec![Object::Reference(cid_font_id)],
    };
    add_object(document, Object::Dictionary(type0_font))
}

fn add_helvetica_font(document: &mut Document) -> Result<ObjectId, AnnotationError> {
    let font = dictionary! {
        "Type" => "Font",
        "Subtype" => "Type1",
        "BaseFont" => "Helvetica",
        "Encoding" => "WinAnsiEncoding",
    };
    add_object(document, Object::Dictionary(font))
}

fn push_rgb_fill(buf: &mut String, color: RgbColor) {
    push_f32(buf, color.r);
    buf.push(' ');
    push_f32(buf, color.g);
    buf.push(' ');
    push_f32(buf, color.b);
    buf.push_str(" rg\n");
}

fn push_rgb_stroke(buf: &mut String, color: RgbColor) {
    push_f32(buf, color.r);
    buf.push(' ');
    push_f32(buf, color.g);
    buf.push(' ');
    push_f32(buf, color.b);
    buf.push_str(" RG\n");
}

fn push_point(buf: &mut String, x: f32, y: f32) {
    push_f32(buf, x);
    buf.push(' ');
    push_f32(buf, y);
}

/// Order 4 quad vertices counter-clockwise around their centroid so that
/// regardless of whether the caller used Z-order (`[TL, TR, BL, BR]`) or
/// CCW order, the resulting polygon is convex and never self-intersects.
fn ordered_quad_local(quad: &QuadPoints, origin: Point) -> [Point; 4] {
    let mut pts = quad
        .points
        .map(|p| Point::new(p.x - origin.x, p.y - origin.y));
    let cx = (pts[0].x + pts[1].x + pts[2].x + pts[3].x) * 0.25;
    let cy = (pts[0].y + pts[1].y + pts[2].y + pts[3].y) * 0.25;
    pts.sort_by(|a, b| {
        let aa = (a.y - cy).atan2(a.x - cx);
        let ba = (b.y - cy).atan2(b.x - cx);
        aa.total_cmp(&ba)
    });
    pts
}

fn build_highlight_stream(origin: Point, quads: &[QuadPoints], color: RgbColor) -> String {
    let mut s = String::with_capacity(quads.len() * 80 + 48);
    s.push_str("q\n/GS0 gs\n");
    push_rgb_fill(&mut s, color);
    for quad in quads {
        let pts = ordered_quad_local(quad, origin);
        push_point(&mut s, pts[0].x, pts[0].y);
        s.push_str(" m\n");
        for pt in &pts[1..] {
            push_point(&mut s, pt.x, pt.y);
            s.push_str(" l\n");
        }
        s.push_str("h f\n");
    }
    s.push_str("Q\n");
    s
}

/// Extract `(bl, br, tl, tr, height)` in local coordinates using the QuadPoints
/// orientation (`[TL, TR, BL, BR]` after normalizing CCW order) rather than Y-sorting,
/// so rotated and vertical text quads draw along the true text baseline.
fn quad_oriented_metrics(quad: &QuadPoints, origin: Point) -> (Point, Point, Point, Point, f32) {
    let normalized = quad.normalized_z_order();
    let [tl, tr, bl, br] = normalized
        .points
        .map(|p| Point::new(p.x - origin.x, p.y - origin.y));
    let left_h = (tl.x - bl.x).hypot(tl.y - bl.y);
    let right_h = (tr.x - br.x).hypot(tr.y - br.y);
    let height = (left_h + right_h) * 0.5;
    (bl, br, tl, tr, height)
}

fn build_underline_stream(
    origin: Point,
    quads: &[QuadPoints],
    color: RgbColor,
    border_width: f32,
) -> String {
    let mut s = String::with_capacity(quads.len() * 64 + 48);
    s.push_str("q\n/GS0 gs\n1 J\n");
    push_rgb_stroke(&mut s, color);
    for quad in quads {
        let (bl, br, tl, tr, h) = quad_oriented_metrics(quad, origin);
        let t = if h > 1e-3 {
            (border_width * 0.75 / h).min(0.25)
        } else {
            0.0
        };
        let start = lerp_point(bl, tl, t);
        let end = lerp_point(br, tr, t);
        push_f32(&mut s, border_width);
        s.push_str(" w\n");
        push_point(&mut s, start.x, start.y);
        s.push_str(" m ");
        push_point(&mut s, end.x, end.y);
        s.push_str(" l S\n");
    }
    s.push_str("Q\n");
    s
}

fn build_strikeout_stream(
    origin: Point,
    quads: &[QuadPoints],
    color: RgbColor,
    border_width: f32,
) -> String {
    let mut s = String::with_capacity(quads.len() * 64 + 48);
    s.push_str("q\n/GS0 gs\n1 J\n");
    push_rgb_stroke(&mut s, color);
    for quad in quads {
        let (bl, br, tl, tr, _) = quad_oriented_metrics(quad, origin);
        let start = lerp_point(bl, tl, 0.45);
        let end = lerp_point(br, tr, 0.45);
        push_f32(&mut s, border_width);
        s.push_str(" w\n");
        push_point(&mut s, start.x, start.y);
        s.push_str(" m ");
        push_point(&mut s, end.x, end.y);
        s.push_str(" l S\n");
    }
    s.push_str("Q\n");
    s
}

fn lerp_point(a: Point, b: Point, t: f32) -> Point {
    Point::new(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t)
}

fn build_ink_stream(
    origin: Point,
    strokes: &[Vec<Point>],
    border_width: f32,
    color: RgbColor,
) -> String {
    let total_points: usize = strokes.iter().map(Vec::len).sum();
    let mut s = String::with_capacity(total_points * 18 + strokes.len() * 8 + 64);
    s.push_str("q\n/GS0 gs\n1 J 1 j\n");
    push_f32(&mut s, border_width.max(0.5));
    s.push_str(" w\n");
    push_rgb_stroke(&mut s, color);

    for stroke in strokes {
        let Some(&first) = stroke.first() else {
            continue;
        };
        let fx = first.x - origin.x;
        let fy = first.y - origin.y;
        push_point(&mut s, fx, fy);
        s.push_str(" m\n");
        if stroke.len() == 1 {
            // Zero-length segment with round cap renders as a dot of diameter `border_width`.
            push_point(&mut s, fx, fy);
            s.push_str(" l\n");
        } else {
            for pt in &stroke[1..] {
                push_point(&mut s, pt.x - origin.x, pt.y - origin.y);
                s.push_str(" l\n");
            }
        }
        s.push_str("S\n");
    }
    s.push_str("Q\n");
    s
}

/// Draw a sticky-note icon with a folded top-right corner and subtle text lines.
fn build_text_icon_stream(width: f32, height: f32, color: RgbColor) -> String {
    let inset = width.min(height) * 0.08;
    let x0 = inset;
    let y0 = inset;
    let x1 = (width - inset).max(x0 + 1.0);
    let y1 = (height - inset).max(y0 + 1.0);
    let fold = (x1 - x0).min(y1 - y0) * 0.28;
    let lw = (width.min(height) * 0.045).clamp(0.6, 2.0);
    let flap_color = RgbColor::new(color.r * 0.82, color.g * 0.82, color.b * 0.82);

    let mut s = String::with_capacity(512);
    s.push_str("q\n/GS0 gs\n1 J 1 j\n");
    push_f32(&mut s, lw);
    s.push_str(" w\n");
    push_rgb_fill(&mut s, color);
    push_rgb_stroke(&mut s, RgbColor::new(0.22, 0.22, 0.22));

    // Main folded-corner note body.
    push_point(&mut s, x0, y0);
    s.push_str(" m ");
    push_point(&mut s, x1, y0);
    s.push_str(" l ");
    push_point(&mut s, x1, y1 - fold);
    s.push_str(" l ");
    push_point(&mut s, x1 - fold, y1);
    s.push_str(" l ");
    push_point(&mut s, x0, y1);
    s.push_str(" l h B\n");

    // Folded corner triangle.
    push_rgb_fill(&mut s, flap_color);
    push_point(&mut s, x1 - fold, y1);
    s.push_str(" m ");
    push_point(&mut s, x1 - fold, y1 - fold);
    s.push_str(" l ");
    push_point(&mut s, x1, y1 - fold);
    s.push_str(" l h B\n");

    // Decorative note lines.
    push_rgb_stroke(&mut s, RgbColor::new(0.32, 0.32, 0.32));
    push_f32(&mut s, (lw * 0.85).max(0.5));
    s.push_str(" w\n");
    let line_x0 = x0 + (x1 - x0) * 0.16;
    let line_x1 = x1 - (x1 - x0) * 0.16;
    let short_x1 = x1 - (x1 - x0) * 0.34;
    for (idx, frac) in [0.64_f32, 0.45, 0.26].into_iter().enumerate() {
        let ly = y0 + (y1 - y0) * frac;
        let rx = if idx == 0 { short_x1 } else { line_x1 };
        push_point(&mut s, line_x0, ly);
        s.push_str(" m ");
        push_point(&mut s, rx, ly);
        s.push_str(" l S\n");
    }

    s.push_str("Q\n");
    s
}

#[allow(clippy::too_many_arguments)]
fn build_freetext_stream(
    width: f32,
    height: f32,
    text: &str,
    font_res_name: &str,
    use_cid: bool,
    embedded: Option<&EmbeddedFont>,
    font_size: f32,
    text_color: RgbColor,
    fill_color: Option<RgbColor>,
    border_color: Option<RgbColor>,
    border_width: f32,
) -> String {
    let mut s = String::with_capacity(text.len() * 5 + 256);
    s.push_str("q\n/GS0 gs\n");

    let has_stroke = border_color.is_some() && border_width > 0.0;
    if fill_color.is_some() || has_stroke {
        let inset = if has_stroke { border_width * 0.5 } else { 0.0 };
        let rw = (width - inset * 2.0).max(0.0);
        let rh = (height - inset * 2.0).max(0.0);
        if let Some(fc) = fill_color {
            push_rgb_fill(&mut s, fc);
        }
        if let Some(bc) = border_color.filter(|_| border_width > 0.0) {
            push_f32(&mut s, border_width);
            s.push_str(" w\n");
            push_rgb_stroke(&mut s, bc);
        }
        push_point(&mut s, inset, inset);
        s.push(' ');
        push_point(&mut s, rw, rh);
        s.push_str(" re ");
        match (fill_color.is_some(), has_stroke) {
            (true, true) => s.push_str("B\n"),
            (true, false) => s.push_str("f\n"),
            (false, true) => s.push_str("S\n"),
            (false, false) => {}
        }
    }

    let (pad, minimum_inner) = if embedded.is_some() {
        (if has_stroke { border_width + 2.0 } else { 2.0 }, 0.0)
    } else {
        (
            (border_width + 2.0).min(width * 0.25).min(height * 0.25),
            1.0,
        )
    };
    let inner_w = (width - pad * 2.0).max(minimum_inner);
    let inner_h = (height - pad * 2.0).max(minimum_inner);

    // Clip text inside the annotation box.
    s.push_str("q\n");
    push_point(&mut s, pad, pad);
    s.push(' ');
    push_point(&mut s, inner_w, inner_h);
    s.push_str(" re W n\n");

    let normalized;
    let text = if embedded.is_some() {
        normalized = text.replace("\r\n", "\n").replace('\r', "\n");
        &normalized
    } else {
        text
    };
    let lines = wrap_lines(text, inner_w, |ch| match embedded {
        Some(font) => font.advance(ch, font_size),
        None if ch.is_ascii() => font_size * 0.55,
        None => font_size,
    });
    let leading = font_size * embedded.map_or(1.25, |font| font.leading);
    let first_baseline_y = height - pad - font_size * embedded.map_or(0.88, |font| font.ascent);

    s.push_str("BT\n/");
    s.push_str(font_res_name);
    s.push(' ');
    push_f32(&mut s, font_size);
    s.push_str(" Tf\n");
    push_rgb_fill(&mut s, text_color);
    push_f32(&mut s, leading);
    s.push_str(" TL\n");
    push_point(&mut s, pad, first_baseline_y);
    s.push_str(" Td\n");

    for (idx, line) in lines.iter().enumerate() {
        if idx > 0 {
            s.push_str("T*\n");
        }
        if !line.is_empty() {
            if let Some(font) = embedded {
                font.encode_line(line, &mut s);
            } else {
                if use_cid {
                    s.push_str(&encode_utf16be_hex_string(line));
                } else {
                    s.push_str(&encode_ascii_literal(line));
                }
                s.push_str(" Tj\n");
            }
        }
    }

    s.push_str("ET\nQ\nQ\n");
    s
}

fn wrap_lines(text: &str, max_width: f32, advance: impl Fn(char) -> f32) -> Vec<String> {
    let mut out = Vec::new();
    for raw_line in text.split('\n') {
        let raw_line = raw_line.trim_end_matches('\r');
        if raw_line.is_empty() {
            out.push(String::new());
            continue;
        }
        let mut current = String::new();
        let mut current_w = 0.0_f32;
        for ch in raw_line.chars() {
            let char_w = advance(ch);
            if !current.is_empty() && current_w + char_w > max_width {
                out.push(current);
                current = String::new();
                current_w = 0.0;
            }
            current.push(ch);
            current_w += char_w;
        }
        out.push(current);
    }
    if out.is_empty() {
        out.push(String::new());
    }
    out
}

fn build_stamp_stream(
    width: f32,
    height: f32,
    text: &str,
    color: RgbColor,
    font: &EmbeddedFont,
) -> String {
    let pad = width.min(height) * 0.12;
    let advance: f32 = text.chars().map(|ch| font.advance(ch, 1.0)).sum();
    let font_size = ((width - 2.0 * pad) / advance).min((height - 2.0 * pad) / font.leading);
    let x = (width - advance * font_size) * 0.5;
    let y = (height - font.leading * font_size) * 0.5 + (font.leading - font.ascent) * font_size;
    let mut s = build_square_stream(width, height, Some(color), None, (pad * 0.5).min(2.0));
    s.push_str("q\n/GS0 gs\nBT\n/");
    s.push_str(RESOURCE_NAME);
    s.push(' ');
    let _ = write!(s, "{font_size}");
    s.push_str(" Tf\n");
    push_rgb_fill(&mut s, color);
    push_shape_point(&mut s, x, y);
    s.push_str(" Td\n");
    font.encode_line(text, &mut s);
    s.push_str("ET\nQ\n");
    s
}

fn build_square_stream(
    width: f32,
    height: f32,
    stroke_color: Option<RgbColor>,
    fill_color: Option<RgbColor>,
    border_width: f32,
) -> String {
    let border_width = border_width.min(width.min(height) * 0.5);
    let has_stroke = stroke_color.is_some() && border_width > 0.0;
    let has_fill = fill_color.is_some();
    if !has_stroke && !has_fill {
        return String::from("q\n/GS0 gs\nQ\n");
    }

    let inset = if has_stroke { border_width * 0.5 } else { 0.0 };
    let rw = (width - inset * 2.0).max(0.0);
    let rh = (height - inset * 2.0).max(0.0);

    let mut s = String::with_capacity(160);
    s.push_str("q\n/GS0 gs\n");
    if let Some(fc) = fill_color {
        push_rgb_fill(&mut s, fc);
    }
    if let Some(sc) = stroke_color.filter(|_| border_width > 0.0) {
        let _ = write!(s, "{border_width}");
        s.push_str(" w\n");
        push_rgb_stroke(&mut s, sc);
    }
    push_shape_point(&mut s, inset, inset);
    s.push(' ');
    push_shape_point(&mut s, rw, rh);
    s.push_str(" re ");
    match (has_fill, has_stroke) {
        (true, true) => s.push_str("B\n"),
        (true, false) => s.push_str("f\n"),
        (false, true) => s.push_str("S\n"),
        (false, false) => {}
    }
    s.push_str("Q\n");
    s
}

// Keep sub-point dimensions and widths from rounding down to zero.
fn push_shape_point(s: &mut String, x: f32, y: f32) {
    let _ = write!(s, "{x} {y}");
}

fn push_ellipse_path(s: &mut String, cx: f32, cy: f32, rx: f32, ry: f32) {
    let ox = rx * KAPPA;
    let oy = ry * KAPPA;
    push_shape_point(s, cx + rx, cy);
    s.push_str(" m\n");
    push_bezier(s, cx + rx, cy + oy, cx + ox, cy + ry, cx, cy + ry);
    push_bezier(s, cx - ox, cy + ry, cx - rx, cy + oy, cx - rx, cy);
    push_bezier(s, cx - rx, cy - oy, cx - ox, cy - ry, cx, cy - ry);
    push_bezier(s, cx + ox, cy - ry, cx + rx, cy - oy, cx + rx, cy);
    s.push_str("h ");
}

fn push_bezier(s: &mut String, x1: f32, y1: f32, x2: f32, y2: f32, x3: f32, y3: f32) {
    push_shape_point(s, x1, y1);
    s.push(' ');
    push_shape_point(s, x2, y2);
    s.push(' ');
    push_shape_point(s, x3, y3);
    s.push_str(" c\n");
}

fn build_circle_stream(
    width: f32,
    height: f32,
    stroke_color: Option<RgbColor>,
    fill_color: Option<RgbColor>,
    border_width: f32,
) -> String {
    let border_width = border_width.min(width.min(height) * 0.5);
    let has_stroke = stroke_color.is_some() && border_width > 0.0;
    let has_fill = fill_color.is_some();
    if !has_stroke && !has_fill {
        return String::from("q\n/GS0 gs\nQ\n");
    }

    let inset = if has_stroke { border_width * 0.5 } else { 0.0 };
    let rx = ((width - inset * 2.0) * 0.5).max(0.0);
    let ry = ((height - inset * 2.0) * 0.5).max(0.0);
    let cx = width * 0.5;
    let cy = height * 0.5;

    let mut s = String::with_capacity(320);
    s.push_str("q\n/GS0 gs\n");
    if let Some(fc) = fill_color {
        push_rgb_fill(&mut s, fc);
    }
    if let Some(sc) = stroke_color.filter(|_| border_width > 0.0) {
        let _ = write!(s, "{border_width}");
        s.push_str(" w\n");
        push_rgb_stroke(&mut s, sc);
    }
    push_ellipse_path(&mut s, cx, cy, rx, ry);
    match (has_fill, has_stroke) {
        (true, true) => s.push_str("B\n"),
        (true, false) => s.push_str("f\n"),
        (false, true) => s.push_str("S\n"),
        (false, false) => {}
    }
    s.push_str("Q\n");
    s
}

fn build_line_stream(
    origin: Point,
    start: Point,
    end: Point,
    endings: &(LineEnding, LineEnding),
    border_width: f32,
    stroke_color: RgbColor,
    interior_color: Option<RgbColor>,
) -> String {
    if border_width == 0.0 {
        return String::from("q\n/GS0 gs\nQ\n");
    }
    let lw = border_width;
    let p0 = Point::new(start.x - origin.x, start.y - origin.y);
    let p1 = Point::new(end.x - origin.x, end.y - origin.y);
    let dx = p1.x - p0.x;
    let dy = p1.y - p0.y;
    let len = dx.hypot(dy);

    let mut s = String::with_capacity(384);
    s.push_str("q\n/GS0 gs\n1 J 1 j\n");
    let _ = writeln!(s, "{lw} w");
    push_rgb_stroke(&mut s, stroke_color);
    if let Some(ic) = interior_color {
        push_rgb_fill(&mut s, ic);
    }

    if len < 1e-4 {
        push_point(&mut s, p0.x, p0.y);
        s.push_str(" m ");
        push_point(&mut s, p0.x, p0.y);
        s.push_str(" l S\nQ\n");
        return s;
    }

    let ux = dx / len;
    let uy = dy / len;
    let head_len = (lw * 4.0).max(7.0);

    // Pull shaft slightly back from closed arrowheads so the stroke cap does not protrude.
    let start_trim = if matches!(endings.0, LineEnding::ClosedArrow) {
        (head_len * 0.5).min(len * 0.4)
    } else {
        0.0
    };
    let end_trim = if matches!(endings.1, LineEnding::ClosedArrow) {
        (head_len * 0.5).min(len * 0.4)
    } else {
        0.0
    };

    let shaft_start = Point::new(p0.x + ux * start_trim, p0.y + uy * start_trim);
    let shaft_end = Point::new(p1.x - ux * end_trim, p1.y - uy * end_trim);

    push_point(&mut s, shaft_start.x, shaft_start.y);
    s.push_str(" m ");
    push_point(&mut s, shaft_end.x, shaft_end.y);
    s.push_str(" l S\n");

    push_line_ending(
        &mut s,
        p0,
        -ux,
        -uy,
        head_len,
        &endings.0,
        interior_color.is_some(),
    );
    push_line_ending(
        &mut s,
        p1,
        ux,
        uy,
        head_len,
        &endings.1,
        interior_color.is_some(),
    );

    s.push_str("Q\n");
    s
}

/// Draw a single line ending at `tip`, where `(dir_x, dir_y)` is the outward unit
/// vector along the line toward `tip`.
fn push_line_ending(
    s: &mut String,
    tip: Point,
    dir_x: f32,
    dir_y: f32,
    size: f32,
    ending: &LineEnding,
    has_fill: bool,
) {
    let paint_closed = if has_fill { "B\n" } else { "S\n" };
    let px = -dir_y;
    let py = dir_x;
    match ending {
        LineEnding::None | LineEnding::Other(_) => {}
        LineEnding::OpenArrow | LineEnding::ClosedArrow => {
            let (sin_a, cos_a) = FRAC_PI_6.sin_cos();
            let left = Point::new(
                tip.x - size * (dir_x * cos_a - dir_y * sin_a),
                tip.y - size * (dir_y * cos_a + dir_x * sin_a),
            );
            let right = Point::new(
                tip.x - size * (dir_x * cos_a + dir_y * sin_a),
                tip.y - size * (dir_y * cos_a - dir_x * sin_a),
            );
            push_point(s, left.x, left.y);
            s.push_str(" m ");
            push_point(s, tip.x, tip.y);
            s.push_str(" l ");
            push_point(s, right.x, right.y);
            s.push_str(" l ");
            if matches!(ending, LineEnding::ClosedArrow) {
                s.push_str("h ");
                s.push_str(paint_closed);
            } else {
                s.push_str("S\n");
            }
        }
        LineEnding::ROpenArrow | LineEnding::RClosedArrow => {
            let (sin_a, cos_a) = FRAC_PI_6.sin_cos();
            let left = Point::new(
                tip.x + size * (dir_x * cos_a - dir_y * sin_a),
                tip.y + size * (dir_y * cos_a + dir_x * sin_a),
            );
            let right = Point::new(
                tip.x + size * (dir_x * cos_a + dir_y * sin_a),
                tip.y + size * (dir_y * cos_a - dir_x * sin_a),
            );
            push_point(s, left.x, left.y);
            s.push_str(" m ");
            push_point(s, tip.x, tip.y);
            s.push_str(" l ");
            push_point(s, right.x, right.y);
            s.push_str(" l ");
            if matches!(ending, LineEnding::RClosedArrow) {
                s.push_str("h ");
                s.push_str(paint_closed);
            } else {
                s.push_str("S\n");
            }
        }
        LineEnding::Square => {
            let r = size * 0.4;
            push_point(s, tip.x - r, tip.y - r);
            s.push(' ');
            push_point(s, r * 2.0, r * 2.0);
            s.push_str(" re ");
            s.push_str(paint_closed);
        }
        LineEnding::Circle => {
            let r = size * 0.4;
            push_ellipse_path(s, tip.x, tip.y, r, r);
            s.push_str(paint_closed);
        }
        LineEnding::Diamond => {
            let r = size * 0.45;
            push_point(s, tip.x + dir_x * r, tip.y + dir_y * r);
            s.push_str(" m ");
            push_point(s, tip.x + px * r, tip.y + py * r);
            s.push_str(" l ");
            push_point(s, tip.x - dir_x * r, tip.y - dir_y * r);
            s.push_str(" l ");
            push_point(s, tip.x - px * r, tip.y - py * r);
            s.push_str(" l h ");
            s.push_str(paint_closed);
        }
        LineEnding::Butt => {
            let r = size * 0.45;
            push_point(s, tip.x + px * r, tip.y + py * r);
            s.push_str(" m ");
            push_point(s, tip.x - px * r, tip.y - py * r);
            s.push_str(" l S\n");
        }
        LineEnding::Slash => {
            let r = size * 0.5;
            let sx = dir_x * 0.5 + px * 0.866_025_4;
            let sy = dir_y * 0.5 + py * 0.866_025_4;
            push_point(s, tip.x + sx * r, tip.y + sy * r);
            s.push_str(" m ");
            push_point(s, tip.x - sx * r, tip.y - sy * r);
            s.push_str(" l S\n");
        }
    }
}

/// Build an `/AP` dictionary pointing `/N` to `ap_id`.
pub(crate) fn ap_dict(ap_id: ObjectId) -> Dictionary {
    dictionary! {
        "N" => ap_id,
    }
}
