use crate::engine::{Bitmap, Result};
use image::{GrayImage, Rgb, RgbImage, RgbaImage, imageops};
use std::{fs, path::Path};

pub fn load(path: &Path, bitmap: Bitmap) -> Result<RgbaImage> {
    let raw = fs::read(path)?;
    if raw.len() != bitmap.width as usize * bitmap.height as usize * 4 {
        return Err(format!("incomplete RGBA bitmap: {}", path.display()).into());
    }
    RgbaImage::from_raw(bitmap.width, bitmap.height, raw).ok_or_else(|| "invalid bitmap".into())
}

fn flatten(image: &RgbaImage) -> RgbImage {
    RgbImage::from_fn(image.width(), image.height(), |x, y| {
        let [r, g, b, a] = image.get_pixel(x, y).0;
        let alpha = u16::from(a);
        Rgb([r, g, b]
            .map(|value| ((u16::from(value) * alpha + 255 * (255 - alpha) + 127) / 255) as u8))
    })
}

pub fn compare(reference: &RgbaImage, candidate: &RgbaImage) -> f64 {
    let reference = imageops::grayscale(&flatten(reference));
    let mut candidate = imageops::grayscale(&flatten(candidate));
    if reference.dimensions() != candidate.dimensions() {
        candidate = imageops::resize(
            &candidate,
            reference.width(),
            reference.height(),
            imageops::FilterType::Triangle,
        );
    }
    ssim(&reference, &candidate)
}

fn ssim(reference: &GrayImage, candidate: &GrayImage) -> f64 {
    const C1: f64 = 6.5025;
    const C2: f64 = 58.5225;
    let width = reference.width() as usize;
    let height = reference.height() as usize;
    let (reference, candidate) = (reference.as_raw(), candidate.as_raw());
    let (mut total, mut windows) = (0.0, 0_u32);
    for top in (0..height).step_by(8) {
        for left in (0..width).step_by(8) {
            let bottom = (top + 8).min(height);
            let right = (left + 8).min(width);
            let (mut x, mut y, mut xx, mut yy, mut xy) = (0_u32, 0_u32, 0_u32, 0_u32, 0_u32);
            for row in top..bottom {
                for column in left..right {
                    let index = row * width + column;
                    let a = u32::from(reference[index]);
                    let b = u32::from(candidate[index]);
                    x += a;
                    y += b;
                    xx += a * a;
                    yy += b * b;
                    xy += a * b;
                }
            }
            let n = ((bottom - top) * (right - left)) as f64;
            let (x, y) = (f64::from(x) / n, f64::from(y) / n);
            let var_x = f64::from(xx) / n - x * x;
            let var_y = f64::from(yy) / n - y * y;
            let cov = f64::from(xy) / n - x * y;
            total += (2.0 * x * y + C1) * (2.0 * cov + C2)
                / ((x * x + y * y + C1) * (var_x + var_y + C2));
            windows += 1;
        }
    }
    (total / f64::from(windows)).clamp(-1.0, 1.0)
}

pub fn save_pair(path: &Path, left: &RgbaImage, right: &RgbaImage) -> Result<()> {
    let left = flatten(left);
    let right = flatten(right);
    let mut pair = RgbImage::from_pixel(
        left.width() + 4 + right.width(),
        left.height().max(right.height()),
        Rgb([230; 3]),
    );
    imageops::replace(&mut pair, &left, 0, 0);
    imageops::replace(&mut pair, &right, i64::from(left.width() + 4), 0);
    pair.save(path)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use image::Luma;

    #[test]
    fn ssim_includes_partial_windows_and_distinguishes_black_from_white() {
        let white = GrayImage::from_pixel(9, 7, Luma([255]));
        let black = GrayImage::from_pixel(9, 7, Luma([0]));
        assert_eq!(ssim(&white, &white), 1.0);
        assert!(ssim(&white, &black) < 0.001);
        let mut changed = white.clone();
        changed.put_pixel(8, 6, Luma([0]));
        assert!(ssim(&white, &changed) < 0.98);
    }
}
