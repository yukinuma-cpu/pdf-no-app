use std::collections::{HashMap, HashSet};

use lopdf::{Dictionary, Document, Object, ObjectId, StringFormat};
use sha2::{Digest, Sha256};

const MAX_DEDUP_PASSES: usize = 16;
const MAX_NESTING_DEPTH: usize = 128;

/// Deduplicate identical streams, images, fonts, and font-supporting dictionaries/arrays.
///
/// Runs to a fixed point so deduplicating a font stream or SMask stream also enables
/// deduplicating the enclosing font descriptor, font dictionary, or image stream.
/// Returns the total number of duplicate objects eliminated.
pub(crate) fn deduplicate_objects(document: &mut Document) -> usize {
    let mut total_deduplicated = 0;

    for _ in 0..MAX_DEDUP_PASSES {
        let trailer_direct = collect_trailer_direct_ids(document);
        let forbidden_arrays = collect_forbidden_array_ids(document);
        let font_aux_arrays = collect_font_aux_array_ids(document, &forbidden_arrays);

        let mut buckets: HashMap<[u8; 32], Vec<ObjectId>> = HashMap::new();
        let mut replacements: HashMap<ObjectId, ObjectId> = HashMap::new();

        // BTreeMap iterates in ascending ObjectId order, so the lowest ID deterministically
        // becomes the canonical survivor.
        for (&id, object) in &document.objects {
            if trailer_direct.contains(&id) {
                continue;
            }
            if !is_dedup_candidate(id, object, &font_aux_arrays) {
                continue;
            }
            let Some(digest) = canonical_hash_object(object) else {
                continue;
            };
            let bucket = buckets.entry(digest).or_default();
            if let Some(&canonical) = bucket.iter().find(|&&existing_id| {
                document
                    .objects
                    .get(&existing_id)
                    .is_some_and(|existing| canonical_object_eq(existing, object))
            }) {
                replacements.insert(id, canonical);
            } else {
                bucket.push(id);
            }
        }

        if replacements.is_empty() {
            break;
        }

        rewrite_all_references(document, &replacements);
        for old_id in replacements.keys() {
            document.objects.remove(old_id);
        }
        total_deduplicated += replacements.len();
    }

    total_deduplicated
}

fn collect_trailer_direct_ids(document: &Document) -> HashSet<ObjectId> {
    let mut ids = HashSet::new();
    for key in [b"Root".as_slice(), b"Info", b"Encrypt"] {
        if let Ok(Object::Reference(id)) = document.trailer.get(key) {
            ids.insert(*id);
        }
    }
    ids
}

fn collect_forbidden_array_ids(document: &Document) -> HashSet<ObjectId> {
    const TREE_ARRAY_KEYS: [&[u8]; 7] = [
        b"Kids", b"Annots", b"Fields", b"CO", b"Names", b"Nums", b"Limits",
    ];
    let mut forbidden = HashSet::new();
    let mut stack: Vec<&Object> = document
        .trailer
        .iter()
        .map(|(_, v)| v)
        .chain(document.objects.values())
        .collect();
    while let Some(obj) = stack.pop() {
        match obj {
            Object::Dictionary(dict) | Object::Stream(lopdf::Stream { dict, .. }) => {
                for (key, value) in dict {
                    if TREE_ARRAY_KEYS.contains(&key.as_slice()) {
                        if let Object::Reference(id) = value {
                            forbidden.insert(*id);
                        }
                    }
                    stack.push(value);
                }
            }
            Object::Array(items) => stack.extend(items.iter()),
            _ => {}
        }
    }
    forbidden
}

fn collect_font_aux_array_ids(
    document: &Document,
    forbidden: &HashSet<ObjectId>,
) -> HashSet<ObjectId> {
    const FONT_ARRAY_KEYS: [&[u8]; 4] = [b"Widths", b"W", b"W2", b"DescendantFonts"];
    let mut ids = HashSet::new();
    for object in document.objects.values() {
        let Object::Dictionary(dict) = object else {
            continue;
        };
        if !dict.has_type(b"Font") {
            continue;
        }
        for key in FONT_ARRAY_KEYS {
            if let Ok(Object::Reference(id)) = dict.get(key) {
                if !forbidden.contains(id)
                    && matches!(document.objects.get(id), Some(Object::Array(_)))
                {
                    ids.insert(*id);
                }
            }
        }
    }
    ids
}

fn is_dedup_candidate(id: ObjectId, object: &Object, font_aux_arrays: &HashSet<ObjectId>) -> bool {
    match object {
        Object::Stream(stream) => {
            !matches!(stream.dict.get_type(), Ok(b"ObjStm" | b"XRef"))
                && !stream.dict.has(b"F")
                && !stream.dict.has(b"Parent")
        }
        Object::Dictionary(dict) => {
            if has_tree_or_identity_keys(dict) {
                return false;
            }
            dict.has_type(b"Font")
                || dict.has_type(b"FontDescriptor")
                || dict.has_type(b"Encoding")
                || dict.has_type(b"ExtGState")
                || is_cid_system_info(dict)
        }
        Object::Array(_) => font_aux_arrays.contains(&id),
        _ => false,
    }
}

fn has_tree_or_identity_keys(dict: &Dictionary) -> bool {
    const FORBIDDEN: [&[u8]; 10] = [
        b"Parent", b"Kids", b"Annots", b"Fields", b"Next", b"Prev", b"First", b"Last", b"Nums",
        b"Names",
    ];
    FORBIDDEN.iter().any(|key| dict.has(key))
}

fn is_cid_system_info(dict: &Dictionary) -> bool {
    !dict.has(b"Type")
        && dict.has(b"Registry")
        && dict.has(b"Ordering")
        && dict.has(b"Supplement")
        && dict.len() <= 4
}

pub(crate) fn rewrite_all_references(
    document: &mut Document,
    replacements: &HashMap<ObjectId, ObjectId>,
) {
    rewrite_dict_references(&mut document.trailer, replacements);
    for object in document.objects.values_mut() {
        rewrite_object_references(object, replacements);
    }
}

fn rewrite_dict_references(dict: &mut Dictionary, replacements: &HashMap<ObjectId, ObjectId>) {
    let mut stack: Vec<&mut Object> = dict.iter_mut().map(|(_, v)| v).collect();
    drain_rewrite_stack(&mut stack, replacements);
}

fn rewrite_object_references(object: &mut Object, replacements: &HashMap<ObjectId, ObjectId>) {
    let mut stack = vec![object];
    drain_rewrite_stack(&mut stack, replacements);
}

fn drain_rewrite_stack(stack: &mut Vec<&mut Object>, replacements: &HashMap<ObjectId, ObjectId>) {
    while let Some(obj) = stack.pop() {
        match obj {
            Object::Reference(id) => {
                if let Some(&new_id) = replacements.get(id) {
                    *id = new_id;
                }
            }
            Object::Array(items) => stack.extend(items.iter_mut()),
            Object::Dictionary(dict) => stack.extend(dict.iter_mut().map(|(_, v)| v)),
            Object::Stream(stream) => stack.extend(stream.dict.iter_mut().map(|(_, v)| v)),
            _ => {}
        }
    }
}

fn canonical_hash_object(object: &Object) -> Option<[u8; 32]> {
    let mut hasher = Sha256::new();
    match object {
        Object::Stream(stream) => {
            hasher.update([0xA1]);
            hash_dict(&mut hasher, &stream.dict, true, 0)?;
            hasher.update((stream.content.len() as u64).to_le_bytes());
            hasher.update(&stream.content);
        }
        Object::Dictionary(dict) => {
            hasher.update([0xA2]);
            hash_dict(&mut hasher, dict, false, 0)?;
        }
        Object::Array(_) => {
            hasher.update([0xA3]);
            hash_value(&mut hasher, object, 0)?;
        }
        _ => return None,
    }
    Some(hasher.finalize().into())
}

fn hash_dict(
    hasher: &mut Sha256,
    dict: &Dictionary,
    ignore_length: bool,
    depth: usize,
) -> Option<()> {
    if depth > MAX_NESTING_DEPTH {
        return None;
    }
    let mut entries: Vec<(&[u8], &Object)> = dict
        .iter()
        .filter(|(key, _)| !(ignore_length && key.as_slice() == b"Length"))
        .map(|(key, value)| (key.as_slice(), value))
        .collect();
    entries.sort_unstable_by_key(|(a, _)| *a);

    hasher.update([0x07]);
    hasher.update((entries.len() as u64).to_le_bytes());
    for (key, value) in entries {
        hasher.update((key.len() as u64).to_le_bytes());
        hasher.update(key);
        hash_value(hasher, value, depth + 1)?;
    }
    Some(())
}

fn hash_value(hasher: &mut Sha256, value: &Object, depth: usize) -> Option<()> {
    if depth > MAX_NESTING_DEPTH {
        return None;
    }
    match value {
        Object::Null => hasher.update([0x00]),
        Object::Boolean(b) => hasher.update([0x01, u8::from(*b)]),
        Object::Integer(n) => {
            hasher.update([0x02]);
            hasher.update(n.to_le_bytes());
        }
        Object::Real(r) => {
            if r.is_nan() {
                return None;
            }
            let bits = if *r == 0.0 {
                0.0_f64.to_bits()
            } else {
                r.to_bits()
            };
            hasher.update([0x03]);
            hasher.update(bits.to_le_bytes());
        }
        Object::Name(name) => {
            hasher.update([0x04]);
            hasher.update((name.len() as u64).to_le_bytes());
            hasher.update(name);
        }
        Object::String(bytes, fmt) => {
            let fmt_tag = match fmt {
                StringFormat::Literal => 0x00,
                StringFormat::Hexadecimal => 0x01,
            };
            hasher.update([0x05, fmt_tag]);
            hasher.update((bytes.len() as u64).to_le_bytes());
            hasher.update(bytes);
        }
        Object::Array(items) => {
            hasher.update([0x06]);
            hasher.update((items.len() as u64).to_le_bytes());
            for item in items {
                hash_value(hasher, item, depth + 1)?;
            }
        }
        Object::Dictionary(dict) => {
            hash_dict(hasher, dict, false, depth + 1)?;
        }
        Object::Stream(stream) => {
            hasher.update([0x08]);
            hash_dict(hasher, &stream.dict, true, depth + 1)?;
            hasher.update((stream.content.len() as u64).to_le_bytes());
            hasher.update(&stream.content);
        }
        Object::Reference((obj_num, gen_num)) => {
            hasher.update([0x09]);
            hasher.update(obj_num.to_le_bytes());
            hasher.update(gen_num.to_le_bytes());
        }
    }
    Some(())
}

fn canonical_object_eq(a: &Object, b: &Object) -> bool {
    match (a, b) {
        (Object::Stream(sa), Object::Stream(sb)) => {
            sa.content == sb.content && canonical_dict_eq(&sa.dict, &sb.dict, true, 0)
        }
        (Object::Dictionary(da), Object::Dictionary(db)) => canonical_dict_eq(da, db, false, 0),
        (Object::Array(aa), Object::Array(ab)) => {
            aa.len() == ab.len()
                && aa
                    .iter()
                    .zip(ab.iter())
                    .all(|(x, y)| canonical_value_eq(x, y, 0))
        }
        _ => false,
    }
}

fn canonical_dict_eq(a: &Dictionary, b: &Dictionary, ignore_length: bool, depth: usize) -> bool {
    if depth > MAX_NESTING_DEPTH {
        return false;
    }
    let count_a = a
        .iter()
        .filter(|(k, _)| !(ignore_length && k.as_slice() == b"Length"))
        .count();
    let count_b = b
        .iter()
        .filter(|(k, _)| !(ignore_length && k.as_slice() == b"Length"))
        .count();
    if count_a != count_b {
        return false;
    }
    for (key, val_a) in a {
        if ignore_length && key.as_slice() == b"Length" {
            continue;
        }
        let Ok(val_b) = b.get(key) else {
            return false;
        };
        if !canonical_value_eq(val_a, val_b, depth + 1) {
            return false;
        }
    }
    true
}

fn canonical_value_eq(a: &Object, b: &Object, depth: usize) -> bool {
    if depth > MAX_NESTING_DEPTH {
        return false;
    }
    match (a, b) {
        (Object::Null, Object::Null) => true,
        (Object::Boolean(x), Object::Boolean(y)) => x == y,
        (Object::Integer(x), Object::Integer(y)) => x == y,
        (Object::Real(x), Object::Real(y)) => !x.is_nan() && !y.is_nan() && x == y,
        (Object::Name(x), Object::Name(y)) => x == y,
        (Object::String(x, fx), Object::String(y, fy)) => fx == fy && x == y,
        (Object::Reference(x), Object::Reference(y)) => x == y,
        (Object::Array(x), Object::Array(y)) => {
            x.len() == y.len()
                && x.iter()
                    .zip(y.iter())
                    .all(|(xi, yi)| canonical_value_eq(xi, yi, depth + 1))
        }
        (Object::Dictionary(x), Object::Dictionary(y)) => canonical_dict_eq(x, y, false, depth + 1),
        (Object::Stream(x), Object::Stream(y)) => {
            x.content == y.content && canonical_dict_eq(&x.dict, &y.dict, true, depth + 1)
        }
        _ => false,
    }
}
