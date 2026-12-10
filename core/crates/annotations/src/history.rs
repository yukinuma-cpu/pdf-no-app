use std::collections::{BTreeMap, HashSet, VecDeque};
use std::ops::Bound::{Excluded, Unbounded};

use lopdf::{Document, Object, ObjectId};

use crate::AnnotationError;

const LIMIT: usize = 100;

#[derive(Default)]
pub(crate) struct History {
    pub(crate) undo: VecDeque<Change>,
    pub(crate) redo: Vec<Change>,
}

impl History {
    pub(crate) fn record(&mut self, change: Change) {
        self.redo.clear();
        if self.undo.len() == LIMIT {
            self.undo.pop_front();
        }
        self.undo.push_back(change);
    }
}

/// Each entry holds the object on the inactive side of an edit. Swapping it
/// with the live object also prepares the reverse operation.
#[derive(Default)]
pub(crate) struct Change(BTreeMap<ObjectId, Option<Object>>);

impl Change {
    pub(crate) fn swap(&mut self, document: &mut Document) {
        for (&id, saved) in &mut self.0 {
            let previous = match saved.take() {
                Some(object) => document.objects.insert(id, object),
                None => document.objects.remove(&id),
            };
            *saved = previous;
        }
    }
}

#[derive(Default)]
pub(crate) struct Edit {
    change: Change,
    reachable_before: HashSet<ObjectId>,
}

impl Edit {
    pub(crate) fn run<T>(
        document: &mut Document,
        action: impl FnOnce(&mut Document, &mut Self) -> Result<T, AnnotationError>,
    ) -> Result<(T, Change), AnnotationError> {
        let max_id = document.max_id;
        let mut edit = Self::default();
        let result = action(document, &mut edit);
        // Appearance generation only allocates fresh object numbers.
        for (&id, _) in document
            .objects
            .range((Excluded((max_id, u16::MAX)), Unbounded))
        {
            edit.change.0.insert(id, None);
        }
        match result {
            Ok(value) => Ok((value, edit.change)),
            Err(error) => {
                edit.change.swap(document);
                document.max_id = max_id;
                Err(error)
            }
        }
    }

    pub(crate) fn remember(&mut self, document: &Document, id: ObjectId) {
        self.change
            .0
            .entry(id)
            .or_insert_with(|| document.objects.get(&id).cloned());
    }

    pub(crate) fn before_pruning_edit(&mut self, document: &mut Document) {
        self.reachable_before = document.traverse_objects(|_| {}).into_iter().collect();
    }

    pub(crate) fn remove(&mut self, document: &mut Document, id: ObjectId) {
        let object = document.objects.remove(&id);
        if self.reachable_before.contains(&id) {
            self.change.0.entry(id).or_insert(object);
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
