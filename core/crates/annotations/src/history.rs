use std::collections::{BTreeMap, HashSet, VecDeque};
use std::ops::Bound::{Excluded, Unbounded};

use lopdf::{Dictionary, Document, Object, ObjectId};

use crate::AnnotationError;

const LIMIT: usize = 100;
const BYTE_LIMIT: usize = 64 * 1024 * 1024;

pub(crate) struct History {
    undo: VecDeque<Change>,
    redo: VecDeque<Change>,
    byte_limit: usize,
}

impl Default for History {
    fn default() -> Self {
        Self::with_byte_limit(BYTE_LIMIT)
    }
}

impl History {
    fn with_byte_limit(byte_limit: usize) -> Self {
        Self {
            undo: VecDeque::new(),
            redo: VecDeque::new(),
            byte_limit,
        }
    }

    pub(crate) fn record(&mut self, change: Change) {
        self.redo.clear();
        self.push_undo(change);
    }

    pub(crate) fn can_undo(&self) -> bool {
        !self.undo.is_empty()
    }

    pub(crate) fn can_redo(&self) -> bool {
        !self.redo.is_empty()
    }

    pub(crate) fn undo(&mut self, document: &mut Document) -> bool {
        let Some(mut change) = self.undo.pop_back() else {
            return false;
        };
        change.swap(document);
        if change.bytes > self.byte_limit {
            // Later redo steps require this step to be replayed first.
            self.redo.clear();
        } else {
            self.redo.push_back(change);
            self.trim();
        }
        true
    }

    pub(crate) fn redo(&mut self, document: &mut Document) -> bool {
        let Some(mut change) = self.redo.pop_back() else {
            return false;
        };
        change.swap(document);
        self.push_undo(change);
        true
    }

    fn push_undo(&mut self, change: Change) {
        if change.bytes > self.byte_limit {
            // Older undo steps require this edit to be reversed first.
            self.undo.clear();
            return;
        }
        self.undo.push_back(change);
        self.trim();
    }

    fn trim(&mut self) {
        let mut bytes = self
            .undo
            .iter()
            .chain(&self.redo)
            .map(|change| change.bytes)
            .sum::<usize>();
        while bytes > self.byte_limit || self.undo.len() + self.redo.len() > LIMIT {
            // Keep a contiguous range of edits around the current document state.
            let Some(change) = self.undo.pop_front().or_else(|| self.redo.pop_front()) else {
                break;
            };
            bytes -= change.bytes;
        }
    }
}

/// Each entry holds the object on the inactive side of an edit. Swapping it
/// with the live object also prepares the reverse operation.
pub(crate) struct Change {
    objects: BTreeMap<ObjectId, Option<Object>>,
    max_id: u32,
    bytes: usize,
}

impl Change {
    fn swap(&mut self, document: &mut Document) {
        for (&id, saved) in &mut self.objects {
            let previous = match saved.take() {
                Some(object) => document.objects.insert(id, object),
                None => document.objects.remove(&id),
            };
            *saved = previous;
        }
        // The document holds the active side's max_id, just as it holds the active objects.
        std::mem::swap(&mut self.max_id, &mut document.max_id);
        self.measure();
    }

    fn measure(&mut self) {
        self.bytes = self.objects.values().fold(0, |total, object| {
            total
                .saturating_add(16)
                .saturating_add(object.as_ref().map_or(0, object_bytes))
        });
    }
}

fn object_bytes(object: &Object) -> usize {
    let payload = match object {
        Object::Name(bytes) | Object::String(bytes, _) => bytes.len(),
        Object::Array(items) => items.iter().fold(0usize, |total, item| {
            total.saturating_add(object_bytes(item))
        }),
        Object::Dictionary(dict) => dictionary_bytes(dict),
        Object::Stream(stream) => stream
            .content
            .len()
            .saturating_add(dictionary_bytes(&stream.dict)),
        _ => 0,
    };
    std::mem::size_of::<Object>().saturating_add(payload)
}

fn dictionary_bytes(dict: &Dictionary) -> usize {
    dict.iter().fold(0usize, |total, (key, value)| {
        total
            .saturating_add(key.len())
            .saturating_add(object_bytes(value))
    })
}

pub(crate) fn normalize_max_id(document: &mut Document) {
    if let Some((&(number, _), _)) = document.objects.last_key_value() {
        document.max_id = document.max_id.max(number);
    }
}

pub(crate) struct Edit {
    change: Change,
    reachable_before: HashSet<ObjectId>,
}

impl Edit {
    pub(crate) fn run<T>(
        document: &mut Document,
        action: impl FnOnce(&mut Document, &mut Self) -> Result<T, AnnotationError>,
    ) -> Result<(T, Change), AnnotationError> {
        // Raw document access and the free-function wrappers can bypass the constructors.
        let original_max_id = document.max_id;
        normalize_max_id(document);
        let max_id = document.max_id;
        let mut edit = Self {
            change: Change {
                objects: BTreeMap::new(),
                max_id,
                bytes: 0,
            },
            reachable_before: HashSet::new(),
        };
        let result = action(document, &mut edit);
        // Appearance generation only allocates fresh object numbers.
        for (&id, _) in document
            .objects
            .range((Excluded((max_id, u16::MAX)), Unbounded))
        {
            edit.change.objects.insert(id, None);
        }
        match result {
            Ok(value) => {
                edit.change.measure();
                Ok((value, edit.change))
            }
            Err(error) => {
                edit.change.swap(document);
                document.max_id = original_max_id;
                Err(error)
            }
        }
    }

    pub(crate) fn remember(&mut self, document: &Document, id: ObjectId) {
        self.change
            .objects
            .entry(id)
            .or_insert_with(|| document.objects.get(&id).cloned());
    }

    pub(crate) fn before_pruning_edit(&mut self, document: &mut Document) {
        self.reachable_before = document.traverse_objects(|_| {}).into_iter().collect();
    }

    pub(crate) fn remove(&mut self, document: &mut Document, id: ObjectId) {
        let object = document.objects.remove(&id);
        if self.reachable_before.contains(&id) {
            self.change.objects.entry(id).or_insert(object);
        }
    }

    pub(crate) fn prune(&mut self, document: &mut Document) {
        let reachable: HashSet<_> = document.traverse_objects(|_| {}).into_iter().collect();
        let unused: Vec<_> = document
            .objects
            .keys()
            .filter(|id| !reachable.contains(id))
            .copied()
            .collect();
        for id in unused {
            self.remove(document, id);
        }
    }
}

#[cfg(test)]
mod tests {
    use lopdf::Stream;

    use super::*;

    fn replace(document: &mut Document, value: Object) -> Result<Change, AnnotationError> {
        let (_, change) = Edit::run(document, |document, edit| {
            edit.remember(document, (1, 0));
            document.objects.insert((1, 0), value);
            Ok(())
        })?;
        Ok(change)
    }

    fn stream(bytes: usize) -> Object {
        Object::Stream(Stream::new(Dictionary::new(), vec![0; bytes]))
    }

    #[test]
    fn history_evicts_oldest_edit_at_byte_limit() -> Result<(), AnnotationError> {
        let mut document = Document::new();
        document.add_object(stream(128));
        let first = replace(&mut document, stream(128))?;
        let limit = first.bytes;
        let mut history = History::with_byte_limit(limit);
        history.record(first);
        assert!(history.can_undo());
        history.record(replace(&mut document, Object::Integer(2))?);

        assert!(history.undo(&mut document));
        assert!(!history.can_undo());
        assert_eq!(document.objects.get(&(1, 0)), Some(&stream(128)));
        assert!(history.redo(&mut document));
        assert_eq!(document.objects.get(&(1, 0)), Some(&Object::Integer(2)));
        Ok(())
    }

    #[test]
    fn oversized_edit_clears_undo_history() -> Result<(), AnnotationError> {
        let mut document = Document::new();
        document.add_object(Object::Integer(0));
        let first = replace(&mut document, stream(1024))?;
        let mut history = History::with_byte_limit(first.bytes);
        history.record(first);
        history.record(replace(&mut document, Object::Integer(2))?);

        assert!(!history.undo(&mut document));
        assert_eq!(document.objects.get(&(1, 0)), Some(&Object::Integer(2)));
        Ok(())
    }

    #[test]
    fn undo_drops_redo_when_swapped_objects_exceed_byte_limit() -> Result<(), AnnotationError> {
        let mut document = Document::new();
        document.add_object(Object::Integer(0));
        let change = replace(&mut document, stream(1024))?;
        let mut history = History::with_byte_limit(change.bytes);
        history.record(change);

        assert!(history.undo(&mut document));
        assert_eq!(document.objects.get(&(1, 0)), Some(&Object::Integer(0)));
        assert!(!history.redo(&mut document));
        Ok(())
    }
}
