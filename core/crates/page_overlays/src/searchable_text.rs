use annotations::text_font::InvisibleTextFont;
use lopdf::content::Content;

use super::*;

pub struct SearchableLine {
    pub text: String,
    /// Left, bottom, right, top in unrotated PDF user space.
    pub rect: [f64; 4],
}

pub struct SearchablePage {
    pub index: usize,
    pub lines: Vec<SearchableLine>,
}

/// Returns the number of pages given a new text layer. The caller should
/// exclude pages with text detected in nested content by its PDF text reader.
pub fn add_searchable_text(
    editor: &mut LopdfEditor,
    pages: &[SearchablePage],
) -> Result<usize, EditError> {
    let indices: Vec<_> = pages.iter().map(|page| page.index).collect();
    let ids = editor.select_page_ids(&indices)?;
    let mut targets = Vec::new();
    for (id, page) in ids.into_iter().zip(pages) {
        if page.lines.is_empty() {
            continue;
        }
        // Detect direct text operators even when the original font cannot
        // decode its glyphs. This also catches a previous OCR export.
        let bytes = editor
            .document()
            .get_page_content_with_limit(id, 64 * 1024 * 1024)
            .map_err(invalid)?;
        let mut has_text = false;
        for op in Content::decode_iter(&bytes) {
            if matches!(
                op.map_err(invalid)?.operator.as_str(),
                "Tj" | "TJ" | "'" | "\""
            ) {
                has_text = true;
                break;
            }
        }
        if has_text {
            continue;
        }
        for line in &page.lines {
            checked_box(line.rect)?;
            if line.text.trim().is_empty() || line.text.chars().any(char::is_control) {
                return Err(invalid("invalid OCR line text"));
            }
        }
        targets.push((id, &page.lines));
    }
    if targets.is_empty() {
        return Ok(0);
    }

    let chars = collect_unique_chars(
        targets
            .iter()
            .flat_map(|(_, lines)| lines.iter().map(|line| line.text.as_str())),
    );
    let font = InvisibleTextFont::prepare(DEFAULT_FONT, &chars).map_err(invalid)?;
    editor.try_update_document(|document| {
        reserve_object_headroom(document, 8)?;
        let font_id = font.embed(document).map_err(invalid)?;
        let mut prefix_q_id = None;
        let mut updates = Vec::with_capacity(targets.len());
        for (id, lines) in targets {
            let mut page = document.get_dictionary(id).map_err(invalid)?.clone();
            let rotation = read_inherited_rotation(document, &page)?;
            let (name, _) = attach_resources(document, &mut page, font_id, None)?;
            let mut ops = String::from("q\nBT\n3 Tr\n0 Tc\n0 Tw\n0 Ts\n");
            for line in lines {
                write_line(&mut ops, &font, &name, rotation, line)?;
            }
            ops.push_str("ET\nQ\n");
            append_isolated_overlay(document, &mut page, &ops, &mut prefix_q_id)?;
            updates.push((id, Object::Dictionary(page)));
        }
        Ok((updates.len(), updates))
    })
}

fn write_line(
    ops: &mut String,
    font: &InvisibleTextFont,
    name: &str,
    rotation: i64,
    line: &SearchableLine,
) -> Result<(), EditError> {
    let [l, b, r, t] = line.rect;
    // Orient the text axes in the same direction as the rendered OCR image.
    let ([a, b_axis, c, d, x, y], width, height) = match rotation {
        90 => ([0., 1., -1., 0., r, b], t - b, r - l),
        180 => ([-1., 0., 0., -1., r, t], r - l, t - b),
        270 => ([0., -1., 1., 0., l, t], t - b, r - l),
        _ => ([1., 0., 0., 1., l, b], r - l, t - b),
    };
    let metrics = font.metrics();
    let size = height / f64::from(metrics.leading);
    let baseline = height - size * f64::from(metrics.ascent);
    let advance = line_width(metrics, &line.text, size)?;
    if size < 0.0001 || advance <= 0.0 || width / advance * 100.0 < 0.0001 {
        return Err(EditError::InvalidSize);
    }
    ops.push('/');
    ops.push_str(name);
    ops.push(' ');
    push_pdf_num(ops, size)?;
    ops.push_str(" Tf\n");
    push_pdf_num(ops, width / advance * 100.0)?;
    ops.push_str(" Tz\n");
    push_matrix(ops, [a, b_axis, c, d, x + c * baseline, y + d * baseline])?;
    ops.push_str(" Tm\n");
    font.encode_line(&line.text, ops).map_err(invalid)?;
    Ok(())
}
