use std::fmt::Write as _;

use annotations::encoding::format_f32;
use annotations::text_font::EmbeddedFont;
use lopdf::{dictionary, Dictionary, Document, Object, ObjectId, Stream};

use crate::fields::{get, number, resolve, Style};

pub(crate) struct Frame {
    width: f32,
    height: f32,
    matrix: [f32; 6],
    background: Option<String>,
    border: Option<String>,
    border_width: f32,
    border_style: Vec<u8>,
    dash: String,
}

impl Frame {
    pub fn new(
        document: &Document,
        widget: &Dictionary,
        field: &Dictionary,
        size: (f32, f32),
    ) -> Self {
        let entry = |section: &[u8], key: &[u8]| {
            [widget, field].into_iter().find_map(|dict| {
                get(document, dict, section)
                    .and_then(|value| value.as_dict().ok())
                    .and_then(|dict| get(document, dict, key))
            })
        };
        let mk = |key: &[u8]| entry(b"MK", key);
        let bs = |key: &[u8]| entry(b"BS", key);
        let (w, h) = size;
        let (width, height, matrix) = match mk(b"R")
            .and_then(|v| v.as_i64().ok())
            .unwrap_or(0)
            .rem_euclid(360)
        {
            90 => (h, w, [0., 1., -1., 0., w, 0.]),
            180 => (w, h, [-1., 0., 0., -1., w, h]),
            270 => (h, w, [0., -1., 1., 0., 0., h]),
            _ => (w, h, [1., 0., 0., 1., 0., 0.]),
        };
        let dash = bs(b"D")
            .and_then(|value| numeric_array(document, value))
            .filter(|dash| dash.iter().all(|&n| n >= 0.0) && dash.iter().any(|&n| n > 0.0))
            .unwrap_or_else(|| vec![3.0]);
        Self {
            width,
            height,
            matrix,
            background: mk(b"BG").and_then(|value| color(document, value, false)),
            border: mk(b"BC").and_then(|value| color(document, value, true)),
            border_width: bs(b"W")
                .and_then(number)
                .unwrap_or(1.0)
                .clamp(0.0, width.min(height) / 2.0),
            border_style: bs(b"S")
                .and_then(|value| value.as_name().ok())
                .unwrap_or(b"S")
                .to_vec(),
            dash: numbers(dash),
        }
    }

    fn inset(&self) -> f32 {
        2.0_f32.min(self.width.min(self.height) / 4.0)
    }

    pub fn visible_rows(&self, style: &Style, font: &EmbeddedFont) -> usize {
        let height = self.height - 2.0 * self.inset();
        let size = style
            .da
            .font_size
            .unwrap_or_else(|| (height / font.leading).clamp(4.0, 12.0));
        ((height / (font.leading * size)).floor() as usize).max(1)
    }

    fn paint(&self) -> String {
        let (w, h) = (self.width, self.height);
        let mut out = String::from("q\n");
        if let Some(background) = &self.background {
            let _ = writeln!(
                out,
                "{background}\n0 0 {} {} re f",
                format_f32(w),
                format_f32(h)
            );
        }
        if let Some(border) = self.border.as_ref().filter(|_| self.border_width > 0.0) {
            let edge = self.border_width / 2.0;
            let (x, y) = (w - edge, h - edge);
            let _ = writeln!(out, "{border}\n{} w", format_f32(self.border_width));
            match self.border_style.as_slice() {
                b"U" => {
                    let (edge, x) = (format_f32(edge), format_f32(x));
                    let _ = writeln!(out, "{edge} {edge} m {x} {edge} l S");
                }
                b"B" | b"I" => {
                    let (light, dark) = if self.border_style == b"B" {
                        ("1 G", "0.35 G")
                    } else {
                        ("0.35 G", "1 G")
                    };
                    let (edge, x, y) = (format_f32(edge), format_f32(x), format_f32(y));
                    let _ = writeln!(out, "{light} {edge} {edge} m {edge} {y} l {x} {y} l S");
                    let _ = writeln!(out, "{dark} {edge} {edge} m {x} {edge} l {x} {y} l S");
                    let inset = self.border_width;
                    let _ = writeln!(
                        out,
                        "{border}\n{} re S",
                        numbers([
                            inset,
                            inset,
                            (w - 2.0 * inset).max(0.0),
                            (h - 2.0 * inset).max(0.0)
                        ])
                    );
                }
                _ => {
                    if self.border_style == b"D" {
                        let _ = writeln!(out, "[{}] 0 d", self.dash);
                    }
                    let _ = writeln!(
                        out,
                        "{} re S",
                        numbers([edge, edge, w - 2.0 * edge, h - 2.0 * edge])
                    );
                }
            }
        }
        out.push_str("Q\n");
        out
    }

    fn form(&self, content: String) -> Stream {
        Stream::new(
            dictionary! {
                "Type" => "XObject",
                "Subtype" => "Form",
                "BBox" => vec![0.into(), 0.into(), self.width.into(), self.height.into()],
                "Matrix" => self.matrix.into_iter().map(Object::from).collect::<Vec<_>>(),
                "Resources" => dictionary! {},
            },
            content.into_bytes(),
        )
    }
}

fn numeric_array(document: &Document, value: &Object) -> Option<Vec<f32>> {
    value
        .as_array()
        .ok()?
        .iter()
        .map(|value| number(resolve(document, value)?))
        .collect()
}

fn color(document: &Document, value: &Object, stroke: bool) -> Option<String> {
    let components = numeric_array(document, value)?;
    let operator = match (components.len(), stroke) {
        (1, false) => "g",
        (1, true) => "G",
        (3, false) => "rg",
        (3, true) => "RG",
        (4, false) => "k",
        (4, true) => "K",
        _ => return None,
    };
    Some(format!(
        "{} {operator}",
        numbers(components.into_iter().map(|n| n.clamp(0.0, 1.0)))
    ))
}

fn numbers(values: impl IntoIterator<Item = f32>) -> String {
    values
        .into_iter()
        .map(format_f32)
        .collect::<Vec<_>>()
        .join(" ")
}

#[derive(Clone, Copy)]
pub(crate) enum Layout<'a> {
    Single,
    Multiline,
    Comb(u32),
    List { selected: &'a [usize], top: usize },
}

pub(crate) fn text(
    frame: &Frame,
    font: &EmbeddedFont,
    resource: (&str, ObjectId),
    style: &Style,
    display: &str,
    layout: Layout<'_>,
) -> Stream {
    let (font_name, font_id) = resource;
    let (width, height) = (frame.width, frame.height);
    let padding = frame.inset();
    let available_width = width - 2.0 * padding;
    let available_height = height - 2.0 * padding;
    let size = style
        .da
        .font_size
        .unwrap_or_else(|| auto_size(font, display, layout, available_width, available_height));
    let lines = lines(font, display, layout, size, available_width);
    let rgb = text_color(style);
    let mut out = frame.paint();
    let _ = writeln!(
        out,
        "/Tx BMC\nq\n0 0 {} {} re W n",
        format_f32(width),
        format_f32(height)
    );
    let mut draw = |line: &str, x: f32, baseline: f32, highlight: Option<f32>| {
        let color = if let Some(bottom) = highlight {
            let _ = writeln!(
                out,
                "0.16 0.34 0.63 rg\n0 {} {} {} re f",
                format_f32(bottom),
                format_f32(width),
                format_f32(font.leading * size)
            );
            "1 g"
        } else {
            &rgb
        };
        let _ = writeln!(
            out,
            "BT\n/{font_name} {} Tf\n{color}\n1 0 0 1 {} {} Tm",
            format_f32(size),
            format_f32(x),
            format_f32(baseline)
        );
        font.encode_line(line, &mut out);
        out.push_str("ET\n");
    };
    let leading = font.leading * size;
    let ascent = font.ascent * size;
    let centered = (height + leading) / 2.0 - ascent;
    match layout {
        Layout::Comb(cells) => {
            let cell_width = available_width / cells as f32;
            let start = match style.alignment {
                1 => cells.saturating_sub(display.chars().count() as u32) / 2,
                2 => cells.saturating_sub(display.chars().count() as u32),
                _ => 0,
            };
            for (index, ch) in display.chars().enumerate() {
                let x = padding
                    + (start as usize + index) as f32 * cell_width
                    + (cell_width - font.advance(ch, size)) / 2.0;
                draw(ch.encode_utf8(&mut [0; 4]), x, centered, None);
            }
        }
        Layout::List { selected, top } => {
            let visible = frame.visible_rows(style, font);
            let top = top.min(lines.len().saturating_sub(1));
            for (offset, line) in lines.iter().skip(top).take(visible).enumerate() {
                let row_top = height - padding - offset as f32 * leading;
                let highlight = selected
                    .binary_search(&(top + offset))
                    .is_ok()
                    .then_some(row_top - leading);
                let x = aligned_x(font, line, size, available_width, padding, style.alignment);
                draw(line, x, row_top - ascent, highlight);
            }
        }
        Layout::Single | Layout::Multiline => {
            let first = if matches!(layout, Layout::Single) {
                centered
            } else {
                height - padding - ascent
            };
            for (index, line) in lines.iter().enumerate() {
                let baseline = first - index as f32 * leading;
                if index > 0 && baseline + ascent < 0.0 {
                    break;
                }
                let x = aligned_x(font, line, size, available_width, padding, style.alignment);
                draw(line, x, baseline, None);
            }
        }
    }
    out.push_str("Q\nEMC\n");
    let mut stream = frame.form(out);
    stream.dict.set(
        "Resources",
        dictionary! {
            "Font" => dictionary! { font_name => font_id },
        },
    );
    stream
}

fn aligned_x(
    font: &EmbeddedFont,
    line: &str,
    size: f32,
    width: f32,
    padding: f32,
    alignment: i64,
) -> f32 {
    let spare = width - line_width(font, line, size);
    padding
        + match alignment {
            1 => spare / 2.0,
            2 => spare,
            _ => 0.0,
        }
}

fn line_width(font: &EmbeddedFont, line: &str, size: f32) -> f32 {
    line.chars().map(|ch| font.advance(ch, size)).sum()
}

fn lines<'a>(
    font: &EmbeddedFont,
    display: &'a str,
    layout: Layout<'_>,
    size: f32,
    width: f32,
) -> Vec<&'a str> {
    if !matches!(layout, Layout::Multiline) {
        return display.split('\n').collect();
    }
    let mut lines = Vec::new();
    for paragraph in display.split('\n') {
        let mut start = 0;
        let mut used = 0.0;
        for (offset, ch) in paragraph.char_indices() {
            let advance = font.advance(ch, size);
            if offset > start && used + advance > width {
                lines.push(&paragraph[start..offset]);
                start = offset;
                used = 0.0;
            }
            used += advance;
        }
        lines.push(&paragraph[start..]);
    }
    lines
}

fn auto_size(
    font: &EmbeddedFont,
    display: &str,
    layout: Layout<'_>,
    width: f32,
    height: f32,
) -> f32 {
    let mut upper = (height / font.leading).clamp(4.0, 12.0);
    match layout {
        Layout::List { .. } => upper,
        Layout::Single => {
            let advance = line_width(font, display, 1.0);
            if advance > 0.0 {
                upper.min(width / advance)
            } else {
                upper
            }
        }
        Layout::Comb(cells) => {
            let advance = display
                .chars()
                .map(|ch| font.advance(ch, 1.0))
                .fold(0.0, f32::max);
            if advance > 0.0 {
                upper.min(width / (cells as f32 * advance))
            } else {
                upper
            }
        }
        Layout::Multiline => {
            let mut lower = 4.0;
            for _ in 0..16 {
                let size = (lower + upper) / 2.0;
                let lines = lines(font, display, layout, size, width);
                if lines.len() as f32 * font.leading * size <= height
                    && lines
                        .iter()
                        .all(|line| line_width(font, line, size) <= width)
                {
                    lower = size;
                } else {
                    upper = size;
                }
            }
            lower
        }
    }
    .max(4.0)
}

pub(crate) fn text_color(style: &Style) -> String {
    let color = style
        .da
        .text_color
        .unwrap_or_else(|| annotations::RgbColor::new(0.0, 0.0, 0.0));
    format!("{} rg", numbers([color.r, color.g, color.b]))
}

pub(crate) fn button(frame: &Frame, on: bool, radio: bool) -> Stream {
    let (width, height) = (frame.width, frame.height);
    let side = width.min(height);
    let mut out = frame.paint();
    let _ = writeln!(
        out,
        "q\n{} 0 0 {} {} {} cm\n0 G 0 g 0.06 w",
        format_f32(side),
        format_f32(side),
        format_f32((width - side) / 2.0),
        format_f32((height - side) / 2.0)
    );
    if radio {
        out.push_str("0.92 0.5 m 0.92 0.732 0.732 0.92 0.5 0.92 c 0.268 0.92 0.08 0.732 0.08 0.5 c 0.08 0.268 0.268 0.08 0.5 0.08 c 0.732 0.08 0.92 0.268 0.92 0.5 c S\n");
        if on {
            out.push_str("0.74 0.5 m 0.74 0.633 0.633 0.74 0.5 0.74 c 0.367 0.74 0.26 0.633 0.26 0.5 c 0.26 0.367 0.367 0.26 0.5 0.26 c 0.633 0.26 0.74 0.367 0.74 0.5 c f\n");
        }
    } else {
        out.push_str("0.08 0.08 0.84 0.84 re S\n");
        if on {
            out.push_str("0.1 w 1 J 1 j 0.22 0.5 m 0.43 0.29 l 0.79 0.75 l S\n");
        }
    }
    out.push_str("Q\n");
    frame.form(out)
}
