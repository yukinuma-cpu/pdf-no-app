use pdf_optimize::{CompressionReport, ImagePreset};

#[derive(Debug, Clone, Copy)]
pub enum CompressionPreset {
    HighQuality,
    Standard,
    Small,
}

pub struct CompressionSkip {
    pub reason: String,
    pub count: u64,
}

pub struct CompressResult {
    pub bytes: Vec<u8>,
    pub input_size: u64,
    pub output_size: u64,
    pub processed_images: u64,
    pub skipped_images: u64,
    pub skip_reasons: Vec<CompressionSkip>,
    pub kept_original: bool,
}

pub fn compress(
    bytes: Vec<u8>,
    preset: CompressionPreset,
    dpi_limit: Option<u32>,
) -> Result<CompressResult, String> {
    let preset = match preset {
        CompressionPreset::HighQuality => ImagePreset::HighQuality,
        CompressionPreset::Standard => ImagePreset::Standard,
        CompressionPreset::Small => ImagePreset::Small,
    };
    let (
        bytes,
        CompressionReport {
            input_size,
            output_size,
            processed_images,
            skipped_images,
            kept_original,
        },
    ) = pdf_optimize::compress(&bytes, preset, dpi_limit).map_err(|error| error.to_string())?;
    Ok(CompressResult {
        bytes,
        input_size: input_size as u64,
        output_size: output_size as u64,
        processed_images: processed_images as u64,
        skipped_images: skipped_images.values().sum::<usize>() as u64,
        skip_reasons: skipped_images
            .into_iter()
            .map(|(reason, count)| CompressionSkip {
                reason: format!("{reason:?}"),
                count: count as u64,
            })
            .collect(),
        kept_original,
    })
}
