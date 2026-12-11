use std::io::{self, Read, Write};

use flate2::read::ZlibDecoder;
use flate2::write::ZlibEncoder;
use flate2::Compression;
use lopdf::{DecompressError, Dictionary, Document, Object, ObjectId, Stream, Writer};

use crate::Error;

/// Decoded payload of a stream used for byte-for-byte content verification.
#[derive(Debug, Clone, PartialEq)]
pub(crate) enum DecodedStreamContent {
    /// Successfully decoded plain bytes.
    Plain(Vec<u8>),
    /// Stream whose filter cannot be decoded (or uses `/DecodeParms` with an unsupported decoder);
    /// verified by confirming filter, parameters, and raw bytes are unchanged.
    Raw(Box<RawStreamContent>),
}

#[derive(Debug, Clone, PartialEq)]
pub(crate) struct RawStreamContent {
    pub(crate) filter: Option<Object>,
    pub(crate) decode_parms: Option<Object>,
    pub(crate) bytes: Vec<u8>,
}

#[derive(Debug)]
pub(crate) enum DecodeError {
    LimitExceeded { limit: usize },
    UnsupportedOrCorrupt,
}

#[derive(Debug)]
enum FilterList {
    None,
    Names(Vec<Vec<u8>>),
    Unsupported,
}

/// Recompress uncompressed or weakly-compressed lossless streams with Flate level 9.
///
/// Streams with image/specialized filters (`DCTDecode`, `JPXDecode`, `JBIG2Decode`,
/// `CCITTFaxDecode`, `Crypt`), streams with `/DecodeParms`, external streams (`/F`),
/// and streams with filters that cannot be strictly decoded are left untouched.
/// A stream is only replaced if its serialized representation strictly shrinks.
pub(crate) fn recompress_streams(
    document: &mut Document,
    max_decompressed_bytes: usize,
) -> Result<usize, Error> {
    let ids: Vec<ObjectId> = document.objects.keys().copied().collect();
    let mut updates: Vec<(ObjectId, Stream)> = Vec::new();

    for id in ids {
        let Some(Object::Stream(stream)) = document.objects.get(&id) else {
            continue;
        };

        if matches!(stream.dict.get_type(), Ok(b"ObjStm" | b"XRef")) {
            continue;
        }
        // External file streams must not be modified.
        if stream.dict.has(b"F") || stream.dict.has(b"FFilter") {
            continue;
        }
        // Streams with /DecodeParms (e.g. PNG/TIFF predictors) must not be modified.
        if has_decode_parms(document, &stream.dict) {
            continue;
        }

        let filters = resolve_filters(document, &stream.dict);
        let filter_names = match &filters {
            FilterList::None => &[][..],
            FilterList::Names(names) => {
                if names.len() > Stream::MAX_FILTERS
                    || names.iter().any(|name| is_protected_filter(name))
                    || !names.iter().all(|name| is_strictly_decodable_filter(name))
                {
                    continue;
                }
                names.as_slice()
            }
            FilterList::Unsupported => continue,
        };

        let plain =
            match decode_lossless_chain(&stream.content, filter_names, max_decompressed_bytes) {
                Ok(bytes) => bytes,
                Err(DecodeError::LimitExceeded { limit }) => {
                    return Err(Error::DecompressionLimitExceeded { limit });
                }
                Err(DecodeError::UnsupportedOrCorrupt) => continue,
            };

        let compressed = match flate_best(&plain) {
            Ok(bytes) => bytes,
            Err(_) => continue,
        };

        let already_single_flate =
            filter_names.len() == 1 && matches!(filter_names[0].as_slice(), b"FlateDecode" | b"Fl");
        if already_single_flate && compressed.len() >= stream.content.len() {
            continue;
        }

        let mut candidate_dict = stream.dict.clone();
        candidate_dict.set("Filter", "FlateDecode");
        candidate_dict.remove(b"DecodeParms");
        candidate_dict.remove(b"DP");
        let mut candidate = Stream::new(candidate_dict, compressed);
        candidate.allows_compression = stream.allows_compression;

        let Ok(before_len) = serialized_stream_len(stream) else {
            continue;
        };
        let Ok(after_len) = serialized_stream_len(&candidate) else {
            continue;
        };

        if after_len < before_len {
            updates.push((id, candidate));
        }
    }

    let count = updates.len();
    for (id, stream) in updates {
        document.objects.insert(id, Object::Stream(stream));
    }
    Ok(count)
}

/// Decode a page `/Contents` stream for equivalence verification, enforcing the decompression cap.
pub(crate) fn decode_stream_for_verification(
    document: &Document,
    stream: &Stream,
    max_decompressed_bytes: usize,
    is_output: bool,
) -> Result<DecodedStreamContent, Error> {
    if !has_decode_parms(document, &stream.dict) {
        match resolve_filters(document, &stream.dict) {
            FilterList::None => {
                if stream.content.len() > max_decompressed_bytes {
                    return Err(Error::DecompressionLimitExceeded {
                        limit: max_decompressed_bytes,
                    });
                }
                return Ok(DecodedStreamContent::Plain(stream.content.clone()));
            }
            FilterList::Names(names)
                if names.len() <= Stream::MAX_FILTERS
                    && names.iter().all(|name| is_strictly_decodable_filter(name)) =>
            {
                return match decode_lossless_chain(&stream.content, &names, max_decompressed_bytes)
                {
                    Ok(bytes) => Ok(DecodedStreamContent::Plain(bytes)),
                    Err(DecodeError::LimitExceeded { limit }) => {
                        Err(Error::DecompressionLimitExceeded { limit })
                    }
                    Err(DecodeError::UnsupportedOrCorrupt) => {
                        let msg = "failed to decode page content stream".to_owned();
                        if is_output {
                            Err(Error::ContentMismatch(msg))
                        } else {
                            Err(Error::InvalidPdf(msg))
                        }
                    }
                };
            }
            _ => {}
        }
    }

    match stream.decompressed_content_with_limit(max_decompressed_bytes) {
        Ok(bytes) => Ok(DecodedStreamContent::Plain(bytes)),
        Err(lopdf::Error::Decompress(DecompressError::MemoryLimitExceeded { limit })) => {
            Err(Error::DecompressionLimitExceeded { limit })
        }
        Err(_) => Ok(DecodedStreamContent::Raw(Box::new(RawStreamContent {
            filter: deref_cloned(document, &stream.dict, b"Filter"),
            decode_parms: deref_cloned(document, &stream.dict, b"DecodeParms"),
            bytes: stream.content.clone(),
        }))),
    }
}

fn deref_cloned(document: &Document, dict: &Dictionary, key: &[u8]) -> Option<Object> {
    let raw = dict.get(key).ok()?;
    let resolved = document.dereference(raw).map(|(_, obj)| obj).unwrap_or(raw);
    Some(resolved.clone())
}

fn has_decode_parms(document: &Document, dict: &Dictionary) -> bool {
    for key in [b"DecodeParms".as_slice(), b"DP"] {
        let Ok(raw) = dict.get(key) else {
            continue;
        };
        let Ok((_, resolved)) = document.dereference(raw) else {
            // Unresolvable /DecodeParms: treat conservatively as present.
            return true;
        };
        match resolved {
            Object::Null => {}
            Object::Array(items) => {
                let any_non_null = items.iter().any(|item| {
                    document
                        .dereference(item)
                        .map(|(_, obj)| !obj.is_null())
                        .unwrap_or(true)
                });
                if any_non_null {
                    return true;
                }
            }
            _ => return true,
        }
    }
    false
}

fn resolve_filters(document: &Document, dict: &Dictionary) -> FilterList {
    let Ok(raw) = dict.get(b"Filter") else {
        return FilterList::None;
    };
    let Ok((_, resolved)) = document.dereference(raw) else {
        return FilterList::Unsupported;
    };
    match resolved {
        Object::Null => FilterList::None,
        Object::Name(name) => FilterList::Names(vec![name.clone()]),
        Object::Array(items) => {
            if items.is_empty() {
                return FilterList::None;
            }
            let mut names = Vec::with_capacity(items.len());
            for item in items {
                let Ok((_, obj)) = document.dereference(item) else {
                    return FilterList::Unsupported;
                };
                let Ok(name) = obj.as_name() else {
                    return FilterList::Unsupported;
                };
                names.push(name.to_vec());
            }
            FilterList::Names(names)
        }
        _ => FilterList::Unsupported,
    }
}

fn is_protected_filter(name: &[u8]) -> bool {
    matches!(
        name,
        b"DCTDecode"
            | b"DCT"
            | b"JPXDecode"
            | b"JBIG2Decode"
            | b"CCITTFaxDecode"
            | b"CCF"
            | b"Crypt"
    )
}

fn is_strictly_decodable_filter(name: &[u8]) -> bool {
    matches!(
        name,
        b"FlateDecode"
            | b"Fl"
            | b"ASCIIHexDecode"
            | b"AHx"
            | b"ASCII85Decode"
            | b"A85"
            | b"RunLengthDecode"
            | b"RL"
    )
}

fn decode_lossless_chain(
    input: &[u8],
    filters: &[Vec<u8>],
    limit: usize,
) -> Result<Vec<u8>, DecodeError> {
    if filters.is_empty() {
        if input.len() > limit {
            return Err(DecodeError::LimitExceeded { limit });
        }
        return Ok(input.to_vec());
    }

    let mut current: Vec<u8> = Vec::new();
    for (idx, filter) in filters.iter().enumerate() {
        let src = if idx == 0 { input } else { current.as_slice() };
        current = match filter.as_slice() {
            b"FlateDecode" | b"Fl" => decode_zlib_strict(src, limit)?,
            b"ASCIIHexDecode" | b"AHx" => decode_ascii_hex_strict(src, limit)?,
            b"ASCII85Decode" | b"A85" => decode_ascii85_strict(src, limit)?,
            b"RunLengthDecode" | b"RL" => decode_run_length_strict(src, limit)?,
            _ => return Err(DecodeError::UnsupportedOrCorrupt),
        };
    }
    Ok(current)
}

fn decode_zlib_strict(input: &[u8], limit: usize) -> Result<Vec<u8>, DecodeError> {
    let cap = u64::try_from(limit)
        .unwrap_or(u64::MAX - 1)
        .saturating_add(1);
    let mut decoder = ZlibDecoder::new(input);
    let mut output = Vec::new();
    let read = Read::take(&mut decoder, cap)
        .read_to_end(&mut output)
        .map_err(|_| DecodeError::UnsupportedOrCorrupt)?;
    if read > limit {
        return Err(DecodeError::LimitExceeded { limit });
    }
    Ok(output)
}

fn decode_ascii_hex_strict(input: &[u8], limit: usize) -> Result<Vec<u8>, DecodeError> {
    let mut output = Vec::new();
    let mut high: Option<u8> = None;
    for &ch in input {
        if ch == b'>' {
            break;
        }
        if ch.is_ascii_whitespace() {
            continue;
        }
        let nibble = match ch {
            b'0'..=b'9' => ch - b'0',
            b'a'..=b'f' => ch - b'a' + 10,
            b'A'..=b'F' => ch - b'A' + 10,
            _ => return Err(DecodeError::UnsupportedOrCorrupt),
        };
        if let Some(h) = high.take() {
            if output.len() >= limit {
                return Err(DecodeError::LimitExceeded { limit });
            }
            output.push((h << 4) | nibble);
        } else {
            high = Some(nibble);
        }
    }
    if let Some(h) = high {
        if output.len() >= limit {
            return Err(DecodeError::LimitExceeded { limit });
        }
        output.push(h << 4);
    }
    Ok(output)
}

fn decode_ascii85_strict(input: &[u8], limit: usize) -> Result<Vec<u8>, DecodeError> {
    let mut output = Vec::new();
    let mut buffer: u32 = 0;
    let mut count: usize = 0;
    let mut idx = 0;
    while idx < input.len() {
        let ch = input[idx];
        idx += 1;
        if ch.is_ascii_whitespace() {
            continue;
        }
        if ch == b'~' {
            if input.get(idx) == Some(&b'>') {
                break;
            }
            return Err(DecodeError::UnsupportedOrCorrupt);
        }
        if ch == b'z' {
            if count != 0 {
                return Err(DecodeError::UnsupportedOrCorrupt);
            }
            if output.len().saturating_add(4) > limit {
                return Err(DecodeError::LimitExceeded { limit });
            }
            output.extend_from_slice(&[0, 0, 0, 0]);
            continue;
        }
        if !(b'!'..=b'u').contains(&ch) {
            return Err(DecodeError::UnsupportedOrCorrupt);
        }
        buffer = buffer
            .checked_mul(85)
            .and_then(|v| v.checked_add(u32::from(ch - b'!')))
            .ok_or(DecodeError::UnsupportedOrCorrupt)?;
        count += 1;
        if count == 5 {
            if output.len().saturating_add(4) > limit {
                return Err(DecodeError::LimitExceeded { limit });
            }
            output.extend_from_slice(&buffer.to_be_bytes());
            buffer = 0;
            count = 0;
        }
    }
    if count == 1 {
        return Err(DecodeError::UnsupportedOrCorrupt);
    }
    if count > 1 {
        for _ in count..5 {
            buffer = buffer
                .checked_mul(85)
                .and_then(|v| v.checked_add(84))
                .ok_or(DecodeError::UnsupportedOrCorrupt)?;
        }
        let emit = count - 1;
        if output.len().saturating_add(emit) > limit {
            return Err(DecodeError::LimitExceeded { limit });
        }
        output.extend_from_slice(&buffer.to_be_bytes()[..emit]);
    }
    Ok(output)
}

fn decode_run_length_strict(input: &[u8], limit: usize) -> Result<Vec<u8>, DecodeError> {
    let mut output = Vec::new();
    let mut idx = 0;
    while idx < input.len() {
        let len = input[idx];
        idx += 1;
        match len {
            128 => break,
            0..=127 => {
                let count = usize::from(len) + 1;
                let end = idx
                    .checked_add(count)
                    .filter(|&end| end <= input.len())
                    .ok_or(DecodeError::UnsupportedOrCorrupt)?;
                if output.len().saturating_add(count) > limit {
                    return Err(DecodeError::LimitExceeded { limit });
                }
                output.extend_from_slice(&input[idx..end]);
                idx = end;
            }
            _ => {
                let Some(&byte) = input.get(idx) else {
                    return Err(DecodeError::UnsupportedOrCorrupt);
                };
                idx += 1;
                let count = 257 - usize::from(len);
                if output.len().saturating_add(count) > limit {
                    return Err(DecodeError::LimitExceeded { limit });
                }
                output.resize(output.len() + count, byte);
            }
        }
    }
    Ok(output)
}

fn flate_best(plain: &[u8]) -> io::Result<Vec<u8>> {
    let mut encoder = ZlibEncoder::new(Vec::new(), Compression::best());
    encoder.write_all(plain)?;
    encoder.finish()
}

struct CountingSink {
    written: usize,
}

impl Write for CountingSink {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        self.written = self.written.saturating_add(buf.len());
        Ok(buf.len())
    }

    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

fn serialized_stream_len(stream: &Stream) -> io::Result<usize> {
    let mut sink = CountingSink { written: 0 };
    // Avoid cloning stream.content by measuring dict separately if needed;
    // Writer::write_object only borrows &Object, so we measure dict + content directly.
    Writer::write_object(&mut sink, &Object::Dictionary(stream.dict.clone()))?;
    // `\nstream\n` (8) + content + `\nendstream` (10)
    Ok(sink
        .written
        .saturating_add(18)
        .saturating_add(stream.content.len()))
}
