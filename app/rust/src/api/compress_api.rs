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

pub struct FileCompressionReport {
    pub input_size: u64,
    pub output_size: u64,
    pub kept_original: bool,
}

/// Processes a private editing snapshot and writes a candidate only if it shrinks.
pub fn compress_pdf_file(
    source: String,
    output: String,
    preset: Option<CompressionPreset>,
) -> Result<FileCompressionReport, String> {
    use std::io::Write;

    let input = std::fs::read(source).map_err(|error| error.to_string())?;
    let (bytes, report) = if let Some(preset) = preset {
        let result = compress(input, preset, None)?;
        (
            result.bytes,
            FileCompressionReport {
                input_size: result.input_size,
                output_size: result.output_size,
                kept_original: result.kept_original,
            },
        )
    } else {
        let (bytes, report) = pdf_optimize::optimize(&input, pdf_optimize::Options::default())
            .map_err(|error| error.to_string())?;
        (
            bytes,
            FileCompressionReport {
                input_size: report.input_size as u64,
                output_size: report.output_size as u64,
                kept_original: report.kept_original,
            },
        )
    };
    if !report.kept_original {
        let mut file = std::fs::File::create_new(output).map_err(|error| error.to_string())?;
        file.write_all(&bytes).map_err(|error| error.to_string())?;
    }
    Ok(report)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::api::editor_api::EditorSession;

    #[test]
    fn keeps_original_when_image_compression_cannot_shrink_blank_pdf(
    ) -> Result<(), Box<dyn std::error::Error>> {
        let dir = tempfile::tempdir()?;
        let path = |name| dir.path().join(name).to_string_lossy().into_owned();
        let source = path("source.pdf");
        let output = path("output.pdf");
        EditorSession::create_blank(595.0, 842.0, 1, path("journal"))?.save(source.clone())?;
        let original = std::fs::read(&source)?;
        let report = compress_pdf_file(
            source.clone(),
            output.clone(),
            Some(CompressionPreset::Standard),
        )?;
        assert!(report.kept_original);
        assert_eq!(report.input_size, original.len() as u64);
        assert_eq!(report.output_size, report.input_size);
        assert!(!std::path::Path::new(&output).exists());

        assert_eq!(std::fs::read(source)?, original);
        Ok(())
    }

    #[test]
    fn lossless_optimization_writes_a_smaller_valid_pdf() -> Result<(), Box<dyn std::error::Error>>
    {
        let dir = tempfile::tempdir()?;
        let path = |name| dir.path().join(name).to_string_lossy().into_owned();
        let source = path("source.pdf");
        let output = path("output.pdf");
        EditorSession::create_blank(595.0, 842.0, 1, path("journal"))?.save(source.clone())?;
        let mut document = lopdf::Document::load(&source)?;
        document.add_object(lopdf::Stream::new(
            lopdf::Dictionary::new(),
            vec![b'x'; 8192],
        ));
        document.save(&source)?;
        let original = std::fs::read(&source)?;
        let report = compress_pdf_file(source.clone(), output.clone(), None)?;
        assert!(!report.kept_original);
        assert_eq!(report.input_size, original.len() as u64);
        assert!(report.output_size < report.input_size);
        assert_eq!(std::fs::metadata(&output)?.len(), report.output_size);
        assert_eq!(crate::api::editor_api::validate_pdf(output)?, 1);
        assert_eq!(std::fs::read(source)?, original);
        Ok(())
    }
}
