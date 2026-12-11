use std::path::Path;

use engine_lopdf::LopdfEditor;
use page_imposition::{BookletBinding, PageOrder, PagesPerSheet, SheetOrientation, SheetSize};
use pdfapp_core::editor::PdfEditor;

use super::editor_api::{edit_error, workspace_for_path};

const POINTS_PER_MM: f64 = 72.0 / 25.4;

fn open(source: &str) -> Result<LopdfEditor, String> {
    let path = Path::new(source);
    LopdfEditor::open_in(path, &workspace_for_path(path)).map_err(edit_error)
}

pub struct ImpositionReport {
    pub pages: u32,
    pub excluded_annotations: u32,
}

pub enum ImpositionPaper {
    A4,
    A3,
    Letter,
    Source,
}

impl From<ImpositionPaper> for SheetSize {
    fn from(value: ImpositionPaper) -> Self {
        match value {
            ImpositionPaper::A4 => Self::A4,
            ImpositionPaper::A3 => Self::A3,
            ImpositionPaper::Letter => Self::Letter,
            ImpositionPaper::Source => Self::Source,
        }
    }
}

pub enum ImpositionOrientation {
    Auto,
    Portrait,
    Landscape,
}

pub enum ImpositionOrder {
    LeftToRight,
    RightToLeft,
    TopToBottom,
}

fn save(
    mut editor: LopdfEditor,
    output: &str,
    excluded: usize,
) -> Result<ImpositionReport, String> {
    let pages = editor.page_count() as u32;
    editor.save(Path::new(output)).map_err(edit_error)?;
    Ok(ImpositionReport {
        pages,
        excluded_annotations: excluded as u32,
    })
}

pub fn impose_n_up(
    source: String,
    output: String,
    per_sheet: u8,
    paper: ImpositionPaper,
    orientation: ImpositionOrientation,
    order: ImpositionOrder,
) -> Result<ImpositionReport, String> {
    let per_sheet = PagesPerSheet::from_count(per_sheet).map_err(edit_error)?;
    let editor = open(&source)?;
    let pages: Vec<_> = (0..editor.page_count()).collect();
    let orientation = match orientation {
        ImpositionOrientation::Auto => SheetOrientation::Auto,
        ImpositionOrientation::Portrait => SheetOrientation::Portrait,
        ImpositionOrientation::Landscape => SheetOrientation::Landscape,
    };
    let order = match order {
        ImpositionOrder::LeftToRight => PageOrder::LeftToRightTopToBottom,
        ImpositionOrder::RightToLeft => PageOrder::RightToLeftTopToBottom,
        ImpositionOrder::TopToBottom => PageOrder::TopToBottomLeftToRight,
    };
    let result = page_imposition::n_up(
        &editor,
        &pages,
        per_sheet,
        paper.into(),
        orientation,
        order,
        0.0,
        0.0,
        false,
    )
    .map_err(edit_error)?;
    save(result.editor, &output, result.excluded_annotations)
}

pub fn impose_booklet(
    source: String,
    output: String,
    paper: ImpositionPaper,
    right_binding: bool,
) -> Result<ImpositionReport, String> {
    let editor = open(&source)?;
    let pages: Vec<_> = (0..editor.page_count()).collect();
    let binding = if right_binding {
        BookletBinding::Right
    } else {
        BookletBinding::Left
    };
    let result =
        page_imposition::booklet(&editor, &pages, paper.into(), binding).map_err(edit_error)?;
    save(result.editor, &output, result.excluded_annotations)
}

pub fn adjust_pdf_margins(
    source: String,
    output: String,
    top_mm: f64,
    bottom_mm: f64,
    left_mm: f64,
    right_mm: f64,
) -> Result<ImpositionReport, String> {
    let mut editor = open(&source)?;
    let pages: Vec<_> = (0..editor.page_count()).collect();
    page_imposition::adjust_margins(
        &mut editor,
        &pages,
        top_mm * POINTS_PER_MM,
        bottom_mm * POINTS_PER_MM,
        left_mm * POINTS_PER_MM,
        right_mm * POINTS_PER_MM,
    )
    .map_err(edit_error)?;
    save(editor, &output, 0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn imposes_and_validates_saved_page_counts() -> Result<(), Box<dyn std::error::Error>> {
        let dir = tempfile::tempdir()?;
        let path = |name| dir.path().join(name).to_string_lossy().into_owned();
        let source = path("source.pdf");
        LopdfEditor::new_blank_in(595.0, 842.0, 5, dir.path())?.save(Path::new(&source))?;
        let n_up = |count, output| {
            impose_n_up(
                source.clone(),
                output,
                count,
                ImpositionPaper::A4,
                ImpositionOrientation::Auto,
                ImpositionOrder::LeftToRight,
            )
        };
        assert!(n_up(8, path("invalid.pdf")).is_err());
        let report = n_up(2, path("n-up.pdf"))?;
        assert_eq!(report.pages, 3);
        assert_eq!(engine_lopdf::validate(Path::new(&path("n-up.pdf")))?, 3);
        let report = impose_booklet(
            source.clone(),
            path("booklet.pdf"),
            ImpositionPaper::A3,
            true,
        )?;
        assert_eq!(report.pages, 4);
        assert_eq!(engine_lopdf::validate(Path::new(&path("booklet.pdf")))?, 4);
        assert!(
            adjust_pdf_margins(source.clone(), path("invalid.pdf"), f64::NAN, 0.0, 0.0, 0.0)
                .is_err()
        );
        let report = adjust_pdf_margins(source, path("margins.pdf"), 25.4, -10.0, 0.0, 0.0)?;
        assert_eq!(report.pages, 5);
        assert_eq!(engine_lopdf::validate(Path::new(&path("margins.pdf")))?, 5);
        assert!(!dir.path().join("invalid.pdf").exists());
        Ok(())
    }
}
