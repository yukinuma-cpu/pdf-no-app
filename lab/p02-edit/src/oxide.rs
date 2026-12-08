use std::cell::RefCell;

use pdf_oxide::document::PdfDocument;
use pdf_oxide::editor::{
    DocumentEditor, EditableDocument, EncryptionAlgorithm, EncryptionConfig, SaveOptions,
};

use crate::{PageEditor, Result, check_rect, check_rotation, select};

pub struct OxideEditor {
    inner: RefCell<DocumentEditor>,
    merged_pages: usize,
}

impl OxideEditor {
    fn ensure_source_page(&self, page: usize) -> Result<()> {
        let count = self.page_count();
        if page >= count {
            return Err("page index out of range".into());
        }
        if page >= count - self.merged_pages {
            return Err(unsupported(
                "DocumentEditor page edits do not address imported pages",
            ));
        }
        Ok(())
    }
}

fn unsupported(message: &str) -> Box<dyn std::error::Error> {
    std::io::Error::new(std::io::ErrorKind::Unsupported, message).into()
}

impl PageEditor for OxideEditor {
    fn load(bytes: &[u8], password: Option<&str>) -> Result<Self> {
        let document = PdfDocument::from_bytes(bytes.to_vec())?;
        if document.is_encrypted()
            && !document.authenticate(password.unwrap_or_default().as_bytes())?
        {
            return Err("incorrect PDF password".into());
        }
        let editor = DocumentEditor::from_document(document)?;
        Ok(Self {
            inner: RefCell::new(editor),
            merged_pages: 0,
        })
    }

    fn page_count(&self) -> usize {
        self.inner.borrow().current_page_count()
    }

    fn delete_pages(&mut self, pages: &[usize]) -> Result<()> {
        let mut pages = select(&(0..self.page_count()).collect::<Vec<_>>(), pages)?;
        if pages.len() == self.page_count() {
            return Err("at least one page is required".into());
        }
        for &page in &pages {
            self.ensure_source_page(page)?;
        }
        pages.sort_unstable();
        for page in pages.into_iter().rev() {
            self.inner.get_mut().remove_page(page)?;
        }
        Ok(())
    }

    fn rotate(&mut self, page: usize, deg: i32) -> Result<()> {
        check_rotation(deg)?;
        self.ensure_source_page(page)?;
        self.inner
            .get_mut()
            .rotate_page_by(page, deg.rem_euclid(360))?;
        Ok(())
    }

    fn reorder(&mut self, new_order: &[usize]) -> Result<()> {
        if self.merged_pages != 0 {
            return Err(unsupported(
                "DocumentEditor::select_pages does not support documents with imported pages",
            ));
        }
        let order: Vec<_> = (0..self.page_count()).collect();
        if order.len() != new_order.len() {
            return Err("reorder requires a complete permutation".into());
        }
        select(&order, new_order)?;
        self.inner.get_mut().select_pages(new_order)?;
        Ok(())
    }

    fn extract(&self, pages: &[usize]) -> Result<Vec<u8>> {
        if self.merged_pages != 0 {
            return Err(unsupported(
                "DocumentEditor extraction after merge cannot preserve requested order",
            ));
        }
        select(&(0..self.page_count()).collect::<Vec<_>>(), pages)?;
        if pages.is_empty() {
            return Err("at least one page is required".into());
        }
        Ok(self.inner.try_borrow_mut()?.extract_pages_to_bytes(pages)?)
    }

    fn insert_blank(&mut self, _at: usize, _w: f32, _h: f32) -> Result<()> {
        Err(unsupported(
            "DocumentEditor has no blank-page insertion API",
        ))
    }

    fn set_crop_box(&mut self, page: usize, rect: [f32; 4]) -> Result<()> {
        check_rect(rect)?;
        self.ensure_source_page(page)?;
        self.inner.get_mut().set_page_crop_box(page, rect)?;
        Ok(())
    }

    fn merge_from(&mut self, other_bytes: &[u8]) -> Result<()> {
        let before = self.page_count();
        let result = self.inner.get_mut().merge_from_bytes(other_bytes);
        self.merged_pages += self.page_count() - before;
        result?;
        Ok(())
    }

    fn save(&mut self) -> Result<Vec<u8>> {
        Ok(self.inner.get_mut().save_to_bytes()?)
    }

    fn save_incremental(&mut self) -> Result<Option<Vec<u8>>> {
        Err(unsupported(
            "save_to_bytes_with_options rejects incremental output (path API only)",
        ))
    }

    fn save_encrypted_aes256(&mut self, user_pw: &str, owner_pw: &str) -> Result<Option<Vec<u8>>> {
        let config =
            EncryptionConfig::new(user_pw, owner_pw).with_algorithm(EncryptionAlgorithm::Aes256);
        Ok(Some(self.inner.get_mut().save_to_bytes_with_options(
            SaveOptions::with_encryption(config),
        )?))
    }
}
