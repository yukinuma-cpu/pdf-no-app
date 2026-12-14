//! lopdf implementation of the page editing boundary.

mod navigation;
mod page_extensions;
mod page_labels;
mod page_removal;
mod page_tree;
pub mod password_protection;
mod validation;

use std::collections::HashMap;
use std::fs;
use std::io::Read;
use std::path::{Path, PathBuf};

use lopdf::{dictionary, Dictionary, Document, LoadOptions, Object, ObjectId};
use pdfapp_core::editor::{BlankPageSize, EditError, PdfEditor};
use pdfapp_core::recovery;

use page_tree::{PageTree, INHERITED};

// Direction is optional during rendering, so keep its extra mobile memory use small.
const READING_DIRECTION_MAX_INPUT: u64 = 8 * 1024 * 1024;
const READING_DIRECTION_MAX_STREAM: usize = 256 * 1024;

/// Returns the explicit right-to-left reading preference, if present.
pub fn pdf_reading_direction(path: &Path) -> Option<&'static str> {
    let file = fs::File::open(path).ok()?;
    let metadata = file.metadata().ok()?;
    if !metadata.is_file() || metadata.len() > READING_DIRECTION_MAX_INPUT {
        return None;
    }
    let mut bytes = Vec::new();
    file.take(READING_DIRECTION_MAX_INPUT + 1)
        .read_to_end(&mut bytes)
        .ok()?;
    if bytes.len() as u64 > READING_DIRECTION_MAX_INPUT {
        return None;
    }
    let document = load_with_options(
        &bytes,
        LoadOptions {
            strict: true,
            max_decompressed_size: Some(READING_DIRECTION_MAX_STREAM),
            ..LoadOptions::default()
        },
    )
    .ok()?;
    let preferences = document
        .catalog()
        .ok()?
        .get_deref(b"ViewerPreferences", &document)
        .ok()?
        .as_dict()
        .ok()?;
    match preferences
        .get_deref(b"Direction", &document)
        .ok()?
        .as_name()
        .ok()?
    {
        b"R2L" => Some("r2l"),
        _ => None,
    }
}

/// An editable PDF loaded into memory.
///
/// In-place page edits preserve the surrounding document and adjust PageLabels.
/// Extraction and merge copy page content, resources, Link annotations, named
/// destinations, and outlines for the included pages into a new document.
pub struct LopdfEditor {
    document: Document,
    root: ObjectId,
    pages: Vec<ObjectId>,
    workspace: PathBuf,
}

impl LopdfEditor {
    pub fn open(path: &Path) -> Result<Self, EditError> {
        Self::open_in(path, &recovery::default_workspace())
    }

    pub fn open_in(path: &Path, workspace: &Path) -> Result<Self, EditError> {
        let bytes = recovery::read_working_copy(workspace, path)?;
        let mut editor = Self::from_bytes(&bytes)?;
        editor.workspace = workspace.to_path_buf();
        Ok(editor)
    }

    pub fn new_blank_in(
        width: f32,
        height: f32,
        page_count: usize,
        workspace: &Path,
    ) -> Result<Self, EditError> {
        let mut editor = Self::new_blank(width, height, page_count)?;
        editor.workspace = workspace.to_path_buf();
        Ok(editor)
    }

    pub fn from_bytes(bytes: &[u8]) -> Result<Self, EditError> {
        Self::from_document_in(load(bytes)?, &recovery::default_workspace())
    }

    /// Construct an editor from an in-memory PDF document, validating its
    /// signature status, page tree, and indirect references.
    pub fn from_document_in(mut document: Document, workspace: &Path) -> Result<Self, EditError> {
        if validation::digitally_signed(&document) {
            return Err(EditError::DigitallySigned);
        }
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
        let root_dict = document.get_dictionary_mut(root).map_err(invalid)?;
        for key in INHERITED {
            root_dict.remove(key);
        }
        set_kids(root_dict, &pages);
        Ok(Self {
            document,
            root,
            pages,
            workspace: workspace.to_path_buf(),
        })
    }

    /// Return the workspace directory used for atomic saves and recovery.
    pub fn workspace(&self) -> &Path {
        &self.workspace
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

    /// Resolve and validate zero-based page indices into their page object IDs.
    pub fn select_page_ids(&self, pages: &[usize]) -> Result<Vec<ObjectId>, EditError> {
        self.selected(pages)
    }

    /// Borrow the underlying PDF document for read-only inspection.
    pub fn document(&self) -> &Document {
        &self.document
    }

    /// Atomically allocate new objects and apply object updates to the document.
    ///
    /// Existing objects should not be mutated in place inside `action`; instead
    /// return updated `(ObjectId, Object)` entries so that an error leaves the
    /// document unchanged.
    pub fn try_update_document<T>(
        &mut self,
        action: impl FnOnce(&mut Document) -> Result<(T, Vec<(ObjectId, Object)>), EditError>,
    ) -> Result<T, EditError> {
        let (value, updates) = self.allocate(action)?;
        self.document.objects.extend(updates);
        Ok(value)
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
        workspace: Option<PathBuf>,
    ) -> Result<Self, EditError> {
        let mut output = Self::empty();
        if let Some(workspace) = workspace {
            output.workspace = workspace;
        }
        let mut pages = Vec::new();
        let mut navigation = navigation::NavigationBuilder::new();
        for (source, selection) in sources {
            output.include_pages(source, selection, &mut pages, &mut navigation)?;
        }
        if pages.is_empty() {
            return Err(EditError::EmptyDocument);
        }
        output.set_pages(pages)?;
        navigation.finish(&mut output.document)?;
        Ok(output)
    }

    fn empty() -> Self {
        let mut document = Document::with_version("1.5");
        let root = document.add_object(dictionary! { "Type" => "Pages" });
        let catalog = document.add_object(dictionary! { "Type" => "Catalog", "Pages" => root });
        document.trailer.set("Root", catalog);
        Self {
            document,
            root,
            pages: Vec::new(),
            workspace: recovery::default_workspace(),
        }
    }

    fn include_pages(
        &mut self,
        source: &Self,
        selection: Vec<ObjectId>,
        pages: &mut Vec<ObjectId>,
        navigation: &mut navigation::NavigationBuilder,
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

        // Pre-allocate destination page IDs so links, named destinations, and
        // outlines within this input can be remapped to their new targets.
        let mut page_map = HashMap::with_capacity(selection.len());
        let mut selected_pages = Vec::with_capacity(selection.len());
        for old_id in selection {
            let new_id = add_object(&mut self.document, Object::Null)?;
            page_map.insert(old_id, new_id);
            selected_pages.push((old_id, new_id));
            pages.push(new_id);
        }

        // Each input gets its own ID map. Keep resources in their page dictionaries,
        // and copy shared indirect objects only once per input.
        let mut ids = HashMap::new();
        let mut pending = Vec::new();
        for &(old_id, new_id) in &selected_pages {
            let mut page = source
                .document
                .get_dictionary(old_id)
                .map_err(invalid)?
                .clone();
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
            remap_references(&mut self.document, &mut object, &mut ids, &mut pending)?;
            object
                .as_dict_mut()
                .map_err(invalid)?
                .set("Parent", self.root);
            self.document.objects.insert(new_id, object);
        }
        navigation.include_source(
            &mut self.document,
            &source.document,
            &selected_pages,
            &page_map,
            &mut ids,
            &mut pending,
        )?;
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
            remap_references(&mut self.document, &mut object, &mut ids, &mut pending)?;
            self.document.objects.insert(new, object);
        }
        Ok(())
    }
}

pub(crate) fn remap_references(
    document: &mut Document,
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
                        let new = add_object(document, Object::Null)?;
                        pending.push((*id, new));
                        *entry.insert(new)
                    }
                };
                *id = new;
            }
            Object::Array(items) => stack.extend(items),
            Object::Dictionary(dict) => stack.extend(dict.iter_mut().map(|(_, value)| value)),
            Object::Stream(stream) => stack.extend(stream.dict.iter_mut().map(|(_, value)| value)),
            _ => {}
        }
    }
    Ok(())
}

impl PdfEditor for LopdfEditor {
    fn new_blank(width: f32, height: f32, page_count: usize) -> Result<Self, EditError> {
        if page_count == 0 {
            return Err(EditError::EmptyDocument);
        }
        if page_count > u32::MAX as usize - 4 {
            return Err(invalid("PDF object number limit reached"));
        }
        let mut editor = Self::empty();
        let mut pages = Vec::new();
        for _ in 0..page_count {
            pages.push(add_object(
                &mut editor.document,
                blank_page(editor.root, width, height)?.into(),
            )?);
        }
        editor.set_pages(pages)?;
        Ok(editor)
    }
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
        page_labels::adjust_for_rotate(&mut self.document, self.pages.len());
        Ok(())
    }

    fn delete_pages(&mut self, pages: &[usize]) -> Result<(), EditError> {
        if pages.is_empty() {
            return Ok(());
        }
        let removed: std::collections::HashSet<_> = self.selected(pages)?.into_iter().collect();
        let old_len = self.pages.len();
        let kept_indices: Vec<usize> = self
            .pages
            .iter()
            .enumerate()
            .filter_map(|(idx, id)| (!removed.contains(id)).then_some(idx))
            .collect();
        let retained: Vec<ObjectId> = kept_indices.iter().map(|&idx| self.pages[idx]).collect();
        if retained.is_empty() {
            return Err(EditError::EmptyDocument);
        }
        page_labels::adjust_for_delete(&mut self.document, old_len, &kept_indices);
        page_removal::remove_page_references(&mut self.document, &self.pages, &removed);
        self.set_pages(retained)?;
        Ok(())
    }

    fn reorder_pages(&mut self, order: &[usize]) -> Result<(), EditError> {
        if order.len() != self.pages.len() {
            return Err(EditError::InvalidOrder);
        }
        let reordered = self.selected(order)?;
        let old_len = self.pages.len();
        self.set_pages(reordered)?;
        page_labels::adjust_for_reorder(&mut self.document, old_len, order);
        Ok(())
    }

    fn insert_blank_page(&mut self, index: usize, size: BlankPageSize) -> Result<(), EditError> {
        if index > self.pages.len() {
            return Err(EditError::PageOutOfRange {
                index,
                page_count: self.pages.len(),
            });
        }
        let old_len = self.pages.len();
        let mut page = dictionary! {
            "Type" => "Page",
            "Parent" => self.root,
            "Resources" => Dictionary::new(),
        };
        match size {
            BlankPageSize::Points { width, height } => {
                page = blank_page(self.root, width, height)?;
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
        page_labels::adjust_for_insert(&mut self.document, old_len, index);
        Ok(())
    }

    fn extract_pages(&self, pages: &[usize]) -> Result<Self, EditError> {
        Self::copy_pages(
            [(self, self.selected(pages)?)],
            Some(self.workspace.clone()),
        )
    }

    fn merge(documents: &[&Self]) -> Result<Self, EditError> {
        Self::copy_pages(
            documents
                .iter()
                .map(|&source| (source, source.pages.clone())),
            documents.first().map(|source| source.workspace.clone()),
        )
    }

    fn save(&mut self, target: &Path) -> Result<(), EditError> {
        let count = self.pages.len();
        recovery::save(
            &self.workspace,
            target,
            |file| self.document.save_to(file),
            |path| verify_page_count(path, count),
        )?;
        Ok(())
    }
}

fn verify_page_count(path: &Path, count: usize) -> Result<(), String> {
    let saved_count = validate(path).map_err(|err| err.to_string())?;
    if saved_count != count {
        return Err("page count changed while saving".to_owned());
    }
    Ok(())
}

/// Strictly reparse a PDF and validate its page tree and internal references.
pub fn validate(path: &Path) -> Result<usize, EditError> {
    validate_bytes(&fs::read(path)?)
}

/// Apply the same strict checks to a PDF before it is published.
pub fn validate_bytes(bytes: &[u8]) -> Result<usize, EditError> {
    validation::validate(&load(bytes)?)
}

/// Detect signature dictionaries without opening the PDF for editing.
pub fn has_digital_signature(path: &Path) -> Result<bool, EditError> {
    Ok(validation::digitally_signed(&load(&fs::read(path)?)?))
}

fn blank_page(root: ObjectId, width: f32, height: f32) -> Result<Dictionary, EditError> {
    if !width.is_finite() || !height.is_finite() || width <= 0.0 || height <= 0.0 {
        return Err(EditError::InvalidSize);
    }
    Ok(dictionary! {
        "Type" => "Page",
        "Parent" => root,
        "Resources" => Dictionary::new(),
        "MediaBox" => vec![Object::from(0), 0.into(), width.into(), height.into()],
    })
}
fn load(bytes: &[u8]) -> Result<Document, EditError> {
    load_with_options(
        bytes,
        LoadOptions {
            strict: true,
            ..LoadOptions::default()
        },
    )
}

fn load_with_options(bytes: &[u8], options: LoadOptions) -> Result<Document, EditError> {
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
    validate_xref(bytes, &document)?;
    Ok(document)
}

fn validate_xref(bytes: &[u8], document: &Document) -> Result<(), EditError> {
    use lopdf::xref::XrefEntry;
    for (&number, entry) in &document.reference_table.entries {
        let generation = match *entry {
            XrefEntry::Normal { offset, generation } => {
                let header = bytes
                    .get(offset as usize..)
                    .ok_or_else(|| invalid("xref offset outside the file"))?;
                let mut tokens = header
                    .split(|&byte| matches!(byte, 0 | 9 | 10 | 12 | 13 | 32))
                    .filter(|token| !token.is_empty());
                let mut integer = || {
                    tokens
                        .next()
                        .and_then(|token| std::str::from_utf8(token).ok())?
                        .parse::<u32>()
                        .ok()
                };
                if integer() != Some(number) || integer() != Some(u32::from(generation)) {
                    return Err(invalid(format!(
                        "xref offset does not point to object {number} {generation}"
                    )));
                }
                generation
            }
            XrefEntry::Compressed { .. } => 0,
            XrefEntry::Free | XrefEntry::UnusableFree => continue,
        };
        if !document.objects.contains_key(&(number, generation)) {
            return Err(invalid(format!(
                "xref object {number} {generation} did not load"
            )));
        }
    }
    Ok(())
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

pub(crate) fn add_object(document: &mut Document, object: Object) -> Result<ObjectId, EditError> {
    // Reserve space for the xref stream and its Size entry.
    if document.max_id >= u32::MAX - 2 {
        return Err(invalid("PDF object number limit reached"));
    }
    Ok(document.add_object(object))
}
