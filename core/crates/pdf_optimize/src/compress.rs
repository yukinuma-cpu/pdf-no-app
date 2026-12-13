use std::{borrow::Cow, collections::BTreeMap};

use image::{codecs::jpeg::JpegEncoder, ExtendedColorType};
use lopdf::{DecompressError, Dictionary, Document, Object, Stream};
use zune_core::{bytestream::ZCursor, colorspace::ColorSpace, options::DecoderOptions};
use zune_jpeg::JpegDecoder;

use crate::placements::{get, Placements};
use crate::{
    clean_trailer, collect_reachable, load_and_check_input, serialize_classic,
    streams::serialized_stream_len,
    strip_structural_containers,
    verify::{verify_output_against_snapshot, DocumentSnapshot},
    Error, DEFAULT_MAX_STREAM_DECOMPRESSED_BYTES, MAX_TOTAL_DECOMPRESSED_BYTES,
};

const MAX_PIXELS: usize = 100_000_000;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ImagePreset {
    HighQuality,
    Standard,
    Small,
}

impl ImagePreset {
    fn settings(self) -> (usize, u8, u32) {
        match self {
            Self::HighQuality => (2400, 85, 300),
            Self::Standard => (1600, 75, 200),
            Self::Small => (1100, 60, 150),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum ImageSkipReason {
    Inline,
    ImageMask,
    SoftMask,
    Mask,
    DecodeArray,
    UnsupportedColorSpace,
    UnsupportedBitDepth,
    UnsupportedFilter,
    UnsupportedDecodeParameters,
    UnknownPlacement,
    InvalidImage,
    NotSmaller,
    LimitExceeded,
    OriginalKept,
}

#[derive(Debug, Default, PartialEq, Eq)]
pub struct CompressionReport {
    pub input_size: usize,
    pub output_size: usize,
    pub processed_images: usize,
    pub skipped_images: BTreeMap<ImageSkipReason, usize>,
    pub kept_original: bool,
}

impl CompressionReport {
    fn skip(&mut self, reason: ImageSkipReason, count: usize) {
        if count != 0 {
            *self.skipped_images.entry(reason).or_default() += count;
        }
    }

    fn original(mut self, input: &[u8], images: usize) -> (Vec<u8>, Self) {
        let classified = self.skipped_images.values().sum::<usize>();
        self.skip(
            ImageSkipReason::OriginalKept,
            images.saturating_sub(classified),
        );
        self.processed_images = 0;
        self.kept_original = true;
        self.output_size = input.len();
        (input.to_vec(), self)
    }
}

/// Recompress page image XObjects. A missing DPI limit uses the preset's default.
/// A provided limit must be positive. Returned counts describe the returned PDF.
pub fn compress(
    input: &[u8],
    preset: ImagePreset,
    dpi_limit: Option<u32>,
) -> Result<(Vec<u8>, CompressionReport), Error> {
    compress_with_budget(input, preset, dpi_limit, MAX_TOTAL_DECOMPRESSED_BYTES)
}

fn compress_with_budget(
    input: &[u8],
    preset: ImagePreset,
    dpi_limit: Option<u32>,
    budget: usize,
) -> Result<(Vec<u8>, CompressionReport), Error> {
    let (max_edge, quality, default_dpi) = preset.settings();
    let dpi = dpi_limit.unwrap_or(default_dpi);
    if dpi == 0 {
        return Err(Error::InvalidDpi);
    }
    let mut report = CompressionReport {
        input_size: input.len(),
        ..Default::default()
    };
    let cap = DEFAULT_MAX_STREAM_DECOMPRESSED_BYTES;
    let mut doc = match load_and_check_input(input, cap) {
        Ok(doc) => doc,
        Err(Error::DecompressionLimitExceeded { .. }) => return Ok(report.original(input, 0)),
        Err(err) => return Err(err),
    };
    let reachable = collect_reachable(&doc);
    let ids: Vec<_> = doc
        .objects
        .iter()
        .filter_map(|(&id, object)| {
            let stream = object.as_stream().ok()?;
            (reachable.contains(&id)
                && get(&doc, &stream.dict, b"Subtype")?.as_name().ok()? == b"Image")
                .then_some(id)
        })
        .collect();
    let total = ids.len();
    let mut remaining = budget;
    let placements = match Placements::collect(&doc, &mut remaining, cap) {
        Ok(placements) => placements,
        Err(reason) => {
            report.skip(reason, usize::from(total != 0));
            return Ok(report.original(input, total));
        }
    };
    report.skip(ImageSkipReason::Inline, placements.inline_count);
    let mut replacements = Vec::new();
    for id in ids {
        let Some(stream) = doc.objects.get(&id).and_then(|o| o.as_stream().ok()) else {
            continue;
        };
        let result =
            ImageSpec::read(&doc, stream, placements.protected.contains(&id)).and_then(|spec| {
                if placements.unknown.contains(&id) {
                    return Err(ImageSkipReason::UnknownPlacement);
                }
                let size = placements
                    .sizes
                    .get(&id)
                    .ok_or(ImageSkipReason::UnknownPlacement)?;
                let scale = (max_edge as f64 / spec.width.max(spec.height) as f64)
                    .min(
                        size.iter()
                            .map(|&(w, h)| {
                                (w * f64::from(dpi) / (72.0 * spec.width as f64))
                                    .min(h * f64::from(dpi) / (72.0 * spec.height as f64))
                            })
                            .fold(0.0, f64::max),
                    )
                    .min(1.0);
                let source = if spec.jpeg {
                    Cow::Borrowed(stream)
                } else {
                    flate_source(&doc, stream)?
                };
                spec.recompress(stream, &source, scale, quality, &mut remaining, cap)
            });
        match result {
            Ok(replacement) => replacements.push((id, replacement)),
            Err(ImageSkipReason::LimitExceeded) => {
                report.skip(ImageSkipReason::LimitExceeded, 1);
                return Ok(report.original(input, total + placements.inline_count));
            }
            Err(reason) => report.skip(reason, 1),
        }
    }
    let processed = replacements.len();
    if processed == 0 {
        return Ok(report.original(input, total + placements.inline_count));
    }
    for (id, stream) in replacements {
        doc.objects.insert(id, stream.into());
    }
    strip_structural_containers(&mut doc);
    clean_trailer(&mut doc);
    // Capture the modified graph before serialization, with the same page/resource IDs.
    let output = DocumentSnapshot::capture(&doc, cap, budget, false).and_then(|snapshot| {
        let output = serialize_classic(&mut doc)?;
        if output.len() >= input.len() {
            return Ok(None);
        }
        verify_output_against_snapshot(&snapshot, &output, cap, budget)?;
        Ok(Some(output))
    });
    match output {
        Ok(Some(output)) => {
            report.processed_images = processed;
            report.output_size = output.len();
            Ok((output, report))
        }
        _ => Ok(report.original(input, total + placements.inline_count)),
    }
}

struct ImageSpec {
    width: usize,
    height: usize,
    channels: usize,
    jpeg: bool,
}

impl ImageSpec {
    fn read(doc: &Document, stream: &Stream, protected: bool) -> Result<Self, ImageSkipReason> {
        use ImageSkipReason::*;
        let dict = &stream.dict;
        if dict.has(b"ImageMask") && get(doc, dict, b"ImageMask") != Some(&Object::Boolean(false)) {
            return Err(ImageMask);
        }
        if dict.has(b"SMask") || dict.has(b"SMaskInData") {
            return Err(SoftMask);
        }
        if dict.has(b"Mask") || protected {
            return Err(Mask);
        }
        if dict.has(b"Decode") {
            return Err(DecodeArray);
        }
        let jpeg = match get(doc, dict, b"Filter").and_then(|filter| match filter {
            Object::Array(items) if items.len() == 1 => {
                doc.dereference(&items[0]).ok()?.1.as_name().ok()
            }
            _ => filter.as_name().ok(),
        }) {
            Some(b"DCTDecode") => true,
            Some(b"FlateDecode") => false,
            _ => return Err(UnsupportedFilter),
        };
        let channels = match get(doc, dict, b"ColorSpace") {
            Some(Object::Name(name)) if name == b"DeviceGray" => 1,
            Some(Object::Name(name)) if name == b"DeviceRGB" => 3,
            Some(Object::Array(items))
                if items.len() == 2 && items[0].as_name().ok() == Some(b"ICCBased") =>
            {
                let profile = doc
                    .dereference(&items[1])
                    .ok()
                    .and_then(|(_, o)| o.as_stream().ok());
                match profile.and_then(|s| integer(doc, &s.dict, b"N")) {
                    Some(n @ (1 | 3)) => n,
                    _ => return Err(UnsupportedColorSpace),
                }
            }
            _ => return Err(UnsupportedColorSpace),
        };
        if integer(doc, dict, b"BitsPerComponent") != Some(8) {
            return Err(UnsupportedBitDepth);
        }
        // External streams, alternate resolutions and explicit JPEG color transforms
        // have semantics beyond the replacement pixel buffer.
        if [b"F".as_slice(), b"Alternates", b"DP"]
            .iter()
            .any(|key| dict.has(key))
            || (jpeg
                && dict.has(b"DecodeParms")
                && get(doc, dict, b"DecodeParms") != Some(&Object::Null))
        {
            return Err(UnsupportedDecodeParameters);
        }
        let width = integer(doc, dict, b"Width")
            .filter(|&n| n > 0)
            .ok_or(InvalidImage)?;
        let height = integer(doc, dict, b"Height")
            .filter(|&n| n > 0)
            .ok_or(InvalidImage)?;
        if width.saturating_mul(height) > MAX_PIXELS {
            return Err(LimitExceeded);
        }
        Ok(Self {
            width,
            height,
            channels,
            jpeg,
        })
    }

    fn recompress(
        &self,
        stream: &Stream,
        source: &Stream,
        scale: f64,
        quality: u8,
        remaining: &mut usize,
        cap: usize,
    ) -> Result<Stream, ImageSkipReason> {
        use ImageSkipReason::*;
        let bytes = self.width * self.height * self.channels;
        let limit = (*remaining).min(cap);
        if bytes > limit {
            return Err(LimitExceeded);
        }
        let pixels = if self.jpeg {
            *remaining -= bytes;
            self.decode_jpeg(&stream.content).ok_or(InvalidImage)?
        } else {
            // Reserve predictor row tags as well as decoded samples.
            let decode_limit = limit.min(bytes + self.height);
            let result = source.decompressed_content_with_limit(decode_limit);
            match result {
                Ok(pixels) => {
                    *remaining -= if stream.dict.has(b"DecodeParms") {
                        decode_limit
                    } else {
                        pixels.len()
                    };
                    pixels
                }
                Err(lopdf::Error::Decompress(DecompressError::MemoryLimitExceeded { .. })) => {
                    return Err(LimitExceeded)
                }
                Err(_) => {
                    *remaining -= decode_limit;
                    return Err(InvalidImage);
                }
            }
        };
        if pixels.len() != bytes {
            return Err(InvalidImage);
        }
        let width = ((self.width as f64 * scale).floor() as usize).clamp(1, self.width);
        let height = ((self.height as f64 * scale).floor() as usize).clamp(1, self.height);
        let pixels = if (width, height) == (self.width, self.height) {
            pixels
        } else {
            self.resize(&pixels, width, height)
        };
        let mut jpeg = Vec::new();
        let color = if self.channels == 1 {
            ExtendedColorType::L8
        } else {
            ExtendedColorType::Rgb8
        };
        JpegEncoder::new_with_quality(&mut jpeg, quality)
            .encode(&pixels, width as u32, height as u32, color)
            .map_err(|_| InvalidImage)?;
        let mut dict = stream.dict.clone();
        dict.set("Filter", "DCTDecode");
        dict.set("Width", width as i64);
        dict.set("Height", height as i64);
        dict.remove(b"DecodeParms");
        let replacement = Stream::new(dict, jpeg);
        if serialized_stream_len(&replacement).map_err(|_| InvalidImage)?
            >= serialized_stream_len(stream).map_err(|_| InvalidImage)?
        {
            return Err(NotSmaller);
        }
        Ok(replacement)
    }

    fn decode_jpeg(&self, data: &[u8]) -> Option<Vec<u8>> {
        let color = if self.channels == 1 {
            ColorSpace::Luma
        } else {
            ColorSpace::RGB
        };
        let options = DecoderOptions::default()
            .set_max_width(self.width)
            .set_max_height(self.height)
            .jpeg_set_out_colorspace(color);
        let mut decoder = JpegDecoder::new_with_options(ZCursor::new(data), options);
        decoder.decode_headers().ok()?;
        let info = decoder.info()?;
        if (
            info.width as usize,
            info.height as usize,
            info.components as usize,
        ) != (self.width, self.height, self.channels)
        {
            return None;
        }
        decoder.decode().ok()
    }

    // Integrate the source pixels covered by each target pixel. Integer coordinates
    // in units of 1/target dimension keep boundary weights exact.
    fn resize(&self, pixels: &[u8], width: usize, height: usize) -> Vec<u8> {
        let mut output = Vec::with_capacity(width * height * self.channels);
        let area = (self.width * self.height) as u64;
        // The source dimension times the target dimension can exceed usize on armv7.
        let (out_w, out_h) = (width as u64, height as u64);
        let (src_w, src_h) = (self.width as u64, self.height as u64);
        for y in 0..height {
            let (top, bottom) = (y as u64 * src_h, (y as u64 + 1) * src_h);
            for x in 0..width {
                let (left, right) = (x as u64 * src_w, (x as u64 + 1) * src_w);
                let mut sums = [0u64; 3];
                for sy in top / out_h..bottom.div_ceil(out_h) {
                    let wy = bottom.min((sy + 1) * out_h) - top.max(sy * out_h);
                    for sx in left / out_w..right.div_ceil(out_w) {
                        let wx = right.min((sx + 1) * out_w) - left.max(sx * out_w);
                        let start = (sy as usize * self.width + sx as usize) * self.channels;
                        for (sum, &pixel) in
                            sums.iter_mut().zip(&pixels[start..start + self.channels])
                        {
                            *sum += u64::from(pixel) * wx * wy;
                        }
                    }
                }
                output.extend(
                    sums[..self.channels]
                        .iter()
                        .map(|sum| ((sum + area / 2) / area) as u8),
                );
            }
        }
        output
    }
}

fn flate_source<'a>(
    doc: &Document,
    stream: &'a Stream,
) -> Result<Cow<'a, Stream>, ImageSkipReason> {
    use ImageSkipReason::UnsupportedDecodeParameters;
    let params = if stream.dict.has(b"DecodeParms") {
        let value = get(doc, &stream.dict, b"DecodeParms").ok_or(UnsupportedDecodeParameters)?;
        let value = match value {
            Object::Array(items) if items.len() == 1 => {
                doc.dereference(&items[0])
                    .map_err(|_| UnsupportedDecodeParameters)?
                    .1
            }
            _ => value,
        };
        match value {
            Object::Null => None,
            Object::Dictionary(dict) => {
                let mut resolved = Dictionary::new();
                for key in [
                    b"Predictor".as_slice(),
                    b"Columns",
                    b"Colors",
                    b"BitsPerComponent",
                ] {
                    if dict.has(key) {
                        let value = get(doc, dict, key)
                            .and_then(|o| o.as_i64().ok())
                            .ok_or(UnsupportedDecodeParameters)?;
                        resolved.set(key.to_vec(), value);
                    }
                }
                Some(resolved)
            }
            _ => return Err(UnsupportedDecodeParameters),
        }
    } else {
        None
    };
    if !stream.dict.has(b"DecodeParms")
        && stream
            .filters()
            .is_ok_and(|f| f == [b"FlateDecode".as_slice()])
    {
        return Ok(Cow::Borrowed(stream));
    }
    let mut source = stream.clone();
    source.dict.set("Filter", "FlateDecode");
    source.dict.remove(b"DecodeParms");
    if let Some(params) = params {
        source.dict.set("DecodeParms", params);
    }
    Ok(Cow::Owned(source))
}

fn integer(doc: &Document, dict: &Dictionary, key: &[u8]) -> Option<usize> {
    get(doc, dict, key)?.as_i64().ok()?.try_into().ok()
}

#[cfg(test)]
mod tests;
