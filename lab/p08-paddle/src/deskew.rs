use image::{RgbImage, imageops};

const MAX_ANGLE: i32 = 12;

// Find the horizontal projection with the clearest separation between text
// lines. A conservative gain threshold lets ambiguous pages pass through.
fn estimate_angle(image: &RgbImage) -> Option<f64> {
    let scale = (640. / f64::from(image.width().max(image.height()))).min(1.);
    let preview = imageops::resize(
        image,
        (f64::from(image.width()) * scale).round().max(1.) as u32,
        (f64::from(image.height()) * scale).round().max(1.) as u32,
        imageops::FilterType::Triangle,
    );
    let ink: Vec<_> = preview
        .enumerate_pixels()
        .filter(|(_, _, pixel)| {
            u32::from(pixel[0]) + u32::from(pixel[1]) + u32::from(pixel[2]) < 450
        })
        .map(|(x, y, _)| (f64::from(x), f64::from(y)))
        .collect();
    if ink.len() < 100 || ink.len() > preview.width() as usize * preview.height() as usize / 3 {
        return None;
    }

    let padding = (f64::from(preview.width()) * f64::from(MAX_ANGLE).to_radians().tan()).ceil();
    let mut rows = vec![0_u64; preview.height() as usize + 2 * padding as usize + 1];
    let mut score = |degrees: i32| {
        rows.fill(0);
        let slope = f64::from(degrees).to_radians().tan();
        for &(x, y) in &ink {
            rows[(y - slope * x + padding).round() as usize] += 1;
        }
        rows.iter().map(|count| count * count).sum::<u64>()
    };
    let flat = score(0);
    let (best, gain) = (-MAX_ANGLE..=MAX_ANGLE)
        .map(|angle| (angle, score(angle)))
        .max_by_key(|&(angle, concentration)| (concentration, -angle.abs()))?;
    (best != 0 && gain * 100 >= flat * 118).then(|| f64::from(best).to_radians())
}

pub fn deskew(image: &RgbImage) -> Option<RgbImage> {
    let angle = estimate_angle(image)?;
    let (sin, cos) = angle.sin_cos();
    let (width, height) = (f64::from(image.width()), f64::from(image.height()));
    let out_w = (width * cos + height * sin.abs()).ceil() as u32;
    let out_h = (height * cos + width * sin.abs()).ceil() as u32;
    let background = *image.get_pixel(0, 0);
    Some(RgbImage::from_fn(out_w, out_h, |x, y| {
        let dx = f64::from(x) - f64::from(out_w - 1) / 2.;
        let dy = f64::from(y) - f64::from(out_h - 1) / 2.;
        let source_x = dx * cos - dy * sin + (width - 1.) / 2.;
        let source_y = dx * sin + dy * cos + (height - 1.) / 2.;
        imageops::interpolate_bilinear(image, source_x as f32, source_y as f32)
            .unwrap_or(background)
    }))
}

#[cfg(test)]
mod tests {
    use super::*;
    use image::Rgb;

    #[test]
    fn straightens_synthetic_lines_in_both_directions() {
        for degrees in [-10_f64, -5., 5., 10.] {
            let slope = degrees.to_radians().tan();
            let image = RgbImage::from_fn(400, 240, |x, y| {
                let row = f64::from(y) - (f64::from(x) - 200.) * slope;
                let ink = (40..360).contains(&x)
                    && x % 12 < 9
                    && [55., 95., 135., 175.]
                        .iter()
                        .any(|line| (row - line).abs() < 3.);
                Rgb([if ink { 0 } else { 255 }; 3])
            });
            assert_eq!(estimate_angle(&image), Some(degrees.to_radians()));
            let corrected = deskew(&image).expect("tilted text should be corrected");
            assert_eq!(estimate_angle(&corrected), None);
        }
    }

    #[test]
    fn leaves_blank_page_unchanged() {
        assert!(deskew(&RgbImage::from_pixel(400, 240, Rgb([255; 3]))).is_none());
    }
}
