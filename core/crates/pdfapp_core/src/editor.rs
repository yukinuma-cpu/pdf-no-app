//! Engine-independent page editing.

use std::path::Path;

use crate::storage::SaveError;

#[derive(Debug, thiserror::Error)]
pub enum EditError {
    #[error("encrypted PDFs cannot be edited")]
    Encrypted,
    #[error("digitally signed PDFs cannot be edited or rewritten")]
    DigitallySigned,
    #[error("invalid PDF: {0}")]
    InvalidPdf(String),
    #[error("page content exceeds the imposition memory limit")]
    ImpositionContentLimit,
    #[error("page index {index} is out of range for {page_count} pages")]
    PageOutOfRange { index: usize, page_count: usize },
    #[error("page index {0} occurs more than once")]
    DuplicatePage(usize),
    #[error("the new order must include every page")]
    InvalidOrder,
    #[error("rotation must be a multiple of 90 degrees")]
    InvalidRotation,
    #[error("the operation requires at least one page")]
    EmptyDocument,
    #[error("page width and height must be finite and positive")]
    InvalidSize,
    #[error("failed to read PDF: {0}")]
    Read(#[from] std::io::Error),
    #[error(transparent)]
    Save(#[from] SaveError),
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum BlankPageSize {
    /// Width and height in PDF points.
    Points { width: f32, height: f32 },
    /// Use the preceding page, or the following page for insertion at index zero.
    MatchAdjacent,
}

/// Page indices are zero-based and refer to the current order. A failed edit
/// leaves the page list and content unchanged.
pub trait PdfEditor {
    fn new_blank(width: f32, height: f32, page_count: usize) -> Result<Self, EditError>
    where
        Self: Sized;

    fn page_count(&self) -> usize;

    /// Add a signed clockwise rotation to each selected page.
    fn rotate_pages(&mut self, pages: &[usize], degrees: i32) -> Result<(), EditError>;

    /// Delete selected pages. Deleting the last page is an error.
    fn delete_pages(&mut self, pages: &[usize]) -> Result<(), EditError>;

    /// Map each new position to an existing page index, with every index used once.
    fn reorder_pages(&mut self, order: &[usize]) -> Result<(), EditError>;

    /// Insert before index, or append when index equals the page count.
    fn insert_blank_page(&mut self, index: usize, size: BlankPageSize) -> Result<(), EditError>;

    /// Create an independent PDF in the given selection order.
    fn extract_pages(&self, pages: &[usize]) -> Result<Self, EditError>
    where
        Self: Sized;

    /// Create an independent PDF by concatenating inputs in order.
    fn merge(documents: &[&Self]) -> Result<Self, EditError>
    where
        Self: Sized;

    /// Write a full PDF through storage. Callers serialize saves to the same path.
    fn save(&mut self, target: &Path) -> Result<(), EditError>;
}
