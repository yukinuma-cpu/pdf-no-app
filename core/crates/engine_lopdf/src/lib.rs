//! lopdf implementation of the page editing boundary.

mod page_tree;

use std::collections::HashMap;
use std::fs;
use std::path::Path;

use lopdf::{dictionary, Dictionary, Document, LoadOptions, Object, ObjectId};
use pdfapp_core::editor::{BlankPageSize, EditError, PdfEditor};
use pdfapp_core::storage;

use page_tree::{PageTree, INHERITED};

/// An editable PDF loaded into memory.
///
/// Deletion, extraction and merge rebuild a page-only document. They preserve
/// page content and its resources and discard annotations and catalog metadata.
pub struct LopdfEditor {
    document: Document,
    root: ObjectId,
    pages: Vec<ObjectId>,
}

impl LopdfEditor {
    pub fn open(path: &Path) -> Result<Self, EditError> {
        Self::from_bytes(&fs::read(path)?)
    }

    pub fn from_bytes(bytes: &[u8]) -> Result<Self, EditError> {
        let mut document = load(bytes)?;
        let tree = PageTree::read(&document)?;
        let root = tree.root;
        let mut pages = Vec::with_capacity(tree.pages.len());
        for (id, inherited) in tree.pages {
            let page = document.get_dictionary_mut(id).map_err(invalid)?;
            for (key, value) in INHERITED.into_iter().zip(inherited) {
                if let Some(value) = value {
                    page.set(key, value);
                } else {
                    page.remove(key);
                }
            }
            page.set("Parent", root);
            pages.push(id);
        }
        // Old intermediate nodes are no longer part of the page tree.
        for id in tree.branches {
            if id != root {
                document.objects.remove(&id);
            }
        }
        let root_dict = document.get_dictionary_mut(root).map_err(invalid)?;
        for key in INHERITED {
            root_dict.remove(key);
        }
        set_kids(root_dict, &pages);
        Ok(Self {
            document,
            root,
            pages,
        })
    }

    fn selected(&self, indices: &[usize]) -> Result<Vec<ObjectId>, EditError> {
        let mut seen = vec![false; self.pages.len()];
        indices
            .iter()
            .map(|&index| {
                let id = *self.pages.get(index).ok_or(EditError::PageOutOfRange {
                    index,
                    page_count: self.pages.len(),
                })?;
                if std::mem::replace(&mut seen[index], true) {
                    return Err(EditError::DuplicatePage(index));
                }
                Ok(id)
            })
            .collect()
    }

    fn set_pages(&mut self, pages: Vec<ObjectId>) -> Result<(), EditError> {
        set_kids(
            self.document
                .get_dictionary_mut(self.root)
                .map_err(invalid)?,
            &pages,
        );
        self.pages = pages;
        Ok(())
    }

    fn copy_pages<'a>(
        sources: impl IntoIterator<Item = (&'a Self, Vec<ObjectId>)>,
    ) -> Result<Self, EditError> {
        let mut document = Document::with_version("1.5");
        let root = document.add_object(dictionary! { "Type" => "Pages" });
        let catalog = document.add_object(dictionary! { "Type" => "Catalog", "Pages" => root });
        document.trailer.set("Root", catalog);
        let mut output = Self {
            document,
            root,
            pages: Vec::new(),
        };
        let mut pages = Vec::new();
        for (source, selection) in sources {
            output.include_pages(source, selection, &mut pages)?;
        }
        if pages.is_empty() {
            return Err(EditError::EmptyDocument);
        }
        output.set_pages(pages)?;
        Ok(output)
    }

    fn include_pages(
        &mut self,
        source: &Self,
        selection: Vec<ObjectId>,
        pages: &mut Vec<ObjectId>,
    ) -> Result<(), EditError> {
        let version = source
            .document
            .catalog()
            .map_err(invalid)?
            .get_deref(b"Version", &source.document)
            .and_then(Object::as_name)
            .ok()
            .filter(|name| matches!(name, [b'1' | b'2', b'.', b'0'..=b'9']))
            .and_then(|name| std::str::from_utf8(name).ok())
            .unwrap_or(source.document.version.as_str())
            .max(source.document.version.as_str());
        if self.document.version.as_str() < version {
            self.document.version = version.to_owned();
        }

        // Each input gets its own ID map. Keep resources in their page dictionaries,
        // and copy shared indirect objects only once per input.
        let mut ids = HashMap::new();
        let mut pending = Vec::new();
        for id in selection {
            let mut page = source.document.get_dictionary(id).map_err(invalid)?.clone();
            for key in [
                b"Parent".as_slice(),
                b"Annots",
                b"StructParents",
                b"B",
                b"AA",
            ] {
                page.remove(key);
            }
            let mut object = Object::Dictionary(page);
            self.remap_references(&mut object, &mut ids, &mut pending)?;
            object
                .as_dict_mut()
                .map_err(invalid)?
                .set("Parent", self.root);
            pages.push(add_object(&mut self.document, object)?);
        }
        while let Some((old, new)) = pending.pop() {
            let mut object = source
                .document
                .objects
                .get(&old)
                .ok_or_else(|| invalid(format!("missing object {old:?}")))?
                .clone();
            if matches!(object.type_name(), Ok(b"Page" | b"Pages" | b"Catalog")) {
                return Err(invalid(
                    "page resource refers to the source page tree or catalog",
                ));
            }
            self.remap_references(&mut object, &mut ids, &mut pending)?;
            self.document.objects.insert(new, object);
        }
        Ok(())
    }

    fn remap_references(
        &mut self,
        object: &mut Object,
        ids: &mut HashMap<ObjectId, ObjectId>,
        pending: &mut Vec<(ObjectId, ObjectId)>,
    ) -> Result<(), EditError> {
        let mut stack = vec![object];
        while let Some(object) = stack.pop() {
            match object {
                Object::Reference(id) => {
                    let new = match ids.entry(*id) {
                        std::collections::hash_map::Entry::Occupied(entry) => *entry.get(),
                        std::collections::hash_map::Entry::Vacant(entry) => {
                            let new = add_object(&mut self.document, Object::Null)?;
                            pending.push((*id, new));
                            *entry.insert(new)
                        }
                    };
                    *id = new;
                }
                Object::Array(items) => stack.extend(items),
                Object::Dictionary(dict) => stack.extend(dict.iter_mut().map(|(_, value)| value)),
                Object::Stream(stream) => {
                    stack.extend(stream.dict.iter_mut().map(|(_, value)| value))
                }
                _ => {}
            }
        }
        Ok(())
    }
}

impl PdfEditor for LopdfEditor {
    fn page_count(&self) -> usize {
        self.pages.len()
    }

    fn rotate_pages(&mut self, pages: &[usize], degrees: i32) -> Result<(), EditError> {
        if degrees % 90 != 0 {
            return Err(EditError::InvalidRotation);
        }
        let degrees = i64::from(degrees).rem_euclid(360);
        let updates = self
            .selected(pages)?
            .into_iter()
            .map(|id| {
                let page = self.document.get_dictionary(id).map_err(invalid)?;
                let rotation = page_tree::rotation(&self.document, page)?;
                Ok((id, (rotation + degrees) % 360))
            })
            .collect::<Result<Vec<_>, EditError>>()?;
        for (id, rotation) in updates {
            self.document
                .get_dictionary_mut(id)
                .map_err(invalid)?
                .set("Rotate", rotation);
        }
        Ok(())
    }

    fn delete_pages(&mut self, pages: &[usize]) -> Result<(), EditError> {
        if pages.is_empty() {
            return Ok(());
        }
        let removed: std::collections::HashSet<_> = self.selected(pages)?.into_iter().collect();
        let retained = self
            .pages
            .iter()
            .copied()
            .filter(|id| !removed.contains(id))
            .collect();
        *self = Self::copy_pages([(self as &Self, retained)])?;
        Ok(())
    }

    fn reorder_pages(&mut self, order: &[usize]) -> Result<(), EditError> {
        if order.len() != self.pages.len() {
            return Err(EditError::InvalidOrder);
        }
        self.set_pages(self.selected(order)?)
    }

    fn insert_blank_page(&mut self, index: usize, size: BlankPageSize) -> Result<(), EditError> {
        if index > self.pages.len() {
            return Err(EditError::PageOutOfRange {
                index,
                page_count: self.pages.len(),
            });
        }
        let mut page = dictionary! {
            "Type" => "Page",
            "Parent" => self.root,
            "Resources" => Dictionary::new(),
        };
        match size {
            BlankPageSize::Points { width, height } => {
                if !width.is_finite() || !height.is_finite() || width <= 0.0 || height <= 0.0 {
                    return Err(EditError::InvalidSize);
                }
                page.set(
                    "MediaBox",
                    vec![0.into(), 0.into(), width.into(), height.into()],
                );
            }
            BlankPageSize::MatchAdjacent => {
                let adjacent = self
                    .document
                    .get_dictionary(self.pages[index.saturating_sub(1)])
                    .map_err(invalid)?;
                for key in [b"MediaBox".as_slice(), b"CropBox", b"Rotate", b"UserUnit"] {
                    if let Ok(value) = adjacent.get(key) {
                        page.set(key.to_vec(), value.clone());
                    }
                }
            }
        }
        let id = add_object(&mut self.document, page.into())?;
        self.pages.insert(index, id);
        set_kids(
            self.document
                .get_dictionary_mut(self.root)
                .map_err(invalid)?,
            &self.pages,
        );
        Ok(())
    }

    fn extract_pages(&self, pages: &[usize]) -> Result<Self, EditError> {
        Self::copy_pages([(self, self.selected(pages)?)])
    }

    fn merge(documents: &[&Self]) -> Result<Self, EditError> {
        Self::copy_pages(
            documents
                .iter()
                .map(|&source| (source, source.pages.clone())),
        )
    }

    fn save(&mut self, target: &Path) -> Result<(), EditError> {
        let count = self.pages.len();
        storage::atomic_save(
            target,
            |file| self.document.save_to(file),
            |path| {
                let check = || -> Result<(), EditError> {
                    let document = load(&fs::read(path)?)?;
                    if PageTree::read(&document)?.pages.len() != count {
                        return Err(invalid("page count changed while saving"));
                    }
                    Ok(())
                };
                check().map_err(|err| err.to_string())
            },
        )?;
        Ok(())
    }
}

fn load(bytes: &[u8]) -> Result<Document, EditError> {
    let options = LoadOptions {
        strict: true,
        ..LoadOptions::default()
    };
    let document = Document::load_mem_with_options(bytes, options).map_err(|err| match err {
        lopdf::Error::Decryption(_) => EditError::Encrypted,
        _ => invalid(err),
    })?;
    if document.was_encrypted() || document.trailer.has(b"Encrypt") {
        return Err(EditError::Encrypted);
    }
    if document.xref_recovery.is_some() {
        return Err(invalid("cross-reference table required repair"));
    }
    Ok(document)
}

fn invalid(reason: impl std::fmt::Display) -> EditError {
    EditError::InvalidPdf(reason.to_string())
}

fn set_kids(root: &mut Dictionary, pages: &[ObjectId]) {
    root.set("Count", pages.len() as i64);
    root.set(
        "Kids",
        pages
            .iter()
            .copied()
            .map(Object::Reference)
            .collect::<Vec<_>>(),
    );
}

fn add_object(document: &mut Document, object: Object) -> Result<ObjectId, EditError> {
    // Reserve space for the xref stream and its Size entry.
    if document.max_id >= u32::MAX - 2 {
        return Err(invalid("PDF object number limit reached"));
    }
    Ok(document.add_object(object))
}
