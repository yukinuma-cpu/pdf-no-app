use std::io::{BufRead, BufReader};
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use engine_lopdf::LopdfEditor;
use pdfapp_core::editor::{BlankPageSize, EditError, PdfEditor};
use pdfapp_core::recovery;
use sha2::{Digest, Sha256};

#[flutter_rust_bridge::frb(opaque)]
pub struct EditorSession {
    editor: Mutex<LopdfEditor>,
}

pub struct OmittedPageAnnotation {
    pub subtype: String,
    pub count: u32,
}

impl EditorSession {
    pub fn open(path: String) -> Result<Self, String> {
        Self::open_in(path, None)
    }

    pub fn open_in(path: String, workspace: Option<String>) -> Result<Self, String> {
        let path = Path::new(&path);
        let workspace = workspace_path_for(path, workspace);
        let editor = LopdfEditor::open_in(path, &workspace).map_err(edit_error)?;
        Ok(Self {
            editor: Mutex::new(editor),
        })
    }

    pub fn create_blank(
        width: f32,
        height: f32,
        page_count: u32,
        workspace: String,
    ) -> Result<Self, String> {
        let editor =
            LopdfEditor::new_blank_in(width, height, page_count as usize, Path::new(&workspace))
                .map_err(edit_error)?;
        Ok(Self {
            editor: Mutex::new(editor),
        })
    }

    pub fn page_count(&self) -> Result<u32, String> {
        self.with_editor(|editor| Ok(editor.page_count() as u32))
    }

    pub fn rotate(&self, pages: Vec<u32>, degrees: i32) -> Result<(), String> {
        self.with_editor(|editor| editor.rotate_pages(&indices(pages), degrees))
    }

    pub fn delete(&self, pages: Vec<u32>) -> Result<(), String> {
        self.with_editor(|editor| editor.delete_pages(&indices(pages)))
    }

    pub fn reorder(&self, order: Vec<u32>) -> Result<(), String> {
        self.with_editor(|editor| editor.reorder_pages(&indices(order)))
    }

    pub fn insert_blank(&self, index: u32) -> Result<(), String> {
        self.with_editor(|editor| {
            editor.insert_blank_page(index as usize, BlankPageSize::MatchAdjacent)
        })
    }

    pub fn extract(&self, pages: Vec<u32>, path: String) -> Result<(), String> {
        ensure_new_output(&path)?;
        self.with_editor(|editor| {
            editor
                .extract_pages(&indices(pages))?
                .save(Path::new(&path))
        })
    }

    /// None inspects all pages, as used for merge inputs.
    pub fn omitted_page_annotations(
        &self,
        pages: Option<Vec<u32>>,
    ) -> Result<Vec<OmittedPageAnnotation>, String> {
        self.with_editor(|editor| {
            let pages = pages
                .map(indices)
                .unwrap_or_else(|| (0..editor.page_count()).collect());
            Ok(editor
                .omitted_page_annotations(&pages)?
                .into_iter()
                .map(|(subtype, count)| OmittedPageAnnotation {
                    subtype,
                    count: u32::try_from(count).unwrap_or(u32::MAX),
                })
                .collect())
        })
    }

    pub fn save(&self, path: String) -> Result<(), String> {
        self.with_editor(|editor| editor.save(Path::new(&path)))
    }

    pub fn duplicate(&self, pages: Vec<u32>) -> Result<u32, String> {
        let excluded = self.with_editor(|editor| editor.duplicate(&indices(pages)))?;
        Ok(u32::try_from(excluded).unwrap_or(u32::MAX))
    }

    /// Each pair is a zero-based start and an exclusive end.
    pub fn split(
        &self,
        starts: Vec<u32>,
        ends: Vec<u32>,
        output_dir: String,
        base_name: String,
    ) -> Result<Vec<String>, String> {
        if starts.len() != ends.len() {
            return Err("split range endpoints do not match".to_owned());
        }
        let ranges: Vec<_> = starts
            .into_iter()
            .zip(ends)
            .map(|(start, end)| start as usize..end as usize)
            .collect();
        self.with_editor(|editor| editor.split(&ranges, Path::new(&output_dir), &base_name))?
            .into_iter()
            .map(path_string)
            .collect()
    }

    pub fn set_crop_box(
        &self,
        pages: Vec<u32>,
        left: f64,
        top: f64,
        right: f64,
        bottom: f64,
    ) -> Result<(), String> {
        self.with_editor(|editor| editor.set_crop_box(&indices(pages), [left, top, right, bottom]))
    }

    pub fn reset_crop_box(&self, pages: Vec<u32>) -> Result<(), String> {
        self.with_editor(|editor| editor.reset_crop_box(&indices(pages)))
    }

    pub fn resize_pages(
        &self,
        pages: Vec<u32>,
        width_pt: f64,
        height_pt: f64,
        fit: String,
    ) -> Result<(), String> {
        self.with_editor(|editor| editor.resize_pages(&indices(pages), width_pt, height_pt, &fit))
    }

    pub fn add_page_numbers(
        &self,
        pages: Vec<u32>,
        format: String,
        position: String,
        font_size_pt: f64,
        margin_pt: f64,
        start_number: u32,
    ) -> Result<(), String> {
        self.with_editor(|editor| {
            page_overlays::add_page_numbers(
                editor,
                &indices(pages),
                &format,
                &position,
                font_size_pt,
                margin_pt,
                start_number,
            )
        })
    }

    #[allow(clippy::too_many_arguments)]
    pub fn add_text_watermark(
        &self,
        pages: Vec<u32>,
        text: String,
        font_size_pt: f64,
        color_r: f64,
        color_g: f64,
        color_b: f64,
        opacity: f64,
        angle_deg: f64,
        position: String,
    ) -> Result<(), String> {
        self.with_editor(|editor| {
            page_overlays::add_text_watermark(
                editor,
                &indices(pages),
                &text,
                font_size_pt,
                [color_r, color_g, color_b],
                opacity,
                angle_deg,
                &position,
            )
        })
    }

    fn with_editor<T>(
        &self,
        action: impl FnOnce(&mut LopdfEditor) -> Result<T, EditError>,
    ) -> Result<T, String> {
        let mut editor = self.editor.lock().map_err(|e| e.to_string())?;
        action(&mut editor).map_err(edit_error)
    }
}

pub fn merge_pdfs(paths: Vec<String>, output: String) -> Result<(), String> {
    if paths.len() < 2 {
        return Err("select at least two PDFs to merge".to_owned());
    }
    ensure_new_output(&output)?;
    let workspace = workspace_for_path(Path::new(&output));
    let inputs = paths
        .iter()
        .map(|path| LopdfEditor::open_in(Path::new(path), &workspace))
        .collect::<Result<Vec<_>, _>>()
        .map_err(edit_error)?;
    let documents: Vec<_> = inputs.iter().collect();
    LopdfEditor::merge(&documents)
        .and_then(|mut editor| editor.save(Path::new(&output)))
        .map_err(edit_error)
}

/// Extract and merge always write a new file, so an existing output path
/// (including one of the inputs) is refused rather than replaced.
fn ensure_new_output(path: &str) -> Result<(), String> {
    match Path::new(path).try_exists() {
        Ok(false) => Ok(()),
        Ok(true) => Err("output already exists".to_owned()),
        Err(error) => Err(format!("cannot check output: {error}")),
    }
}

pub struct PendingPdfEdit {
    pub target_path: String,
    pub candidate_path: String,
}

/// Use the same app-private workspace supplied when opening an editor.
pub fn recover_pdf_saves(workspace: Option<String>) -> Result<Vec<PendingPdfEdit>, String> {
    recovery::recover_pending(&workspace_path(workspace))
        .map_err(|e| e.to_string())?
        .into_iter()
        .map(|entry| {
            Ok(PendingPdfEdit {
                target_path: path_string(entry.target)?,
                candidate_path: path_string(entry.candidate)?,
            })
        })
        .collect()
}

pub fn discard_recovered_pdf(
    workspace: Option<String>,
    candidate_path: String,
) -> Result<(), String> {
    recovery::discard_pending(&workspace_path(workspace), Path::new(&candidate_path))
        .map_err(|e| e.to_string())
}

pub fn validate_pdf(path: String) -> Result<u32, String> {
    let count = engine_lopdf::validate(Path::new(&path)).map_err(edit_error)?;
    u32::try_from(count).map_err(|e| e.to_string())
}

pub fn pdf_has_digital_signature(path: String) -> Result<bool, String> {
    engine_lopdf::has_digital_signature(Path::new(&path)).map_err(edit_error)
}

fn workspace_path(workspace: Option<String>) -> PathBuf {
    workspace.map_or_else(recovery::default_workspace, PathBuf::from)
}

pub fn pdf_content_hash(path: String) -> Result<String, String> {
    let file = std::fs::File::open(path).map_err(|error| error.to_string())?;
    let mut input = BufReader::new(file);
    let mut digest = Sha256::new();
    loop {
        let bytes = input.fill_buf().map_err(|error| error.to_string())?;
        if bytes.is_empty() {
            break;
        }
        digest.update(bytes);
        let len = bytes.len();
        input.consume(len);
    }
    Ok(digest
        .finalize()
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect())
}

pub(crate) fn workspace_path_for(path: &Path, workspace: Option<String>) -> PathBuf {
    workspace.map_or_else(|| workspace_for_path(path), PathBuf::from)
}

// Existing Flutter callers supply an app-owned organizer snapshot or export
// path. Resolve both to the app support directory on mobile.
pub(crate) fn workspace_for_path(_path: &Path) -> PathBuf {
    #[cfg(any(target_os = "android", target_os = "ios"))]
    {
        if let Some(outputs) = _path
            .ancestors()
            .find(|p| p.file_name().is_some_and(|name| name == "pdf-outputs"))
        {
            if let Some(support) = outputs.parent() {
                return support.join("pdf-editor");
            }
        }
        if let Some(directory) = _path.parent().filter(|dir| {
            dir.file_name()
                .is_some_and(|name| name.to_string_lossy().starts_with("page-organizer-"))
        }) {
            if let Some(container) = directory.parent().and_then(Path::parent) {
                #[cfg(target_os = "android")]
                return container.join("files/pdf-editor");
                #[cfg(target_os = "ios")]
                return container.join("Library/Application Support/pdf-editor");
            }
        }
    }
    recovery::default_workspace()
}

fn path_string(path: PathBuf) -> Result<String, String> {
    path.into_os_string()
        .into_string()
        .map_err(|_| "save journal path is not Unicode".to_owned())
}

pub(super) fn edit_error(error: EditError) -> String {
    match error {
        EditError::DigitallySigned => format!("digitally_signed: {error}"),
        EditError::ImpositionContentLimit => format!("imposition_content_limit: {error}"),
        _ => error.to_string(),
    }
}

fn indices(pages: Vec<u32>) -> Vec<usize> {
    pages.into_iter().map(|page| page as usize).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn session_adds_page_numbers_and_text_watermark() -> Result<(), Box<dyn std::error::Error>> {
        let dir = tempfile::tempdir()?;
        let workspace = dir
            .path()
            .join("ws")
            .to_str()
            .ok_or("non-UTF8 path")?
            .to_owned();
        let output = dir
            .path()
            .join("out.pdf")
            .to_str()
            .ok_or("non-UTF8 path")?
            .to_owned();

        let session = EditorSession::create_blank(595.0, 842.0, 2, workspace)?;
        session.add_page_numbers(
            vec![0, 1],
            "{n} / {total}".to_owned(),
            "bottom_center".to_owned(),
            12.0,
            24.0,
            1,
        )?;
        session.add_text_watermark(
            vec![0, 1],
            "社外秘".to_owned(),
            48.0,
            0.5,
            0.5,
            0.5,
            0.25,
            45.0,
            "center".to_owned(),
        )?;
        session.save(output.clone())?;
        assert_eq!(validate_pdf(output)?, 2);
        Ok(())
    }

    #[test]
    fn extract_and_merge_refuse_an_existing_output() -> Result<(), Box<dyn std::error::Error>> {
        let dir = tempfile::tempdir()?;
        let path = |name: &str| -> Result<String, Box<dyn std::error::Error>> {
            Ok(dir
                .path()
                .join(name)
                .to_str()
                .ok_or("non-UTF8 path")?
                .to_owned())
        };
        let session = EditorSession::create_blank(595.0, 842.0, 2, path("ws")?)?;
        let first = path("first.pdf")?;
        let second = path("second.pdf")?;
        session.save(first.clone())?;
        session.save(second.clone())?;
        let original = std::fs::read(&first)?;

        assert!(session.extract(vec![0], first.clone()).is_err());
        assert!(merge_pdfs(vec![first.clone(), second.clone()], first.clone()).is_err());
        assert_eq!(std::fs::read(&first)?, original);

        let extracted = path("extracted.pdf")?;
        session.extract(vec![0], extracted.clone())?;
        assert_eq!(validate_pdf(extracted)?, 1);
        let merged = path("merged.pdf")?;
        merge_pdfs(vec![first, second], merged.clone())?;
        assert_eq!(validate_pdf(merged)?, 4);
        Ok(())
    }
}
