use std::collections::HashSet;

use lopdf::{Dictionary, Document, Object, ObjectId, dictionary};

mod oxide;
pub use oxide::OxideEditor;
pub type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;

/// Page indices are zero-based. Rotation is relative and clockwise.
pub trait PageEditor: Sized {
    fn load(bytes: &[u8], password: Option<&str>) -> Result<Self>;
    fn page_count(&self) -> usize;
    fn delete_pages(&mut self, pages: &[usize]) -> Result<()>;
    fn rotate(&mut self, page: usize, deg: i32) -> Result<()>;
    fn reorder(&mut self, new_order: &[usize]) -> Result<()>;
    fn extract(&self, pages: &[usize]) -> Result<Vec<u8>>;
    fn insert_blank(&mut self, at: usize, w: f32, h: f32) -> Result<()>;
    fn set_crop_box(&mut self, page: usize, rect: [f32; 4]) -> Result<()>;
    fn merge_from(&mut self, other_bytes: &[u8]) -> Result<()>;
    fn save(&mut self) -> Result<Vec<u8>>;
    fn save_incremental(&mut self) -> Result<Option<Vec<u8>>>;
    fn save_encrypted_aes256(&mut self, user_pw: &str, owner_pw: &str) -> Result<Option<Vec<u8>>>;
}

pub struct LopdfEditor {
    document: Document,
    original: Vec<u8>,
}

pub fn open_lopdf(bytes: &[u8], password: Option<&str>) -> Result<Document> {
    let mut document = match password {
        Some(password) => {
            Document::load_mem_with_options(bytes, lopdf::LoadOptions::with_password(password))?
        }
        None => Document::load_mem(bytes)?,
    };
    if document.is_encrypted() {
        document.decrypt(password.unwrap_or_default())?;
    }
    Ok(document)
}

fn write(document: &mut Document) -> Result<Vec<u8>> {
    let mut bytes = Vec::new();
    document.save_to(&mut bytes)?;
    Ok(bytes)
}

fn page_ids(document: &Document) -> Vec<ObjectId> {
    document.page_iter().collect()
}

fn select<T: Copy>(items: &[T], indices: &[usize]) -> Result<Vec<T>> {
    let mut seen = HashSet::new();
    indices
        .iter()
        .map(|&index| {
            if !seen.insert(index) {
                return Err("duplicate page index".into());
            }
            items
                .get(index)
                .copied()
                .ok_or_else(|| "page index out of range".into())
        })
        .collect()
}

pub fn inherited<'a>(
    document: &'a Document,
    id: ObjectId,
    key: &[u8],
) -> Result<Option<&'a Object>> {
    inherited_entry(document, id, key)?
        .map(|value| Ok(document.dereference(value)?.1))
        .transpose()
}

fn inherited_entry<'a>(
    document: &'a Document,
    mut id: ObjectId,
    key: &[u8],
) -> Result<Option<&'a Object>> {
    let mut seen = HashSet::new();
    loop {
        if !seen.insert(id) {
            return Err("cycle in page parents".into());
        }
        let dict = document.get_dictionary(id)?;
        if let Ok(value) = dict.get(key)
            && !matches!(value, Object::Null)
        {
            return Ok(Some(value));
        }
        match dict.get(b"Parent") {
            Ok(parent) => id = parent.as_reference()?,
            Err(_) => return Ok(None),
        }
    }
}

fn page_root(document: &Document) -> Result<ObjectId> {
    Ok(document.catalog()?.get(b"Pages")?.as_reference()?)
}

fn materialize(document: &Document, id: ObjectId) -> Result<Dictionary> {
    let mut page = document.get_dictionary(id)?.clone();
    for key in [b"Resources".as_slice(), b"MediaBox", b"CropBox", b"Rotate"] {
        if let Some(value) = inherited_entry(document, id, key)? {
            page.set(key, value.clone());
        }
    }
    Ok(page)
}

fn replace_pages(document: &mut Document, pages: &[ObjectId]) -> Result<()> {
    if pages.is_empty() {
        return Err("at least one page is required".into());
    }
    let root = page_root(document)?;
    let dictionaries = pages
        .iter()
        .map(|&id| materialize(document, id))
        .collect::<Result<Vec<_>>>()?;
    // Clear root inheritance so imported and blank pages cannot acquire destination defaults.
    document.set_object(
        root,
        dictionary! {
            "Type" => "Pages",
            "Kids" => pages.iter().copied().map(Object::Reference).collect::<Vec<_>>(),
            "Count" => i64::try_from(pages.len())?,
        },
    );
    for (&id, mut page) in pages.iter().zip(dictionaries) {
        page.set("Parent", root);
        document.set_object(id, page);
    }
    Ok(())
}

fn page_only(document: &mut Document, pages: &[ObjectId]) -> Result<()> {
    replace_pages(document, pages)?;
    let root = page_root(document)?;
    let catalog = document.try_add_object(dictionary! { "Type" => "Catalog", "Pages" => root })?;
    document.trailer = dictionary! { "Root" => catalog };
    document.prune_objects();
    Ok(())
}

fn check_rotation(deg: i32) -> Result<()> {
    if deg % 90 != 0 {
        return Err("rotation must be a multiple of 90".into());
    }
    Ok(())
}

fn check_rect([x0, y0, x1, y1]: [f32; 4]) -> Result<()> {
    if ![x0, y0, x1, y1].iter().all(|n| n.is_finite()) || x0 >= x1 || y0 >= y1 {
        return Err("invalid page rectangle".into());
    }
    Ok(())
}

impl LopdfEditor {
    fn page(&self, index: usize) -> Result<ObjectId> {
        self.document
            .page_iter()
            .nth(index)
            .ok_or_else(|| "page index out of range".into())
    }
}

impl PageEditor for LopdfEditor {
    fn load(bytes: &[u8], password: Option<&str>) -> Result<Self> {
        Ok(Self {
            document: open_lopdf(bytes, password)?,
            original: bytes.to_vec(),
        })
    }

    fn page_count(&self) -> usize {
        self.document.page_iter().count()
    }

    fn delete_pages(&mut self, pages: &[usize]) -> Result<()> {
        let mut ids = page_ids(&self.document);
        let removed: HashSet<_> = select(&ids, pages)?.into_iter().collect();
        ids.retain(|id| !removed.contains(id));
        replace_pages(&mut self.document, &ids)
    }

    fn rotate(&mut self, page: usize, deg: i32) -> Result<()> {
        check_rotation(deg)?;
        let id = self.page(page)?;
        let old = inherited(&self.document, id, b"Rotate")?
            .map(Object::as_i64)
            .transpose()?
            .unwrap_or_default();
        let rotation = (old.rem_euclid(360) + i64::from(deg)).rem_euclid(360);
        self.document
            .get_dictionary_mut(id)?
            .set("Rotate", rotation);
        Ok(())
    }

    fn reorder(&mut self, new_order: &[usize]) -> Result<()> {
        let ids = page_ids(&self.document);
        if ids.len() != new_order.len() {
            return Err("reorder requires a complete permutation".into());
        }
        replace_pages(&mut self.document, &select(&ids, new_order)?)
    }

    fn extract(&self, pages: &[usize]) -> Result<Vec<u8>> {
        let mut document = self.document.clone();
        let ids = select(&page_ids(&document), pages)?;
        page_only(&mut document, &ids)?;
        write(&mut document)
    }

    fn insert_blank(&mut self, at: usize, w: f32, h: f32) -> Result<()> {
        check_rect([0., 0., w, h])?;
        let mut ids = page_ids(&self.document);
        if at > ids.len() {
            return Err("insertion index out of range".into());
        }
        let id = self.document.try_add_object(dictionary! {
            "Type" => "Page", "MediaBox" => vec![0.into(), 0.into(), w.into(), h.into()],
            "Resources" => Dictionary::new(),
        })?;
        ids.insert(at, id);
        if let Err(error) = replace_pages(&mut self.document, &ids) {
            self.document.objects.remove(&id);
            return Err(error);
        }
        Ok(())
    }

    fn set_crop_box(&mut self, page: usize, rect: [f32; 4]) -> Result<()> {
        check_rect(rect)?;
        let id = self.page(page)?;
        self.document
            .get_dictionary_mut(id)?
            .set("CropBox", rect.map(Object::from).to_vec());
        Ok(())
    }

    fn merge_from(&mut self, other_bytes: &[u8]) -> Result<()> {
        let mut source = open_lopdf(other_bytes, None)?;
        let source_ids = page_ids(&source);
        page_only(&mut source, &source_ids)?;
        for id in source.traverse_objects(|_| {}) {
            if !source.objects.contains_key(&id) {
                return Err(format!("import has a dangling object reference: {id:?}").into());
            }
        }
        let mut merged = self.document.clone();
        let mut ids = page_ids(&merged);
        let start = merged
            .max_id
            .checked_add(1)
            .ok_or("object number overflow")?;
        if u64::from(start) + source.objects.len() as u64 > u64::from(u32::MAX) {
            return Err("object number overflow".into());
        }
        source.renumber_objects_with(start);
        ids.extend(source.page_iter());
        merged.max_id = source.max_id;
        merged.objects.extend(source.objects);
        replace_pages(&mut merged, &ids)?;
        merged.prune_objects();
        self.document = merged;
        Ok(())
    }

    fn save(&mut self) -> Result<Vec<u8>> {
        write(&mut self.document.clone())
    }

    fn save_incremental(&mut self) -> Result<Option<Vec<u8>>> {
        let previous = Document::load_mem(&self.original)?;
        if previous.is_encrypted() || previous.encryption_state.is_some() {
            return Ok(None);
        }
        let mut incremental =
            lopdf::IncrementalDocument::create_from(self.original.clone(), previous);
        let old = incremental.get_prev_documents();
        let changed = self
            .document
            .objects
            .iter()
            .filter(|(id, object)| old.objects.get(id) != Some(object))
            .map(|(&id, object)| (id, object.clone()))
            .collect();
        incremental.new_document.objects = changed;
        incremental.new_document.max_id = self.document.max_id;
        let mut output = Vec::new();
        incremental.save_to(&mut output)?;
        Ok(Some(output))
    }

    fn save_encrypted_aes256(&mut self, user_pw: &str, owner_pw: &str) -> Result<Option<Vec<u8>>> {
        use lopdf::{EncryptionState, EncryptionVersion, Permissions};
        let mut document = self.document.clone();
        document.version = "2.0".into();
        let mut key = [0; 32];
        getrandom::fill(&mut key).map_err(|error| error.to_string())?;
        let name = b"StdCF".to_vec();
        let state = EncryptionState::try_from(EncryptionVersion::V5 {
            encrypt_metadata: true,
            crypt_filters: std::collections::BTreeMap::from([(
                name.clone(),
                std::sync::Arc::new(lopdf::encryption::crypt_filters::Aes256CryptFilter) as _,
            )]),
            file_encryption_key: &key,
            stream_filter: name.clone(),
            string_filter: name,
            owner_password: owner_pw,
            user_password: user_pw,
            permissions: Permissions::all(),
        })?;
        document.encrypt(&state)?;
        Ok(Some(write(&mut document)?))
    }
}
