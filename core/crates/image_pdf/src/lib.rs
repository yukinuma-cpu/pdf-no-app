use std::io::{Cursor, Write};

use flate2::{write::ZlibEncoder, Compression};
use lopdf::{
    content::{Content, Operation},
    dictionary, Document, Object, Stream,
};
use zune_jpeg::{
    zune_core::{bytestream::ZCursor, options::DecoderOptions},
    JpegDecoder,
};

pub const MAX_IMAGES: usize = 50;
const MAX_INPUT: usize = 64 * 1024 * 1024;
const MAX_IMAGE_WORKING_BYTES: u64 = 192 * 1024 * 1024;
const MAX_TOTAL_WORKING_BYTES: u64 = 384 * 1024 * 1024;
const MAX_PDF_IMAGE_BYTES: usize = 96 * 1024 * 1024;
const INVALID: &str = "image_invalid";
const TOO_LARGE: &str = "image_too_large";

pub struct ImageInput {
    pub bytes: Vec<u8>,
    pub quarter_turns: u8,
}

#[derive(Clone, Copy)]
pub enum PageSize {
    Fit,
    A4,
    Letter,
}
#[derive(Clone, Copy)]
pub enum Orientation {
    Auto,
    Portrait,
    Landscape,
}
#[derive(Clone, Copy)]
pub enum Fit {
    Contain,
    Cover,
}

fn charge(width: u32, height: u32, budget: &mut u64) -> Result<(), String> {
    let pixels = u64::from(width) * u64::from(height);
    if pixels == 0 || pixels > 100_000_000 || pixels * 16 > MAX_IMAGE_WORKING_BYTES {
        return Err(TOO_LARGE.into());
    }
    // Allow for 16-bit RGBA, splitting alpha, and JPEG decoder working storage.
    *budget = budget.checked_sub(pixels * 16).ok_or(TOO_LARGE)?;
    Ok(())
}

fn image_dict(width: u32, height: u32, bits: u8, space: &str) -> lopdf::Dictionary {
    dictionary! {
        "Type" => "XObject", "Subtype" => "Image", "Width" => width, "Height" => height,
        "ColorSpace" => space, "BitsPerComponent" => bits,
    }
}

fn flate_stream(dict: lopdf::Dictionary, encoder: ZlibEncoder<Vec<u8>>) -> Result<Stream, String> {
    let mut stream = Stream::new(dict, encoder.finish().map_err(|e| e.to_string())?);
    stream.dict.set("Filter", "FlateDecode");
    Ok(stream)
}

const PNG_DECODER_BYTES: usize = 16 * 1024 * 1024;

fn png_peak(input: usize, row: usize, height: u32, band_rows: usize) -> u64 {
    let row = row as u64;
    // At Vec growth, the old and new Flate buffers can coexist. Allow up to
    // three times the raw size plus codec overhead, decoder and row storage.
    (input as u64)
        .saturating_add(row.saturating_mul(u64::from(height)).saturating_mul(3))
        .saturating_add(row.saturating_mul(band_rows as u64))
        .saturating_add(row.saturating_mul(4))
        .saturating_add(2 * PNG_DECODER_BYTES as u64 + 2 * 1024 * 1024)
}

fn png_decoder(bytes: &[u8]) -> png::Decoder<Cursor<&[u8]>> {
    let mut decoder = png::Decoder::new(Cursor::new(bytes));
    decoder.set_limits(png::Limits {
        bytes: PNG_DECODER_BYTES,
    });
    decoder.set_transformations(png::Transformations::EXPAND);
    decoder.set_ignore_text_chunk(true);
    decoder
}

fn read_adam7_band(
    reader: &mut png::Reader<Cursor<&[u8]>>,
    first_row: usize,
    rows: &mut [u8],
    row_size: usize,
    pixel_len: usize,
) -> Result<(), String> {
    // Each tuple gives a pass's first column and row, then its column and row strides.
    const PASSES: [(usize, usize, usize, usize); 7] = [
        (0, 0, 8, 8),
        (4, 0, 8, 8),
        (0, 4, 4, 8),
        (2, 0, 4, 4),
        (0, 2, 2, 4),
        (1, 0, 2, 2),
        (0, 1, 1, 2),
    ];
    let width = reader.info().width as usize;
    let height = reader.info().height as usize;
    for (x, y, dx, dy) in PASSES {
        if x >= width {
            continue;
        }
        for y in (y..height).step_by(dy) {
            let row = reader.next_row().map_err(|_| INVALID)?.ok_or(INVALID)?;
            if let Some(band_row) = y
                .checked_sub(first_row)
                .filter(|&i| i < rows.len() / row_size)
            {
                let start = band_row * row_size;
                let pixels = row.data().chunks_exact(pixel_len);
                if pixels.len() != (width - x).div_ceil(dx) || !pixels.remainder().is_empty() {
                    return Err(INVALID.into());
                }
                let target = &mut rows[start..start + row_size];
                for (column, pixel) in (x..width).step_by(dx).zip(pixels) {
                    let offset = column * pixel_len;
                    target[offset..offset + pixel_len].copy_from_slice(pixel);
                }
            }
        }
    }
    if reader.next_row().map_err(|_| INVALID)?.is_some() {
        return Err(INVALID.into());
    }
    Ok(())
}

fn valid_icc(profile: &[u8], channels: i64) -> Option<()> {
    let word = |offset: usize| {
        let bytes = profile.get(offset..offset + 4)?.try_into().ok()?;
        Some(u32::from_be_bytes(bytes) as usize)
    };
    let size = word(0)?;
    let count = word(128)?;
    let tags_end = count.checked_mul(12)?.checked_add(132)?;
    if size != profile.len()
        || count == 0
        || tags_end > size
        || profile.get(36..40)? != b"acsp"
        || profile.get(16..20)? != if channels == 1 { b"GRAY" } else { b"RGB " }
        || !matches!(profile.get(20..24)?, b"XYZ " | b"Lab ")
    {
        return None;
    }
    let required: &[&[u8; 4]] = if channels == 1 {
        &[b"kTRC"]
    } else {
        &[b"rXYZ", b"gXYZ", b"bXYZ", b"rTRC", b"gTRC", b"bTRC"]
    };
    let mut matrix_tags = 0_u8;
    let mut has_lut = false;
    for offset in (132..tags_end).step_by(12) {
        let name = profile.get(offset..offset + 4)?;
        let start = word(offset + 4)?;
        let length = word(offset + 8)?;
        if start < tags_end
            || !start.is_multiple_of(4)
            || length < 8
            || start.checked_add(length)? > size
        {
            return None;
        }
        let kind = profile.get(start..start + 4)?;
        if let Some(index) = required.iter().position(|tag| *tag == name) {
            let valid = if name.ends_with(b"TRC") {
                matches!(kind, b"curv" | b"para") && length >= 12
            } else {
                kind == b"XYZ " && length >= 20
            };
            if valid {
                matrix_tags |= 1 << index;
            }
        }
        if matches!(name, b"A2B0" | b"D2B0") {
            has_lut |= matches!(kind, b"mft1" | b"mft2" | b"mAB " | b"mpet") && length >= 16;
        }
    }
    (has_lut || matrix_tags == (1 << required.len()) - 1).then_some(())
}

fn gamma_table(gamma: png::ScaledFloat, bits: u8) -> Option<Vec<u16>> {
    let source = f64::from(gamma.into_value());
    let target = 1. / 2.2;
    if source <= 0. || (source - target).abs() <= 0.05 {
        return None;
    }
    let max = (1_u32 << bits) - 1;
    Some(
        (0..=max)
            .map(|sample| {
                let linear = (f64::from(sample) / f64::from(max)).powf(1. / source);
                (linear.powf(target) * f64::from(max)).round() as u16
            })
            .collect(),
    )
}

struct PdfImage {
    color: Stream,
    mask: Option<Stream>,
    profile: Option<Stream>,
    matrix: [f32; 6],
}

fn png(bytes: &[u8], budget: u64) -> Result<PdfImage, String> {
    let mut decoder = png_decoder(bytes);
    let header = decoder.read_header_info().map_err(|_| INVALID)?;
    let (width, height, interlaced) = (header.width, header.height, header.interlaced);
    // Check before the decoder reserves its scanline buffers.
    let widest_row = u64::from(width) * 8;
    if widest_row > PNG_DECODER_BYTES as u64 / 4 {
        return Err(TOO_LARGE.into());
    }
    let mut reader = decoder.read_info().map_err(|_| INVALID)?;
    let row_size = reader
        .output_line_size(width)
        .filter(|&size| size != 0)
        .ok_or(TOO_LARGE)?;
    // Reassemble Adam7 in bounded bands, replaying IDAT for each band.
    // Ordinary PNG scanlines are already in raster order.
    let band_rows = if interlaced {
        (PNG_DECODER_BYTES / row_size).max(1).min(height as usize)
    } else {
        0
    };
    if png_peak(bytes.len(), row_size, height, band_rows) > MAX_IMAGE_WORKING_BYTES.min(budget) {
        return Err(TOO_LARGE.into());
    }
    let (color_type, depth) = reader.output_color_type();
    let bits = depth as u8;
    let (space, channels, has_alpha) = match color_type {
        png::ColorType::Grayscale => ("DeviceGray", 1, false),
        png::ColorType::GrayscaleAlpha => ("DeviceGray", 1, true),
        png::ColorType::Rgb => ("DeviceRGB", 3, false),
        png::ColorType::Rgba => ("DeviceRGB", 3, true),
        png::ColorType::Indexed => return Err(INVALID.into()),
    };
    let info = reader.info();
    let profile = if info.srgb.is_none() {
        info.icc_profile
            .as_deref()
            .filter(|icc| valid_icc(icc, channels).is_some())
            .map(|icc| {
                Stream::new(
                    dictionary! { "N" => channels, "Alternate" => space },
                    icc.to_vec(),
                )
            })
    } else {
        None
    };
    let gamma = if profile.is_none() && info.srgb.is_none() {
        info.gama_chunk.and_then(|gamma| gamma_table(gamma, bits))
    } else {
        None
    };
    let encoder = || ZlibEncoder::new(Vec::new(), Compression::fast());
    let mut color_encoder = encoder();
    let mut alpha_encoder = has_alpha.then(encoder);
    let sample = usize::from(bits / 8);
    let color_len = sample * channels as usize;
    let pixel_len = sample * color_type.samples();
    let mut color_row = Vec::with_capacity(row_size);
    let mut alpha_row = Vec::with_capacity(row_size / color_type.samples());
    let mut write_row = |row: &[u8]| -> Result<(), String> {
        if !has_alpha && gamma.is_none() {
            return color_encoder.write_all(row).map_err(|e| e.to_string());
        }
        color_row.clear();
        alpha_row.clear();
        for pixel in row.chunks_exact(pixel_len) {
            if let Some(table) = &gamma {
                for channel in pixel[..color_len].chunks_exact(sample) {
                    if bits == 8 {
                        color_row.push(table[usize::from(channel[0])] as u8);
                    } else {
                        let value = u16::from_be_bytes([channel[0], channel[1]]);
                        color_row.extend_from_slice(&table[usize::from(value)].to_be_bytes());
                    }
                }
            } else {
                color_row.extend_from_slice(&pixel[..color_len]);
            }
            if has_alpha {
                alpha_row.extend_from_slice(&pixel[color_len..]);
            }
        }
        color_encoder
            .write_all(&color_row)
            .map_err(|e| e.to_string())?;
        if let Some(encoder) = &mut alpha_encoder {
            encoder.write_all(&alpha_row).map_err(|e| e.to_string())?;
        }
        Ok(())
    };

    if interlaced {
        let mut band = vec![0; band_rows * row_size];
        let mut first_row = 0;
        loop {
            let count = band_rows.min(height as usize - first_row);
            let rows = &mut band[..count * row_size];
            read_adam7_band(&mut reader, first_row, rows, row_size, pixel_len)?;
            for row in rows.chunks_exact(row_size) {
                write_row(row)?;
            }
            first_row += count;
            if first_row == height as usize {
                break;
            }
            drop(reader);
            let mut decoder = png_decoder(bytes);
            decoder.set_ignore_iccp_chunk(true);
            reader = decoder.read_info().map_err(|_| INVALID)?;
        }
    } else {
        for _ in 0..height {
            let row = reader.next_row().map_err(|_| INVALID)?.ok_or(INVALID)?;
            if row.data().len() != row_size {
                return Err(INVALID.into());
            }
            write_row(row.data())?;
        }
        if reader.next_row().map_err(|_| INVALID)?.is_some() {
            return Err(INVALID.into());
        }
    }
    reader.finish().map_err(|_| INVALID)?;
    let matrix = orientation_matrix(
        reader
            .info()
            .exif_metadata
            .as_deref()
            .and_then(exif_orientation)
            .unwrap_or(1),
    );
    let mask = alpha_encoder
        .map(|encoder| flate_stream(image_dict(width, height, bits, "DeviceGray"), encoder))
        .transpose()?;
    let color = flate_stream(image_dict(width, height, bits, space), color_encoder)?;
    Ok(PdfImage {
        color,
        mask,
        profile,
        matrix,
    })
}

fn adobe_transform(mut header: &[u8]) -> Option<u8> {
    header = header.get(2..)?;
    loop {
        header = header.strip_prefix(&[0xff])?;
        while let Some(rest) = header.strip_prefix(&[0xff]) {
            header = rest;
        }
        let (&marker, rest) = header.split_first()?;
        if matches!(marker, 0xda | 0xd9) {
            return None;
        }
        let length = usize::from(u16::from_be_bytes(rest.get(..2)?.try_into().ok()?));
        let segment = rest.get(2..length)?;
        if marker == 0xee && segment.starts_with(b"Adobe") {
            return segment.get(11).copied();
        }
        header = rest.get(length..)?;
    }
}

fn exif_orientation(tiff: &[u8]) -> Option<u16> {
    let tiff = tiff.strip_prefix(b"Exif\0\0").unwrap_or(tiff);
    let little = match tiff.get(..2)? {
        b"II" => true,
        b"MM" => false,
        _ => return None,
    };
    let short = |value: &[u8]| {
        let bytes = value.try_into().ok()?;
        Some(if little {
            u16::from_le_bytes(bytes)
        } else {
            u16::from_be_bytes(bytes)
        })
    };
    let long = |value: &[u8]| {
        let bytes = value.try_into().ok()?;
        Some(if little {
            u32::from_le_bytes(bytes)
        } else {
            u32::from_be_bytes(bytes)
        })
    };
    if short(tiff.get(2..4)?)? != 42 {
        return None;
    }
    let entries = tiff.get(long(tiff.get(4..8)?)? as usize..)?;
    let count = short(entries.get(..2)?)?;
    let (entries, _) = entries.get(2..)?.as_chunks::<12>();
    for entry in entries.iter().take(usize::from(count)) {
        if short(&entry[..2])? == 0x112 && short(&entry[2..4])? == 3 && long(&entry[4..8])? == 1 {
            return short(&entry[8..10]);
        }
    }
    None
}

fn orientation_matrix(orientation: u16) -> [f32; 6] {
    match orientation {
        2 => [-1., 0., 0., 1., 1., 0.],
        3 => [-1., 0., 0., -1., 1., 1.],
        4 => [1., 0., 0., -1., 0., 1.],
        5 => [0., -1., -1., 0., 1., 1.],
        6 => [0., -1., 1., 0., 0., 1.],
        7 => [0., 1., 1., 0., 0., 0.],
        8 => [0., 1., -1., 0., 1., 0.],
        _ => [1., 0., 0., 1., 0., 0.],
    }
}

fn jpeg(bytes: Vec<u8>, budget: &mut u64) -> Result<(Stream, [f32; 6]), String> {
    let options = DecoderOptions::new_safe().set_strict_mode(true);
    let mut decoder = JpegDecoder::new_with_options(ZCursor::new(bytes.as_slice()), options);
    decoder.decode_headers().map_err(|_| INVALID)?;
    let info = decoder.info().ok_or(INVALID)?;
    let (width, height) = (u32::from(info.width), u32::from(info.height));
    charge(width, height, budget)?;
    let space = match info.components {
        1 => "DeviceGray",
        3 => "DeviceRGB",
        4 => "DeviceCMYK",
        _ => return Err(INVALID.into()),
    };
    let matrix = orientation_matrix(
        info.exif_data
            .as_deref()
            .and_then(exif_orientation)
            .unwrap_or(1),
    );
    // Verify the entropy data, but preserve the original compressed stream.
    decoder.decode().map_err(|_| INVALID)?;
    let mut dict = image_dict(width, height, 8, space);
    dict.set("Filter", "DCTDecode");
    if let Some(transform) = adobe_transform(&bytes) {
        if info.components == 4 {
            dict.set(
                "Decode",
                [1, 0, 1, 0, 1, 0, 1, 0]
                    .into_iter()
                    .map(Object::Integer)
                    .collect::<Vec<_>>(),
            );
        }
        dict.set(
            "DecodeParms",
            dictionary! { "ColorTransform" => i64::from(transform != 0) },
        );
    }
    Ok((Stream::new(dict, bytes), matrix))
}

fn turn([a, b, c, d, x, y]: [f32; 6]) -> [f32; 6] {
    [b, -a, d, -c, y, 1. - x]
}

fn page_dimensions(
    image: (f32, f32),
    size: PageSize,
    orientation: Orientation,
    margin: f32,
) -> (f32, f32) {
    let (iw, ih) = image;
    let (mut width, mut height) = match size {
        PageSize::Fit => {
            let scale = (14_400. - 2. * margin) / iw.max(ih);
            let scale = scale.min(1.);
            (iw * scale + 2. * margin, ih * scale + 2. * margin)
        }
        PageSize::A4 => (595.276, 841.89),
        PageSize::Letter => (612., 792.),
    };
    let landscape = match orientation {
        Orientation::Auto => iw > ih,
        Orientation::Portrait => false,
        Orientation::Landscape => true,
    };
    if (width > height) != landscape {
        std::mem::swap(&mut width, &mut height);
    }
    (width, height)
}

pub fn images_to_pdf(
    images: Vec<ImageInput>,
    size: PageSize,
    orientation: Orientation,
    margin: f32,
    fit: Fit,
) -> Result<Vec<u8>, String> {
    if images
        .iter()
        .try_fold(0usize, |total, image| total.checked_add(image.bytes.len()))
        .is_none_or(|total| total > MAX_INPUT)
    {
        return Err(TOO_LARGE.into());
    }
    let mut builder = ImagePdfBuilder::new(size, orientation, margin, fit)?;
    for image in images {
        builder.add_image(image)?;
    }
    builder.finish()
}

pub struct ImagePdfBuilder {
    document: Document,
    pages_id: lopdf::ObjectId,
    kids: Vec<Object>,
    input_bytes: usize,
    encoded_bytes: usize,
    retained_bytes: u64,
    size: PageSize,
    orientation: Orientation,
    margin: f32,
    fit: Fit,
}

impl ImagePdfBuilder {
    pub fn new(
        size: PageSize,
        orientation: Orientation,
        margin: f32,
        fit: Fit,
    ) -> Result<Self, String> {
        if !(0. ..=200.).contains(&margin) {
            return Err("image_margin_invalid".into());
        }
        let mut document = Document::with_version("1.7");
        let pages_id = document.new_object_id();
        Ok(Self {
            document,
            pages_id,
            kids: Vec::new(),
            input_bytes: 0,
            encoded_bytes: 0,
            retained_bytes: 0,
            size,
            orientation,
            margin,
            fit,
        })
    }

    pub fn add_image(&mut self, input: ImageInput) -> Result<(), String> {
        if self.kids.len() >= MAX_IMAGES {
            return Err("image_count_invalid".into());
        }
        if input.quarter_turns > 3 {
            return Err("image_rotation_invalid".into());
        }
        let input_bytes = self
            .input_bytes
            .checked_add(input.bytes.len())
            .ok_or(TOO_LARGE)?;
        if input_bytes > MAX_INPUT {
            return Err(TOO_LARGE.into());
        }
        let available = MAX_TOTAL_WORKING_BYTES - self.retained_bytes;
        let PdfImage {
            color: mut stream,
            mut matrix,
            mask,
            profile,
        } = if input.bytes.starts_with(&[0xff, 0xd8]) {
            let mut budget = available.saturating_sub(input.bytes.len() as u64);
            let (color, matrix) = jpeg(input.bytes, &mut budget)?;
            PdfImage {
                color,
                matrix,
                mask: None,
                profile: None,
            }
        } else if input.bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
            png(&input.bytes, available)?
        } else {
            return Err(INVALID.into());
        };
        let streams = [&stream]
            .into_iter()
            .chain(mask.iter())
            .chain(profile.iter());
        let encoded_bytes =
            self.encoded_bytes + streams.clone().map(|s| s.content.len()).sum::<usize>();
        let retained_bytes =
            self.retained_bytes + streams.map(|s| s.content.capacity() as u64).sum::<u64>();
        if encoded_bytes > MAX_PDF_IMAGE_BYTES || retained_bytes > MAX_TOTAL_WORKING_BYTES {
            return Err(TOO_LARGE.into());
        }
        let (size, orientation, margin, fit) = (self.size, self.orientation, self.margin, self.fit);
        let document = &mut self.document;
        let pages_id = self.pages_id;
        for _ in 0..input.quarter_turns {
            matrix = turn(matrix);
        }
        let mut iw = stream
            .dict
            .get(b"Width")
            .and_then(Object::as_i64)
            .map_err(|_| INVALID)? as f32;
        let mut ih = stream
            .dict
            .get(b"Height")
            .and_then(Object::as_i64)
            .map_err(|_| INVALID)? as f32;
        if matrix[0] == 0. {
            std::mem::swap(&mut iw, &mut ih);
        }
        let (width, height) = page_dimensions((iw, ih), size, orientation, margin);
        let (inner_w, inner_h) = (width - 2. * margin, height - 2. * margin);
        let scale = match fit {
            Fit::Contain => (inner_w / iw).min(inner_h / ih),
            Fit::Cover => (inner_w / iw).max(inner_h / ih),
        };
        let (dw, dh) = (iw * scale, ih * scale);
        let [a, b, c, d, x, y] = matrix;
        let ops = Content {
            operations: vec![
                Operation::new("q", vec![]),
                Operation::new(
                    "re",
                    vec![margin.into(), margin.into(), inner_w.into(), inner_h.into()],
                ),
                Operation::new("W", vec![]),
                Operation::new("n", vec![]),
                Operation::new(
                    "cm",
                    [
                        a * dw,
                        b * dh,
                        c * dw,
                        d * dh,
                        (width - dw) / 2. + x * dw,
                        (height - dh) / 2. + y * dh,
                    ]
                    .into_iter()
                    .map(Object::from)
                    .collect(),
                ),
                Operation::new("Do", vec![Object::Name(b"Im".to_vec())]),
                Operation::new("Q", vec![]),
            ],
        };
        let content = ops.encode().map_err(|e| e.to_string())?;
        if let Some(mask) = mask {
            stream.dict.set("SMask", document.add_object(mask));
        }
        if let Some(profile) = profile {
            stream.dict.set(
                "ColorSpace",
                vec![
                    Object::Name(b"ICCBased".to_vec()),
                    Object::Reference(document.add_object(profile)),
                ],
            );
        }
        let image_id = document.add_object(stream);
        let content = document.add_object(Stream::new(dictionary! {}, content));
        self.kids
            .push(Object::Reference(document.add_object(dictionary! {
                "Type" => "Page", "Parent" => pages_id, "Contents" => content,
                "MediaBox" => vec![0.into(), 0.into(), width.into(), height.into()],
                "Resources" => dictionary! { "XObject" => dictionary! { "Im" => image_id } },
            })));
        self.input_bytes = input_bytes;
        self.encoded_bytes = encoded_bytes;
        self.retained_bytes = retained_bytes;
        Ok(())
    }

    pub fn finish(self) -> Result<Vec<u8>, String> {
        let Self {
            mut document,
            pages_id,
            kids,
            ..
        } = self;
        if kids.is_empty() {
            return Err("image_count_invalid".into());
        }
        let count = kids.len();
        document.objects.insert(
            pages_id,
            dictionary! { "Type" => "Pages", "Kids" => kids, "Count" => count as i64 }.into(),
        );
        let catalog = document.add_object(dictionary! { "Type" => "Catalog", "Pages" => pages_id });
        document.trailer.set("Root", catalog);
        let mut bytes = Vec::with_capacity(self.encoded_bytes + count * 2048 + 1024);
        document.save_to(&mut bytes).map_err(|e| e.to_string())?;
        drop(document);
        if engine_lopdf::validate_bytes(&bytes).map_err(|e| e.to_string())? != count {
            return Err("image_pdf_page_count_invalid".into());
        }
        Ok(bytes)
    }
}

#[cfg(test)]
#[allow(clippy::unwrap_used)]
mod tests {
    use super::*;

    fn sample_png(color: png::ColorType, depth: png::BitDepth, data: &[u8]) -> Vec<u8> {
        let mut bytes = Vec::new();
        let mut encoder = png::Encoder::new(&mut bytes, 2, 1);
        encoder.set_color(color);
        encoder.set_depth(depth);
        if color == png::ColorType::Indexed {
            encoder.set_palette(vec![255, 0, 0, 0, 0, 255]);
            encoder.set_trns(vec![255, 80]);
        }
        let mut writer = encoder.write_header().unwrap();
        writer.write_image_data(data).unwrap();
        writer.finish().unwrap();
        bytes
    }

    fn tiff(orientation: u8) -> Vec<u8> {
        vec![
            b'I',
            b'I',
            42,
            0,
            8,
            0,
            0,
            0,
            1,
            0,
            0x12,
            1,
            3,
            0,
            1,
            0,
            0,
            0,
            orientation,
            0,
            0,
            0,
            0,
            0,
            0,
            0,
        ]
    }

    fn marker(out: &mut Vec<u8>, kind: u8, data: &[u8]) {
        out.extend_from_slice(&[0xff, kind]);
        out.extend_from_slice(&((data.len() + 2) as u16).to_be_bytes());
        out.extend_from_slice(data);
    }

    // One MCU of uniform blocks. Each block is a zero DC difference and EOB.
    fn sample_jpeg(components: u8, adobe: Option<u8>, orientation: u8) -> Vec<u8> {
        let mut out = vec![0xff, 0xd8];
        if let Some(transform) = adobe {
            marker(
                &mut out,
                0xee,
                &[b'A', b'd', b'o', b'b', b'e', 0, 100, 0, 0, 0, 0, transform],
            );
        }
        if orientation != 1 {
            let mut exif = b"Exif\0\0".to_vec();
            exif.extend(tiff(orientation));
            marker(&mut out, 0xe1, &exif);
        }
        let mut quantization = vec![0];
        quantization.extend_from_slice(&[1; 64]);
        marker(&mut out, 0xdb, &quantization);
        let mut frame = vec![8, 0, 2, 0, 3, components];
        let mut scan = vec![components];
        for id in 1..=components {
            frame.extend_from_slice(&[id, 0x11, 0]);
            scan.extend_from_slice(&[id, 0]);
        }
        marker(&mut out, 0xc0, &frame);
        let mut huffman = Vec::new();
        for table in [0, 0x10] {
            huffman.extend_from_slice(&[table, 1]);
            huffman.extend_from_slice(&[0; 16]);
        }
        marker(&mut out, 0xc4, &huffman);
        scan.extend_from_slice(&[0, 63, 0]);
        marker(&mut out, 0xda, &scan);
        out.extend_from_slice(&[((0xff_u16) >> (components * 2)) as u8, 0xff, 0xd9]);
        out
    }

    fn convert(bytes: Vec<u8>, turns: u8) -> Vec<u8> {
        images_to_pdf(
            vec![ImageInput {
                bytes,
                quarter_turns: turns,
            }],
            PageSize::Fit,
            Orientation::Auto,
            0.,
            Fit::Contain,
        )
        .unwrap()
    }

    fn image_stream(doc: &Document) -> &Stream {
        let id = doc.get_pages()[&1];
        let page = doc.get_dictionary(id).unwrap();
        let resources = page.get(b"Resources").unwrap().as_dict().unwrap();
        let objects = resources.get(b"XObject").unwrap().as_dict().unwrap();
        doc.get_object(objects.get(b"Im").unwrap().as_reference().unwrap())
            .unwrap()
            .as_stream()
            .unwrap()
    }

    #[test]
    fn jpeg_streams_remain_unchanged() {
        for (components, adobe, space) in [
            (1, None, b"DeviceGray".as_slice()),
            (3, None, b"DeviceRGB".as_slice()),
            (3, Some(0), b"DeviceRGB".as_slice()),
            (4, None, b"DeviceCMYK".as_slice()),
            (4, Some(0), b"DeviceCMYK".as_slice()),
            (4, Some(2), b"DeviceCMYK".as_slice()),
        ] {
            let jpeg = sample_jpeg(components, adobe, 1);
            let doc = Document::load_mem(&convert(jpeg.clone(), 0)).unwrap();
            let stream = image_stream(&doc);
            assert_eq!(stream.content, jpeg);
            assert_eq!(
                stream.dict.get(b"ColorSpace").unwrap().as_name().unwrap(),
                space
            );
            assert_eq!(
                stream.dict.get(b"Filter").unwrap().as_name().unwrap(),
                b"DCTDecode"
            );
            if components == 4 && adobe.is_some() {
                let decode = stream.dict.get(b"Decode").unwrap().as_array().unwrap();
                assert_eq!(
                    decode
                        .iter()
                        .map(|value| value.as_i64().unwrap())
                        .collect::<Vec<_>>(),
                    [1, 0, 1, 0, 1, 0, 1, 0],
                );
            } else {
                assert!(!stream.dict.has(b"Decode"));
            }
        }
    }

    fn png_with_metadata(info: png::Info<'_>, pixels: &[u8]) -> Vec<u8> {
        let mut bytes = Vec::new();
        let mut writer = png::Encoder::with_info(&mut bytes, info)
            .unwrap()
            .write_header()
            .unwrap();
        writer.write_image_data(pixels).unwrap();
        writer.finish().unwrap();
        bytes
    }

    #[test]
    fn all_exif_orientations_place_the_four_png_colors() {
        let samples = [
            255, 0, 0, 0, 255, 0, 0, 0, 0, 0, 0, 0, 0, 0, 255, 255, 255, 0,
        ];
        let corners = [[255, 0, 0], [0, 255, 0], [0, 0, 255], [255, 255, 0]];
        for (index, expected) in [
            [0, 1, 2, 3],
            [1, 0, 3, 2],
            [3, 2, 1, 0],
            [2, 3, 0, 1],
            [0, 2, 1, 3],
            [2, 0, 3, 1],
            [3, 1, 2, 0],
            [1, 3, 0, 2],
        ]
        .into_iter()
        .enumerate()
        {
            let orientation = (index + 1) as u8;
            let mut info = png::Info::with_size(2, 3);
            info.color_type = png::ColorType::Rgb;
            info.exif_metadata = Some(tiff(orientation).into());
            let pdf = convert(png_with_metadata(info, &samples), 0);
            assert_eq!(engine_lopdf::validate_bytes(&pdf).unwrap(), 1);
            let doc = Document::load_mem(&pdf).unwrap();
            let page = doc.get_pages()[&1];
            let matrix = doc
                .get_and_decode_page_content(page)
                .unwrap()
                .operations
                .into_iter()
                .find(|op| op.operator == "cm")
                .unwrap()
                .operands;
            let numbers = matrix
                .iter()
                .map(|value| value.as_float().unwrap())
                .collect::<Vec<_>>();
            let (width, height) = if orientation <= 4 { (2., 3.) } else { (3., 2.) };
            let raster = image_stream(&doc).decompressed_content().unwrap();
            let mut placed = [[0; 3]; 4];
            for ((x, y), offset) in [((0., 1.), 0), ((1., 1.), 3), ((0., 0.), 12), ((1., 0.), 15)] {
                let dx = numbers[0] * x + numbers[2] * y + numbers[4];
                let dy = numbers[1] * x + numbers[3] * y + numbers[5];
                assert!(dx == 0. || dx == width);
                assert!(dy == 0. || dy == height);
                let output = usize::from(dy == 0.) * 2 + usize::from(dx == width);
                placed[output].copy_from_slice(&raster[offset..offset + 3]);
            }
            assert_eq!(
                placed,
                expected.map(|corner| corners[corner]),
                "EXIF {orientation}"
            );
        }
    }

    // Matrix/TRC ICC profile with a D50 white point and gamma 1 curves.
    fn sample_icc(gray: bool) -> Vec<u8> {
        let xyz = |x: i32, y: i32, z: i32| {
            let mut data = b"XYZ \0\0\0\0".to_vec();
            for value in [x, y, z] {
                data.extend(value.to_be_bytes());
            }
            data
        };
        let curve = b"curv\0\0\0\0\0\0\0\0".to_vec();
        let white = xyz(63190, 65536, 54061);
        let mut tags = vec![(b"wtpt", white.clone())];
        if gray {
            tags.push((b"kTRC", curve));
        } else {
            tags.extend([
                (b"rXYZ", xyz(28578, 14581, 913)),
                (b"gXYZ", xyz(25240, 46980, 6364)),
                (b"bXYZ", xyz(9372, 3975, 46784)),
                (b"rTRC", curve.clone()),
                (b"gTRC", curve.clone()),
                (b"bTRC", curve),
            ]);
        }
        let mut profile = vec![0; 132 + tags.len() * 12];
        profile[8..12].copy_from_slice(&[2, 0x10, 0, 0]);
        profile[12..16].copy_from_slice(b"mntr");
        profile[16..20].copy_from_slice(if gray { b"GRAY" } else { b"RGB " });
        profile[20..24].copy_from_slice(b"XYZ ");
        profile[36..40].copy_from_slice(b"acsp");
        profile[68..80].copy_from_slice(&white[8..]);
        profile[128..132].copy_from_slice(&(tags.len() as u32).to_be_bytes());
        for (index, (name, tag)) in tags.into_iter().enumerate() {
            let base = 132 + index * 12;
            let offset = profile.len() as u32;
            profile[base..base + 4].copy_from_slice(name);
            profile[base + 4..base + 8].copy_from_slice(&offset.to_be_bytes());
            profile[base + 8..base + 12].copy_from_slice(&(tag.len() as u32).to_be_bytes());
            profile.extend(tag);
        }
        let len = profile.len() as u32;
        profile[..4].copy_from_slice(&len.to_be_bytes());
        profile
    }

    #[test]
    fn png_color_metadata_prefers_icc_and_srgb_over_gamma() {
        for (gray, channels) in [(false, 3), (true, 1)] {
            let data = vec![64; channels];
            let mut info = png::Info::with_size(1, 1);
            info.color_type = if gray {
                png::ColorType::Grayscale
            } else {
                png::ColorType::Rgb
            };
            info.source_gamma = Some(png::ScaledFloat::new(1.));
            let profile = sample_icc(gray);
            info.icc_profile = Some(profile.clone().into());

            let doc =
                Document::load_mem(&convert(png_with_metadata(info.clone(), &data), 0)).unwrap();
            let image = image_stream(&doc);
            let space = image.dict.get(b"ColorSpace").unwrap().as_array().unwrap();
            assert_eq!(space[0].as_name().unwrap(), b"ICCBased");
            let embedded = doc
                .get_object(space[1].as_reference().unwrap())
                .unwrap()
                .as_stream()
                .unwrap();
            assert_eq!(
                embedded.dict.get(b"N").unwrap().as_i64().unwrap(),
                channels as i64
            );
            assert_eq!(embedded.content, profile);
            assert_eq!(image.decompressed_content().unwrap(), data);

            let mut broken = profile;
            broken[136..140].copy_from_slice(&u32::MAX.to_be_bytes());
            info.icc_profile = Some(broken.into());
            let doc = Document::load_mem(&convert(png_with_metadata(info, &data), 0)).unwrap();
            let image = image_stream(&doc);
            assert_eq!(
                image.dict.get(b"ColorSpace").unwrap().as_name().unwrap(),
                if gray {
                    b"DeviceGray".as_slice()
                } else {
                    b"DeviceRGB".as_slice()
                }
            );
            assert_eq!(image.decompressed_content().unwrap(), vec![136; channels]);
        }
        let mut info = png::Info::with_size(1, 1);
        info.color_type = png::ColorType::Rgb;
        info.srgb = Some(png::SrgbRenderingIntent::Perceptual);
        info.source_gamma = Some(png::ScaledFloat::new(1.));
        let samples = [64, 64, 64];
        let doc = Document::load_mem(&convert(png_with_metadata(info, &samples), 0)).unwrap();
        let image = image_stream(&doc);
        assert_eq!(
            image.dict.get(b"ColorSpace").unwrap().as_name().unwrap(),
            b"DeviceRGB"
        );
        assert_eq!(image.decompressed_content().unwrap(), samples);
    }

    #[test]
    fn png_budget_uses_estimated_peak() {
        let bytes = sample_png(png::ColorType::Rgba, png::BitDepth::Sixteen, &[0; 16]);
        let estimated = png_peak(bytes.len(), 16, 1, 0);
        assert!(matches!(png(&bytes, estimated - 1), Err(error) if error == "image_too_large"));
        assert!(png(&bytes, estimated).is_ok());
        assert!(png_peak(64, 4096 * 8, 4096, 0) > MAX_IMAGE_WORKING_BYTES);
    }

    #[test]
    fn incomplete_builder_can_be_dropped_and_failed_add_can_be_retried() {
        let build =
            || ImagePdfBuilder::new(PageSize::Fit, Orientation::Auto, 0., Fit::Contain).unwrap();
        let input = || ImageInput {
            bytes: sample_jpeg(1, None, 1),
            quarter_turns: 0,
        };
        let mut cancelled = build();
        cancelled.add_image(input()).unwrap();
        drop(cancelled);

        let mut next = build();
        assert!(next
            .add_image(ImageInput {
                bytes: vec![],
                quarter_turns: 0
            })
            .is_err());
        next.add_image(input()).unwrap();
        let pdf = next.finish().unwrap();
        assert_eq!(Document::load_mem(&pdf).unwrap().get_pages().len(), 1);
        assert_eq!(engine_lopdf::validate_bytes(&pdf).unwrap(), 1);
    }

    #[test]
    fn exif_and_manual_rotation_compose() {
        let bytes = sample_jpeg(3, None, 6);
        for (turns, expected) in [(0, [2., 3.]), (1, [3., 2.])] {
            let doc = Document::load_mem(&convert(bytes.clone(), turns)).unwrap();
            let page = doc.get_dictionary(doc.get_pages()[&1]).unwrap();
            let bounds = page.get(b"MediaBox").unwrap().as_array().unwrap();
            assert_eq!(
                [bounds[2].as_float().unwrap(), bounds[3].as_float().unwrap()],
                expected
            );
        }
    }

    #[test]
    fn png_16_bit_and_palette_alpha_are_separate_masks() {
        let samples = [0, 1, 0, 2, 0, 3, 0, 4, 0, 5, 0, 6, 0, 7, 0, 8];
        for (png, depth, color, alpha) in [
            (
                sample_png(png::ColorType::Rgba, png::BitDepth::Sixteen, &samples),
                16,
                vec![0, 1, 0, 2, 0, 3, 0, 5, 0, 6, 0, 7],
                vec![0, 4, 0, 8],
            ),
            (
                sample_png(png::ColorType::Indexed, png::BitDepth::One, &[0x40]),
                8,
                vec![255, 0, 0, 0, 0, 255],
                vec![255, 80],
            ),
        ] {
            let doc = Document::load_mem(&convert(png, 0)).unwrap();
            let stream = image_stream(&doc);
            let alpha_id = stream.dict.get(b"SMask").unwrap().as_reference().unwrap();
            let mask = doc.get_object(alpha_id).unwrap().as_stream().unwrap();
            assert_eq!(
                stream
                    .dict
                    .get(b"BitsPerComponent")
                    .unwrap()
                    .as_i64()
                    .unwrap(),
                depth
            );
            assert_eq!(stream.decompressed_content().unwrap(), color);
            assert_eq!(mask.decompressed_content().unwrap(), alpha);
        }
    }

    #[test]
    fn adam7_passes_are_reassembled_in_row_order() {
        // Use the Adam7 pass map to generate a scanline stream covering all seven passes.
        const PASSES: [&[u8; 8]; 8] = [
            b"16462646",
            b"77777777",
            b"56565656",
            b"77777777",
            b"36463646",
            b"77777777",
            b"56565656",
            b"77777777",
        ];
        let width = 9;
        let height = 9;
        let raster: Vec<u8> = (0..(width * height) as u8).collect();
        let mut encoder = ZlibEncoder::new(Vec::new(), Compression::fast());
        for pass in b'1'..=b'7' {
            for y in 0..height {
                let mut columns = (0..width)
                    .filter(|x| PASSES[y % 8][x % 8] == pass)
                    .peekable();
                if columns.peek().is_some() {
                    encoder.write_all(&[0]).unwrap();
                    for x in columns {
                        encoder.write_all(&[raster[y * width + x]]).unwrap();
                    }
                }
            }
        }
        let mut info = png::Info::with_size(width as u32, height as u32);
        info.interlaced = true;
        let mut bytes = Vec::new();
        let mut writer = png::Encoder::with_info(&mut bytes, info)
            .unwrap()
            .write_header()
            .unwrap();
        writer
            .write_chunk(png::chunk::IDAT, &encoder.finish().unwrap())
            .unwrap();
        writer.finish().unwrap();

        for (y, expected) in raster.chunks_exact(width).enumerate() {
            let mut reader = png_decoder(&bytes).read_info().unwrap();
            let mut row = vec![0; width];
            read_adam7_band(&mut reader, y, &mut row, width, 1).unwrap();
            assert_eq!(row, expected);
        }
        let doc = Document::load_mem(&convert(bytes, 0)).unwrap();
        assert_eq!(image_stream(&doc).decompressed_content().unwrap(), raster);
    }

    #[test]
    fn rejects_corrupt_and_oversized_inputs() {
        let mut jpeg = sample_jpeg(3, None, 1);
        jpeg.truncate(jpeg.len() - 5);
        let mut png = sample_png(png::ColorType::Grayscale, png::BitDepth::Eight, &[0, 0]);
        png.truncate(png.len() - 10);
        for bytes in [vec![], jpeg, png] {
            let input = ImageInput {
                bytes,
                quarter_turns: 0,
            };
            assert_eq!(
                images_to_pdf(
                    vec![input],
                    PageSize::Fit,
                    Orientation::Auto,
                    0.,
                    Fit::Contain
                ),
                Err("image_invalid".into())
            );
        }
        let mut budget = MAX_IMAGE_WORKING_BYTES;
        assert_eq!(
            charge(20_000, 20_000, &mut budget),
            Err("image_too_large".into())
        );
        assert!(charge(3000, 3000, &mut budget).is_ok());
        assert!(charge(3000, 3000, &mut budget).is_err());
    }

    #[test]
    fn page_sizes_and_fitting() {
        for (size, orientation, expected) in [
            (PageSize::Fit, Orientation::Auto, (120., 70.)),
            (PageSize::A4, Orientation::Auto, (841.89, 595.276)),
            (PageSize::Letter, Orientation::Portrait, (612., 792.)),
        ] {
            assert_eq!(
                page_dimensions((100., 50.), size, orientation, 10.),
                expected
            );
        }
        for (fit, expected_width) in [(Fit::Contain, 592.), (Fit::Cover, 1544.)] {
            let bytes = sample_png(png::ColorType::Grayscale, png::BitDepth::Eight, &[0, 0]);
            let bytes = images_to_pdf(
                vec![ImageInput {
                    bytes,
                    quarter_turns: 0,
                }],
                PageSize::Letter,
                Orientation::Portrait,
                10.,
                fit,
            )
            .unwrap();
            let doc = Document::load_mem(&bytes).unwrap();
            let page = doc.get_pages()[&1];
            let content = doc.get_and_decode_page_content(page).unwrap();
            let matrix = &content
                .operations
                .iter()
                .find(|op| op.operator == "cm")
                .unwrap()
                .operands;
            assert_eq!(matrix[0].as_float().unwrap(), expected_width);
            assert!(content.operations.iter().any(|op| op.operator == "W"));
        }
    }
}
