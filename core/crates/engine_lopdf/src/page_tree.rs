use std::collections::HashSet;

use lopdf::{Dictionary, Document, Object, ObjectId};
use pdfapp_core::editor::EditError;

use crate::invalid;

pub(crate) const INHERITED: [&[u8]; 4] = [b"Resources", b"MediaBox", b"CropBox", b"Rotate"];
type Inherited<T> = [Option<T>; INHERITED.len()];

pub(crate) struct PageTree {
    pub root: ObjectId,
    pub branches: Vec<ObjectId>,
    pub pages: Vec<(ObjectId, Inherited<Object>)>,
}

enum Visit<'a> {
    Node {
        id: ObjectId,
        parent: Option<ObjectId>,
        inherited: Inherited<&'a Object>,
    },
    Count {
        first: usize,
        expected: usize,
    },
}

impl PageTree {
    pub fn read(document: &Document) -> Result<Self, EditError> {
        let catalog = document.catalog().map_err(invalid)?;
        if catalog
            .get(b"Type")
            .and_then(Object::as_name)
            .map_err(invalid)?
            != b"Catalog"
        {
            return Err(invalid("invalid catalog type"));
        }
        let root = catalog
            .get(b"Pages")
            .and_then(Object::as_reference)
            .map_err(invalid)?;
        let mut tree = Self {
            root,
            branches: Vec::new(),
            pages: Vec::new(),
        };
        let mut seen = HashSet::new();
        let mut pending = vec![Visit::Node {
            id: root,
            parent: None,
            inherited: [None; 4],
        }];
        while let Some(visit) = pending.pop() {
            let Visit::Node {
                id,
                parent,
                mut inherited,
            } = visit
            else {
                if let Visit::Count { first, expected } = visit {
                    if tree.pages.len() - first != expected {
                        return Err(invalid("incorrect page tree Count"));
                    }
                }
                continue;
            };
            if !seen.insert(id) {
                return Err(invalid("repeated or cyclic page tree entry"));
            }
            // Page tree entries must refer directly to their dictionaries.
            let node = document
                .objects
                .get(&id)
                .ok_or_else(|| invalid(format!("missing page tree object {id:?}")))?
                .as_dict()
                .map_err(invalid)?;
            if let Some(parent) = parent {
                if node
                    .get(b"Parent")
                    .and_then(Object::as_reference)
                    .map_err(invalid)?
                    != parent
                {
                    return Err(invalid("incorrect page tree Parent"));
                }
            } else if node.has(b"Parent") {
                return Err(invalid("page tree root has a Parent"));
            }
            for (key, value) in INHERITED.into_iter().zip(&mut inherited) {
                if let Ok(own) = node.get(key) {
                    if !document.dereference(own).map_err(invalid)?.1.is_null() {
                        *value = Some(own);
                    }
                }
            }
            match node
                .get(b"Type")
                .and_then(Object::as_name)
                .map_err(invalid)?
            {
                b"Pages" => {
                    tree.branches.push(id);
                    let kids = node
                        .get_deref(b"Kids", document)
                        .and_then(Object::as_array)
                        .map_err(invalid)?;
                    let count = node
                        .get_deref(b"Count", document)
                        .and_then(Object::as_i64)
                        .map_err(invalid)?;
                    let expected = usize::try_from(count).map_err(invalid)?;
                    pending.push(Visit::Count {
                        first: tree.pages.len(),
                        expected,
                    });
                    for child in kids.iter().rev() {
                        pending.push(Visit::Node {
                            id: child.as_reference().map_err(invalid)?,
                            parent: Some(id),
                            inherited,
                        });
                    }
                }
                b"Page" if parent.is_some() => {
                    validate_page(document, node, inherited)?;
                    tree.pages.push((id, inherited.map(|value| value.cloned())));
                }
                _ => return Err(invalid("unexpected page tree entry type")),
            }
        }
        if tree.pages.is_empty() {
            return Err(invalid("PDF has no pages"));
        }
        validate_references(document)?;
        Ok(tree)
    }
}

fn validate_page(
    document: &Document,
    page: &Dictionary,
    inherited: Inherited<&Object>,
) -> Result<(), EditError> {
    let [resources, media_box, crop_box, rotate] = inherited;
    let resolve = |value| {
        document
            .dereference(value)
            .map(|(_, value)| value)
            .map_err(invalid)
    };
    if let Some(resources) = resources {
        resolve(resources)?.as_dict().map_err(invalid)?;
    }
    let media_box = media_box.ok_or_else(|| invalid("page has no MediaBox"))?;
    for value in [Some(media_box), crop_box].into_iter().flatten() {
        let rect = resolve(value)?.as_array().map_err(invalid)?;
        if rect.len() != 4 {
            return Err(invalid("page box must have four coordinates"));
        }
        for coordinate in rect {
            if !resolve(coordinate)?
                .as_float()
                .map_err(invalid)?
                .is_finite()
            {
                return Err(invalid("non-finite page box coordinate"));
            }
        }
    }
    if let Some(value) = rotate {
        checked_rotation(resolve(value)?)?;
    }
    if let Ok(contents) = page.get(b"Contents") {
        match resolve(contents)? {
            Object::Null | Object::Stream(_) => {}
            Object::Array(streams) => {
                for stream in streams {
                    resolve(stream)?.as_stream().map_err(invalid)?;
                }
            }
            _ => {
                return Err(invalid(
                    "page Contents must be a stream or an array of streams",
                ))
            }
        }
    }
    Ok(())
}

pub(crate) fn rotation(document: &Document, page: &Dictionary) -> Result<i64, EditError> {
    match page.get(b"Rotate") {
        Ok(value) => checked_rotation(document.dereference(value).map_err(invalid)?.1),
        Err(_) => Ok(0),
    }
}

fn checked_rotation(value: &Object) -> Result<i64, EditError> {
    let degrees = value.as_i64().map_err(invalid)?;
    if degrees % 90 != 0 {
        return Err(invalid("page Rotate is not a multiple of 90"));
    }
    Ok(degrees.rem_euclid(360))
}

fn validate_references(document: &Document) -> Result<(), EditError> {
    let mut seen = HashSet::new();
    let mut pending = vec![document.trailer.get(b"Root").map_err(invalid)?];
    while let Some(object) = pending.pop() {
        match object {
            Object::Reference(id) if seen.insert(*id) => {
                // Dereference also rejects chains consisting only of references that cycle.
                pending.push(document.get_object(*id).map_err(invalid)?);
            }
            Object::Array(items) => pending.extend(items),
            Object::Dictionary(dict) => pending.extend(dict.iter().map(|(_, value)| value)),
            Object::Stream(stream) => pending.extend(stream.dict.iter().map(|(_, value)| value)),
            _ => {}
        }
    }
    Ok(())
}
