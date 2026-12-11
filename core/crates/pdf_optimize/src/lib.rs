//! Lossless PDF optimization core.
//!
//! Performs safe, strictly lossless optimizations:
//! - Removing unreferenced objects unreachable from `/Root`, `/Info`, or `/Encrypt`
//! - Recompressing uncompressed or weakly-compressed lossless streams with Flate level 9
//!   (leaving JPEG/JPX/JBIG2/CCITTFax, `/DecodeParms` predictor streams, and unknown filters untouched)
//! - Deduplicating identical streams, images, fonts, and font-supporting structures
//! - Optionally stripping XMP `/Metadata` and application `/PieceInfo` (preserved by default)
//! - Saving with PDF 1.5 object streams and cross-reference streams (supported by `lopdf` 0.48)
//!
//! Encrypted PDFs and digitally signed PDFs (`/ByteRange`) are rejected. Every output is
//! validated via `engine_lopdf` and checked against the input's page count and reachable
//! object graph, including stream payload hashes. The input is returned unchanged if the
//! verification budget is exhausted or the optimized PDF is larger.

mod compress;
mod dedup;
mod placements;
mod streams;
mod verify;

pub use compress::{compress, CompressionReport, ImagePreset, ImageSkipReason};

use std::collections::{BTreeMap, HashMap, HashSet};

use lopdf::{DecompressError, Dictionary, Document, LoadOptions, Object, ObjectId, SaveOptions};
use pdfapp_core::editor::EditError;

use crate::dedup::{deduplicate_objects, rewrite_all_references};
use crate::streams::recompress_streams;
use crate::verify::{verify_output_against_snapshot, DocumentSnapshot};

/// Default per-stream decompression cap (64 MiB) to defend against decompression bombs.
pub const DEFAULT_MAX_STREAM_DECOMPRESSED_BYTES: usize = 64 * 1024 * 1024;

const MAX_TOTAL_DECOMPRESSED_BYTES: usize = 512 * 1024 * 1024;

/// Configuration for [`optimize`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Options {
    /// Remove XMP `/Metadata` streams when `true`. Preserved (`false`) by default.
    pub strip_metadata: bool,
    /// Remove application-private `/PieceInfo` dictionaries when `true`. Preserved (`false`) by default.
    pub strip_piece_info: bool,
    /// Maximum decompressed size in bytes permitted for any single stream (decompression bomb guard).
    pub max_stream_decompressed_bytes: usize,
    /// Save using PDF 1.5 object streams and cross-reference streams (`lopdf` 0.48 supports both).
    pub use_object_streams: bool,
}

impl Default for Options {
    fn default() -> Self {
        Self {
            strip_metadata: false,
            strip_piece_info: false,
            max_stream_decompressed_bytes: DEFAULT_MAX_STREAM_DECOMPRESSED_BYTES,
            use_object_streams: true,
        }
    }
}

/// Summary of lossless optimization results returned by [`optimize`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Report {
    /// Input PDF size in bytes.
    pub input_size: usize,
    /// Returned PDF size in bytes.
    pub output_size: usize,
    /// Number of unreferenced objects removed.
    pub removed_objects: usize,
    /// Number of streams recompressed with Flate level 9.
    pub recompressed_streams: usize,
    /// Number of duplicate objects merged into existing canonical objects.
    pub deduplicated_objects: usize,
    /// `true` when the original was kept due to output size or the verification budget.
    pub kept_original: bool,
}

/// Errors returned by [`optimize`] and [`verify_pdf_equivalence`].
#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("image DPI limit must be positive")]
    InvalidDpi,
    #[error("encrypted PDFs cannot be optimized")]
    Encrypted,
    #[error("digitally signed PDFs cannot be optimized")]
    DigitallySigned,
    #[error("invalid PDF: {0}")]
    InvalidPdf(String),
    #[error("stream decompressed size exceeds limit of {limit} bytes")]
    DecompressionLimitExceeded { limit: usize },
    #[error("total stream decompression exceeds verification limit of {limit} bytes")]
    TotalDecompressionLimitExceeded { limit: usize },
    #[error("output validation failed: {0}")]
    ValidationFailed(String),
    #[error("content verification failed: {0}")]
    ContentMismatch(String),
    #[error("failed to serialize optimized PDF: {0}")]
    Serialize(String),
}

/// Losslessly optimize a PDF byte buffer.
///
/// Rejects encrypted PDFs and digitally signed PDFs (`/ByteRange`). Validates the optimized PDF
/// with `engine_lopdf` and compares the reachable object graphs and stream payload hashes.
/// Returns the input if the output is larger or the cumulative verification budget is exhausted.
pub fn optimize(input: &[u8], options: Options) -> Result<(Vec<u8>, Report), Error> {
    optimize_with_budget(input, options, MAX_TOTAL_DECOMPRESSED_BYTES)
}

fn optimize_with_budget(
    input: &[u8],
    options: Options,
    max_total: usize,
) -> Result<(Vec<u8>, Report), Error> {
    let mut document = load_and_check_input(input, options.max_stream_decompressed_bytes)?;
    // Strip regenerated structural streams (ObjStm/XRef) before counting user object removals.
    strip_structural_containers(&mut document);

    if options.strip_metadata {
        strip_xmp_metadata(&mut document);
    }
    if options.strip_piece_info {
        strip_piece_info(&mut document);
    }

    let mut removed_objects = prune_unreachable(&mut document);
    let baseline = match DocumentSnapshot::capture(
        &document,
        options.max_stream_decompressed_bytes,
        max_total,
        false,
    ) {
        Ok(baseline) => baseline,
        Err(Error::TotalDecompressionLimitExceeded { .. }) => return Ok(keep_original(input)),
        Err(err) => return Err(err),
    };
    let recompressed_streams =
        recompress_streams(&mut document, options.max_stream_decompressed_bytes)?;
    let deduplicated_objects = deduplicate_objects(&mut document);
    removed_objects += prune_unreachable(&mut document);

    clean_trailer(&mut document);
    renumber_objects(&mut document)?;

    let output = serialize_best(&mut document, input.len(), options.use_object_streams)?;

    drop(document);
    match verify_output_against_snapshot(
        &baseline,
        &output,
        options.max_stream_decompressed_bytes,
        max_total,
    ) {
        Ok(()) => {}
        Err(Error::TotalDecompressionLimitExceeded { .. }) => return Ok(keep_original(input)),
        Err(err) => return Err(err),
    }
    if output.len() > input.len() {
        return Ok(keep_original(input));
    }

    let output_size = output.len();
    Ok((
        output,
        Report {
            input_size: input.len(),
            output_size,
            removed_objects,
            recompressed_streams,
            deduplicated_objects,
            kept_original: false,
        },
    ))
}

fn keep_original(input: &[u8]) -> (Vec<u8>, Report) {
    (
        input.to_vec(),
        Report {
            input_size: input.len(),
            output_size: input.len(),
            removed_objects: 0,
            recompressed_streams: 0,
            deduplicated_objects: 0,
            kept_original: true,
        },
    )
}

/// Verify structure, page count, and the reachable object graph including stream payloads.
pub fn verify_pdf_equivalence(
    original: &[u8],
    candidate: &[u8],
    max_stream_decompressed_bytes: usize,
) -> Result<(), Error> {
    let original_doc = load_and_check_input(original, max_stream_decompressed_bytes)?;
    let expected = DocumentSnapshot::capture(
        &original_doc,
        max_stream_decompressed_bytes,
        MAX_TOTAL_DECOMPRESSED_BYTES,
        false,
    )?;
    drop(original_doc);
    verify_output_against_snapshot(
        &expected,
        candidate,
        max_stream_decompressed_bytes,
        MAX_TOTAL_DECOMPRESSED_BYTES,
    )
}

fn load_and_check_input(bytes: &[u8], max_decompressed_bytes: usize) -> Result<Document, Error> {
    let load_options = LoadOptions {
        strict: true,
        max_decompressed_size: Some(max_decompressed_bytes),
        ..LoadOptions::default()
    };
    let document =
        Document::load_mem_with_options(bytes, load_options).map_err(|err| match err {
            lopdf::Error::Decryption(_) => Error::Encrypted,
            lopdf::Error::Decompress(DecompressError::MemoryLimitExceeded { limit }) => {
                Error::DecompressionLimitExceeded { limit }
            }
            other => Error::InvalidPdf(other.to_string()),
        })?;

    if document.was_encrypted() || document.is_encrypted() || document.trailer.has(b"Encrypt") {
        return Err(Error::Encrypted);
    }
    if document.xref_recovery.is_some() {
        return Err(Error::InvalidPdf(
            "cross-reference table required repair".to_owned(),
        ));
    }
    if has_digital_signature(&document) {
        return Err(Error::DigitallySigned);
    }

    // Validate input structure using engine_lopdf before mutating anything.
    engine_lopdf::validate_bytes(bytes).map_err(|err| match err {
        EditError::Encrypted => Error::Encrypted,
        EditError::DigitallySigned => Error::DigitallySigned,
        other => Error::InvalidPdf(other.to_string()),
    })?;

    Ok(document)
}

/// Detect any digital signature dictionary by checking for `/ByteRange` across all dictionaries.
///
/// Checking `/ByteRange` directly (rather than requiring optional `/Type /Sig`) also catches
/// `/Type /DocTimeStamp` and signatures that omit `/Type`.
fn has_digital_signature(document: &Document) -> bool {
    let mut stack: Vec<&Object> = document
        .objects
        .values()
        .chain(document.trailer.iter().map(|(_, v)| v))
        .collect();
    while let Some(obj) = stack.pop() {
        match obj {
            Object::Dictionary(dict) | Object::Stream(lopdf::Stream { dict, .. }) => {
                if dict.has(b"ByteRange") {
                    return true;
                }
                stack.extend(dict.iter().map(|(_, v)| v));
            }
            Object::Array(items) => stack.extend(items.iter()),
            _ => {}
        }
    }
    false
}

/// Remove `ObjStm` and `XRef` container objects that `lopdf` loads into `document.objects`
/// and regenerates on save, so they are not miscounted as pruned unused user objects.
fn strip_structural_containers(document: &mut Document) {
    let containers: Vec<ObjectId> = document
        .objects
        .iter()
        .filter_map(|(&id, obj)| matches!(obj.type_name(), Ok(b"ObjStm" | b"XRef")).then_some(id))
        .collect();
    for id in containers {
        document.objects.remove(&id);
    }
}

/// Remove `/Metadata` entries whose targets are XMP metadata streams (or located on Catalog/Page).
/// Orphaned metadata stream objects are subsequently removed by [`prune_unreachable`].
fn strip_xmp_metadata(document: &mut Document) {
    let metadata_stream_ids: HashSet<ObjectId> = document
        .objects
        .iter()
        .filter_map(|(&id, obj)| {
            let Object::Stream(stream) = obj else {
                return None;
            };
            let is_metadata = stream.dict.has_type(b"Metadata")
                || matches!(
                    stream.dict.get(b"Subtype").and_then(Object::as_name),
                    Ok(b"XML")
                );
            is_metadata.then_some(id)
        })
        .collect();

    let mut stack: Vec<&mut Object> = document.objects.values_mut().collect();
    while let Some(obj) = stack.pop() {
        match obj {
            Object::Dictionary(dict) | Object::Stream(lopdf::Stream { dict, .. }) => {
                let should_remove = dict.get(b"Metadata").ok().is_some_and(|val| match val {
                    Object::Reference(id) => {
                        metadata_stream_ids.contains(id)
                            || dict.has_type(b"Catalog")
                            || dict.has_type(b"Page")
                    }
                    Object::Stream(_) => true,
                    _ => false,
                });
                if should_remove {
                    dict.remove(b"Metadata");
                }
                stack.extend(dict.iter_mut().map(|(_, v)| v));
            }
            Object::Array(items) => stack.extend(items.iter_mut()),
            _ => {}
        }
    }
}

/// Remove `/PieceInfo` entries from all dictionaries and stream dictionaries.
/// Orphaned objects are subsequently removed by [`prune_unreachable`].
fn strip_piece_info(document: &mut Document) {
    let mut stack: Vec<&mut Object> = document.objects.values_mut().collect();
    while let Some(obj) = stack.pop() {
        match obj {
            Object::Dictionary(dict) | Object::Stream(lopdf::Stream { dict, .. }) => {
                dict.remove(b"PieceInfo");
                stack.extend(dict.iter_mut().map(|(_, v)| v));
            }
            Object::Array(items) => stack.extend(items.iter_mut()),
            _ => {}
        }
    }
}

/// Remove objects not reachable from trailer `/Root`, `/Info`, or `/Encrypt`.
fn prune_unreachable(document: &mut Document) -> usize {
    let reachable = collect_reachable(document);
    let unreachable: Vec<ObjectId> = document
        .objects
        .keys()
        .filter(|id| !reachable.contains(id))
        .copied()
        .collect();
    for id in &unreachable {
        document.objects.remove(id);
    }
    unreachable.len()
}

fn collect_reachable(document: &Document) -> HashSet<ObjectId> {
    let mut visited = HashSet::new();
    let mut stack: Vec<&Object> = Vec::new();
    for key in [b"Root".as_slice(), b"Info", b"Encrypt"] {
        if let Ok(obj) = document.trailer.get(key) {
            stack.push(obj);
        }
    }
    while let Some(obj) = stack.pop() {
        match obj {
            Object::Reference(id) => {
                if visited.insert(*id) {
                    if let Some(target) = document.objects.get(id) {
                        stack.push(target);
                    }
                }
            }
            Object::Array(items) => stack.extend(items.iter()),
            Object::Dictionary(dict) => stack.extend(dict.iter().map(|(_, v)| v)),
            Object::Stream(stream) => stack.extend(stream.dict.iter().map(|(_, v)| v)),
            _ => {}
        }
    }
    visited
}

/// Keep only standard trailer entries (`/Root`, `/Info`, `/ID`) and drop stale xref-stream keys
/// such as `/Prev`, `/XRefStm`, `/DecodeParms`, `/Filter`, `/W`, `/Index`, `/Size`, `/Length`.
fn clean_trailer(document: &mut Document) {
    let mut cleaned = Dictionary::new();
    for key in [b"Root".as_slice(), b"Info", b"ID"] {
        if let Ok(value) = document.trailer.get(key) {
            cleaned.set(key.to_vec(), value.clone());
        }
    }
    document.trailer = cleaned;
}

/// Compactly renumber all surviving objects to `(1, 0)..=(N, 0)` so xref tables/streams have no
/// gaps and every non-stream object has generation 0 (required for PDF 1.5 object streams).
fn renumber_objects(document: &mut Document) -> Result<(), Error> {
    let old_ids: Vec<ObjectId> = document.objects.keys().copied().collect();
    // Reserve IDs for generated ObjStm(s), XRef stream, and /Size = last_id + 1.
    if old_ids.len() > (u32::MAX as usize) / 2 {
        return Err(Error::InvalidPdf(
            "PDF object number limit reached".to_owned(),
        ));
    }

    let mut replacements: HashMap<ObjectId, ObjectId> = HashMap::with_capacity(old_ids.len());
    let mut renumbered: BTreeMap<ObjectId, Object> = BTreeMap::new();
    for (idx, old_id) in old_ids.into_iter().enumerate() {
        let new_id = ((idx as u32) + 1, 0u16);
        replacements.insert(old_id, new_id);
        if let Some(obj) = document.objects.remove(&old_id) {
            renumbered.insert(new_id, obj);
        }
    }

    document.objects = renumbered;
    rewrite_all_references(document, &replacements);
    document.max_id = document
        .objects
        .keys()
        .next_back()
        .map_or(0, |&(num, _)| num);
    Ok(())
}

fn serialize_best(
    document: &mut Document,
    input_len: usize,
    use_object_streams: bool,
) -> Result<Vec<u8>, Error> {
    if !use_object_streams {
        return serialize_classic(document);
    }

    let modern = serialize_modern(document)?;
    // On tiny PDFs (few objects) or when ObjStm/XRef framing exceeds input_len, compare against
    // a classic xref save so framing overhead does not mask real savings.
    if document.objects.len() < 32 || modern.len() > input_len {
        let classic = serialize_classic(document)?;
        if classic.len() < modern.len() {
            return Ok(classic);
        }
    }
    Ok(modern)
}

fn serialize_modern(document: &mut Document) -> Result<Vec<u8>, Error> {
    // lopdf 0.48 supports saving with Flate-compressed PDF 1.5 object streams and
    // cross-reference streams via `SaveOptions`. (Note: lopdf writes the XRef stream
    // itself uncompressed with W=[1 4 2], while each ObjStm is Flate-compressed at level 9.)
    let mut cloned_version = document.version.clone();
    let prev_xref_type = document.reference_table.cross_reference_type;
    let save_options = SaveOptions::builder()
        .use_object_streams(true)
        .use_xref_streams(true)
        .max_objects_per_stream(100)
        .compression_level(9)
        .build();
    let mut out = Vec::new();
    let res = document
        .save_with_options(&mut out, save_options)
        .map_err(|err| Error::Serialize(err.to_string()));
    // Restore document version and xref type in case a classic save is compared afterwards.
    std::mem::swap(&mut document.version, &mut cloned_version);
    document.reference_table.cross_reference_type = prev_xref_type;
    res?;
    Ok(out)
}

fn serialize_classic(document: &mut Document) -> Result<Vec<u8>, Error> {
    let mut out = Vec::new();
    let prev_xref_type = document.reference_table.cross_reference_type;
    document.reference_table.cross_reference_type = lopdf::xref::XrefType::CrossReferenceTable;
    let res = document
        .save_to(&mut out)
        .map_err(|err| Error::Serialize(err.to_string()));
    document.reference_table.cross_reference_type = prev_xref_type;
    res?;
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use lopdf::{dictionary, Stream};

    #[test]
    fn shared_streams_are_charged_once_and_total_budget_keeps_input(
    ) -> Result<(), Box<dyn std::error::Error>> {
        const STREAM_BYTES: usize = 32 * 1024;
        let mut doc = Document::with_version("1.4");
        let pages = doc.new_object_id();
        let mut contents = Stream::new(Dictionary::new(), vec![b' '; STREAM_BYTES]);
        contents.compress()?;
        let shared = doc.add_object(contents.clone());
        let second = doc.add_object(contents);
        let kids: Vec<_> = (0..128)
            .map(|index| {
                doc.add_object(dictionary! {
                    "Type" => "Page", "Parent" => pages,
                    "Contents" => if index == 0 { second } else { shared },
                })
                .into()
            })
            .collect();
        doc.objects.insert(
            pages,
            dictionary! {
                "Type" => "Pages", "Count" => kids.len() as i64, "Kids" => kids,
                "MediaBox" => vec![0.into(), 0.into(), 10.into(), 10.into()],
            }
            .into(),
        );
        let root = doc.add_object(dictionary! { "Type" => "Catalog", "Pages" => pages });
        doc.trailer.set("Root", root);
        let input = serialize_classic(&mut doc)?;

        let (output, report) = optimize_with_budget(&input, Options::default(), 2 * STREAM_BYTES)?;
        assert!(!report.kept_original);
        assert_eq!(report.deduplicated_objects, 1);
        assert!(output.len() < input.len());

        let (output, report) =
            optimize_with_budget(&input, Options::default(), 2 * STREAM_BYTES - 1)?;
        assert!(report.kept_original);
        assert_eq!(output, input);
        assert_eq!(report.recompressed_streams, 0);
        Ok(())
    }
}
