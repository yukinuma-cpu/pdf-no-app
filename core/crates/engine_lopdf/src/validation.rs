use std::collections::{HashMap, HashSet};

use lopdf::{Dictionary, Document, Object, ObjectId};
use pdfapp_core::editor::EditError;

use crate::{invalid, page_tree::PageTree};

fn resolve<'a>(document: &'a Document, value: &'a Object) -> Result<&'a Object, EditError> {
    document
        .dereference(value)
        .map(|(_, value)| value)
        .map_err(invalid)
}

fn optional<'a>(
    document: &'a Document,
    dict: &'a Dictionary,
    key: &[u8],
) -> Result<Option<&'a Object>, EditError> {
    match dict.get(key) {
        Ok(value) => Ok(Some(resolve(document, value)?).filter(|value| !value.is_null())),
        Err(_) => Ok(None),
    }
}

fn dictionaries(document: &Document) -> impl Iterator<Item = &Dictionary> {
    let mut pending: Vec<_> = document
        .objects
        .values()
        .chain(document.trailer.iter().map(|(_, value)| value))
        .collect();
    std::iter::from_fn(move || {
        while let Some(value) = pending.pop() {
            match value {
                Object::Array(items) => pending.extend(items),
                Object::Dictionary(dict) | Object::Stream(lopdf::Stream { dict, .. }) => {
                    pending.extend(dict.iter().map(|(_, value)| value));
                    return Some(dict);
                }
                _ => {}
            }
        }
        None
    })
}

pub(crate) fn digitally_signed(document: &Document) -> bool {
    let permissions = document
        .catalog()
        .and_then(|catalog| catalog.get_deref(b"Perms", document))
        .and_then(Object::as_dict);
    if permissions.is_ok_and(|dict| {
        dict.iter()
            .any(|(_, entry)| matches!(resolve(document, entry), Ok(Object::Dictionary(_))))
    }) {
        return true;
    }
    dictionaries(document).any(|dict| {
        matches!(
            dict.get_deref(b"Type", document).and_then(Object::as_name),
            Ok(b"Sig" | b"DocTimeStamp")
        ) || dict.has(b"ByteRange")
            || (dict.has(b"SubFilter") && dict.has(b"Contents"))
            || (matches!(
                dict.get_deref(b"FT", document).and_then(Object::as_name),
                Ok(b"Sig")
            ) && matches!(dict.get_deref(b"V", document), Ok(Object::Dictionary(_))))
    })
}

pub(crate) fn validate(document: &Document) -> Result<usize, EditError> {
    let tree = PageTree::read(document)?;
    let pages: HashSet<_> = tree.pages.iter().map(|(id, _)| *id).collect();
    let catalog = document.catalog().map_err(invalid)?;
    document
        .trailer
        .get(b"Root")
        .and_then(Object::as_reference)
        .map_err(invalid)?;

    let mut names = Destinations {
        document,
        pages: &pages,
        legacy: HashMap::new(),
        tree: HashMap::new(),
    };
    names.read(catalog)?;
    if let Some(outlines) = optional(document, catalog, b"Outlines")? {
        let root = outlines.as_dict().map_err(invalid)?;
        let mut seen = HashSet::new();
        let mut pending: Vec<_> = root.get(b"First").into_iter().collect();
        if let Some(last) = optional(document, root, b"Last")? {
            last.as_dict().map_err(invalid)?;
        }
        while let Some(item) = pending.pop() {
            let id = item.as_reference().map_err(invalid)?;
            if !seen.insert(id) {
                return Err(invalid("repeated or cyclic outline item"));
            }
            let item = resolve(document, item)?.as_dict().map_err(invalid)?;
            names.check_owner(item)?;
            for key in [b"First".as_slice(), b"Next"] {
                pending.extend(item.get(key));
            }
            for key in [b"Last".as_slice(), b"Parent", b"Prev"] {
                if let Some(value) = optional(document, item, key)? {
                    value.as_dict().map_err(invalid)?;
                }
            }
        }
    }
    for id in &pages {
        let page = document.get_dictionary(*id).map_err(invalid)?;
        if let Some(annotations) = optional(document, page, b"Annots")? {
            for annotation in annotations.as_array().map_err(invalid)? {
                let annotation = resolve(document, annotation)?;
                if annotation.is_null() {
                    continue;
                }
                let annotation = annotation.as_dict().map_err(invalid)?;
                if matches!(
                    annotation
                        .get_deref(b"Subtype", document)
                        .and_then(Object::as_name),
                    Ok(b"Link")
                ) {
                    names.check_owner(annotation)?;
                }
            }
        }
    }
    if let Some(action) = optional(document, catalog, b"OpenAction")? {
        match action {
            Object::Dictionary(_) => {}
            _ => names.check(action)?,
        }
    }
    // Local actions can also be chained through /Next or used in /AA.
    for dictionary in dictionaries(document) {
        if matches!(
            dictionary
                .get_deref(b"S", document)
                .and_then(Object::as_name),
            Ok(b"GoTo")
        ) {
            names.check(dictionary.get(b"D").map_err(invalid)?)?;
        }
    }
    if let Some(form) = optional(document, catalog, b"AcroForm")? {
        validate_fields(document, &pages, form.as_dict().map_err(invalid)?)?;
    }
    validate_page_labels(document, pages.len(), catalog)?;
    Ok(pages.len())
}

const MAX_TREE_NODES: usize = 65_536;

struct Destinations<'a> {
    document: &'a Document,
    pages: &'a HashSet<ObjectId>,
    legacy: HashMap<&'a [u8], &'a Object>,
    tree: HashMap<&'a [u8], &'a Object>,
}

impl<'a> Destinations<'a> {
    fn read(&mut self, catalog: &'a Dictionary) -> Result<(), EditError> {
        let document = self.document;
        if let Some(legacy) = optional(document, catalog, b"Dests")? {
            self.legacy.extend(
                legacy
                    .as_dict()
                    .map_err(invalid)?
                    .iter()
                    .map(|(key, value)| (key.as_slice(), value)),
            );
        }
        if let Some(names) = optional(document, catalog, b"Names")? {
            let names = names.as_dict().map_err(invalid)?;
            let mut pending: Vec<_> = names.get(b"Dests").into_iter().collect();
            let mut seen = HashSet::new();
            let mut visited_nodes = 0usize;
            while let Some(node) = pending.pop() {
                visited_nodes += 1;
                if visited_nodes > MAX_TREE_NODES {
                    return Err(invalid("destination name tree exceeds node limit"));
                }
                let (id, node) = document.dereference(node).map_err(invalid)?;
                if id.is_some_and(|id| !seen.insert(id)) {
                    return Err(invalid("repeated or cyclic destination name tree node"));
                }
                let node = node.as_dict().map_err(invalid)?;
                if let Ok(kids_raw) = node.get(b"Kids") {
                    let (kids_id, kids) = document.dereference(kids_raw).map_err(invalid)?;
                    if !kids.is_null() {
                        if kids_id.is_some_and(|id| !seen.insert(id)) {
                            return Err(invalid(
                                "repeated or cyclic destination name tree Kids array",
                            ));
                        }
                        pending.extend(kids.as_array().map_err(invalid)?);
                    }
                }
                if let Some(names) = optional(document, node, b"Names")? {
                    let (pairs, remainder) = names.as_array().map_err(invalid)?.as_chunks::<2>();
                    if !remainder.is_empty() {
                        return Err(invalid("incomplete name tree destination pair"));
                    }
                    for [key, value] in pairs {
                        let key = resolve(document, key)?.as_str().map_err(invalid)?;
                        if self.tree.insert(key, value).is_some() {
                            return Err(invalid("duplicate destination name"));
                        }
                    }
                }
            }
        }
        for value in self.legacy.values().chain(self.tree.values()) {
            let value = resolve(document, value)?;
            let value = match value {
                Object::Dictionary(dict) => dict.get(b"D").map_err(invalid)?,
                _ => value,
            };
            self.explicit_destination(resolve(document, value)?)?;
        }
        Ok(())
    }

    fn explicit_destination(&self, value: &Object) -> Result<(), EditError> {
        let array = value.as_array().map_err(invalid)?;
        let [page, kind, ..] = array.as_slice() else {
            return Err(invalid("incomplete explicit destination"));
        };
        if !self.pages.contains(&page.as_reference().map_err(invalid)?) {
            return Err(invalid("destination page is outside the page tree"));
        }
        resolve(self.document, kind)?.as_name().map_err(invalid)?;
        Ok(())
    }

    fn check(&self, value: &Object) -> Result<(), EditError> {
        match resolve(self.document, value)? {
            Object::Name(name) if self.legacy.contains_key(name.as_slice()) => Ok(()),
            Object::String(name, _) if self.tree.contains_key(name.as_slice()) => Ok(()),
            Object::Name(_) | Object::String(_, _) => {
                Err(invalid("named destination does not exist"))
            }
            array => self.explicit_destination(array),
        }
    }

    fn check_owner(&self, owner: &Dictionary) -> Result<(), EditError> {
        if let Some(destination) = optional(self.document, owner, b"Dest")? {
            self.check(destination)?;
        }
        if let Some(action) = optional(self.document, owner, b"A")? {
            action.as_dict().map_err(invalid)?;
        }
        Ok(())
    }
}

fn validate_fields(
    document: &Document,
    pages: &HashSet<ObjectId>,
    form: &Dictionary,
) -> Result<(), EditError> {
    let fields = form
        .get_deref(b"Fields", document)
        .and_then(Object::as_array)
        .map_err(invalid)?;
    let mut pending: Vec<_> = fields.iter().map(|field| (field, None)).collect();
    let mut seen = HashSet::new();
    while let Some((field, expected_parent)) = pending.pop() {
        let id = field.as_reference().map_err(invalid)?;
        if !seen.insert(id) {
            return Err(invalid("repeated or cyclic AcroForm field"));
        }
        let field = resolve(document, field)?.as_dict().map_err(invalid)?;
        let actual_parent = field
            .get(b"Parent")
            .ok()
            .map(Object::as_reference)
            .transpose()
            .map_err(invalid)?;
        if actual_parent != expected_parent {
            return Err(invalid("incorrect AcroForm field Parent"));
        }
        if let Ok(page) = field.get(b"P") {
            if !pages.contains(&page.as_reference().map_err(invalid)?) {
                return Err(invalid("AcroForm widget page is outside the page tree"));
            }
        }
        if let Some(kids) = optional(document, field, b"Kids")? {
            pending.extend(
                kids.as_array()
                    .map_err(invalid)?
                    .iter()
                    .map(|kid| (kid, Some(id))),
            );
        }
    }
    if let Some(order) = optional(document, form, b"CO")? {
        for field in order.as_array().map_err(invalid)? {
            if !seen.contains(&field.as_reference().map_err(invalid)?) {
                return Err(invalid(
                    "AcroForm calculation order refers to an unknown field",
                ));
            }
        }
    }
    Ok(())
}

fn validate_page_labels(
    document: &Document,
    page_count: usize,
    catalog: &Dictionary,
) -> Result<(), EditError> {
    let Ok(root) = catalog.get(b"PageLabels") else {
        return Ok(());
    };
    if resolve(document, root)?.is_null() {
        return Ok(());
    }
    let mut pending = vec![root];
    let mut seen = HashSet::new();
    let mut keys = HashSet::new();
    let mut visited_nodes = 0usize;
    while let Some(node) = pending.pop() {
        visited_nodes += 1;
        if visited_nodes > MAX_TREE_NODES {
            return Err(invalid("PageLabels number tree exceeds node limit"));
        }
        let (id, node) = document.dereference(node).map_err(invalid)?;
        if id.is_some_and(|id| !seen.insert(id)) {
            return Err(invalid("repeated or cyclic PageLabels number tree node"));
        }
        let node = node.as_dict().map_err(invalid)?;
        if let Ok(kids_raw) = node.get(b"Kids") {
            let (kids_id, kids) = document.dereference(kids_raw).map_err(invalid)?;
            if !kids.is_null() {
                if kids_id.is_some_and(|id| !seen.insert(id)) {
                    return Err(invalid(
                        "repeated or cyclic PageLabels number tree Kids array",
                    ));
                }
                pending.extend(kids.as_array().map_err(invalid)?);
            }
        }
        if let Some(nums) = optional(document, node, b"Nums")? {
            let (pairs, remainder) = nums.as_array().map_err(invalid)?.as_chunks::<2>();
            if !remainder.is_empty() {
                return Err(invalid("incomplete PageLabels number tree pair"));
            }
            for [key, value] in pairs {
                let raw_key = resolve(document, key)?.as_i64().map_err(invalid)?;
                let index = usize::try_from(raw_key).map_err(invalid)?;
                if index >= page_count {
                    return Err(invalid("PageLabels start index is outside the page range"));
                }
                if !keys.insert(index) {
                    return Err(invalid("duplicate PageLabels start index"));
                }
                let dict = resolve(document, value)?.as_dict().map_err(invalid)?;
                if let Some(style) = optional(document, dict, b"S")? {
                    let style = style.as_name().map_err(invalid)?;
                    if !matches!(style, b"D" | b"R" | b"r" | b"A" | b"a") {
                        return Err(invalid("invalid PageLabels numbering style"));
                    }
                }
                if let Some(prefix) = optional(document, dict, b"P")? {
                    prefix.as_str().map_err(invalid)?;
                }
                if let Some(start) = optional(document, dict, b"St")? {
                    if start.as_i64().map_err(invalid)? < 1 {
                        return Err(invalid("PageLabels start value must be at least 1"));
                    }
                }
            }
        }
    }
    Ok(())
}
