#![allow(clippy::unwrap_used)]

use super::*;
use lopdf::dictionary;

fn image(width: usize, height: usize, channels: usize, jpeg: bool) -> Stream {
    let mut rng = 1u32;
    let pixels: Vec<u8> = (0..width * height * channels)
        .map(|_| {
            rng = rng.wrapping_mul(1664525).wrapping_add(1013904223);
            (rng >> 24) as u8
        })
        .collect();
    let mut dict = dictionary! {
        "Type" => "XObject", "Subtype" => "Image",
        "Width" => width as i64, "Height" => height as i64,
        "BitsPerComponent" => 8, "ColorSpace" => match channels {
            1 => "DeviceGray",
            4 => "DeviceCMYK",
            _ => "DeviceRGB",
        },
    };
    if jpeg {
        let mut data = Vec::new();
        let color = if channels == 1 {
            ExtendedColorType::L8
        } else {
            ExtendedColorType::Rgb8
        };
        JpegEncoder::new_with_quality(&mut data, 98)
            .encode(&pixels, width as u32, height as u32, color)
            .unwrap();
        dict.set("Filter", "DCTDecode");
        Stream::new(dict, data)
    } else {
        use std::io::Write;
        let mut encoder =
            flate2::write::ZlibEncoder::new(Vec::new(), flate2::Compression::default());
        encoder.write_all(&pixels).unwrap();
        dict.set("Filter", "FlateDecode");
        Stream::new(dict, encoder.finish().unwrap())
    }
}

fn document(images: Vec<Stream>, content: &[u8]) -> (Vec<u8>, Vec<lopdf::ObjectId>) {
    let mut doc = Document::with_version("1.5");
    let pages = doc.new_object_id();
    let mut xobjects = Dictionary::new();
    let mut ids = Vec::new();
    for (index, stream) in images.into_iter().enumerate() {
        let id = doc.add_object(stream);
        xobjects.set(format!("I{index}"), id);
        ids.push(id);
    }
    let contents = doc.add_object(Stream::new(Dictionary::new(), content.to_vec()));
    let page = doc.add_object(dictionary! {
        "Type" => "Page", "Parent" => pages, "Contents" => contents,
    });
    doc.objects.insert(
        pages,
        dictionary! {
            "Type" => "Pages", "Kids" => vec![Object::Reference(page)], "Count" => 1,
            "MediaBox" => vec![0.into(), 0.into(), 612.into(), 792.into()],
            "Resources" => dictionary! {"XObject" => xobjects},
        }
        .into(),
    );
    let root = doc.add_object(dictionary! {"Type" => "Catalog", "Pages" => pages});
    doc.trailer.set("Root", root);
    (serialize_classic(&mut doc).unwrap(), ids)
}

#[test]
fn recompresses_gray_and_rgb_jpeg_and_flate_once_per_id() {
    let (input, ids) = document(
        vec![
            image(320, 160, 1, true),
            image(320, 160, 3, true),
            image(320, 160, 1, false),
            image(320, 160, 3, false),
        ],
        b"q 36 0 0 18 0 0 cm /I0 Do Q q 0 72 -36 0 0 0 cm /I0 Do /I1 Do /I2 Do /I3 Do Q",
    );
    let (output, report) = compress(&input, ImagePreset::Small, Some(100)).unwrap();
    assert_eq!(report.processed_images, 4);
    assert_eq!(report.output_size, output.len());
    assert!(output.len() < input.len());
    let doc = Document::load_mem(&output).unwrap();
    for id in ids {
        let stream = doc.get_object(id).unwrap().as_stream().unwrap();
        assert_eq!(stream.dict.get(b"Width").unwrap().as_i64().unwrap(), 100);
        assert_eq!(stream.dict.get(b"Height").unwrap().as_i64().unwrap(), 50);
        assert_eq!(stream.filters().unwrap(), [b"DCTDecode"]);
    }
}

#[test]
fn skips_unsupported_images_and_larger_encodings() {
    let mut stencil = image(8, 8, 1, false);
    stencil.dict.set("ImageMask", true);
    let (input, ids) = document(
        vec![
            image(80, 80, 3, false),
            image(80, 80, 4, false),
            image(1, 1, 1, false),
            stencil,
        ],
        b"q 72 0 0 72 0 0 cm /I0 Do /I1 Do /I2 Do /I3 Do Q BI /W 1 /H 1 /BPC 8 /CS /G ID x EI ",
    );
    let mut doc = Document::load_mem(&input).unwrap();
    let mask = doc.add_object(image(80, 80, 1, false));
    doc.get_object_mut(ids[0])
        .unwrap()
        .as_stream_mut()
        .unwrap()
        .dict
        .set("SMask", mask);
    let input = serialize_classic(&mut doc).unwrap();
    let (output, report) = compress(&input, ImagePreset::Standard, None).unwrap();
    assert_eq!(output, input);
    assert_eq!(report.processed_images, 0);
    for reason in [
        ImageSkipReason::SoftMask,
        ImageSkipReason::Mask,
        ImageSkipReason::UnsupportedColorSpace,
        ImageSkipReason::NotSmaller,
        ImageSkipReason::ImageMask,
        ImageSkipReason::Inline,
    ] {
        assert_eq!(report.skipped_images.get(&reason), Some(&1), "{report:?}");
    }
}

#[test]
fn rolls_back_on_pixel_or_cumulative_limit() {
    let mut huge = image(1, 1, 1, false);
    huge.dict.set("Width", 10_001);
    huge.dict.set("Height", 10_000);
    let operations = b"q 36 0 0 36 0 0 cm /I0 Do /I1 Do Q";
    let (huge_input, _) = document(vec![image(320, 320, 1, false), huge], operations);
    let (budget_input, _) = document(
        vec![image(320, 320, 1, false), image(320, 320, 1, true)],
        operations,
    );
    for input in [huge_input, budget_input] {
        let (output, report) =
            compress_with_budget(&input, ImagePreset::Small, None, 160_000).unwrap();
        assert_eq!(output, input);
        assert_eq!(report.processed_images, 0);
        assert_eq!(report.skipped_images[&ImageSkipReason::LimitExceeded], 1);
        assert_eq!(report.skipped_images[&ImageSkipReason::OriginalKept], 1);
    }
}
