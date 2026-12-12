use std::io::ErrorKind;
use std::path::Path;

use engine_lopdf::LopdfEditor;
use page_overlays::{add_searchable_text, SearchableLine, SearchablePage};
use pdfapp_core::editor::PdfEditor;

use super::editor_api::{edit_error, workspace_for_path};

pub struct OcrLineDto {
    pub text: String,
    pub left: f64,
    pub bottom: f64,
    pub right: f64,
    pub top: f64,
}

pub struct OcrPageDto {
    /// Zero-based index in the source PDF.
    pub page: u32,
    pub lines: Vec<OcrLineDto>,
}

/// Writes to a fresh path in the caller's private output directory.
/// Returns the number of updated pages, or zero without creating an output.
pub fn save_searchable_pdf(
    source: String,
    output: String,
    pages: Vec<OcrPageDto>,
) -> Result<u32, String> {
    let source = Path::new(&source);
    let output = Path::new(&output);
    match output.symlink_metadata() {
        Ok(_) => return Err("output_exists: OCR requires a new file".to_owned()),
        Err(error) if error.kind() == ErrorKind::NotFound => {}
        Err(error) => return Err(error.to_string()),
    }
    let mut editor =
        LopdfEditor::open_in(source, &workspace_for_path(output)).map_err(edit_error)?;
    let pages: Vec<_> = pages
        .into_iter()
        .map(|page| SearchablePage {
            index: page.page as usize,
            lines: page
                .lines
                .into_iter()
                .map(|line| SearchableLine {
                    text: line.text,
                    rect: [line.left, line.bottom, line.right, line.top],
                })
                .collect(),
        })
        .collect();
    let updated = u32::try_from(add_searchable_text(&mut editor, &pages).map_err(edit_error)?)
        .map_err(|error| error.to_string())?;
    if updated > 0 {
        editor.save(output).map_err(edit_error)?;
    }
    Ok(updated)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    #[test]
    fn writes_only_a_new_output() -> Result<(), Box<dyn std::error::Error>> {
        let dir = tempfile::tempdir()?;
        let source = dir.path().join("source.pdf");
        let output = dir.path().join("searchable.pdf");
        LopdfEditor::new_blank_in(595.0, 842.0, 1, dir.path())?.save(&source)?;
        let original = fs::read(&source)?;
        let save = |destination: &Path| {
            save_searchable_pdf(
                source.to_string_lossy().into_owned(),
                destination.to_string_lossy().into_owned(),
                vec![OcrPageDto {
                    page: 0,
                    lines: vec![OcrLineDto {
                        text: "検索 OCR".to_owned(),
                        left: 10.0,
                        bottom: 20.0,
                        right: 100.0,
                        top: 40.0,
                    }],
                }],
            )
        };
        assert!(save(&source).is_err());
        assert_eq!(save(&output)?, 1);
        assert!(save(&output).is_err());
        assert_eq!(fs::read(&source)?, original);
        assert_eq!(
            lopdf::Document::load(&output)?.extract_text(&[1])?.trim(),
            "検索 OCR"
        );
        Ok(())
    }
}
