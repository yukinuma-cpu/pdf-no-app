use std::collections::HashSet;

use lopdf::{Dictionary, Document, Object, ObjectId};

#[derive(Default)]
struct RemovedNames {
    legacy: HashSet<Vec<u8>>,
    tree: HashSet<Vec<u8>>,
}

pub(crate) fn remove_page_references(
    document: &mut Document,
    pages: &[ObjectId],
    removed: &HashSet<ObjectId>,
) {
    let mut discarded = removed.clone();
    let mut retained_annots = HashSet::new();
    let mut removed_annots = HashSet::new();
    for id in pages {
        let Ok(page) = document.get_dictionary(*id) else {
            continue;
        };
        let Some(annots) = array(document, page, b"Annots") else {
            continue;
        };
        let ids = if removed.contains(id) {
            &mut removed_annots
        } else {
            &mut retained_annots
        };
        ids.extend(
            annots
                .iter()
                .filter_map(|value| resolved_id(document, value)),
        );
    }
    discarded.extend(removed_annots.difference(&retained_annots));
    for (&id, object) in &document.objects {
        if let Ok(dict) = object.as_dict() {
            if matches!(
                dict.get(b"Subtype").and_then(Object::as_name),
                Ok(b"Widget")
            ) && dict
                .get(b"P")
                .ok()
                .and_then(|page| resolved_id(document, page))
                .is_some_and(|page| removed.contains(&page))
                && !retained_annots.contains(&id)
            {
                discarded.insert(id);
            }
        }
    }

    // Walk back from deleted widgets through nonterminal fields. Keep a field
    // with surviving children and clear references to removed children.
    let mut pending: Vec<_> = discarded.iter().copied().collect();
    while let Some(id) = pending.pop() {
        let Ok(child) = document.get_dictionary(id) else {
            continue;
        };
        let Some(parent_id) = child
            .get(b"Parent")
            .ok()
            .and_then(|parent| resolved_id(document, parent))
        else {
            continue;
        };
        if let Ok(parent) = document.get_dictionary(parent_id) {
            if array(document, parent, b"Kids").is_some_and(|kids| {
                !kids.is_empty()
                    && kids.iter().all(|kid| {
                        resolved_id(document, kid).is_some_and(|id| discarded.contains(&id))
                    })
            }) && !matches!(parent.get(b"Type").and_then(Object::as_name), Ok(b"Pages"))
                && discarded.insert(parent_id)
            {
                pending.push(parent_id);
            }
        }
    }

    let names = remove_named_destinations(document, removed);
    let discard = |object: &Object| {
        let Ok((id, value)) = document.dereference(object) else {
            return false;
        };
        id.is_some_and(|id| discarded.contains(&id))
            || value.as_dict().is_ok_and(|dict| {
                matches!(dict.get(b"S").and_then(Object::as_name), Ok(b"GoTo"))
                    && dict
                        .get(b"D")
                        .is_ok_and(|dest| invalid_destination(document, dest, removed, &names))
            })
    };
    let mut compact_arrays = HashSet::new();
    let mut updates = Vec::new();
    for (&id, object) in &document.objects {
        if discarded.contains(&id) {
            continue;
        }
        let mut edited = match object {
            Object::Stream(stream) => Object::Dictionary(stream.dict.clone()),
            _ => object.clone(),
        };
        if clean_object(
            document,
            &mut edited,
            &discard,
            removed,
            &names,
            &mut compact_arrays,
        ) {
            updates.push((id, edited));
        }
    }
    let mut trailer = Object::Dictionary(document.trailer.clone());
    clean_object(
        document,
        &mut trailer,
        &discard,
        removed,
        &names,
        &mut compact_arrays,
    );
    if let Object::Dictionary(trailer) = trailer {
        document.trailer = trailer;
    }
    for (id, object) in updates {
        if let (Some(Object::Stream(stream)), Object::Dictionary(dict)) =
            (document.objects.get_mut(&id), &object)
        {
            stream.dict = dict.clone();
        } else {
            document.objects.insert(id, object);
        }
    }
    for id in compact_arrays {
        if let Some(Object::Array(items)) = document.objects.get_mut(&id) {
            items.retain(|item| !item.is_null());
        }
    }
    for id in discarded {
        document.objects.remove(&id);
    }
    document.prune_objects();
}

fn clean_object(
    document: &Document,
    object: &mut Object,
    discard: &impl Fn(&Object) -> bool,
    removed: &HashSet<ObjectId>,
    names: &RemovedNames,
    compact_arrays: &mut HashSet<ObjectId>,
) -> bool {
    let mut changed = false;
    let mut pending = vec![object];
    while let Some(object) = pending.pop() {
        let dict = match object {
            Object::Dictionary(dict) => dict,
            Object::Stream(stream) => &mut stream.dict,
            Object::Array(items) => {
                for item in items {
                    if discard(item) {
                        *item = Object::Null;
                        changed = true;
                    } else {
                        pending.push(item);
                    }
                }
                continue;
            }
            Object::Reference(_) if discard(object) => {
                *object = Object::Null;
                changed = true;
                continue;
            }
            _ => continue,
        };
        let keys: Vec<_> = dict
            .iter()
            .filter_map(|(key, value)| {
                (discard(value)
                    || (matches!(key.as_slice(), b"Dest" | b"OpenAction")
                        && invalid_destination(document, value, removed, names)))
                .then_some(key.clone())
            })
            .collect();
        changed |= !keys.is_empty();
        for key in keys {
            dict.remove(&key);
        }
        for (key, value) in dict.iter_mut() {
            if matches!(
                key.as_slice(),
                b"Kids" | b"Fields" | b"Annots" | b"CO" | b"Next"
            ) {
                match value {
                    Object::Array(items) => {
                        let length = items.len();
                        items.retain(|item| !discard(item));
                        changed |= length != items.len();
                    }
                    Object::Reference(_) => {
                        if let Ok((Some(id), Object::Array(items))) = document.dereference(value) {
                            if items.iter().any(discard) {
                                compact_arrays.insert(id);
                            }
                        }
                    }
                    _ => {}
                }
            }
            pending.push(value);
        }
    }
    changed
}

fn resolved_id(document: &Document, value: &Object) -> Option<ObjectId> {
    document.dereference(value).ok()?.0
}

fn array<'a>(document: &'a Document, dict: &'a Dictionary, key: &[u8]) -> Option<&'a Vec<Object>> {
    dict.get_deref(key, document).ok()?.as_array().ok()
}

fn invalid_destination(
    document: &Document,
    value: &Object,
    removed: &HashSet<ObjectId>,
    names: &RemovedNames,
) -> bool {
    let Ok((_, value)) = document.dereference(value) else {
        return false;
    };
    match value {
        Object::Array(items) => items
            .first()
            .and_then(|page| resolved_id(document, page))
            .is_some_and(|id| removed.contains(&id)),
        Object::Name(name) => names.legacy.contains(name),
        Object::String(name, _) => names.tree.contains(name),
        _ => false,
    }
}

fn named_target_removed(document: &Document, value: &Object, removed: &HashSet<ObjectId>) -> bool {
    let Ok((_, target)) = document.dereference(value) else {
        return false;
    };
    let target = match target {
        Object::Dictionary(dict) => match dict.get(b"D") {
            Ok(value) => value,
            Err(_) => return false,
        },
        _ => target,
    };
    invalid_destination(document, target, removed, &RemovedNames::default())
}

fn remove_named_destinations(document: &mut Document, removed: &HashSet<ObjectId>) -> RemovedNames {
    let mut deleted = RemovedNames::default();
    let Ok(catalog) = document.catalog() else {
        return deleted;
    };
    let legacy_id = catalog
        .get(b"Dests")
        .ok()
        .and_then(|value| resolved_id(document, value));
    let names_id = catalog
        .get(b"Names")
        .ok()
        .and_then(|value| resolved_id(document, value));
    let legacy = catalog
        .get_deref(b"Dests", document)
        .ok()
        .and_then(|obj| obj.as_dict().ok())
        .map(|dict| {
            let mut result = dict.clone();
            for (key, value) in dict.iter() {
                if named_target_removed(document, value, removed) {
                    result.remove(key);
                    deleted.legacy.insert(key.clone());
                }
            }
            result
        });

    let mut names = catalog
        .get_deref(b"Names", document)
        .ok()
        .and_then(|obj| obj.as_dict().ok())
        .cloned();
    let mut tree_changed = false;
    if let Some(names) = &mut names {
        let mut pending: Vec<_> = names.get(b"Dests").into_iter().collect();
        let mut visited = HashSet::new();
        let mut entries = Vec::new();
        while let Some(node) = pending.pop() {
            let Ok((id, node)) = document.dereference(node) else {
                continue;
            };
            if id.is_some_and(|id| !visited.insert(id)) {
                continue;
            }
            let Ok(node) = node.as_dict() else {
                continue;
            };
            if let Some(kids) = array(document, node, b"Kids") {
                pending.extend(kids.iter().rev());
            }
            if let Some(pairs) = array(document, node, b"Names") {
                let (pairs, _) = pairs.as_chunks::<2>();
                for pair in pairs {
                    let Ok(Object::String(name, _)) =
                        document.dereference(&pair[0]).map(|(_, key)| key)
                    else {
                        continue;
                    };
                    if named_target_removed(document, &pair[1], removed) {
                        deleted.tree.insert(name.clone());
                        tree_changed = true;
                    } else {
                        entries.extend_from_slice(pair);
                    }
                }
            }
        }
        if tree_changed {
            // A single root leaf needs no Limits. Other name trees are kept.
            names.set("Dests", lopdf::dictionary! { "Names" => entries });
        }
    }
    for (key, id, update) in [
        (
            "Dests",
            legacy_id,
            legacy.filter(|_| !deleted.legacy.is_empty()),
        ),
        ("Names", names_id, names.filter(|_| tree_changed)),
    ] {
        if let Some(dict) = update {
            if let Some(id) = id {
                document.objects.insert(id, dict.into());
            } else if let Ok(catalog) = document.catalog_mut() {
                catalog.set(key, dict);
            }
        }
    }
    deleted
}
