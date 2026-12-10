use std::collections::{BTreeMap, HashSet};

use lopdf::{dictionary, Dictionary, Document, Object, ObjectId};

const MAX_TREE_NODES: usize = 65_536;

struct PageLabels {
    root_id: Option<ObjectId>,
    ranges: Vec<(usize, Dictionary)>,
}

#[derive(Clone, Copy, PartialEq, Eq)]
struct PageLabelSlot {
    range_idx: usize,
    offset: usize,
}

/// Adjust Catalog /PageLabels after rotating pages (clamps any out-of-range
/// start indices while leaving valid ranges untouched).
pub(crate) fn adjust_for_rotate(document: &mut Document, page_count: usize) {
    let Some(labels) = read_page_labels(document) else {
        return;
    };
    if labels.ranges.iter().all(|(start, _)| *start < page_count) {
        return;
    }
    let map = build_range_map(page_count, &labels.ranges);
    let rebuilt = rebuild_from_page_ranges(&labels.ranges, &map);
    write_page_labels(document, labels.root_id, rebuilt);
}

/// Adjust Catalog /PageLabels after deleting pages.
/// `kept_indices` lists the surviving 0-based page indices from before deletion.
pub(crate) fn adjust_for_delete(
    document: &mut Document,
    old_page_count: usize,
    kept_indices: &[usize],
) {
    let Some(labels) = read_page_labels(document) else {
        return;
    };
    let map = build_range_map(old_page_count, &labels.ranges);
    let new_page_ranges: Vec<Option<usize>> = kept_indices
        .iter()
        .map(|&old_idx| map.get(old_idx).copied().flatten())
        .collect();
    let rebuilt = rebuild_from_page_ranges(&labels.ranges, &new_page_ranges);
    write_page_labels(document, labels.root_id, rebuilt);
}

/// Adjust Catalog /PageLabels after reordering pages.
/// `order[new_idx]` is the 0-based page index from before reordering.
/// Preserves each page's original within-range offset so splitting or
/// internally reordering a numbered range emits entries with adjusted `/St`.
pub(crate) fn adjust_for_reorder(document: &mut Document, old_page_count: usize, order: &[usize]) {
    let Some(labels) = read_page_labels(document) else {
        return;
    };
    let slots = build_slot_map(old_page_count, &labels.ranges);
    let reordered_slots: Vec<Option<PageLabelSlot>> = order
        .iter()
        .map(|&old_idx| slots.get(old_idx).copied().flatten())
        .collect();
    let rebuilt = rebuild_from_page_slots(&labels.ranges, &reordered_slots);
    write_page_labels(document, labels.root_id, rebuilt);
}

/// Adjust Catalog /PageLabels after inserting a blank page at `insert_index`.
/// The inserted page joins the immediately preceding range (or the first range
/// when inserted at index 0).
pub(crate) fn adjust_for_insert(
    document: &mut Document,
    old_page_count: usize,
    insert_index: usize,
) {
    let Some(labels) = read_page_labels(document) else {
        return;
    };
    let mut map = build_range_map(old_page_count, &labels.ranges);
    let inherited = map.get(insert_index.saturating_sub(1)).copied().flatten();
    map.insert(insert_index, inherited);
    let rebuilt = rebuild_from_page_ranges(&labels.ranges, &map);
    write_page_labels(document, labels.root_id, rebuilt);
}

fn read_page_labels(document: &Document) -> Option<PageLabels> {
    let catalog = document.catalog().ok()?;
    let raw = catalog.get(b"PageLabels").ok()?;
    let (root_id, root_val) = document.dereference(raw).ok()?;
    if root_val.is_null() {
        return None;
    }

    let mut entries = BTreeMap::new();
    let mut pending = vec![raw];
    let mut visited = HashSet::new();
    let mut visited_nodes = 0usize;
    while let Some(node_ref) = pending.pop() {
        visited_nodes += 1;
        if visited_nodes > MAX_TREE_NODES {
            break;
        }
        let Ok((id, node_val)) = document.dereference(node_ref) else {
            continue;
        };
        if id.is_some_and(|id| !visited.insert(id)) {
            continue;
        }
        let Ok(node) = node_val.as_dict() else {
            continue;
        };
        if let Ok(kids_raw) = node.get(b"Kids") {
            if let Ok((kids_id, Object::Array(kids))) = document.dereference(kids_raw) {
                if kids_id.is_none_or(|id| visited.insert(id)) {
                    pending.extend(kids.iter().rev());
                }
            }
        }
        if let Ok(Object::Array(nums)) = node.get_deref(b"Nums", document) {
            let (chunks, _) = nums.as_chunks::<2>();
            for [key_obj, val_obj] in chunks {
                let Ok((_, Object::Integer(raw_key))) = document.dereference(key_obj) else {
                    continue;
                };
                let Ok(start) = usize::try_from(*raw_key) else {
                    continue;
                };
                let Ok((_, Object::Dictionary(dict))) = document.dereference(val_obj) else {
                    continue;
                };
                entries.insert(start, clean_label_dict(document, dict));
            }
        }
    }

    Some(PageLabels {
        root_id,
        ranges: entries.into_iter().collect(),
    })
}

fn clean_label_dict(document: &Document, dict: &Dictionary) -> Dictionary {
    let mut clean = Dictionary::new();
    for (key, value) in dict.iter() {
        let Ok((_, resolved)) = document.dereference(value) else {
            continue;
        };
        match resolved {
            Object::Name(_)
            | Object::String(_, _)
            | Object::Integer(_)
            | Object::Real(_)
            | Object::Boolean(_) => clean.set(key.clone(), resolved.clone()),
            _ => {}
        }
    }
    clean
}

fn build_range_map(old_page_count: usize, ranges: &[(usize, Dictionary)]) -> Vec<Option<usize>> {
    let mut map = vec![None; old_page_count];
    for (range_idx, (start, _)) in ranges.iter().enumerate() {
        if *start >= old_page_count {
            break;
        }
        let end = ranges
            .get(range_idx + 1)
            .map_or(old_page_count, |(next_start, _)| {
                (*next_start).min(old_page_count)
            });
        for slot in &mut map[*start..end] {
            *slot = Some(range_idx);
        }
    }
    map
}

fn build_slot_map(
    old_page_count: usize,
    ranges: &[(usize, Dictionary)],
) -> Vec<Option<PageLabelSlot>> {
    let mut map = vec![None; old_page_count];
    for (range_idx, (start, _)) in ranges.iter().enumerate() {
        if *start >= old_page_count {
            break;
        }
        let end = ranges
            .get(range_idx + 1)
            .map_or(old_page_count, |(next_start, _)| {
                (*next_start).min(old_page_count)
            });
        for (offset, slot) in map[*start..end].iter_mut().enumerate() {
            *slot = Some(PageLabelSlot { range_idx, offset });
        }
    }
    map
}

fn rebuild_from_page_ranges(
    ranges: &[(usize, Dictionary)],
    new_page_ranges: &[Option<usize>],
) -> Vec<(usize, Dictionary)> {
    let mut result = Vec::new();
    let mut current: Option<usize> = None;
    for (new_idx, &range_opt) in new_page_ranges.iter().enumerate() {
        match range_opt {
            Some(range_idx) => {
                if current != Some(range_idx) {
                    result.push((new_idx, ranges[range_idx].1.clone()));
                    current = Some(range_idx);
                }
            }
            None => current = None,
        }
    }
    result
}

fn rebuild_from_page_slots(
    ranges: &[(usize, Dictionary)],
    new_page_slots: &[Option<PageLabelSlot>],
) -> Vec<(usize, Dictionary)> {
    let mut result = Vec::new();
    let mut active: Option<(usize, usize)> = None;
    for (new_idx, &slot_opt) in new_page_slots.iter().enumerate() {
        match slot_opt {
            Some(PageLabelSlot { range_idx, offset }) => {
                let base_dict = &ranges[range_idx].1;
                let numbered = base_dict.has(b"S");
                let continues = match active {
                    Some((cur_range, expected_offset)) if cur_range == range_idx => {
                        !numbered || offset == expected_offset
                    }
                    _ => false,
                };
                if continues {
                    if numbered {
                        active = Some((range_idx, offset.saturating_add(1)));
                    }
                } else {
                    result.push((new_idx, label_dict_at_offset(base_dict, offset)));
                    let next_offset = if numbered {
                        offset.saturating_add(1)
                    } else {
                        0
                    };
                    active = Some((range_idx, next_offset));
                }
            }
            None => active = None,
        }
    }
    result
}

fn label_dict_at_offset(base: &Dictionary, offset: usize) -> Dictionary {
    let mut dict = base.clone();
    if !dict.has(b"S") {
        return dict;
    }
    let base_st = dict
        .get(b"St")
        .and_then(Object::as_i64)
        .ok()
        .filter(|&st| st >= 1)
        .unwrap_or(1);
    let adjusted = base_st.saturating_add(i64::try_from(offset).unwrap_or(i64::MAX));
    if offset > 0 || dict.has(b"St") {
        dict.set("St", adjusted);
    }
    dict
}

fn write_page_labels(
    document: &mut Document,
    root_id: Option<ObjectId>,
    entries: Vec<(usize, Dictionary)>,
) {
    if entries.is_empty() {
        if let Ok(catalog) = document.catalog_mut() {
            catalog.remove(b"PageLabels");
        }
        return;
    }

    let mut nums = Vec::with_capacity(entries.len() * 2);
    for (start, dict) in entries {
        nums.push(Object::Integer(start as i64));
        nums.push(Object::Dictionary(dict));
    }
    let tree = dictionary! { "Nums" => nums };
    if let Some(id) = root_id {
        document.objects.insert(id, tree.into());
    } else if let Ok(catalog) = document.catalog_mut() {
        catalog.set("PageLabels", tree);
    }
}
