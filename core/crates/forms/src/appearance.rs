use std::fmt::Write as _;

use annotations::encoding::format_f32;
use annotations::text_font::{EmbeddedFont, RESOURCE_NAME};
use lopdf::{dictionary, ObjectId, Stream};

use crate::fields::Style;

#[derive(Clone, Copy)]
pub(crate) enum Layout<'a> {
    Single,
    Multiline,
    Comb(u32),
    List { selected: &'a [usize], top: usize },
}

pub(crate) fn text(
    size: (f32, f32),
    font: &EmbeddedFont,
    font_id: ObjectId,
    style: &Style,
    display: &str,
    layout: Layout<'_>,
) -> Stream {
    let (width, height) = size;
    let padding = 2.0_f32.min(width.min(height) / 4.0);
    let available_width = width - 2.0 * padding;
    let available_height = height - 2.0 * padding;
    let size = style
        .da
        .font_size
        .unwrap_or_else(|| auto_size(font, display, layout, available_width, available_height));
    let lines = lines(font, display, layout, size, available_width);
    let color = style
        .da
        .text_color
        .unwrap_or_else(|| annotations::RgbColor::new(0.0, 0.0, 0.0));
    let rgb = format!(
        "{} {} {} rg",
        format_f32(color.r),
        format_f32(color.g),
        format_f32(color.b)
    );
    let mut out = format!(
        "/Tx BMC\nq\n0 0 {} {} re W n\n",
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
            "BT\n/{RESOURCE_NAME} {} Tf\n{color}\n1 0 0 1 {} {} Tm",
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
            let cell_width = width / cells as f32;
            for (index, ch) in display.chars().enumerate() {
                let x = index as f32 * cell_width + (cell_width - font.advance(ch, size)) / 2.0;
                draw(ch.encode_utf8(&mut [0; 4]), x, centered, None);
            }
        }
        Layout::List { selected, top } => {
            let visible = ((available_height / leading).ceil() as usize).max(1);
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
    let mut stream = form(width, height, out);
    stream.dict.set(
        "Resources",
        dictionary! {
            "Font" => dictionary! { RESOURCE_NAME => font_id },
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
    let spare = (width - line_width(font, line, size)).max(0.0);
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
    let mut upper = (height / font.leading).min(72.0);
    match layout {
        Layout::List { .. } => upper.min(12.0),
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
            let mut lower = 0.0;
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
    .max(0.001)
}

pub(crate) fn button(width: f32, height: f32, on: bool, radio: bool) -> Stream {
    // Draw in a unit square, then scale to the widget.
    let mut out = format!(
        "q\n{} 0 0 {} 0 0 cm\n0 G 0 g 0.06 w\n",
        format_f32(width),
        format_f32(height)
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
    form(width, height, out)
}

fn form(width: f32, height: f32, content: String) -> Stream {
    Stream::new(
        dictionary! {
            "Type" => "XObject",
            "Subtype" => "Form",
            "BBox" => vec![0.into(), 0.into(), width.into(), height.into()],
            "Resources" => dictionary! {},
        },
        content.into_bytes(),
    )
}
