use std::path::Path;
use std::sync::Mutex;

use engine_lopdf::LopdfEditor;
use pdfapp_core::editor::{BlankPageSize, EditError, PdfEditor};

#[flutter_rust_bridge::frb(opaque)]
pub struct EditorSession {
    editor: Mutex<LopdfEditor>,
}

impl EditorSession {
    pub fn open(path: String) -> Result<Self, String> {
        let editor = LopdfEditor::open(Path::new(&path)).map_err(|e| e.to_string())?;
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
        self.with_editor(|editor| editor.extract_pages(&indices(pages))?.save(Path::new(&path)))
    }

    pub fn save(&self, path: String) -> Result<(), String> {
        self.with_editor(|editor| editor.save(Path::new(&path)))
    }

    fn with_editor<T>(
        &self,
        action: impl FnOnce(&mut LopdfEditor) -> Result<T, EditError>,
    ) -> Result<T, String> {
        let mut editor = self.editor.lock().map_err(|e| e.to_string())?;
        action(&mut editor).map_err(|e| e.to_string())
    }
}

pub fn merge_pdfs(paths: Vec<String>, output: String) -> Result<(), String> {
    if paths.len() < 2 {
        return Err("select at least two PDFs to merge".to_owned());
    }
    let inputs = paths
        .iter()
        .map(|path| LopdfEditor::open(Path::new(path)))
        .collect::<Result<Vec<_>, _>>()
        .map_err(|e| e.to_string())?;
    let documents: Vec<_> = inputs.iter().collect();
    LopdfEditor::merge(&documents)
        .and_then(|mut editor| editor.save(Path::new(&output)))
        .map_err(|e| e.to_string())
}

fn indices(pages: Vec<u32>) -> Vec<usize> {
    pages.into_iter().map(|page| page as usize).collect()
}
