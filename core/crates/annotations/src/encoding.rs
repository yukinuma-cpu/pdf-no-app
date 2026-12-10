//! PDF text string encoding/decoding (PDFDocEncoding, UTF-16BE, UTF-8) and `/DA`/`/DS` helpers.

use std::fmt::Write as _;

use lopdf::{Object, StringFormat};

use crate::model::RgbColor;

/// Font resource name used for unembedded Adobe-Japan1 Japanese FreeText annotations.
pub const JAPANESE_FONT_NAME: &str = "KozMinPr6N-Regular";
/// Font resource name used for pure-ASCII FreeText annotations.
pub const ASCII_FONT_NAME: &str = "Helv";

/// Encode a Rust string as a PDF text string (`Object::String`).
///
/// Pure printable ASCII uses a PDF literal string; strings containing non-ASCII
/// characters (such as Japanese) use UTF-16BE with a `0xFE 0xFF` BOM encoded as
/// hexadecimal for universal compatibility across PDF viewers.
pub fn encode_pdf_text_string(text: &str) -> Object {
    if text
        .bytes()
        .all(|b| (0x20..=0x7E).contains(&b) || b == b'\n' || b == b'\r' || b == b'\t')
    {
        Object::String(text.as_bytes().to_vec(), StringFormat::Literal)
    } else {
        let mut bytes = Vec::with_capacity(2 + text.len() * 2);
        bytes.push(0xFE);
        bytes.push(0xFF);
        for unit in text.encode_utf16() {
            bytes.extend_from_slice(&unit.to_be_bytes());
        }
        Object::String(bytes, StringFormat::Hexadecimal)
    }
}

/// Decode a PDF text string byte slice into a Rust `String`.
///
/// Supports UTF-16BE (`FE FF` BOM), UTF-8 (`EF BB BF` BOM, PDF 2.0), and
/// ISO 32000-1 Annex D.2 PDFDocEncoding. Never panics on malformed bytes.
pub fn decode_pdf_text_string(bytes: &[u8]) -> String {
    if let Some(rest) = bytes.strip_prefix(&[0xFE, 0xFF]) {
        let units = rest
            .as_chunks::<2>()
            .0
            .iter()
            .map(|&pair| u16::from_be_bytes(pair));
        return char::decode_utf16(units)
            .map(|res| res.unwrap_or(char::REPLACEMENT_CHARACTER))
            .collect();
    }
    if let Some(rest) = bytes.strip_prefix(&[0xEF, 0xBB, 0xBF]) {
        return String::from_utf8_lossy(rest).into_owned();
    }
    bytes.iter().map(|&b| pdf_doc_encoding_char(b)).collect()
}

/// Encode text as a raw UTF-16BE uppercase hex string (`<XXXX...>`) for
/// `/Encoding /UniJIS-UTF16-H` content stream `Tj` operators (no BOM).
pub fn encode_utf16be_hex_string(text: &str) -> String {
    let mut out = String::with_capacity(2 + text.len() * 4);
    out.push('<');
    for unit in text.encode_utf16() {
        let _ = write!(out, "{unit:04X}");
    }
    out.push('>');
    out
}

/// Encode an ASCII string as a PDF content stream literal `(...)` with escaping.
pub fn encode_ascii_literal(text: &str) -> String {
    let mut out = String::with_capacity(text.len() + 2);
    out.push('(');
    for ch in text.chars() {
        match ch {
            '\\' => out.push_str("\\\\"),
            '(' => out.push_str("\\("),
            ')' => out.push_str("\\)"),
            c if c.is_ascii() && (c as u8) >= 0x20 && (c as u8) <= 0x7E => out.push(c),
            _ => out.push(' '),
        }
    }
    out.push(')');
    out
}

/// Returns `true` if `text` contains any character outside printable ASCII,
/// requiring the Adobe-Japan1 CID font in FreeText appearance streams.
pub fn needs_cid_font(text: &str) -> bool {
    !text.is_ascii()
}

/// Format a finite `f32` compactly for PDF content streams / `/DA` strings.
///
/// Intermediate rounding uses `f64` so large finite `f32` values never overflow
/// to `inf` during `* 1000.0`, and non-finite inputs are clamped safely to `0`.
pub fn push_f32(buf: &mut String, value: f32) {
    let v = f64::from(value);
    if !v.is_finite() || v.abs() < 1e-6 {
        buf.push('0');
        return;
    }
    let rounded = (v * 1000.0).round() / 1000.0;
    if !rounded.is_finite() {
        buf.push('0');
        return;
    }
    if rounded.abs() <= 9e15 {
        if (rounded - rounded.trunc()).abs() < 1e-6 {
            let _ = write!(buf, "{}", rounded as i64);
        } else {
            let mut tmp = String::new();
            let _ = write!(tmp, "{rounded:.3}");
            let trimmed = tmp.trim_end_matches('0').trim_end_matches('.');
            buf.push_str(trimmed);
        }
    } else {
        // Large finite values outside i64 safe integer range: format without saturation.
        let _ = write!(buf, "{rounded:.0}");
    }
}

pub fn format_f32(value: f32) -> String {
    let mut out = String::new();
    push_f32(&mut out, value);
    out
}

/// Format a FreeText `/DA` (Default Appearance) string.
pub fn format_default_appearance(
    font_name: &str,
    font_size: f32,
    text_color: RgbColor,
    border_color: Option<RgbColor>,
) -> String {
    let mut out = String::with_capacity(64);
    out.push('/');
    out.push_str(font_name);
    out.push(' ');
    push_f32(&mut out, font_size);
    out.push_str(" Tf ");
    push_f32(&mut out, text_color.r);
    out.push(' ');
    push_f32(&mut out, text_color.g);
    out.push(' ');
    push_f32(&mut out, text_color.b);
    out.push_str(" rg");
    if let Some(bc) = border_color {
        out.push(' ');
        push_f32(&mut out, bc.r);
        out.push(' ');
        push_f32(&mut out, bc.g);
        out.push(' ');
        push_f32(&mut out, bc.b);
        out.push_str(" RG");
    }
    out
}

/// Format a FreeText `/DS` (Default Style) CSS-like string per ISO 32000-1 §12.7.3.3.
pub fn format_default_style(font_family: &str, font_size: f32, text_color: RgbColor) -> String {
    format!(
        "font: {}pt {}; color: {}",
        format_f32(font_size),
        font_family,
        text_color.to_hex()
    )
}

/// Parsed fields extracted from a FreeText `/DA` string.
#[derive(Debug, Clone, PartialEq)]
pub struct ParsedDa {
    pub font_name: Option<String>,
    pub font_size: Option<f32>,
    pub text_color: Option<RgbColor>,
    pub border_color: Option<RgbColor>,
}

/// Parse a PDF `/DA` string (e.g. `"/KozMinPr6N-Regular 12 Tf 0 0 0 rg 1 0 0 RG"`).
///
/// Tolerates arbitrary whitespace, DeviceGray (`g`/`G`), DeviceRGB (`rg`/`RG`),
/// and DeviceCMYK (`k`/`K`) operators. Never panics on malformed input.
pub fn parse_default_appearance(da: &str) -> ParsedDa {
    let mut result = ParsedDa {
        font_name: None,
        font_size: None,
        text_color: None,
        border_color: None,
    };
    let tokens: Vec<&str> = da.split_whitespace().collect();
    for (idx, &tok) in tokens.iter().enumerate() {
        match tok {
            "Tf" if idx >= 2 => {
                if let Some(name) = tokens[idx - 2].strip_prefix('/') {
                    result.font_name = Some(name.to_owned());
                }
                if let Ok(size) = tokens[idx - 1].parse::<f32>() {
                    if size.is_finite() && size > 0.0 {
                        result.font_size = Some(size);
                    }
                }
            }
            "rg" if idx >= 3 => {
                if let Some(rgb) = parse_rgb_triplet(&tokens[idx - 3..idx]) {
                    result.text_color = Some(rgb);
                }
            }
            "RG" if idx >= 3 => {
                if let Some(rgb) = parse_rgb_triplet(&tokens[idx - 3..idx]) {
                    result.border_color = Some(rgb);
                }
            }
            "g" if idx >= 1 => {
                if let Some(gray) = parse_unit_f32(tokens[idx - 1]) {
                    result.text_color = Some(RgbColor::new(gray, gray, gray));
                }
            }
            "G" if idx >= 1 => {
                if let Some(gray) = parse_unit_f32(tokens[idx - 1]) {
                    result.border_color = Some(RgbColor::new(gray, gray, gray));
                }
            }
            "k" if idx >= 4 => {
                if let Some(rgb) = parse_cmyk_quad(&tokens[idx - 4..idx]) {
                    result.text_color = Some(rgb);
                }
            }
            "K" if idx >= 4 => {
                if let Some(rgb) = parse_cmyk_quad(&tokens[idx - 4..idx]) {
                    result.border_color = Some(rgb);
                }
            }
            _ => {}
        }
    }
    result
}

fn parse_unit_f32(token: &str) -> Option<f32> {
    let val = token.parse::<f32>().ok()?;
    val.is_finite().then(|| val.clamp(0.0, 1.0))
}

fn parse_rgb_triplet(tokens: &[&str]) -> Option<RgbColor> {
    let r = parse_unit_f32(tokens.first()?)?;
    let g = parse_unit_f32(tokens.get(1)?)?;
    let b = parse_unit_f32(tokens.get(2)?)?;
    Some(RgbColor::new(r, g, b))
}

fn parse_cmyk_quad(tokens: &[&str]) -> Option<RgbColor> {
    let c = parse_unit_f32(tokens.first()?)?;
    let m = parse_unit_f32(tokens.get(1)?)?;
    let y = parse_unit_f32(tokens.get(2)?)?;
    let k = parse_unit_f32(tokens.get(3)?)?;
    Some(RgbColor::new(
        (1.0 - c) * (1.0 - k),
        (1.0 - m) * (1.0 - k),
        (1.0 - y) * (1.0 - k),
    ))
}

/// ISO 32000-1 Annex D.2 PDFDocEncoding single-byte mapping.
fn pdf_doc_encoding_char(byte: u8) -> char {
    match byte {
        0x18 => '\u{02D8}', // BREVE
        0x19 => '\u{02C7}', // CARON
        0x1A => '\u{02C6}', // MODIFIER LETTER CIRCUMFLEX ACCENT
        0x1B => '\u{02D9}', // DOT ABOVE
        0x1C => '\u{02DD}', // DOUBLE ACUTE ACCENT
        0x1D => '\u{02DB}', // OGONEK
        0x1E => '\u{02DA}', // RING ABOVE
        0x1F => '\u{02DC}', // SMALL TILDE
        0x80 => '\u{2022}', // BULLET
        0x81 => '\u{2020}', // DAGGER
        0x82 => '\u{2021}', // DOUBLE DAGGER
        0x83 => '\u{2026}', // HORIZONTAL ELLIPSIS
        0x84 => '\u{2014}', // EM DASH
        0x85 => '\u{2013}', // EN DASH
        0x86 => '\u{0192}', // LATIN SMALL LETTER F WITH HOOK
        0x87 => '\u{2044}', // FRACTION SLASH
        0x88 => '\u{2039}', // SINGLE LEFT-POINTING ANGLE QUOTATION MARK
        0x89 => '\u{203A}', // SINGLE RIGHT-POINTING ANGLE QUOTATION MARK
        0x8A => '\u{2212}', // MINUS SIGN
        0x8B => '\u{2030}', // PER MILLE SIGN
        0x8C => '\u{201E}', // DOUBLE LOW-9 QUOTATION MARK
        0x8D => '\u{201C}', // LEFT DOUBLE QUOTATION MARK
        0x8E => '\u{201D}', // RIGHT DOUBLE QUOTATION MARK
        0x8F => '\u{2018}', // LEFT SINGLE QUOTATION MARK
        0x90 => '\u{2019}', // RIGHT SINGLE QUOTATION MARK
        0x91 => '\u{201A}', // SINGLE LOW-9 QUOTATION MARK
        0x92 => '\u{2122}', // TRADE MARK SIGN
        0x93 => '\u{FB01}', // LATIN SMALL LIGATURE FI
        0x94 => '\u{FB02}', // LATIN SMALL LIGATURE FL
        0x95 => '\u{0141}', // LATIN CAPITAL LETTER L WITH STROKE
        0x96 => '\u{0152}', // LATIN CAPITAL LIGATURE OE
        0x97 => '\u{0160}', // LATIN CAPITAL LETTER S WITH CARON
        0x98 => '\u{0178}', // LATIN CAPITAL LETTER Y WITH DIAERESIS
        0x99 => '\u{017D}', // LATIN CAPITAL LETTER Z WITH CARON
        0x9A => '\u{0131}', // LATIN SMALL LETTER DOTLESS I
        0x9B => '\u{0142}', // LATIN SMALL LETTER L WITH STROKE
        0x9C => '\u{0153}', // LATIN SMALL LIGATURE OE
        0x9D => '\u{0161}', // LATIN SMALL LETTER S WITH CARON
        0x9E => '\u{017E}', // LATIN SMALL LETTER Z WITH CARON
        0x9F => char::REPLACEMENT_CHARACTER,
        0xA0 => '\u{20AC}', // EURO SIGN
        0xAD => '\u{00AD}', // SOFT HYPHEN
        other => char::from(other),
    }
}
