use std::collections::{HashMap, HashSet};

use lopdf::{DecompressError, Dictionary, Document, LoadOptions, Object, ObjectId, Stream};
use sha2::{Digest, Sha256};

use crate::streams::{decode_stream_for_verification, DecodeError, VerificationPayload};
use crate::Error;

/// A reachable object graph whose stream bodies are replaced by SHA-256 digests.
pub(crate) struct DocumentSnapshot {
    roots: Dictionary,
    objects: HashMap<ObjectId, Object>,
    pages: usize,
}

impl DocumentSnapshot {
    pub(crate) fn capture(
        document: &Document,
        max_stream: usize,
        max_total: usize,
        is_output: bool,
    ) -> Result<Self, Error> {
        let pages = collect_page_ids_in_order(document, is_output)?.len();
        let mut roots = Dictionary::new();
        let mut capture = GraphCapture {
            document,
            max_stream,
            max_total,
            remaining: max_total,
            is_output,
            pending: Vec::new(),
        };
        for key in [b"Root".as_slice(), b"Info"] {
            if let Ok(value) = document.trailer.get(key) {
                roots.set(key.to_vec(), capture.object(value)?);
            }
        }
        let mut objects = HashMap::new();
        while let Some(id) = capture.pending.pop() {
            if let std::collections::hash_map::Entry::Vacant(entry) = objects.entry(id) {
                let object = document.objects.get(&id).ok_or_else(|| {
                    map_struct_err(format!("missing referenced object {id:?}"), is_output)
                })?;
                entry.insert(capture.object(object)?);
            }
        }
        Ok(Self {
            roots,
            objects,
            pages,
        })
    }

    fn matches(&self, other: &Self) -> bool {
        let mut pending = Vec::new();
        let mut visited = HashSet::new();
        if !pair_dicts(&self.roots, &other.roots, &mut pending) {
            return false;
        }
        while let Some((left, right)) = pending.pop() {
            match (left, right) {
                (Object::Reference(a), Object::Reference(b)) => {
                    // Deduplication may map several input IDs to one output ID.
                    if visited.insert((*a, *b)) {
                        let (Some(left), Some(right)) = (self.objects.get(a), other.objects.get(b))
                        else {
                            return false;
                        };
                        pending.push((left, right));
                    }
                }
                (Object::Array(a), Object::Array(b)) if a.len() == b.len() => {
                    pending.extend(a.iter().zip(b));
                }
                (Object::Dictionary(a), Object::Dictionary(b)) => {
                    if !pair_dicts(a, b, &mut pending) {
                        return false;
                    }
                }
                (Object::Stream(a), Object::Stream(b)) => {
                    if a.content != b.content || !pair_dicts(&a.dict, &b.dict, &mut pending) {
                        return false;
                    }
                }
                (Object::Real(a), Object::Integer(b)) | (Object::Integer(b), Object::Real(a))
                    if *a == *b as f64 => {}
                (Object::String(a, _), Object::String(b, _)) if a == b => {}
                (
                    Object::Reference(_)
                    | Object::Array(_)
                    | Object::Dictionary(_)
                    | Object::Stream(_),
                    _,
                ) => {
                    return false;
                }
                _ if left == right => {}
                _ => return false,
            }
        }
        true
    }
}

fn pair_dicts<'a>(
    left: &'a Dictionary,
    right: &'a Dictionary,
    pending: &mut Vec<(&'a Object, &'a Object)>,
) -> bool {
    left.len() == right.len()
        && left.iter().all(|(key, value)| {
            let Ok(other) = right.get(key) else {
                return false;
            };
            pending.push((value, other));
            true
        })
}

struct GraphCapture<'a> {
    document: &'a Document,
    max_stream: usize,
    max_total: usize,
    remaining: usize,
    is_output: bool,
    pending: Vec<ObjectId>,
}

impl GraphCapture<'_> {
    fn object(&mut self, object: &Object) -> Result<Object, Error> {
        Ok(match object {
            Object::Reference(id) => {
                self.pending.push(*id);
                Object::Reference(*id)
            }
            Object::Array(items) => Object::Array(
                items
                    .iter()
                    .map(|item| self.object(item))
                    .collect::<Result<_, _>>()?,
            ),
            Object::Dictionary(dict) => Object::Dictionary(self.dict(dict, &[])?),
            Object::Stream(stream) => Object::Stream(self.stream(stream)?),
            other => other.clone(),
        })
    }

    fn dict(&mut self, dict: &Dictionary, skip: &[&[u8]]) -> Result<Dictionary, Error> {
        let mut result = Dictionary::new();
        for (key, value) in dict {
            if !skip.contains(&key.as_slice()) {
                result.set(key.clone(), self.object(value)?);
            }
        }
        Ok(result)
    }

    fn stream(&mut self, stream: &Stream) -> Result<Stream, Error> {
        let limit = self.max_stream.min(self.remaining);
        let decoded = decode_stream_for_verification(self.document, stream, limit).map_err(
            |err| match err {
                DecodeError::LimitExceeded { .. } if self.remaining < self.max_stream => {
                    Error::TotalDecompressionLimitExceeded {
                        limit: self.max_total,
                    }
                }
                DecodeError::LimitExceeded { limit } => Error::DecompressionLimitExceeded { limit },
                DecodeError::UnsupportedOrCorrupt if self.is_output => {
                    Error::ContentMismatch("failed to decode a reachable stream".to_owned())
                }
                DecodeError::UnsupportedOrCorrupt => {
                    Error::InvalidPdf("failed to decode a reachable stream".to_owned())
                }
            },
        )?;
        let (digest, skip): (Vec<u8>, &[&[u8]]) = match decoded {
            VerificationPayload::Plain(bytes) => {
                self.remaining -= bytes.len();
                let mut digest = vec![1];
                digest.extend_from_slice(&Sha256::digest(bytes));
                (digest, &[b"Length", b"Filter", b"DecodeParms", b"DP"])
            }
            VerificationPayload::Preserved(bytes) => {
                self.remaining -= bytes.len();
                let mut digest = vec![2];
                digest.extend_from_slice(&Sha256::digest(bytes));
                digest.extend_from_slice(&Sha256::digest(&stream.content));
                (digest, &[b"Length"])
            }
            VerificationPayload::Opaque => {
                let mut digest = vec![0];
                digest.extend_from_slice(&Sha256::digest(&stream.content));
                (digest, &[b"Length"])
            }
        };
        let mut snapshot = Stream::new(self.dict(&stream.dict, skip)?, digest);
        snapshot.dict.remove(b"Length");
        Ok(snapshot)
    }
}

pub(crate) fn verify_output_against_snapshot(
    expected: &DocumentSnapshot,
    candidate: &[u8],
    max_decompressed_bytes: usize,
    max_total: usize,
) -> Result<(), Error> {
    let load_options = LoadOptions {
        strict: true,
        max_decompressed_size: Some(max_decompressed_bytes),
        ..LoadOptions::default()
    };
    let output_doc =
        Document::load_mem_with_options(candidate, load_options).map_err(|err| match err {
            lopdf::Error::Decompress(DecompressError::MemoryLimitExceeded { limit }) => {
                Error::DecompressionLimitExceeded { limit }
            }
            other => Error::ValidationFailed(other.to_string()),
        })?;
    if output_doc.xref_recovery.is_some() {
        return Err(Error::ValidationFailed(
            "optimized PDF required cross-reference repair".to_owned(),
        ));
    }

    let actual = DocumentSnapshot::capture(&output_doc, max_decompressed_bytes, max_total, true)?;
    drop(output_doc);
    let validated_pages = engine_lopdf::validate_bytes(candidate)
        .map_err(|err| Error::ValidationFailed(err.to_string()))?;
    if validated_pages != expected.pages || actual.pages != expected.pages {
        return Err(Error::ContentMismatch(format!(
            "page count changed: expected {}, got {} (validated: {validated_pages})",
            expected.pages, actual.pages
        )));
    }
    if !expected.matches(&actual) {
        return Err(Error::ContentMismatch(
            "reachable object graph or stream payload changed".to_owned(),
        ));
    }
    Ok(())
}

pub(crate) fn collect_page_ids_in_order(
    document: &Document,
    is_output: bool,
) -> Result<Vec<ObjectId>, Error> {
    let catalog = document
        .catalog()
        .map_err(|err| map_struct_err(err.to_string(), is_output))?;
    let root_pages_id = catalog
        .get(b"Pages")
        .and_then(Object::as_reference)
        .map_err(|err| map_struct_err(err.to_string(), is_output))?;

    let mut pages = Vec::new();
    let mut visited = HashSet::new();
    let mut stack = vec![root_pages_id];

    while let Some(id) = stack.pop() {
        if !visited.insert(id) {
            return Err(map_struct_err(
                "cycle or duplicate node in page tree".to_owned(),
                is_output,
            ));
        }
        let dict = document
            .objects
            .get(&id)
            .and_then(|obj| obj.as_dict().ok())
            .ok_or_else(|| map_struct_err(format!("missing page tree node {id:?}"), is_output))?;
        match dict
            .get(b"Type")
            .and_then(Object::as_name)
            .map_err(|err| map_struct_err(err.to_string(), is_output))?
        {
            b"Pages" => {
                let kids = dict
                    .get_deref(b"Kids", document)
                    .and_then(Object::as_array)
                    .map_err(|err| map_struct_err(err.to_string(), is_output))?;
                for kid in kids.iter().rev() {
                    let kid_id = kid
                        .as_reference()
                        .map_err(|err| map_struct_err(err.to_string(), is_output))?;
                    stack.push(kid_id);
                }
            }
            b"Page" => {
                check_page_contents(document, dict, is_output)?;
                pages.push(id);
            }
            _ => {
                return Err(map_struct_err(
                    "unexpected page tree entry type".to_owned(),
                    is_output,
                ));
            }
        }
    }

    Ok(pages)
}

fn check_page_contents(
    document: &Document,
    page: &Dictionary,
    is_output: bool,
) -> Result<(), Error> {
    let Ok(contents) = page.get(b"Contents") else {
        return Ok(());
    };
    let (_, contents) = document
        .dereference(contents)
        .map_err(|err| map_struct_err(err.to_string(), is_output))?;
    match contents {
        Object::Null | Object::Stream(_) => Ok(()),
        Object::Array(items) => {
            for item in items {
                document
                    .dereference(item)
                    .and_then(|(_, value)| value.as_stream())
                    .map_err(|err| map_struct_err(err.to_string(), is_output))?;
            }
            Ok(())
        }
        _ => Err(map_struct_err(
            "page /Contents must be a stream or array of streams".to_owned(),
            is_output,
        )),
    }
}

fn map_struct_err(msg: String, is_output: bool) -> Error {
    if is_output {
        Error::ValidationFailed(msg)
    } else {
        Error::InvalidPdf(msg)
    }
}
