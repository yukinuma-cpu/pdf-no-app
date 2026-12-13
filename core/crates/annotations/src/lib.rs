//! Pure-Rust PDF annotation read/write and appearance stream core built on `lopdf`.
//!
//! All created and updated annotations receive an explicit `/AP /N` Form XObject
//! appearance stream so that Acrobat Reader, Apple Preview, Chrome (PDFium), and
//! pdf.js render consistent visuals.
//!
//! Safe file persistence reuses the atomic journal (`pdfapp_core::recovery`) and
//! strict post-save structural validation (`engine_lopdf::validate`) without
//! modifying existing annotations, AcroForm fields, outlines, or links.

mod appearance;
mod embedded_font;
pub mod encoding;
mod history;
mod model;
mod read;
mod signature;
mod write;

/// Shared CFF font support for PDF text appearances.
pub mod text_font {
    pub use super::embedded_font::{EmbeddedFont, InvisibleTextFont, RESOURCE_NAME};
}

use std::fs;
use std::io::{self, BufWriter, Write as _};
use std::path::{Path, PathBuf};
use std::sync::Arc;

use history::{normalize_max_id, Edit, History};
use lopdf::{Document, LoadOptions};
use pdfapp_core::recovery;
use sha2::{Digest as _, Sha256};

pub use encoding::{ASCII_FONT_NAME, JAPANESE_FONT_NAME};
pub use model::{
    Annotation, AnnotationError, AnnotationKind, LineEnding, PageGeometry, Point, QuadPoints, Rect,
    RgbColor, StampPreset, TextIcon,
};
pub use read::{collect_pages, list_annotations, list_page_annotations, safe_deref};
pub use write::{
    add_annotation, delete_annotation, delete_annotation_on_page, update_annotation,
    update_annotation_on_page,
};

/// Compute the SHA-256 digest of a byte slice.
fn sha256_bytes(bytes: &[u8]) -> [u8; 32] {
    let mut hasher = Sha256::new();
    hasher.update(bytes);
    hasher.finalize().into()
}

/// An editable PDF document focused on reading, adding, updating, deleting,
/// and safely saving PDF annotations.
pub struct AnnotationDocument {
    document: Document,
    workspace: PathBuf,
    source_sha256: Option<[u8; 32]>,
    source_path: Option<PathBuf>,
    text_font: Option<Arc<[u8]>>,
    history: History,
}

impl AnnotationDocument {
    /// Open a PDF file via the safe working-copy path (`pdfapp_core::recovery`).
    pub fn open(path: &Path) -> Result<Self, AnnotationError> {
        Self::open_in(path, &recovery::default_workspace())
    }

    /// Open a PDF file using an explicit safe-save journal workspace directory.
    pub fn open_in(path: &Path, workspace: &Path) -> Result<Self, AnnotationError> {
        let bytes = recovery::read_working_copy(workspace, path)?;
        let mut doc = Self::from_bytes(&bytes)?;
        doc.workspace = workspace.to_path_buf();
        doc.source_path = Some(fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf()));
        Ok(doc)
    }

    /// Load a PDF from memory bytes with strict parsing.
    ///
    /// Encrypted PDFs and digitally signed PDFs are rejected to match
    /// `engine_lopdf`'s safety guarantees.
    pub fn from_bytes(bytes: &[u8]) -> Result<Self, AnnotationError> {
        let options = LoadOptions {
            strict: true,
            ..LoadOptions::default()
        };
        let document =
            Document::load_mem_with_options(bytes, options).map_err(|err| match err {
                lopdf::Error::Decryption(_) => AnnotationError::Encrypted,
                other => AnnotationError::InvalidPdf(other.to_string()),
            })?;
        let mut doc = Self::from_document(document);
        doc.source_sha256 = Some(sha256_bytes(bytes));
        doc.ensure_writable()?;
        Ok(doc)
    }

    /// Wrap an already-loaded `lopdf::Document` directly.
    pub fn from_document(document: Document) -> Self {
        Self::from_document_in(document, &recovery::default_workspace())
    }

    /// Wrap an already-loaded `lopdf::Document` with an explicit journal workspace.
    pub fn from_document_in(mut document: Document, workspace: &Path) -> Self {
        normalize_max_id(&mut document);
        Self {
            document,
            workspace: workspace.to_path_buf(),
            source_sha256: None,
            source_path: None,
            text_font: None,
            history: History::default(),
        }
    }

    /// Verify that the document is neither encrypted nor digitally signed.
    fn ensure_writable(&self) -> Result<(), AnnotationError> {
        if self.document.was_encrypted() || self.document.trailer.has(b"Encrypt") {
            return Err(AnnotationError::Encrypted);
        }
        if read::has_digital_signature(&self.document) {
            return Err(AnnotationError::DigitallySigned);
        }
        Ok(())
    }

    /// Supply a CFF OpenType font for subsequent FreeText and Stamp appearances.
    /// Stamp creation and updates require this font.
    ///
    /// Unsupported characters display as a fullwidth question mark when available.
    /// The annotation contents retain the original text.
    pub fn set_text_font(&mut self, bytes: Arc<[u8]>) {
        self.text_font = Some(bytes);
    }

    pub fn document(&self) -> &Document {
        &self.document
    }

    /// Access the raw PDF for edits outside annotation history, clearing both stacks.
    pub fn document_mut(&mut self) -> &mut Document {
        self.history = History::default();
        &mut self.document
    }

    pub fn into_document(self) -> Document {
        self.document
    }

    pub fn page_count(&self) -> usize {
        read::collect_pages(&self.document).len()
    }

    /// Read effective crop boxes and clockwise rotations in document order.
    pub fn page_geometries(&self) -> Vec<Result<PageGeometry, AnnotationError>> {
        read::collect_pages(&self.document)
            .into_iter()
            .map(|page_id| read::page_geometry(&self.document, page_id))
            .collect()
    }

    /// List all annotations across every page in document order.
    ///
    /// Unsupported subtypes are returned as [`AnnotationKind::Unsupported`] with
    /// their subtype name and bounding rectangle. Malformed `/Annots` entries
    /// (non-arrays, missing references, circular references) are skipped safely.
    pub fn list(&self) -> Vec<Annotation> {
        list_annotations(&self.document)
    }

    /// List all annotations on a specific zero-based page.
    pub fn list_page(&self, page: usize) -> Result<Vec<Annotation>, AnnotationError> {
        list_page_annotations(&self.document, page)
    }

    /// Add an annotation with a generated `/AP /N` appearance stream.
    ///
    /// Returns the assigned `/NM` identifier.
    pub fn add(&mut self, annotation: &Annotation) -> Result<String, AnnotationError> {
        self.add_with_ink_simplification(annotation, false)
    }

    /// Add an annotation, optionally simplifying Ink centerlines before writing.
    pub fn add_with_ink_simplification(
        &mut self,
        annotation: &Annotation,
        simplify_ink: bool,
    ) -> Result<String, AnnotationError> {
        self.ensure_writable()?;
        let font = self.text_font.as_deref();
        let (id, change) = Edit::run(&mut self.document, |doc, edit| {
            write::add_annotation_impl(doc, edit, annotation, font, simplify_ink)
        })?;
        self.history.record(change);
        Ok(id)
    }

    /// Update an existing annotation identified by `annotation.id` (`/NM`) and
    /// regenerate its `/AP /N` appearance stream.
    ///
    /// Returns [`AnnotationError::AmbiguousId`] if multiple annotations share `/NM`.
    pub fn update(&mut self, annotation: &Annotation) -> Result<(), AnnotationError> {
        self.update_from(None, annotation)
    }

    /// Update an existing annotation located on `source_page` identified by
    /// `annotation.id` (`/NM`), moving it to `annotation.page` if different.
    pub fn update_on_page(
        &mut self,
        source_page: usize,
        annotation: &Annotation,
    ) -> Result<(), AnnotationError> {
        self.update_from(Some(source_page), annotation)
    }

    fn update_from(
        &mut self,
        source_page: Option<usize>,
        annotation: &Annotation,
    ) -> Result<(), AnnotationError> {
        self.ensure_writable()?;
        let font = self.text_font.as_deref();
        let ((), change) = Edit::run(&mut self.document, |doc, edit| {
            write::update_annotation_impl(doc, edit, source_page, annotation, font)
        })?;
        self.history.record(change);
        Ok(())
    }

    /// Delete an annotation identified by `/NM`, removing it from `/Annots` and
    /// cleaning up `/Popup` and `/IRT` references.
    ///
    /// Returns [`AnnotationError::AmbiguousId`] if multiple annotations share `/NM`.
    pub fn delete(&mut self, id: &str) -> Result<(), AnnotationError> {
        self.delete_from(None, id)
    }

    /// Delete an annotation on a specific zero-based `page` identified by `/NM`.
    pub fn delete_on_page(&mut self, page: usize, id: &str) -> Result<(), AnnotationError> {
        self.delete_from(Some(page), id)
    }

    fn delete_from(&mut self, page: Option<usize>, id: &str) -> Result<(), AnnotationError> {
        self.ensure_writable()?;
        let ((), change) = Edit::run(&mut self.document, |doc, edit| {
            write::delete_annotation_impl(doc, edit, page, id)
        })?;
        self.history.record(change);
        Ok(())
    }

    pub fn can_undo(&self) -> bool {
        self.history.can_undo()
    }

    pub fn can_redo(&self) -> bool {
        self.history.can_redo()
    }

    /// Reverse the most recent edit, returning false if the history is empty.
    pub fn undo(&mut self) -> Result<bool, AnnotationError> {
        self.ensure_writable()?;
        Ok(self.history.undo(&mut self.document))
    }

    /// Reapply the most recently undone edit, returning false if none remain.
    pub fn redo(&mut self) -> Result<bool, AnnotationError> {
        self.ensure_writable()?;
        Ok(self.history.redo(&mut self.document))
    }

    /// Save atomically through `pdfapp_core::recovery::save` and verify the
    /// output with `engine_lopdf::validate` (same safe-save path as `LopdfEditor`).
    ///
    /// If the document was loaded with a known SHA-256 digest and the target
    /// file was modified externally since opening, returns [`AnnotationError::Conflict`]
    /// without overwriting.
    pub fn save(&mut self, target: &Path) -> Result<(), AnnotationError> {
        self.save_with_bytes(target, None)
    }

    /// Atomically save bytes already serialized and structurally validated by the caller.
    pub fn save_verified_bytes(
        &mut self,
        target: &Path,
        bytes: &[u8],
    ) -> Result<(), AnnotationError> {
        self.save_with_bytes(target, Some(bytes))
    }

    fn save_with_bytes(
        &mut self,
        target: &Path,
        bytes: Option<&[u8]>,
    ) -> Result<(), AnnotationError> {
        self.ensure_writable()?;
        if let Some(expected_hash) = self.source_sha256 {
            check_save_conflict(target, self.source_path.as_deref(), expected_hash)?;
        }

        let expected_pages = self.page_count();
        let expected_hash = self.source_sha256;
        let source_path = self.source_path.clone();
        let mut conflict_detected = false;
        let mut new_hash: Option<[u8; 32]> = None;

        let save_result = recovery::save(
            &self.workspace,
            target,
            |file| {
                if let Some(bytes) = bytes {
                    return file.write_all(bytes);
                }
                let mut writer = BufWriter::new(file);
                self.document.save_to(&mut writer)?;
                writer.flush()
            },
            |staged_path| {
                if bytes.is_none() {
                    let saved_pages =
                        engine_lopdf::validate(staged_path).map_err(|err| err.to_string())?;
                    if saved_pages != expected_pages {
                        return Err(format!(
                            "page count changed while saving: expected {expected_pages}, got {saved_pages}"
                        ));
                    }
                }
                if let Some(hash) = expected_hash {
                    if let Err(err) = check_save_conflict(target, source_path.as_deref(), hash) {
                        conflict_detected = true;
                        return Err(err.to_string());
                    }
                }
                let staged_bytes = fs::read(staged_path).map_err(|err| err.to_string())?;
                if bytes.is_some_and(|bytes| bytes != staged_bytes) {
                    return Err("staged bytes differ from the validated PDF".to_owned());
                }
                new_hash = Some(sha256_bytes(&staged_bytes));
                Ok(())
            },
        );
        if conflict_detected {
            return Err(AnnotationError::Conflict);
        }
        save_result?;
        if let Some(hash) = new_hash {
            self.source_sha256 = Some(hash);
        }
        self.source_path = Some(fs::canonicalize(target).unwrap_or_else(|_| target.to_path_buf()));
        Ok(())
    }

    /// Serialize the current PDF into an in-memory byte vector.
    pub fn save_to_bytes(&mut self) -> Result<Vec<u8>, AnnotationError> {
        self.ensure_writable()?;
        let mut bytes = Vec::new();
        self.document.save_to(&mut bytes)?;
        Ok(bytes)
    }
}

fn check_save_conflict(
    target: &Path,
    source_path: Option<&Path>,
    expected_hash: [u8; 32],
) -> Result<(), AnnotationError> {
    match fs::read(target) {
        Ok(disk_bytes) => {
            if sha256_bytes(&disk_bytes) != expected_hash {
                return Err(AnnotationError::Conflict);
            }
            Ok(())
        }
        Err(err) if err.kind() == io::ErrorKind::NotFound => {
            // If we opened this exact file path and it disappeared externally, treat as conflict.
            if source_path.is_some_and(|src| src == target) {
                return Err(AnnotationError::Conflict);
            }
            Ok(())
        }
        Err(err) => Err(AnnotationError::Io(err)),
    }
}
