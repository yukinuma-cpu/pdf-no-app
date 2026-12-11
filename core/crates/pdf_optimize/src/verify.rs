use std::collections::HashSet;

use lopdf::{DecompressError, Document, LoadOptions, Object, ObjectId};

use crate::streams::{decode_stream_for_verification, DecodedStreamContent};
use crate::Error;

/// Snapshot of a PDF's page count and decoded `/Contents` streams in page order.
#[derive(Debug, Clone, PartialEq)]
pub(crate) struct DocumentSnapshot {
    pub(crate) pages: Vec<Vec<DecodedStreamContent>>,
}

impl DocumentSnapshot {
    pub(crate) fn capture(
        document: &Document,
        max_decompressed_bytes: usize,
        is_output: bool,
    ) -> Result<Self, Error> {
        let page_ids = collect_page_ids_in_order(document, is_output)?;
        let mut pages = Vec::with_capacity(page_ids.len());
        for page_id in page_ids {
            let page_dict = document
                .get_dictionary(page_id)
                .map_err(|err| map_struct_err(err.to_string(), is_output))?;
            let streams =
                capture_page_contents(document, page_dict, max_decompressed_bytes, is_output)?;
            pages.push(streams);
        }
        Ok(Self { pages })
    }
}

/// Validate `candidate` using `engine_lopdf` and verify page count and every page's decoded
/// `/Contents` match `expected` byte-for-byte.
pub(crate) fn verify_output_against_snapshot(
    expected: &DocumentSnapshot,
    candidate: &[u8],
    max_decompressed_bytes: usize,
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

    let validated_pages = engine_lopdf::validate_bytes(candidate)
        .map_err(|err| Error::ValidationFailed(err.to_string()))?;

    let actual = DocumentSnapshot::capture(&output_doc, max_decompressed_bytes, true)?;
    if validated_pages != expected.pages.len() || actual.pages.len() != expected.pages.len() {
        return Err(Error::ContentMismatch(format!(
            "page count changed: expected {}, got {} (validated: {})",
            expected.pages.len(),
            actual.pages.len(),
            validated_pages
        )));
    }

    for (index, (expected_page, actual_page)) in
        expected.pages.iter().zip(actual.pages.iter()).enumerate()
    {
        if expected_page != actual_page {
            return Err(Error::ContentMismatch(format!(
                "decoded /Contents of page {} do not match byte-for-byte",
                index + 1
            )));
        }
    }

    Ok(())
}

fn collect_page_ids_in_order(document: &Document, is_output: bool) -> Result<Vec<ObjectId>, Error> {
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
            b"Page" => pages.push(id),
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

fn capture_page_contents(
    document: &Document,
    page_dict: &lopdf::Dictionary,
    max_decompressed_bytes: usize,
    is_output: bool,
) -> Result<Vec<DecodedStreamContent>, Error> {
    let Ok(contents_raw) = page_dict.get(b"Contents") else {
        return Ok(Vec::new());
    };
    let (_, resolved) = document
        .dereference(contents_raw)
        .map_err(|err| map_struct_err(err.to_string(), is_output))?;

    match resolved {
        Object::Null => Ok(Vec::new()),
        Object::Stream(stream) => Ok(vec![decode_stream_for_verification(
            document,
            stream,
            max_decompressed_bytes,
            is_output,
        )?]),
        Object::Array(items) => {
            let mut decoded = Vec::with_capacity(items.len());
            for item in items {
                let (_, item_obj) = document
                    .dereference(item)
                    .map_err(|err| map_struct_err(err.to_string(), is_output))?;
                let stream = item_obj
                    .as_stream()
                    .map_err(|err| map_struct_err(err.to_string(), is_output))?;
                decoded.push(decode_stream_for_verification(
                    document,
                    stream,
                    max_decompressed_bytes,
                    is_output,
                )?);
            }
            Ok(decoded)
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
