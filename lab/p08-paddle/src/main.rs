mod deskew;
mod layout;

use anyhow::{Context, Result, ensure};
use image::{RgbImage, imageops};
use layout::{Line, arrange, detect_areas};
use rten::{Model, Value, ValueView};
use rten_tensor::{AsView, Layout};
use serde::{Deserialize, Serialize};
use std::{
    env, fs,
    path::{Path, PathBuf},
    time::Instant,
};

const MEAN: [f32; 3] = [0.485, 0.456, 0.406];
const STD: [f32; 3] = [0.229, 0.224, 0.225];

struct Engine {
    det: Model,
    rec: Model,
    ori: Option<Model>,
    dictionary: Vec<String>,
}

fn run(model: &Model, width: u32, height: u32, data: &[f32]) -> Result<Value> {
    let input = ValueView::from_shape([1, 3, height as usize, width as usize], data)?;
    Ok(model.run_one(input.into(), None)?)
}

fn tensor(
    image: &RgbImage,
    width: u32,
    channels: [usize; 3],
    mean: [f32; 3],
    std: [f32; 3],
) -> Vec<f32> {
    let plane = (width * image.height()) as usize;
    let mut result = vec![0.; plane * 3];
    for (x, y, pixel) in image.enumerate_pixels() {
        for channel in 0..3 {
            let index = channel * plane + (y * width + x) as usize;
            result[index] =
                (f32::from(pixel[channels[channel]]) / 255. - mean[channel]) / std[channel];
        }
    }
    result
}

fn resize(image: &RgbImage, width: u32, height: u32) -> RgbImage {
    imageops::resize(image, width, height, imageops::FilterType::Triangle)
}

fn decode_ctc(scores: &[f32], classes: usize, dictionary: &[String]) -> Result<String> {
    // PaddleOCR CTC heads: index 0 is blank, then the dictionary, and with
    // use_space_char (the PP-OCRv5 default) one trailing class for a space.
    let with_space = classes == dictionary.len() + 2;
    ensure!(
        classes == dictionary.len() + 1 || with_space,
        "CTC classes {classes}, expected {} or {}",
        dictionary.len() + 1,
        dictionary.len() + 2
    );
    let mut result = String::new();
    let mut previous = 0;
    for frame in scores.chunks_exact(classes) {
        let label = frame
            .iter()
            .enumerate()
            .max_by(|a, b| a.1.total_cmp(b.1))
            .context("empty recognition frame")?
            .0;
        if label != 0 && label != previous {
            match dictionary.get(label - 1) {
                Some(text) => result.push_str(text),
                None if with_space => result.push(' '),
                None => anyhow::bail!("CTC label {label} out of range"),
            }
        }
        previous = label;
    }
    Ok(result)
}

impl Engine {
    fn load(models: &Path, orientation: bool) -> Result<Self> {
        let load = |name: &str| {
            let path = models.join(name);
            Model::load_file(&path).with_context(|| format!("loading {}", path.display()))
        };
        Ok(Self {
            det: load("det.onnx")?,
            rec: load("rec.onnx")?,
            ori: orientation.then(|| load("ori.onnx")).transpose()?,
            dictionary: serde_json::from_slice(&fs::read(models.join("dictionary.json"))?)?,
        })
    }

    fn recognize(&self, mut crop: RgbImage) -> Result<String> {
        if crop.height() * 2 >= crop.width() * 3 {
            crop = imageops::rotate270(&crop);
        }
        if let Some(model) = &self.ori {
            let input = tensor(&resize(&crop, 160, 80), 160, [0, 1, 2], MEAN, STD);
            let output = run(model, 160, 80, &input)?;
            let view = output
                .as_tensor_view::<f32>()
                .context("orientation output must be f32")?;
            let scores = view.to_vec();
            ensure!(scores.len() == 2, "expected two orientation classes");
            if scores[1] > scores[0] {
                crop = imageops::rotate180(&crop);
            }
        }
        let width = (48 * crop.width()).div_ceil(crop.height()).clamp(1, 3200);
        let padded_width = width.max(320);
        let input = tensor(
            &resize(&crop, width, 48),
            padded_width,
            [2, 1, 0],
            [0.5; 3],
            [0.5; 3],
        );
        let output = run(&self.rec, padded_width, 48, &input)?;
        let view = output
            .as_tensor_view::<f32>()
            .context("recognition output must be f32")?;
        let &[1, _, classes] = view.shape() else {
            anyhow::bail!("unexpected recognition shape {:?}", view.shape());
        };
        decode_ctc(&view.to_vec(), classes, &self.dictionary)
    }

    fn page(&self, image: &RgbImage, sample: &Sample) -> Result<String> {
        let straightened = deskew::deskew(image);
        let image = straightened.as_ref().unwrap_or(image);
        let scale = 960. / f64::from(image.width().max(image.height()));
        let dimension =
            |length: u32| ((f64::from(length) * scale / 32.).round() as u32).max(1) * 32;
        let (width, height) = (dimension(image.width()), dimension(image.height()));
        let input = tensor(&resize(image, width, height), width, [2, 1, 0], MEAN, STD);
        let output = run(&self.det, width, height, &input)?;
        let view = output
            .as_tensor_view::<f32>()
            .context("detection output must be f32")?;
        let &[1, 1, height, width] = view.shape() else {
            anyhow::bail!("unexpected detection shape {:?}", view.shape());
        };
        let areas = detect_areas(&view.to_vec(), width, height);
        // Layout hints come from the dataset labels, which the standard OCR
        // engines never see. They are off by default so the comparison is fair;
        // P08_LAYOUT_HINTS=1 gives a labelled upper-bound reference only.
        let hints = env::var("P08_LAYOUT_HINTS").is_ok_and(|value| value == "1");
        let direction = if hints {
            sample.writing_direction.as_deref()
        } else {
            None
        };
        let category = if hints {
            sample.category.as_str()
        } else {
            "unknown"
        };
        let vertical = match direction {
            Some("vertical-rtl") => true,
            Some(_) => false,
            None => {
                areas
                    .iter()
                    .filter(|area| area.height() > area.width() * 2)
                    .count()
                    > areas.len() / 2
            }
        };
        let mut lines = Vec::new();
        for area in areas {
            let area = area.scale(width, height, image.width(), image.height());
            let crop = imageops::crop_imm(image, area.left, area.top, area.width(), area.height())
                .to_image();
            let text = self.recognize(crop)?;
            if !text.trim().is_empty() {
                lines.push(Line { area, text });
            }
        }
        Ok(arrange(lines, vertical, category))
    }
}

#[derive(Deserialize)]
struct Manifest {
    samples: Vec<Sample>,
}

#[derive(Deserialize)]
struct Sample {
    id: String,
    image: PathBuf,
    era: String,
    category: String,
    writing_direction: Option<String>,
}

#[derive(Serialize)]
struct Recognition {
    id: String,
    era: String,
    category: String,
    actual: String,
    elapsed_ms: f64,
}

fn main() -> Result<()> {
    let args: Vec<_> = env::args_os().skip(1).collect();
    ensure!(
        (args.len() == 4 || (args.len() == 5 && args[4] == "--no-orientation"))
            && (args[1] == "--manifest" || args[1] == "--image"),
        "usage: p08-paddle MODEL_DIR (--manifest MANIFEST | --image IMAGE) OUTPUT.json [--no-orientation]"
    );
    let input = Path::new(&args[2]);
    let (root, samples) = if args[1] == "--manifest" {
        let manifest: Manifest = serde_json::from_slice(&fs::read(input)?)?;
        (
            input.parent().context("manifest has no parent")?,
            manifest.samples,
        )
    } else {
        (
            Path::new(""),
            vec![Sample {
                id: "image".into(),
                image: input.to_path_buf(),
                era: "unknown".into(),
                category: "unknown".into(),
                writing_direction: None,
            }],
        )
    };
    ensure!(!samples.is_empty(), "no images supplied");
    let engine = Engine::load(Path::new(&args[0]), args.len() == 4)?;
    let mut records = Vec::with_capacity(samples.len());
    for sample in samples {
        let start = Instant::now();
        let path = root.join(&sample.image);
        let image = image::open(&path)
            .with_context(|| format!("decoding {}", path.display()))?
            .into_rgb8();
        let actual = engine
            .page(&image, &sample)
            .with_context(|| format!("OCR failed for {}", sample.id))?;
        records.push(Recognition {
            id: sample.id,
            era: sample.era,
            category: sample.category,
            actual,
            elapsed_ms: start.elapsed().as_secs_f64() * 1000.,
        });
    }
    fs::write(&args[3], serde_json::to_vec_pretty(&records)?)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ctc_repeated_character_requires_a_blank() -> Result<()> {
        let scores = [0., 1., 0., 1., 1., 0., 0., 1.];
        assert_eq!(decode_ctc(&scores, 2, &["日".into()])?, "日日");
        assert!(decode_ctc(&scores, 4, &["日".into()]).is_err());
        Ok(())
    }

    #[test]
    fn ctc_trailing_class_is_a_space() -> Result<()> {
        // blank, "日", space: frames 日, space, 日
        let scores = [0., 1., 0., 0., 0., 1., 0., 1., 0.];
        assert_eq!(decode_ctc(&scores, 3, &["日".into()])?, "日 日");
        Ok(())
    }
}
