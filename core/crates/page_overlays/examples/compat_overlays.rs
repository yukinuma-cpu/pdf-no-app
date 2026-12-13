use std::{env, error::Error, fs, path::PathBuf};

use engine_lopdf::LopdfEditor;
use lopdf::{dictionary, Dictionary, Document, Object, Stream};
use page_overlays::{add_page_numbers, add_text_watermark};
use pdfapp_core::editor::PdfEditor;

const PAGE_BOX: [i32; 4] = [0, 0, 420, 560];
const CROP_MEDIA_BOX: [i32; 4] = [0, 0, 520, 680];
const CROP_OFFSET_BOX: [i32; 4] = [80, 100, 480, 620];

const WATERMARK_TEXT: &str = "社外秘";
const CENTER_WM_COLOR: [f64; 3] = [0.8, 0.1, 0.1];
const TILED_WM_COLOR: [f64; 3] = [0.1, 0.2, 0.7];
const WM_OPACITY: f64 = 0.3;

struct OverlayManifestEntry {
    sample: &'static str,
    kind: &'static str,
    page: u32,
    crop_box: [i32; 4],
    rotation: i32,
    expected_texts: Vec<&'static str>,
    forbidden_texts: Vec<&'static str>,
    watermark_text: Option<&'static str>,
    min_occurrences: u32,
    display_boxes: Vec<[i32; 4]>,
    opacity: Option<f64>,
    color_rgb: [f64; 3],
}

fn rect_array(rect: [i32; 4]) -> Vec<Object> {
    rect.into_iter().map(Object::from).collect()
}

fn json_string(value: &str) -> String {
    let mut out = String::with_capacity(value.len() + 2);
    out.push('"');
    for ch in value.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => {
                out.push_str(&format!("\\u{:04x}", c as u32));
            }
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

fn json_opt_string(value: Option<&str>) -> String {
    match value {
        Some(text) => json_string(text),
        None => "null".to_owned(),
    }
}

fn json_opt_f64(value: Option<f64>) -> String {
    match value {
        Some(num) => format!("{num}"),
        None => "null".to_owned(),
    }
}

fn json_string_array(values: &[&str]) -> String {
    let items: Vec<String> = values.iter().map(|s| json_string(s)).collect();
    format!("[{}]", items.join(","))
}

fn json_boxes_array(boxes: &[[i32; 4]]) -> String {
    let items: Vec<String> = boxes
        .iter()
        .map(|b| format!("[{},{},{},{}]", b[0], b[1], b[2], b[3]))
        .collect();
    format!("[{}]", items.join(","))
}

fn save_document(doc: &mut Document) -> Result<Vec<u8>, Box<dyn Error>> {
    let mut bytes = Vec::new();
    doc.save_to(&mut bytes)?;
    Ok(bytes)
}

fn build_base_document() -> Result<Vec<u8>, Box<dyn Error>> {
    let mut doc = Document::with_version("1.7");
    let pages_id = doc.new_object_id();
    let helv_id = doc.add_object(dictionary! {
        "Type" => "Font",
        "Subtype" => "Type1",
        "BaseFont" => "Helvetica",
    });
    let parent_resources_id = doc.add_object(dictionary! {
        "Font" => dictionary! { "F1" => helv_id },
    });

    let page_resources = || {
        dictionary! {
            "Font" => dictionary! { "F1" => helv_id },
        }
    };

    // Page 1 (a): normal page (/Rotate 0), body text near top-left.
    let p1_content = doc.add_object(Stream::new(
        Dictionary::new(),
        b"BT /F1 12 Tf 40 510 Td (BodyPage1) Tj ET\n".to_vec(),
    ));
    let page1 = doc.add_object(dictionary! {
        "Type" => "Page",
        "Parent" => pages_id,
        "MediaBox" => rect_array(PAGE_BOX),
        "CropBox" => rect_array(PAGE_BOX),
        "Rotate" => 0,
        "Resources" => page_resources(),
        "Contents" => p1_content,
    });

    // Page 2 (b1): /Rotate 90. PDF (40, 50) lies near display top-left (50, 380),
    // away from display bottom-center (280, 24..44).
    let p2_content = doc.add_object(Stream::new(
        Dictionary::new(),
        b"BT /F1 12 Tf 40 50 Td (BodyPage2) Tj ET\n".to_vec(),
    ));
    let page2 = doc.add_object(dictionary! {
        "Type" => "Page",
        "Parent" => pages_id,
        "MediaBox" => rect_array(PAGE_BOX),
        "CropBox" => rect_array(PAGE_BOX),
        "Rotate" => 90,
        "Resources" => page_resources(),
        "Contents" => p2_content,
    });

    // Page 3 (b2): /Rotate 270. PDF (340, 500) lies near display top-left (60, 340),
    // away from display bottom-center (280, 24..44).
    let p3_content = doc.add_object(Stream::new(
        Dictionary::new(),
        b"BT /F1 12 Tf 340 500 Td (BodyPage3) Tj ET\n".to_vec(),
    ));
    let page3 = doc.add_object(dictionary! {
        "Type" => "Page",
        "Parent" => pages_id,
        "MediaBox" => rect_array(PAGE_BOX),
        "CropBox" => rect_array(PAGE_BOX),
        "Rotate" => 270,
        "Resources" => page_resources(),
        "Contents" => p3_content,
    });

    // Page 4 (c): CropBox origin shifted to (80, 100), size 400x520.
    // PDF (120, 560) lies near display top-left (40, 460).
    let p4_content = doc.add_object(Stream::new(
        Dictionary::new(),
        b"BT /F1 12 Tf 120 560 Td (BodyPage4) Tj ET\n".to_vec(),
    ));
    let page4 = doc.add_object(dictionary! {
        "Type" => "Page",
        "Parent" => pages_id,
        "MediaBox" => rect_array(CROP_MEDIA_BOX),
        "CropBox" => rect_array(CROP_OFFSET_BOX),
        "Rotate" => 0,
        "Resources" => page_resources(),
        "Contents" => p4_content,
    });

    // Page 5 (d): center Japanese watermark over both white canvas and a solid
    // blue backdrop rectangle [140, 250, 280, 310] so semi-transparency blends
    // visibly with underlying content without obliterating it.
    let p5_content = doc.add_object(Stream::new(
        Dictionary::new(),
        concat!(
            "q 0.2 0.6 0.9 rg 140 250 140 60 re f Q\n",
            "BT /F1 12 Tf 40 510 Td (BodyPage5) Tj ET\n",
        )
        .as_bytes()
        .to_vec(),
    ));
    let page5 = doc.add_object(dictionary! {
        "Type" => "Page",
        "Parent" => pages_id,
        "MediaBox" => rect_array(PAGE_BOX),
        "CropBox" => rect_array(PAGE_BOX),
        "Rotate" => 0,
        "Resources" => page_resources(),
        "Contents" => p5_content,
    });

    // Page 6 (e): tiled Japanese watermark across the entire page.
    let p6_content = doc.add_object(Stream::new(
        Dictionary::new(),
        b"BT /F1 12 Tf 20 535 Td (BodyPage6) Tj ET\n".to_vec(),
    ));
    let page6 = doc.add_object(dictionary! {
        "Type" => "Page",
        "Parent" => pages_id,
        "MediaBox" => rect_array(PAGE_BOX),
        "CropBox" => rect_array(PAGE_BOX),
        "Rotate" => 0,
        "Resources" => page_resources(),
        "Contents" => p6_content,
    });

    // Page 7 (f): existing /Contents is an array of streams and /Resources is
    // omitted on the Page dictionary (inherited from /Pages). Stream 1 also
    // changes fill color without q/Q to verify overlay graphics-state isolation.
    let p7_part1 = doc.add_object(Stream::new(
        Dictionary::new(),
        b"0 0.4 0.8 rg\nBT /F1 12 Tf 40 500 Td (ArrayPart1) Tj ET\n".to_vec(),
    ));
    let p7_part2 = doc.add_object(Stream::new(
        Dictionary::new(),
        b"BT /F1 12 Tf 40 480 Td (ArrayPart2) Tj ET\n".to_vec(),
    ));
    let page7 = doc.add_object(dictionary! {
        "Type" => "Page",
        "Parent" => pages_id,
        "MediaBox" => rect_array(PAGE_BOX),
        "CropBox" => rect_array(PAGE_BOX),
        "Rotate" => 0,
        "Contents" => vec![Object::Reference(p7_part1), Object::Reference(p7_part2)],
    });

    doc.objects.insert(
        pages_id,
        Object::Dictionary(dictionary! {
            "Type" => "Pages",
            "Kids" => vec![
                Object::Reference(page1),
                Object::Reference(page2),
                Object::Reference(page3),
                Object::Reference(page4),
                Object::Reference(page5),
                Object::Reference(page6),
                Object::Reference(page7),
            ],
            "Count" => 7,
            "Resources" => parent_resources_id,
        }),
    );
    let catalog_id = doc.add_object(dictionary! {
        "Type" => "Catalog",
        "Pages" => pages_id,
    });
    doc.trailer.set("Root", catalog_id);

    save_document(&mut doc)
}

fn manifest_entries() -> Vec<OverlayManifestEntry> {
    vec![
        OverlayManifestEntry {
            sample: "normal_page_number",
            kind: "page_number",
            page: 1,
            crop_box: PAGE_BOX,
            rotation: 0,
            expected_texts: vec!["1 / 5", "BodyPage1"],
            forbidden_texts: vec!["2 / 5", "3 / 5", "4 / 5", "5 / 5"],
            watermark_text: None,
            min_occurrences: 1,
            display_boxes: vec![[150, 12, 270, 54]],
            opacity: None,
            color_rgb: [0.0, 0.0, 0.0],
        },
        OverlayManifestEntry {
            sample: "rotate90_page_number",
            kind: "page_number",
            page: 2,
            crop_box: PAGE_BOX,
            rotation: 90,
            expected_texts: vec!["2 / 5", "BodyPage2"],
            forbidden_texts: vec!["1 / 5", "3 / 5", "4 / 5", "5 / 5"],
            watermark_text: None,
            min_occurrences: 1,
            display_boxes: vec![[220, 12, 340, 54]],
            opacity: None,
            color_rgb: [0.0, 0.0, 0.0],
        },
        OverlayManifestEntry {
            sample: "rotate270_page_number",
            kind: "page_number",
            page: 3,
            crop_box: PAGE_BOX,
            rotation: 270,
            expected_texts: vec!["3 / 5", "BodyPage3"],
            forbidden_texts: vec!["1 / 5", "2 / 5", "4 / 5", "5 / 5"],
            watermark_text: None,
            min_occurrences: 1,
            display_boxes: vec![[220, 12, 340, 54]],
            opacity: None,
            color_rgb: [0.0, 0.0, 0.0],
        },
        OverlayManifestEntry {
            sample: "crop_offset_page_number",
            kind: "page_number",
            page: 4,
            crop_box: CROP_OFFSET_BOX,
            rotation: 0,
            expected_texts: vec!["4 / 5", "BodyPage4"],
            forbidden_texts: vec!["1 / 5", "2 / 5", "3 / 5", "5 / 5"],
            watermark_text: None,
            min_occurrences: 1,
            display_boxes: vec![[140, 12, 260, 54]],
            opacity: None,
            color_rgb: [0.0, 0.0, 0.0],
        },
        OverlayManifestEntry {
            sample: "watermark_center_jp",
            kind: "watermark",
            page: 5,
            crop_box: PAGE_BOX,
            rotation: 0,
            expected_texts: vec!["BodyPage5"],
            forbidden_texts: vec!["1 / 5", "5 / 5"],
            watermark_text: Some(WATERMARK_TEXT),
            min_occurrences: 1,
            display_boxes: vec![[110, 180, 310, 380]],
            opacity: Some(WM_OPACITY),
            color_rgb: CENTER_WM_COLOR,
        },
        OverlayManifestEntry {
            sample: "watermark_tiled_jp",
            kind: "watermark",
            page: 6,
            crop_box: PAGE_BOX,
            rotation: 0,
            expected_texts: vec!["BodyPage6"],
            forbidden_texts: vec!["1 / 5", "5 / 5"],
            watermark_text: Some(WATERMARK_TEXT),
            min_occurrences: 4,
            display_boxes: vec![
                [10, 290, 200, 510],
                [220, 290, 410, 510],
                [10, 20, 200, 270],
                [220, 20, 410, 270],
            ],
            opacity: Some(WM_OPACITY),
            color_rgb: TILED_WM_COLOR,
        },
        OverlayManifestEntry {
            sample: "contents_array_inherited_resources",
            kind: "page_number",
            page: 7,
            crop_box: PAGE_BOX,
            rotation: 0,
            expected_texts: vec!["5 / 5", "ArrayPart1", "ArrayPart2"],
            forbidden_texts: vec!["1 / 5", "2 / 5", "3 / 5", "4 / 5"],
            watermark_text: None,
            min_occurrences: 1,
            display_boxes: vec![[150, 12, 270, 54]],
            opacity: None,
            color_rgb: [0.0, 0.0, 0.0],
        },
    ]
}

fn format_manifest(entries: &[OverlayManifestEntry]) -> String {
    let rows: Vec<String> = entries
        .iter()
        .map(|entry| {
            format!(
                concat!(
                    "    {{\"sample\":{},\"kind\":{},\"page\":{},",
                    "\"crop_box\":[{},{},{},{}],\"rotation\":{},",
                    "\"expected_texts\":{},\"forbidden_texts\":{},",
                    "\"watermark_text\":{},\"min_occurrences\":{},",
                    "\"display_boxes\":{},\"opacity\":{},",
                    "\"color_rgb\":[{},{},{}]}}"
                ),
                json_string(entry.sample),
                json_string(entry.kind),
                entry.page,
                entry.crop_box[0],
                entry.crop_box[1],
                entry.crop_box[2],
                entry.crop_box[3],
                entry.rotation,
                json_string_array(&entry.expected_texts),
                json_string_array(&entry.forbidden_texts),
                json_opt_string(entry.watermark_text),
                entry.min_occurrences,
                json_boxes_array(&entry.display_boxes),
                json_opt_f64(entry.opacity),
                entry.color_rgb[0],
                entry.color_rgb[1],
                entry.color_rgb[2],
            )
        })
        .collect();
    format!(
        "{{\n  \"pdf\": \"overlays.pdf\",\n  \"baseline\": \"overlays-baseline.pdf\",\n  \"overlays\": [\n{}\n  ]\n}}\n",
        rows.join(",\n")
    )
}

fn main() -> Result<(), Box<dyn Error>> {
    let output = PathBuf::from(
        env::args_os()
            .nth(1)
            .ok_or("usage: compat_overlays OUTPUT_DIR")?,
    );
    fs::create_dir_all(&output)?;

    let baseline_bytes = build_base_document()?;
    fs::write(output.join("overlays-baseline.pdf"), &baseline_bytes)?;

    let mut editor = LopdfEditor::from_bytes(&baseline_bytes)?;

    // (a), (b) /Rotate 90 & 270, (c) CropBox offset, (f) /Contents array + inherited /Resources
    add_page_numbers(
        &mut editor,
        &[0, 1, 2, 3, 6],
        "{n} / {total}",
        "bottom_center",
        14.0,
        24.0,
        1,
    )?;

    // (d) Center Japanese watermark "社外秘", opacity 0.3, 45 deg
    add_text_watermark(
        &mut editor,
        &[4],
        WATERMARK_TEXT,
        56.0,
        CENTER_WM_COLOR,
        WM_OPACITY,
        45.0,
        "center",
    )?;

    // (e) Tiled Japanese watermark "社外秘", opacity 0.3, 30 deg
    add_text_watermark(
        &mut editor,
        &[5],
        WATERMARK_TEXT,
        28.0,
        TILED_WM_COLOR,
        WM_OPACITY,
        30.0,
        "tiled",
    )?;

    let overlays_path = output.join("overlays.pdf");
    editor.save(&overlays_path)?;
    let validated_pages = engine_lopdf::validate(&overlays_path)?;
    if validated_pages != 7 {
        return Err(format!("expected 7 validated pages, got {validated_pages}").into());
    }

    let entries = manifest_entries();
    fs::write(
        output.join("overlays_manifest.json"),
        format_manifest(&entries),
    )?;
    Ok(())
}
