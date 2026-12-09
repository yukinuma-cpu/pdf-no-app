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
pub mod encoding;
mod model;
mod read;
mod write;

use std::io::{BufWriter, Write as _};
use std::path::{Path, PathBuf};

use lopdf::{Document, LoadOptions};
use pdfapp_core::recovery;

pub use encoding::{ASCII_FONT_NAME, JAPANESE_FONT_NAME};
pub use model::{
    Annotation, AnnotationError, AnnotationKind, LineEnding, Point, QuadPoints, Rect, RgbColor,
    TextIcon,
};
pub use read::{list_annotations, list_page_annotations};
pub use write::{add_annotation, delete_annotation, update_annotation};

/// An editable PDF document focused on reading, adding, updating, deleting,
/// and safely saving PDF annotations.
pub struct AnnotationDocument {
    document: Document,
    workspace: PathBuf,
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
        Ok(doc)
    }

    /// Load a PDF from memory bytes with strict parsing.
    ///
    /// Encrypted PDFs and digitally signed PDFs (`/Type /Sig` with `/ByteRange`)
    /// are rejected to match `engine_lopdf`'s safety guarantees.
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
        if document.was_encrypted() || document.trailer.has(b"Encrypt") {
            return Err(AnnotationError::Encrypted);
        }
        if read::has_digital_signature(&document) {
            return Err(AnnotationError::DigitallySigned);
        }
        Ok(Self {
            document,
            workspace: recovery::default_workspace(),
        })
    }

    /// Wrap an already-loaded `lopdf::Document` directly.
    pub fn from_document(document: Document) -> Self {
        Self {
            document,
            workspace: recovery::default_workspace(),
        }
    }

    /// Wrap an already-loaded `lopdf::Document` with an explicit journal workspace.
    pub fn from_document_in(document: Document, workspace: &Path) -> Self {
        Self {
            document,
            workspace: workspace.to_path_buf(),
        }
    }

    pub fn document(&self) -> &Document {
        &self.document
    }

    pub fn document_mut(&mut self) -> &mut Document {
        &mut self.document
    }

    pub fn into_document(self) -> Document {
        self.document
    }

    pub fn page_count(&self) -> usize {
        read::collect_pages(&self.document).len()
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
        add_annotation(&mut self.document, annotation)
    }

    /// Update an existing annotation identified by `annotation.id` (`/NM`) and
    /// regenerate its `/AP /N` appearance stream.
    pub fn update(&mut self, annotation: &Annotation) -> Result<(), AnnotationError> {
        update_annotation(&mut self.document, annotation)
    }

    /// Delete an annotation identified by `/NM`, removing it from `/Annots` and
    /// cleaning up `/Popup` and `/IRT` references.
    pub fn delete(&mut self, id: &str) -> Result<(), AnnotationError> {
        delete_annotation(&mut self.document, id)
    }

    /// Save atomically through `pdfapp_core::recovery::save` and verify the
    /// output with `engine_lopdf::validate` (same safe-save path as `LopdfEditor`).
    pub fn save(&mut self, target: &Path) -> Result<(), AnnotationError> {
        let expected_pages = self.page_count();
        recovery::save(
            &self.workspace,
            target,
            |file| {
                let mut writer = BufWriter::new(file);
                self.document.save_to(&mut writer)?;
                writer.flush()
            },
            |path| {
                let saved_pages = engine_lopdf::validate(path).map_err(|err| err.to_string())?;
                if saved_pages != expected_pages {
                    return Err(format!(
                        "page count changed while saving: expected {expected_pages}, got {saved_pages}"
                    ));
                }
                Ok(())
            },
        )?;
        Ok(())
    }

    /// Serialize the current PDF into an in-memory byte vector.
    pub fn save_to_bytes(&mut self) -> Result<Vec<u8>, AnnotationError> {
        let mut bytes = Vec::new();
        self.document.save_to(&mut bytes)?;
        Ok(bytes)
    }
}
