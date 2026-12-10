use std::collections::{BTreeMap, HashMap, HashSet};

use lopdf::{dictionary, Dictionary, Document, Object, ObjectId, StringFormat};
use pdfapp_core::editor::EditError;

use crate::{add_object, invalid, remap_references};

const MAX_OUTLINE_DEPTH: usize = 128;
const MAX_ACTION_DEPTH: usize = 64;
const MAX_ACTION_EXPANSIONS: usize = 256;
const MAX_TREE_NODES: usize = 65_536;

const SAFE_LINK_KEYS: [&[u8]; 14] = [
    b"Type",
    b"Subtype",
    b"Rect",
    b"Contents",
    b"NM",
    b"M",
    b"F",
    b"Border",
    b"BS",
    b"C",
    b"H",
    b"QuadPoints",
    b"AS",
    b"AP",
];

/// Collects and remaps navigation structures (Link annotations, named
/// destinations, and outlines) while extracting or merging pages.
pub(crate) struct NavigationBuilder {
    legacy_dests: BTreeMap<Vec<u8>, Object>,
    tree_dests: BTreeMap<Vec<u8>, Object>,
    outlines: Vec<OutlineNode>,
}

struct OutlineNode {
    title: Object,
    target: OutlineTarget,
    color: Option<Object>,
    flags: Option<Object>,
    open: bool,
    children: Vec<OutlineNode>,
}

enum OutlineTarget {
    None,
    Dest(Object),
    Action(Object),
}

struct SourceMapper<'a> {
    source: &'a Document,
    page_map: &'a HashMap<ObjectId, ObjectId>,
    legacy_name_map: HashMap<Vec<u8>, Vec<u8>>,
    tree_name_map: HashMap<Vec<u8>, Vec<u8>>,
}

impl NavigationBuilder {
    pub(crate) fn new() -> Self {
        Self {
            legacy_dests: BTreeMap::new(),
            tree_dests: BTreeMap::new(),
            outlines: Vec::new(),
        }
    }

    pub(crate) fn include_source(
        &mut self,
        output: &mut Document,
        source: &Document,
        selected_pages: &[(ObjectId, ObjectId)],
        page_map: &HashMap<ObjectId, ObjectId>,
        ids: &mut HashMap<ObjectId, ObjectId>,
        pending: &mut Vec<(ObjectId, ObjectId)>,
    ) -> Result<(), EditError> {
        let catalog = source.catalog().map_err(invalid)?;

        let mut mapper = SourceMapper {
            source,
            page_map,
            legacy_name_map: HashMap::new(),
            tree_name_map: HashMap::new(),
        };

        // 1. Collect surviving legacy /Dests and allocate collision-free names.
        let surviving_legacy = collect_legacy_dests(&mapper, catalog);
        let own_legacy: HashSet<Vec<u8>> = surviving_legacy.keys().cloned().collect();
        for (old_name, dest_obj) in surviving_legacy {
            let new_name = allocate_unique_name(&old_name, &self.legacy_dests, &own_legacy, false);
            self.legacy_dests.insert(new_name.clone(), dest_obj);
            mapper.legacy_name_map.insert(old_name, new_name);
        }

        // 2. Collect surviving /Names/Dests and allocate collision-free names.
        let surviving_tree = collect_tree_dests(&mapper, catalog);
        let own_tree: HashSet<Vec<u8>> = surviving_tree.keys().cloned().collect();
        for (old_name, dest_obj) in surviving_tree {
            let new_name = allocate_unique_name(&old_name, &self.tree_dests, &own_tree, true);
            self.tree_dests.insert(new_name.clone(), dest_obj);
            mapper.tree_name_map.insert(old_name, new_name);
        }

        // 3. Copy surviving Link annotations on each included page.
        for &(old_page_id, new_page_id) in selected_pages {
            copy_page_links(output, &mapper, old_page_id, new_page_id, ids, pending)?;
        }

        // 4. Collect surviving outlines for this source.
        if let Some(Object::Dictionary(outlines_root)) = optional(source, catalog, b"Outlines") {
            if let Ok(first) = outlines_root.get(b"First") {
                let mut visited = HashSet::new();
                let nodes = collect_outline_siblings(&mapper, first, &mut visited, 0);
                self.outlines.extend(nodes);
            }
        }

        Ok(())
    }

    pub(crate) fn finish(self, output: &mut Document) -> Result<(), EditError> {
        if !self.legacy_dests.is_empty() {
            let mut legacy = Dictionary::new();
            for (name, dest) in self.legacy_dests {
                legacy.set(name, dest);
            }
            let legacy_id = add_object(output, Object::Dictionary(legacy))?;
            output
                .catalog_mut()
                .map_err(invalid)?
                .set("Dests", legacy_id);
        }

        if !self.tree_dests.is_empty() {
            let mut entries = Vec::with_capacity(self.tree_dests.len() * 2);
            for (name, dest) in self.tree_dests {
                entries.push(pdf_string(name));
                entries.push(dest);
            }
            let dests_tree = add_object(output, dictionary! { "Names" => entries }.into())?;
            let names = add_object(output, dictionary! { "Dests" => dests_tree }.into())?;
            output.catalog_mut().map_err(invalid)?.set("Names", names);
        }

        if !self.outlines.is_empty() {
            let root_id = add_object(output, Object::Null)?;
            if let Some((first_id, last_id, visible)) =
                write_outline_siblings(output, root_id, &self.outlines)?
            {
                output.objects.insert(
                    root_id,
                    dictionary! {
                        "Type" => "Outlines",
                        "First" => first_id,
                        "Last" => last_id,
                        "Count" => visible as i64,
                    }
                    .into(),
                );
                output
                    .catalog_mut()
                    .map_err(invalid)?
                    .set("Outlines", root_id);
            }
        }

        Ok(())
    }
}

impl SourceMapper<'_> {
    fn remap_explicit_dest(&self, obj: &Object) -> Option<Object> {
        let (_, value) = self.source.dereference(obj).ok()?;
        let items = value.as_array().ok()?;
        let [page, kind, rest @ ..] = items.as_slice() else {
            return None;
        };
        let old_page_id = self.source.dereference(page).ok()?.0?;
        let &new_page_id = self.page_map.get(&old_page_id)?;
        let kind_name = self.source.dereference(kind).ok()?.1.as_name().ok()?;

        let mut remapped = Vec::with_capacity(items.len());
        remapped.push(Object::Reference(new_page_id));
        remapped.push(Object::Name(kind_name.to_vec()));
        for param in rest {
            let resolved = self.source.dereference(param).ok()?.1;
            match resolved {
                Object::Null
                | Object::Integer(_)
                | Object::Real(_)
                | Object::Boolean(_)
                | Object::Name(_) => remapped.push(resolved.clone()),
                _ => return None,
            }
        }
        Some(Object::Array(remapped))
    }

    fn remap_named_dest_target(&self, obj: &Object) -> Option<Object> {
        let (_, value) = self.source.dereference(obj).ok()?;
        match value {
            Object::Dictionary(dict) => {
                let d = dict.get(b"D").ok()?;
                let remapped = self.remap_explicit_dest(d)?;
                Some(Object::Dictionary(dictionary! { "D" => remapped }))
            }
            _ => self.remap_explicit_dest(value),
        }
    }

    fn remap_dest(&self, obj: &Object) -> Option<Object> {
        let (_, value) = self.source.dereference(obj).ok()?;
        match value {
            Object::Name(name) => self
                .legacy_name_map
                .get(name)
                .map(|new_name| Object::Name(new_name.clone())),
            Object::String(name, fmt) => self
                .tree_name_map
                .get(name)
                .map(|new_name| Object::String(new_name.clone(), *fmt)),
            Object::Array(_) => self.remap_explicit_dest(value),
            _ => None,
        }
    }

    fn remap_action(&self, obj: &Object) -> Option<Object> {
        let mut state = ActionRemapState {
            visiting: HashSet::new(),
            remaining: MAX_ACTION_EXPANSIONS,
        };
        self.remap_action_with_state(obj, &mut state, 0)
    }

    fn remap_action_with_state(
        &self,
        obj: &Object,
        state: &mut ActionRemapState,
        depth: usize,
    ) -> Option<Object> {
        if depth >= MAX_ACTION_DEPTH || state.remaining == 0 {
            return None;
        }
        state.remaining -= 1;
        let (id, value) = self.source.dereference(obj).ok()?;
        if let Some(id) = id {
            if !state.visiting.insert(id) {
                return None;
            }
        }
        let result = self.remap_action_inner(value, state, depth);
        if let Some(id) = id {
            state.visiting.remove(&id);
        }
        result
    }

    fn remap_action_inner(
        &self,
        value: &Object,
        state: &mut ActionRemapState,
        depth: usize,
    ) -> Option<Object> {
        let dict = value.as_dict().ok()?;
        let action_type = dict.get_deref(b"S", self.source).ok()?.as_name().ok()?;
        let mut new_action = match action_type {
            b"GoTo" => {
                let d = dict.get(b"D").ok()?;
                let remapped_d = self.remap_dest(d)?;
                dictionary! { "S" => "GoTo", "D" => remapped_d }
            }
            b"URI" => {
                let Object::String(uri, fmt) = dict.get_deref(b"URI", self.source).ok()? else {
                    return None;
                };
                let mut action = dictionary! {
                    "S" => "URI",
                    "URI" => Object::String(uri.clone(), *fmt),
                };
                if let Ok(Object::Boolean(is_map)) = dict.get_deref(b"IsMap", self.source) {
                    action.set("IsMap", *is_map);
                }
                action
            }
            _ => return None,
        };
        if matches!(
            dict.get_deref(b"Type", self.source)
                .and_then(Object::as_name),
            Ok(b"Action")
        ) {
            new_action.set("Type", "Action");
        }
        if let Some(next) = self.remap_next(dict, state, depth + 1) {
            new_action.set("Next", next);
        }
        Some(Object::Dictionary(new_action))
    }

    fn remap_next(
        &self,
        action_dict: &Dictionary,
        state: &mut ActionRemapState,
        next_depth: usize,
    ) -> Option<Object> {
        if next_depth >= MAX_ACTION_DEPTH || state.remaining == 0 {
            return None;
        }
        let next_raw = action_dict.get(b"Next").ok()?;
        let (_, resolved) = self.source.dereference(next_raw).ok()?;
        if resolved.is_null() {
            return None;
        }
        match resolved {
            Object::Array(items) => {
                let mut kept = Vec::new();
                for item in items {
                    if state.remaining == 0 {
                        break;
                    }
                    if let Some(remapped) = self.remap_action_with_state(item, state, next_depth) {
                        kept.push(remapped);
                    }
                }
                match kept.len() {
                    0 => None,
                    1 => kept.into_iter().next(),
                    _ => Some(Object::Array(kept)),
                }
            }
            _ => self.remap_action_with_state(next_raw, state, next_depth),
        }
    }
}

struct ActionRemapState {
    visiting: HashSet<ObjectId>,
    remaining: usize,
}

fn collect_legacy_dests(
    mapper: &SourceMapper<'_>,
    catalog: &Dictionary,
) -> BTreeMap<Vec<u8>, Object> {
    let mut result = BTreeMap::new();
    let Some(Object::Dictionary(dests)) = optional(mapper.source, catalog, b"Dests") else {
        return result;
    };
    for (name, value) in dests.iter() {
        if let Some(remapped) = mapper.remap_named_dest_target(value) {
            result.insert(name.clone(), remapped);
        }
    }
    result
}

fn collect_tree_dests(
    mapper: &SourceMapper<'_>,
    catalog: &Dictionary,
) -> BTreeMap<Vec<u8>, Object> {
    let mut result = BTreeMap::new();
    let Some(Object::Dictionary(names)) = optional(mapper.source, catalog, b"Names") else {
        return result;
    };
    let Ok(dests_root) = names.get(b"Dests") else {
        return result;
    };
    let mut pending = vec![dests_root];
    let mut visited = HashSet::new();
    let mut visited_nodes = 0usize;
    while let Some(node_ref) = pending.pop() {
        visited_nodes += 1;
        if visited_nodes > MAX_TREE_NODES {
            break;
        }
        let Ok((id, node_val)) = mapper.source.dereference(node_ref) else {
            continue;
        };
        if id.is_some_and(|id| !visited.insert(id)) {
            continue;
        }
        let Ok(node) = node_val.as_dict() else {
            continue;
        };
        if let Ok(kids_raw) = node.get(b"Kids") {
            if let Ok((kids_id, Object::Array(kids))) = mapper.source.dereference(kids_raw) {
                if kids_id.is_none_or(|id| visited.insert(id)) {
                    pending.extend(kids.iter().rev());
                }
            }
        }
        if let Some(Object::Array(pairs)) = optional(mapper.source, node, b"Names") {
            let (chunks, _) = pairs.as_chunks::<2>();
            for [key, value] in chunks {
                let Ok((_, Object::String(name, _))) = mapper.source.dereference(key) else {
                    continue;
                };
                if let Some(remapped) = mapper.remap_named_dest_target(value) {
                    result.insert(name.clone(), remapped);
                }
            }
        }
    }
    result
}

fn allocate_unique_name(
    original: &[u8],
    used: &BTreeMap<Vec<u8>, Object>,
    source_own: &HashSet<Vec<u8>>,
    allow_utf16be: bool,
) -> Vec<u8> {
    if !used.contains_key(original) {
        return original.to_vec();
    }
    let mut suffix: usize = 2;
    loop {
        let candidate = append_suffix(original, suffix, allow_utf16be);
        if !used.contains_key(&candidate) && !source_own.contains(&candidate) {
            return candidate;
        }
        suffix = suffix.saturating_add(1);
    }
}

fn append_suffix(base: &[u8], suffix: usize, allow_utf16be: bool) -> Vec<u8> {
    let tag = format!("_{suffix}");
    if allow_utf16be && base.len() >= 2 && base.starts_with(&[0xFE, 0xFF]) && base.len() & 1 == 0 {
        let mut out = Vec::with_capacity(base.len() + tag.len() * 2);
        out.extend_from_slice(base);
        for byte in tag.bytes() {
            out.push(0);
            out.push(byte);
        }
        out
    } else {
        let mut out = Vec::with_capacity(base.len() + tag.len());
        out.extend_from_slice(base);
        out.extend_from_slice(tag.as_bytes());
        out
    }
}

fn copy_page_links(
    output: &mut Document,
    mapper: &SourceMapper<'_>,
    old_page_id: ObjectId,
    new_page_id: ObjectId,
    ids: &mut HashMap<ObjectId, ObjectId>,
    pending: &mut Vec<(ObjectId, ObjectId)>,
) -> Result<(), EditError> {
    let source_page = mapper.source.get_dictionary(old_page_id).map_err(invalid)?;
    let Some(Object::Array(annots)) = optional(mapper.source, source_page, b"Annots") else {
        return Ok(());
    };

    let mut new_annots = Vec::new();
    for annot_obj in annots {
        let Ok((_, value)) = mapper.source.dereference(annot_obj) else {
            continue;
        };
        let Ok(annot) = value.as_dict() else {
            continue;
        };
        if !matches!(
            annot
                .get_deref(b"Subtype", mapper.source)
                .and_then(Object::as_name),
            Ok(b"Link")
        ) {
            continue;
        }

        let new_dest = annot
            .get(b"Dest")
            .ok()
            .filter(|v| !is_null(mapper.source, v))
            .and_then(|v| mapper.remap_dest(v));
        let new_action = annot
            .get(b"A")
            .ok()
            .filter(|v| !is_null(mapper.source, v))
            .and_then(|v| mapper.remap_action(v));

        if new_dest.is_none() && new_action.is_none() {
            continue;
        }

        let mut copied = Dictionary::new();
        for key in SAFE_LINK_KEYS {
            if let Ok(val) = annot.get(key) {
                let mut cloned = val.clone();
                remap_references(output, &mut cloned, ids, pending)?;
                copied.set(key.to_vec(), cloned);
            }
        }
        if annot
            .get(b"P")
            .ok()
            .is_some_and(|v| !is_null(mapper.source, v))
        {
            copied.set("P", Object::Reference(new_page_id));
        }
        if let Some(dest) = new_dest {
            copied.set("Dest", dest);
        }
        if let Some(action) = new_action {
            copied.set("A", action);
        }

        let annot_id = add_object(output, Object::Dictionary(copied))?;
        new_annots.push(Object::Reference(annot_id));
    }

    if !new_annots.is_empty() {
        output
            .get_dictionary_mut(new_page_id)
            .map_err(invalid)?
            .set("Annots", Object::Array(new_annots));
    }
    Ok(())
}

fn collect_outline_siblings(
    mapper: &SourceMapper<'_>,
    first: &Object,
    visited: &mut HashSet<ObjectId>,
    depth: usize,
) -> Vec<OutlineNode> {
    if depth >= MAX_OUTLINE_DEPTH {
        return Vec::new();
    }
    let mut nodes = Vec::new();
    let mut current = Some(first);
    while let Some(item_ref) = current {
        let Ok((id, value)) = mapper.source.dereference(item_ref) else {
            break;
        };
        if let Some(id) = id {
            if !visited.insert(id) {
                break;
            }
        }
        let Ok(item) = value.as_dict() else {
            break;
        };
        let next = item.get(b"Next").ok();

        let children = item
            .get(b"First")
            .ok()
            .filter(|v| !is_null(mapper.source, v))
            .map(|child| collect_outline_siblings(mapper, child, visited, depth + 1))
            .unwrap_or_default();

        let raw_dest = item
            .get(b"Dest")
            .ok()
            .filter(|v| !is_null(mapper.source, v));
        let raw_action = item.get(b"A").ok().filter(|v| !is_null(mapper.source, v));
        let had_target = raw_dest.is_some() || raw_action.is_some();

        let remapped_target = if let Some(dest) = raw_dest.and_then(|v| mapper.remap_dest(v)) {
            OutlineTarget::Dest(dest)
        } else if let Some(action) = raw_action.and_then(|v| mapper.remap_action(v)) {
            OutlineTarget::Action(action)
        } else {
            OutlineTarget::None
        };

        let keep_self = match (&remapped_target, had_target) {
            (OutlineTarget::Dest(_) | OutlineTarget::Action(_), _) => true,
            (OutlineTarget::None, false) => !children.is_empty(),
            (OutlineTarget::None, true) => false,
        };

        if keep_self {
            let title = optional(mapper.source, item, b"Title")
                .and_then(|obj| match obj {
                    Object::String(bytes, fmt) => Some(Object::String(bytes.clone(), *fmt)),
                    _ => None,
                })
                .unwrap_or_else(|| Object::string_literal(""));
            let color = extract_outline_color(mapper.source, item);
            let flags = optional(mapper.source, item, b"F")
                .and_then(|obj| obj.as_i64().ok())
                .map(Object::Integer);
            let open = optional(mapper.source, item, b"Count")
                .and_then(|obj| obj.as_i64().ok())
                .is_none_or(|count| count >= 0);

            nodes.push(OutlineNode {
                title,
                target: remapped_target,
                color,
                flags,
                open,
                children,
            });
        } else {
            // Target pointed to an excluded page: promote any surviving children.
            nodes.extend(children);
        }

        current = next;
    }
    nodes
}

fn extract_outline_color(source: &Document, item: &Dictionary) -> Option<Object> {
    let Object::Array(components) = optional(source, item, b"C")? else {
        return None;
    };
    if components.len() != 3 {
        return None;
    }
    let mut color = Vec::with_capacity(3);
    for component in components {
        let resolved = source.dereference(component).ok()?.1;
        match resolved {
            Object::Integer(_) | Object::Real(_) => color.push(resolved.clone()),
            _ => return None,
        }
    }
    Some(Object::Array(color))
}

fn write_outline_siblings(
    output: &mut Document,
    parent_id: ObjectId,
    nodes: &[OutlineNode],
) -> Result<Option<(ObjectId, ObjectId, usize)>, EditError> {
    if nodes.is_empty() {
        return Ok(None);
    }
    let mut node_ids = Vec::with_capacity(nodes.len());
    for _ in nodes {
        node_ids.push(add_object(output, Object::Null)?);
    }

    let mut visible_total = 0usize;
    for (index, node) in nodes.iter().enumerate() {
        let id = node_ids[index];
        let mut dict = dictionary! {
            "Title" => node.title.clone(),
            "Parent" => parent_id,
        };
        if index > 0 {
            dict.set("Prev", node_ids[index - 1]);
        }
        if index + 1 < node_ids.len() {
            dict.set("Next", node_ids[index + 1]);
        }
        match &node.target {
            OutlineTarget::None => {}
            OutlineTarget::Dest(dest) => dict.set("Dest", dest.clone()),
            OutlineTarget::Action(action) => dict.set("A", action.clone()),
        }
        if let Some(color) = &node.color {
            dict.set("C", color.clone());
        }
        if let Some(flags) = &node.flags {
            dict.set("F", flags.clone());
        }

        visible_total += 1;
        if let Some((first_child, last_child, child_visible)) =
            write_outline_siblings(output, id, &node.children)?
        {
            dict.set("First", first_child);
            dict.set("Last", last_child);
            let count = child_visible as i64;
            if node.open {
                dict.set("Count", count);
                visible_total += child_visible;
            } else {
                dict.set("Count", -count);
            }
        }

        output.objects.insert(id, Object::Dictionary(dict));
    }

    let first = node_ids[0];
    let last = node_ids[node_ids.len() - 1];
    Ok(Some((first, last, visible_total)))
}

fn optional<'a>(document: &'a Document, dict: &'a Dictionary, key: &[u8]) -> Option<&'a Object> {
    let value = dict.get(key).ok()?;
    let (_, resolved) = document.dereference(value).ok()?;
    (!resolved.is_null()).then_some(resolved)
}

fn is_null(document: &Document, value: &Object) -> bool {
    document
        .dereference(value)
        .ok()
        .is_some_and(|(_, resolved)| resolved.is_null())
}

fn pdf_string(bytes: Vec<u8>) -> Object {
    let format =
        if bytes.starts_with(&[0xFE, 0xFF]) || bytes.iter().any(|&b| !(0x20..0x7F).contains(&b)) {
            StringFormat::Hexadecimal
        } else {
            StringFormat::Literal
        };
    Object::String(bytes, format)
}
