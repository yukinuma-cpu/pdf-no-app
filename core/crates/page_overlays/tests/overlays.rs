use std::collections::BTreeMap;
use std::error::Error;

use engine_lopdf::LopdfEditor;
use lopdf::content::Content;
use lopdf::{dictionary, Dictionary, Document, Object, ObjectId, Stream};
use page_overlays::{
    add_page_numbers, add_searchable_text, add_text_watermark, SearchableLine, SearchablePage,
};
use pdfapp_core::editor::PdfEditor;

type TestResult<T = ()> = Result<T, Box<dyn Error>>;

fn to_bytes(doc: &mut Document) -> TestResult<Vec<u8>> {
    let mut out = Vec::new();
    doc.save_to(&mut out)?;
    Ok(out)
}

fn multi_page_doc(rotations: &[i64], crop: Option<[i64; 4]>) -> Document {
    let mut doc = Document::with_version("1.7");
    let pages_id = doc.new_object_id();
    let font_id = doc.add_object(dictionary! {
        "Type" => "Font",
        "Subtype" => "Type1",
        "BaseFont" => "Helvetica",
    });
    let resources_id = doc.add_object(dictionary! {
        "Font" => dictionary! { "F1" => font_id },
    });

    let mut kids = Vec::new();
    for (idx, &rot) in rotations.iter().enumerate() {
        let content_id = doc.add_object(Stream::new(
            Dictionary::new(),
            format!("BT /F1 12 Tf 10 20 Td (Original {idx}) Tj ET").into_bytes(),
        ));
        let mut page = dictionary! {
            "Type" => "Page",
            "Parent" => pages_id,
            "MediaBox" => vec![0.into(), 0.into(), 500.into(), 700.into()],
            "Contents" => content_id,
            "Rotate" => rot,
        };
        if let Some([l, b, r, t]) = crop {
            page.set("CropBox", vec![l.into(), b.into(), r.into(), t.into()]);
        }
        kids.push(Object::Reference(doc.add_object(page)));
    }
    doc.objects.insert(
        pages_id,
        Object::Dictionary(dictionary! {
            "Type" => "Pages",
            "Kids" => kids,
            "Count" => rotations.len() as i64,
            "Resources" => resources_id,
        }),
    );
    let catalog_id = doc.add_object(dictionary! {
        "Type" => "Catalog",
        "Pages" => pages_id,
    });
    doc.trailer.set("Root", catalog_id);
    doc
}

fn page_ids(doc: &Document) -> Vec<ObjectId> {
    doc.get_pages().into_values().collect()
}

fn decode_stream(doc: &Document, id: ObjectId) -> TestResult<String> {
    let stream = doc.get_object(id)?.as_stream()?;
    let bytes = stream
        .decompressed_content()
        .unwrap_or_else(|_| stream.content.clone());
    Ok(String::from_utf8(bytes)?)
}

fn parse_tounicode_bfchar(cmap: &str) -> BTreeMap<u16, String> {
    let mut map = BTreeMap::new();
    for line in cmap.lines() {
        let trimmed = line.trim();
        if let Some(rest) = trimmed.strip_prefix('<') {
            if let Some((cid_hex, rest)) = rest.split_once("> <") {
                if let Some(uni_hex) = rest.strip_suffix('>') {
                    if let Ok(cid) = u16::from_str_radix(cid_hex, 16) {
                        let units: Vec<u16> = (0..uni_hex.len())
                            .step_by(4)
                            .filter_map(|i| {
                                uni_hex
                                    .get(i..i + 4)
                                    .and_then(|chunk| u16::from_str_radix(chunk, 16).ok())
                            })
                            .collect();
                        let decoded: String = char::decode_utf16(units)
                            .map(|r| r.unwrap_or(char::REPLACEMENT_CHARACTER))
                            .collect();
                        map.insert(cid, decoded);
                    }
                }
            }
        }
    }
    map
}

fn extract_tj_strings(
    doc: &Document,
    stream_id: ObjectId,
    cmap: &BTreeMap<u16, String>,
) -> TestResult<Vec<String>> {
    let text = decode_stream(doc, stream_id)?;
    let parsed = Content::decode(text.as_bytes())?;
    let mut out = Vec::new();
    for op in parsed.operations {
        if op.operator == "Tj" {
            if let Some(Object::String(bytes, _)) = op.operands.first() {
                let mut decoded = String::new();
                for pair in bytes.as_chunks::<2>().0 {
                    let cid = u16::from_be_bytes([pair[0], pair[1]]);
                    if let Some(ch) = cmap.get(&cid) {
                        decoded.push_str(ch);
                    }
                }
                out.push(decoded);
            }
        }
    }
    Ok(out)
}

fn font_tounicode_map(doc: &Document, font_id: ObjectId) -> TestResult<BTreeMap<u16, String>> {
    let font_dict = doc.get_dictionary(font_id)?;
    assert_eq!(font_dict.get(b"Subtype")?.as_name()?, b"Type0");
    assert_eq!(font_dict.get(b"Encoding")?.as_name()?, b"Identity-H");
    let tounicode_id = font_dict.get(b"ToUnicode")?.as_reference()?;
    let cmap = decode_stream(doc, tounicode_id)?;
    Ok(parse_tounicode_bfchar(&cmap))
}

#[test]
fn searchable_text_round_trips_without_changing_original_streams() -> TestResult {
    let dir = tempfile::tempdir()?;
    let target = dir.path().join("searchable.pdf");
    let mut raw = multi_page_doc(&[0, 90, 180, 270, 0], Some([10, 20, 410, 620]));
    let ids = page_ids(&raw);
    let parent = raw.get_dictionary(ids[0])?.get(b"Parent")?.as_reference()?;
    let resources = raw
        .get_dictionary(parent)?
        .get(b"Resources")?
        .as_reference()?;
    let mut originals = Vec::new();
    for &page in &ids[..4] {
        let stream = raw.get_dictionary(page)?.get(b"Contents")?.as_reference()?;
        let mut existing = Stream::new(Dictionary::new(), b"20 20 70 60 re f\n".to_vec());
        existing.compress()?;
        originals.push((stream, existing.content.clone()));
        raw.objects.insert(stream, existing.into());
    }
    let annotation = raw.add_object(dictionary! {
        "Type" => "Annot",
        "Subtype" => "Text",
        "Rect" => vec![20.into(), 30.into(), 40.into(), 50.into()],
        "Contents" => Object::string_literal("Keep this annotation"),
    });
    raw.get_dictionary_mut(ids[1])?
        .set("Annots", vec![Object::Reference(annotation)]);
    let before = to_bytes(&mut raw)?;
    let mut editor = LopdfEditor::from_document_in(raw, dir.path())?;
    let recognized = "日本語 OCR 髙崎";
    let pages = (0..5)
        .map(|index| SearchablePage {
            index,
            lines: vec![SearchableLine {
                text: recognized.to_owned(),
                rect: [55., 80., 155., 100.],
            }],
        })
        .collect::<Vec<_>>();
    assert_eq!(add_searchable_text(&mut editor, &pages)?, 4);
    editor.save(&target)?;
    let saved = Document::load(&target)?;
    let after = std::fs::read(&target)?;
    for id in [
        resources,
        saved
            .get_dictionary(resources)?
            .get(b"Font")?
            .as_dict()?
            .get(b"F1")?
            .as_reference()?,
    ] {
        assert_eq!(
            serialized_object(&before, id)?,
            serialized_object(&after, id)?
        );
    }
    for (id, bytes) in originals {
        assert_eq!(saved.get_object(id)?.as_stream()?.content, bytes);
    }
    assert_eq!(
        saved.get_dictionary(ids[1])?.get(b"Annots")?.as_array()?,
        &[Object::Reference(annotation)]
    );
    assert_eq!(
        saved
            .get_dictionary(annotation)?
            .get(b"Contents")?
            .as_str()?,
        b"Keep this annotation"
    );
    for (page, axes) in [
        (0, [1., 0., 0., 1.]),
        (1, [0., 1., -1., 0.]),
        (2, [-1., 0., 0., -1.]),
        (3, [0., -1., 1., 0.]),
    ] {
        assert_eq!(saved.extract_text(&[page as u32 + 1])?.trim(), recognized);
        let contents = saved.get_page_contents(ids[page]);
        let stream = decode_stream(&saved, contents[2])?;
        let ops = Content::decode(stream.as_bytes())?.operations;
        assert_eq!(
            ops.iter()
                .map(|op| op.operator.as_str())
                .collect::<Vec<_>>(),
            ["Q", "q", "BT", "Tr", "Tc", "Tw", "Ts", "Tf", "Tz", "Tm", "Tj", "ET", "Q"],
        );
        assert!(ops
            .iter()
            .any(|op| op.operator == "Tr" && op.operands == [3.into()]));
        let matrix = ops
            .iter()
            .find(|op| op.operator == "Tm")
            .ok_or("missing Tm")?;
        for (operand, expected) in matrix.operands.iter().zip(axes) {
            assert_eq!(operand.as_float()?, expected);
        }
        assert!(ops
            .iter()
            .any(|op| op.operator == "Tz" && op.operands[0].as_float().is_ok_and(|v| v > 0.0)));
    }
    assert_eq!(saved.extract_text(&[5])?.trim(), "Original 4");
    if std::env::var("PDFAPP_TEST_PDFTOTEXT").as_deref() == Ok("1") {
        let output = std::process::Command::new("pdftotext")
            .args(["-enc", "UTF-8", "-nopgbrk"])
            .arg(&target)
            .arg("-")
            .output()?;
        assert!(
            output.status.success(),
            "{}",
            String::from_utf8_lossy(&output.stderr)
        );
        let extracted = String::from_utf8(output.stdout)?;
        // Poppler infers word spaces from glyph gaps and drops them on the
        // 90/270 degree pages; every character must still come back in order.
        let squash = |line: &str| line.split_whitespace().collect::<String>();
        assert_eq!(
            extracted
                .lines()
                .filter(|line| !line.trim().is_empty())
                .map(squash)
                .collect::<Vec<_>>(),
            [recognized, recognized, recognized, recognized, "Original 4"].map(squash),
        );
    }
    let mut exported = LopdfEditor::open_in(&target, dir.path())?;
    assert_eq!(add_searchable_text(&mut exported, &pages)?, 0);
    Ok(())
}

#[test]
fn searchable_text_keeps_distinct_unicode_for_shared_fallback_glyphs() -> TestResult {
    let dir = tempfile::tempdir()?;
    let target = dir.path().join("fallback.pdf");
    let mut editor = LopdfEditor::new_blank_in(200., 200., 1, dir.path())?;
    let text = "𠮷🧪🛸";
    assert_eq!(
        add_searchable_text(
            &mut editor,
            &[SearchablePage {
                index: 0,
                lines: vec![SearchableLine {
                    text: text.to_owned(),
                    rect: [10., 10., 90., 40.],
                }],
            }],
        )?,
        1,
    );
    editor.save(&target)?;
    assert_eq!(Document::load(&target)?.extract_text(&[1])?.trim(), text);
    Ok(())
}

fn serialized_object(bytes: &[u8], id: ObjectId) -> TestResult<&[u8]> {
    let marker = format!("\n{} {} obj", id.0, id.1);
    let start = bytes
        .windows(marker.len())
        .position(|window| window == marker.as_bytes())
        .ok_or("missing serialized object")?;
    let object = &bytes[start..];
    let end = object
        .windows(b"endobj".len())
        .position(|window| window == b"endobj")
        .ok_or("missing endobj")?;
    Ok(&object[..end])
}

#[test]
fn page_numbers_wrap_streams_keep_existing_immutable_and_share_font() -> TestResult {
    let dir = tempfile::tempdir()?;
    let target = dir.path().join("numbered.pdf");
    let mut raw_doc = multi_page_doc(&[0, 0, 0], None);
    let mut editor = LopdfEditor::from_bytes(&to_bytes(&mut raw_doc)?)?;

    // Record original stream bytes before editing.
    let orig_page_ids = page_ids(editor.document());
    let orig_streams: Vec<(ObjectId, Vec<u8>)> = orig_page_ids
        .iter()
        .map(|&pid| -> TestResult<(ObjectId, Vec<u8>)> {
            let sid = editor
                .document()
                .get_dictionary(pid)?
                .get(b"Contents")?
                .as_reference()?;
            let bytes = editor
                .document()
                .get_object(sid)?
                .as_stream()?
                .content
                .clone();
            Ok((sid, bytes))
        })
        .collect::<TestResult<_>>()?;

    add_page_numbers(
        &mut editor,
        &[0, 2],
        "{n} / {total}",
        "bottom_center",
        12.0,
        24.0,
        1,
    )?;
    editor.save(&target)?;
    assert_eq!(engine_lopdf::validate(&target)?, 3);

    let saved = Document::load(&target)?;
    let pids = page_ids(&saved);

    // Page 0 and Page 2 must have [q, original, suffix], with original untouched.
    let mut embedded_font_ids = Vec::new();
    for (sel_idx, &page_idx) in [0usize, 2usize].iter().enumerate() {
        let page = saved.get_dictionary(pids[page_idx])?;
        let contents = page.get(b"Contents")?.as_array()?;
        assert_eq!(contents.len(), 3);
        let prefix_id = contents[0].as_reference()?;
        let middle_id = contents[1].as_reference()?;
        let suffix_id = contents[2].as_reference()?;

        assert_eq!(decode_stream(&saved, prefix_id)?, "q\n");
        assert_eq!(middle_id, orig_streams[page_idx].0);
        assert_eq!(
            saved.get_object(middle_id)?.as_stream()?.content,
            orig_streams[page_idx].1
        );

        let suffix = decode_stream(&saved, suffix_id)?;
        assert!(
            suffix.starts_with("\nQ\nq\n"),
            "unexpected suffix: {suffix}"
        );
        assert!(suffix.ends_with("Q\n"));

        let resources = page.get_deref(b"Resources", &saved)?.as_dict()?;
        let fonts = resources.get_deref(b"Font", &saved)?.as_dict()?;
        assert!(fonts.has(b"F1"), "existing font /F1 must be preserved");
        let font_id = fonts.get(b"PdfAppFont0")?.as_reference()?;
        embedded_font_ids.push(font_id);

        let cmap = font_tounicode_map(&saved, font_id)?;
        let texts = extract_tj_strings(&saved, suffix_id, &cmap)?;
        let expected = if sel_idx == 0 { "1 / 2" } else { "2 / 2" };
        assert_eq!(texts, vec![expected.to_owned()]);
    }

    // Single shared subset font across pages; only used characters are mapped.
    assert_eq!(embedded_font_ids[0], embedded_font_ids[1]);
    let cmap = font_tounicode_map(&saved, embedded_font_ids[0])?;
    let chars: String = cmap.values().cloned().collect();
    assert!(chars.contains('1') && chars.contains('2') && chars.contains('/'));
    assert!(
        !chars.contains('9'),
        "unused glyphs should not be subsetted"
    );

    // Unselected page 1 must remain completely untouched.
    let page1 = saved.get_dictionary(pids[1])?;
    assert_eq!(page1.get(b"Contents")?.as_reference()?, orig_streams[1].0);
    let page1_fonts = page1
        .get_deref(b"Resources", &saved)?
        .as_dict()?
        .get_deref(b"Font", &saved)?
        .as_dict()?;
    assert!(!page1_fonts.has(b"PdfAppFont0"));

    Ok(())
}

#[test]
fn page_numbers_formats_start_number_and_blank_page() -> TestResult {
    let dir = tempfile::tempdir()?;
    let target = dir.path().join("blank_numbered.pdf");
    let mut editor = LopdfEditor::new_blank(400.0, 600.0, 2)?;
    add_page_numbers(&mut editor, &[0, 1], "- {n} -", "top_left", 10.0, 18.0, 5)?;
    editor.save(&target)?;
    assert_eq!(engine_lopdf::validate(&target)?, 2);

    let saved = Document::load(&target)?;
    let pids = page_ids(&saved);
    for (idx, expected) in ["- 5 -", "- 6 -"].into_iter().enumerate() {
        let page = saved.get_dictionary(pids[idx])?;
        let contents = page.get(b"Contents")?.as_array()?;
        assert_eq!(contents.len(), 1);
        let stream_id = contents[0].as_reference()?;
        let body = decode_stream(&saved, stream_id)?;
        assert!(body.starts_with("q\n") && body.ends_with("Q\n"));
        let font_id = page
            .get_deref(b"Resources", &saved)?
            .as_dict()?
            .get_deref(b"Font", &saved)?
            .as_dict()?
            .get(b"PdfAppFont0")?
            .as_reference()?;
        let cmap = font_tounicode_map(&saved, font_id)?;
        assert_eq!(
            extract_tj_strings(&saved, stream_id, &cmap)?,
            vec![expected]
        );
    }
    Ok(())
}

#[test]
fn resources_avoid_name_collisions_and_do_not_mutate_shared_dicts() -> TestResult {
    let dir = tempfile::tempdir()?;
    let target = dir.path().join("collision.pdf");

    let mut doc = Document::with_version("1.7");
    let pages_id = doc.new_object_id();
    let existing_font = doc.add_object(dictionary! {
        "Type" => "Font",
        "Subtype" => "Type1",
        "BaseFont" => "Helvetica",
    });
    let existing_gs = doc.add_object(dictionary! {
        "Type" => "ExtGState",
        "ca" => 0.9,
    });
    let shared_fonts_id = doc.add_object(dictionary! {
        "F1" => existing_font,
        "PdfAppFont0" => existing_font,
    });
    let shared_gs_id = doc.add_object(dictionary! {
        "PdfAppGS0" => existing_gs,
    });
    let xobject_id = doc.add_object(Stream::new(
        dictionary! {
            "Type" => "XObject",
            "Subtype" => "Form",
            "BBox" => vec![0.into(), 0.into(), 10.into(), 10.into()],
        },
        Vec::new(),
    ));
    let shared_res_id = doc.add_object(dictionary! {
        "Font" => shared_fonts_id,
        "ExtGState" => shared_gs_id,
        "XObject" => dictionary! { "Im0" => xobject_id },
    });

    let mut kids = Vec::new();
    for _ in 0..2 {
        let content_id = doc.add_object(Stream::new(
            Dictionary::new(),
            b"0 0 m 10 10 l S\n".to_vec(),
        ));
        kids.push(Object::Reference(doc.add_object(dictionary! {
            "Type" => "Page",
            "Parent" => pages_id,
            "MediaBox" => vec![0.into(), 0.into(), 400.into(), 600.into()],
            "Resources" => shared_res_id,
            "Contents" => content_id,
        })));
    }
    doc.objects.insert(
        pages_id,
        Object::Dictionary(dictionary! {
            "Type" => "Pages",
            "Kids" => kids,
            "Count" => 2,
        }),
    );
    let catalog_id = doc.add_object(dictionary! {
        "Type" => "Catalog",
        "Pages" => pages_id,
    });
    doc.trailer.set("Root", catalog_id);

    let mut editor = LopdfEditor::from_bytes(&to_bytes(&mut doc)?)?;
    add_text_watermark(
        &mut editor,
        &[0],
        "CONFIDENTIAL",
        36.0,
        [0.5, 0.5, 0.5],
        0.3,
        45.0,
        "center",
    )?;
    editor.save(&target)?;
    assert_eq!(engine_lopdf::validate(&target)?, 2);

    let saved = Document::load(&target)?;
    let pids = page_ids(&saved);

    let page0_res = saved
        .get_dictionary(pids[0])?
        .get_deref(b"Resources", &saved)?
        .as_dict()?;
    let page0_fonts = page0_res.get_deref(b"Font", &saved)?.as_dict()?;
    let page0_gs = page0_res.get_deref(b"ExtGState", &saved)?.as_dict()?;
    assert_eq!(page0_fonts.get(b"F1")?.as_reference()?, existing_font);
    assert_eq!(
        page0_fonts.get(b"PdfAppFont0")?.as_reference()?,
        existing_font
    );
    assert!(
        page0_fonts.has(b"PdfAppFont1"),
        "should avoid PdfAppFont0 collision"
    );
    assert_eq!(page0_gs.get(b"PdfAppGS0")?.as_reference()?, existing_gs);
    assert!(
        page0_gs.has(b"PdfAppGS1"),
        "should avoid PdfAppGS0 collision"
    );
    assert!(page0_res
        .get_deref(b"XObject", &saved)?
        .as_dict()?
        .has(b"Im0"));

    // Page 1 must still have only the original shared entries.
    let page1_res = saved
        .get_dictionary(pids[1])?
        .get_deref(b"Resources", &saved)?
        .as_dict()?;
    let page1_fonts = page1_res.get_deref(b"Font", &saved)?.as_dict()?;
    let page1_gs = page1_res.get_deref(b"ExtGState", &saved)?.as_dict()?;
    assert!(!page1_fonts.has(b"PdfAppFont1"));
    assert!(!page1_gs.has(b"PdfAppGS1"));

    // Confirm overlay stream actually references the collision-free names.
    let contents = saved
        .get_dictionary(pids[0])?
        .get(b"Contents")?
        .as_array()?;
    let overlay_text = decode_stream(&saved, contents[2].as_reference()?)?;
    assert!(overlay_text.contains("/PdfAppFont1 "));
    assert!(overlay_text.contains("/PdfAppGS1 gs"));
    Ok(())
}

fn operand_f64(obj: &Object) -> TestResult<f64> {
    Ok(match obj {
        Object::Integer(v) => *v as f64,
        Object::Real(v) => *v,
        _ => return Err("expected numeric operand".into()),
    })
}

fn rotate_cw(v: (f64, f64), degrees: i64) -> (f64, f64) {
    match degrees.rem_euclid(360) {
        90 => (v.1, -v.0),
        180 => (-v.0, -v.1),
        270 => (-v.1, v.0),
        _ => v,
    }
}

#[test]
fn rotated_pages_with_crop_box_place_numbers_upright_in_display_space() -> TestResult {
    let dir = tempfile::tempdir()?;
    let target = dir.path().join("rotated.pdf");
    // CropBox [40, 60, 440, 660] -> pdf_w = 400, pdf_h = 600
    let mut raw_doc = multi_page_doc(&[0, 90, 180, 270], Some([40, 60, 440, 660]));
    let mut editor = LopdfEditor::from_bytes(&to_bytes(&mut raw_doc)?)?;
    add_page_numbers(
        &mut editor,
        &[0, 1, 2, 3],
        "{n}",
        "top_right",
        12.0,
        20.0,
        1,
    )?;
    editor.save(&target)?;
    assert_eq!(engine_lopdf::validate(&target)?, 4);

    let saved = Document::load(&target)?;
    let pids = page_ids(&saved);
    let rotations = [0i64, 90, 180, 270];

    for (idx, &rot) in rotations.iter().enumerate() {
        let contents = saved
            .get_dictionary(pids[idx])?
            .get(b"Contents")?
            .as_array()?;
        let stream_text = decode_stream(&saved, contents[2].as_reference()?)?;
        let parsed = Content::decode(stream_text.as_bytes())?;

        let cm = parsed
            .operations
            .iter()
            .find(|op| op.operator == "cm")
            .ok_or("missing cm operator")?;
        let tm = parsed
            .operations
            .iter()
            .find(|op| op.operator == "Tm")
            .ok_or("missing Tm operator")?;

        let a = operand_f64(&cm.operands[0])?;
        let b = operand_f64(&cm.operands[1])?;
        let c = operand_f64(&cm.operands[2])?;
        let d = operand_f64(&cm.operands[3])?;
        let e = operand_f64(&cm.operands[4])?;
        let f = operand_f64(&cm.operands[5])?;
        let tx = operand_f64(&tm.operands[4])?;
        let ty = operand_f64(&tm.operands[5])?;

        // Basis vectors after viewer clockwise rotation must be upright (+x right, +y up).
        let right = rotate_cw((a, b), rot);
        let up = rotate_cw((c, d), rot);
        assert!(
            (right.0 - 1.0).abs() < 1e-4 && right.1.abs() < 1e-4,
            "rot={rot} right={right:?}"
        );
        assert!(
            up.0.abs() < 1e-4 && (up.1 - 1.0).abs() < 1e-4,
            "rot={rot} up={up:?}"
        );

        // Transformed PDF point must lie inside the CropBox near the displayed top-right corner.
        let px = a * tx + c * ty + e;
        let py = b * tx + d * ty + f;
        assert!(
            (40.0..=440.0).contains(&px) && (60.0..=660.0).contains(&py),
            "rot={rot} point ({px}, {py}) outside CropBox"
        );
        // Expected PDF corner for display top-right of CropBox [40, 60, 440, 660]:
        // rot=0 -> near (440, 660)
        // rot=90 -> near (40, 660)
        // rot=180 -> near (40, 60)
        // rot=270 -> near (440, 60)
        let (corner_x, corner_y) = match rot {
            0 => (440.0, 660.0),
            90 => (40.0, 660.0),
            180 => (40.0, 60.0),
            270 => (440.0, 60.0),
            _ => unreachable!(),
        };
        assert!(
            (px - corner_x).abs() < 60.0 && (py - corner_y).abs() < 60.0,
            "rot={rot} point ({px}, {py}) not near displayed top-right corner ({corner_x}, {corner_y})"
        );
    }
    Ok(())
}

#[test]
fn japanese_watermark_center_and_tiled_tounicode_and_extgstate() -> TestResult {
    let dir = tempfile::tempdir()?;
    let target = dir.path().join("watermark.pdf");
    let mut raw_doc = multi_page_doc(&[0, 90], None);
    let mut editor = LopdfEditor::from_bytes(&to_bytes(&mut raw_doc)?)?;

    let text = "社外秘 𠮷";
    add_text_watermark(
        &mut editor,
        &[0],
        text,
        42.0,
        [0.8, 0.1, 0.2],
        0.25,
        45.0,
        "center",
    )?;
    add_text_watermark(
        &mut editor,
        &[1],
        text,
        36.0,
        [0.2, 0.2, 0.2],
        0.15,
        -30.0,
        "tiled",
    )?;
    editor.save(&target)?;
    assert_eq!(engine_lopdf::validate(&target)?, 2);

    let saved = Document::load(&target)?;
    let pids = page_ids(&saved);

    // Check center watermark on page 0.
    let page0 = saved.get_dictionary(pids[0])?;
    let p0_res = page0.get_deref(b"Resources", &saved)?.as_dict()?;
    let p0_font = p0_res
        .get_deref(b"Font", &saved)?
        .as_dict()?
        .get(b"PdfAppFont0")?
        .as_reference()?;
    let p0_gs_id = p0_res
        .get_deref(b"ExtGState", &saved)?
        .as_dict()?
        .get(b"PdfAppGS0")?
        .as_reference()?;
    let p0_gs = saved.get_dictionary(p0_gs_id)?;
    assert_eq!(p0_gs.get(b"Type")?.as_name()?, b"ExtGState");
    assert!((p0_gs.get(b"ca")?.as_float()? - 0.25).abs() < 1e-4);
    assert!((p0_gs.get(b"CA")?.as_float()? - 0.25).abs() < 1e-4);

    let cmap = font_tounicode_map(&saved, p0_font)?;
    let p0_suffix = page0.get(b"Contents")?.as_array()?[2].as_reference()?;
    let p0_stream = decode_stream(&saved, p0_suffix)?;
    assert!(p0_stream.contains("0.8 0.1 0.2 rg"));
    assert!(p0_stream.contains("/PdfAppGS0 gs"));
    let p0_texts = extract_tj_strings(&saved, p0_suffix, &cmap)?;
    assert_eq!(p0_texts, vec![text.to_owned()]);

    // Check tiled watermark on page 1.
    let page1 = saved.get_dictionary(pids[1])?;
    let p1_res = page1.get_deref(b"Resources", &saved)?.as_dict()?;
    let p1_font = p1_res
        .get_deref(b"Font", &saved)?
        .as_dict()?
        .get(b"PdfAppFont0")?
        .as_reference()?;
    let p1_cmap = font_tounicode_map(&saved, p1_font)?;
    let p1_suffix = page1.get(b"Contents")?.as_array()?[2].as_reference()?;
    let p1_stream = decode_stream(&saved, p1_suffix)?;
    assert!(
        p1_stream.contains("re W n"),
        "tiled watermark should clip to CropBox"
    );
    let p1_texts = extract_tj_strings(&saved, p1_suffix, &p1_cmap)?;
    assert!(
        p1_texts.len() >= 2,
        "expected multiple tiles, got {}",
        p1_texts.len()
    );
    assert!(p1_texts.iter().all(|item| item == text));
    Ok(())
}

#[test]
fn rejects_invalid_parameters_without_mutating_document() -> TestResult {
    let mut raw_doc = multi_page_doc(&[0], None);
    let mut editor = LopdfEditor::from_bytes(&to_bytes(&mut raw_doc)?)?;
    let before_count = editor.document().objects.len();
    let before_max_id = editor.document().max_id;

    assert!(add_page_numbers(&mut editor, &[0], "bad", "bottom_center", 12.0, 20.0, 1).is_err());
    assert!(add_page_numbers(&mut editor, &[0], "{n}", "middle", 12.0, 20.0, 1).is_err());
    assert!(
        add_page_numbers(&mut editor, &[0], "{n}", "bottom_center", f64::NAN, 20.0, 1).is_err()
    );
    assert!(add_page_numbers(&mut editor, &[0], "{n}", "bottom_center", 0.0, 20.0, 1).is_err());
    assert!(add_page_numbers(&mut editor, &[0], "{n}", "bottom_center", 12.0, -1.0, 1).is_err());
    assert!(add_page_numbers(&mut editor, &[0], "{n}", "bottom_center", 12.0, 20.0, 0).is_err());
    assert!(add_page_numbers(&mut editor, &[1], "{n}", "bottom_center", 12.0, 20.0, 1).is_err());
    assert!(add_page_numbers(&mut editor, &[0, 0], "{n}", "bottom_center", 12.0, 20.0, 1).is_err());

    assert!(add_text_watermark(
        &mut editor,
        &[0],
        "   ",
        36.0,
        [0.0, 0.0, 0.0],
        0.5,
        45.0,
        "center"
    )
    .is_err());
    assert!(add_text_watermark(
        &mut editor,
        &[0],
        "OK",
        f64::INFINITY,
        [0.0, 0.0, 0.0],
        0.5,
        45.0,
        "center"
    )
    .is_err());
    assert!(add_text_watermark(
        &mut editor,
        &[0],
        "OK",
        36.0,
        [1.5, 0.0, 0.0],
        0.5,
        45.0,
        "center"
    )
    .is_err());
    assert!(add_text_watermark(
        &mut editor,
        &[0],
        "OK",
        36.0,
        [0.0, 0.0, 0.0],
        -0.1,
        45.0,
        "center"
    )
    .is_err());
    assert!(add_text_watermark(
        &mut editor,
        &[0],
        "OK",
        36.0,
        [0.0, 0.0, 0.0],
        1.1,
        45.0,
        "center"
    )
    .is_err());
    assert!(add_text_watermark(
        &mut editor,
        &[0],
        "OK",
        36.0,
        [0.0, 0.0, 0.0],
        0.5,
        f64::NAN,
        "center"
    )
    .is_err());
    assert!(add_text_watermark(
        &mut editor,
        &[0],
        "OK",
        36.0,
        [0.0, 0.0, 0.0],
        0.5,
        45.0,
        "grid"
    )
    .is_err());

    assert_eq!(editor.document().objects.len(), before_count);
    assert_eq!(editor.document().max_id, before_max_id);
    Ok(())
}

fn contents_refs(doc: &Document, page_id: ObjectId) -> TestResult<Vec<ObjectId>> {
    let contents = doc.get_dictionary(page_id)?.get(b"Contents")?.as_array()?;
    contents
        .iter()
        .map(|item| Ok(item.as_reference()?))
        .collect()
}

#[test]
fn multi_stream_contents_array_preserves_order_and_wraps_overlays() -> TestResult {
    let dir = tempfile::tempdir()?;
    let target = dir.path().join("multi_stream_overlays.pdf");

    let mut doc = Document::with_version("1.7");
    let pages_id = doc.new_object_id();
    let font_id = doc.add_object(dictionary! {
        "Type" => "Font",
        "Subtype" => "Type1",
        "BaseFont" => "Helvetica",
    });
    let resources_id = doc.add_object(dictionary! {
        "Font" => dictionary! { "F1" => font_id },
    });

    let mut kids = Vec::new();
    for page_idx in 0..2 {
        let streams: Vec<Object> = (0..3)
            .map(|part| {
                let id = doc.add_object(Stream::new(
                    Dictionary::new(),
                    format!(
                        "BT /F1 12 Tf 10 {} Td (P{page_idx} part {part}) Tj ET\n",
                        20 + part * 15
                    )
                    .into_bytes(),
                ));
                Object::Reference(id)
            })
            .collect();
        kids.push(Object::Reference(doc.add_object(dictionary! {
            "Type" => "Page",
            "Parent" => pages_id,
            "MediaBox" => vec![0.into(), 0.into(), 500.into(), 700.into()],
            "Contents" => streams,
        })));
    }
    doc.objects.insert(
        pages_id,
        Object::Dictionary(dictionary! {
            "Type" => "Pages",
            "Kids" => kids,
            "Count" => 2,
            "Resources" => resources_id,
        }),
    );
    let catalog_id = doc.add_object(dictionary! {
        "Type" => "Catalog",
        "Pages" => pages_id,
    });
    doc.trailer.set("Root", catalog_id);

    let mut editor = LopdfEditor::from_bytes(&to_bytes(&mut doc)?)?;
    let pids = page_ids(editor.document());
    let orig_p0_refs = contents_refs(editor.document(), pids[0])?;
    let orig_p1_refs = contents_refs(editor.document(), pids[1])?;
    assert_eq!(orig_p0_refs.len(), 3);
    assert_eq!(orig_p1_refs.len(), 3);

    let orig_bytes = |d: &Document, refs: &[ObjectId]| -> TestResult<Vec<Vec<u8>>> {
        refs.iter()
            .map(|&id| Ok(d.get_object(id)?.as_stream()?.content.clone()))
            .collect()
    };
    let orig_p0_bytes = orig_bytes(editor.document(), &orig_p0_refs)?;
    let orig_p1_bytes = orig_bytes(editor.document(), &orig_p1_refs)?;

    // Apply page numbers to page 0, then watermark to both pages 0 and 1.
    add_page_numbers(&mut editor, &[0], "{n}", "bottom_center", 12.0, 20.0, 1)?;
    let p0_after_numbers = contents_refs(editor.document(), pids[0])?;
    assert_eq!(p0_after_numbers.len(), 5);
    assert_eq!(&p0_after_numbers[1..4], orig_p0_refs.as_slice());
    assert_eq!(
        decode_stream(editor.document(), p0_after_numbers[0])?,
        "q\n"
    );
    let num_suffix = decode_stream(editor.document(), p0_after_numbers[4])?;
    assert!(num_suffix.starts_with("\nQ\nq\n") && num_suffix.ends_with("Q\n"));

    add_text_watermark(
        &mut editor,
        &[0, 1],
        "DRAFT",
        36.0,
        [0.5, 0.5, 0.5],
        0.3,
        45.0,
        "center",
    )?;
    let p0_before_save = contents_refs(editor.document(), pids[0])?;
    let p1_before_save = contents_refs(editor.document(), pids[1])?;
    assert_eq!(p0_before_save.len(), 7);
    assert_eq!(&p0_before_save[2..5], orig_p0_refs.as_slice());
    assert_eq!(p0_before_save[1], p0_after_numbers[0]);
    assert_eq!(p0_before_save[5], p0_after_numbers[4]);
    assert_eq!(p1_before_save.len(), 5);
    assert_eq!(&p1_before_save[1..4], orig_p1_refs.as_slice());

    editor.save(&target)?;
    assert_eq!(engine_lopdf::validate(&target)?, 2);

    let saved = Document::load(&target)?;
    let saved_pids = page_ids(&saved);
    let p0_saved = contents_refs(&saved, saved_pids[0])?;
    let p1_saved = contents_refs(&saved, saved_pids[1])?;

    assert_eq!(p0_saved, p0_before_save);
    assert_eq!(p1_saved, p1_before_save);

    // Verify prefix streams, untouched original streams in order, and suffix streams after reload.
    for &prefix_id in &[p0_saved[0], p0_saved[1], p1_saved[0]] {
        assert_eq!(decode_stream(&saved, prefix_id)?, "q\n");
    }
    assert_eq!(orig_bytes(&saved, &p0_saved[2..5])?, orig_p0_bytes);
    assert_eq!(orig_bytes(&saved, &p1_saved[1..4])?, orig_p1_bytes);

    for &suffix_id in &[p0_saved[5], p0_saved[6], p1_saved[4]] {
        let body = decode_stream(&saved, suffix_id)?;
        assert!(body.starts_with("\nQ\nq\n") && body.ends_with("Q\n"));
    }

    let p0_fonts = saved
        .get_dictionary(saved_pids[0])?
        .get_deref(b"Resources", &saved)?
        .as_dict()?
        .get_deref(b"Font", &saved)?
        .as_dict()?;
    let p0_num_cmap = font_tounicode_map(&saved, p0_fonts.get(b"PdfAppFont0")?.as_reference()?)?;
    let p0_wm_cmap = font_tounicode_map(&saved, p0_fonts.get(b"PdfAppFont1")?.as_reference()?)?;
    assert_eq!(
        extract_tj_strings(&saved, p0_saved[5], &p0_num_cmap)?,
        vec!["1"]
    );
    assert_eq!(
        extract_tj_strings(&saved, p0_saved[6], &p0_wm_cmap)?,
        vec!["DRAFT"]
    );

    let p1_fonts = saved
        .get_dictionary(saved_pids[1])?
        .get_deref(b"Resources", &saved)?
        .as_dict()?
        .get_deref(b"Font", &saved)?
        .as_dict()?;
    let p1_wm_cmap = font_tounicode_map(&saved, p1_fonts.get(b"PdfAppFont0")?.as_reference()?)?;
    assert_eq!(
        extract_tj_strings(&saved, p1_saved[4], &p1_wm_cmap)?,
        vec!["DRAFT"]
    );
    Ok(())
}

fn extract_tf_size_and_tm_pos(doc: &Document, stream_id: ObjectId) -> TestResult<(f64, f64, f64)> {
    let stream_text = decode_stream(doc, stream_id)?;
    let parsed = Content::decode(stream_text.as_bytes())?;
    let tf = parsed
        .operations
        .iter()
        .find(|op| op.operator == "Tf")
        .ok_or("missing Tf operator")?;
    let tm = parsed
        .operations
        .iter()
        .find(|op| op.operator == "Tm")
        .ok_or("missing Tm operator")?;
    let font_size = operand_f64(&tf.operands[1])?;
    let tx = operand_f64(&tm.operands[4])?;
    let ty = operand_f64(&tm.operands[5])?;
    Ok((font_size, tx, ty))
}

#[test]
fn page_numbers_scale_position_and_font_size_for_user_unit() -> TestResult {
    let dir = tempfile::tempdir()?;

    for position in ["bottom_left", "bottom_center", "top_right"] {
        let mut doc = Document::with_version("1.7");
        let pages_id = doc.new_object_id();

        // Both pages have identical physical size (500pt x 700pt):
        // page 0 uses default UserUnit (1.0), page 1 uses UserUnit 2.0.
        let p0_content = doc.add_object(Stream::new(
            Dictionary::new(),
            b"0 0 m 10 10 l S\n".to_vec(),
        ));
        let p1_content =
            doc.add_object(Stream::new(Dictionary::new(), b"0 0 m 5 5 l S\n".to_vec()));
        let page0 = doc.add_object(dictionary! {
            "Type" => "Page",
            "Parent" => pages_id,
            "MediaBox" => vec![0.into(), 0.into(), 500.into(), 700.into()],
            "Contents" => p0_content,
        });
        let page1 = doc.add_object(dictionary! {
            "Type" => "Page",
            "Parent" => pages_id,
            "MediaBox" => vec![0.into(), 0.into(), 250.into(), 350.into()],
            "UserUnit" => Object::Real(2.0),
            "Contents" => p1_content,
        });
        doc.objects.insert(
            pages_id,
            Object::Dictionary(dictionary! {
                "Type" => "Pages",
                "Kids" => vec![Object::Reference(page0), Object::Reference(page1)],
                "Count" => 2,
            }),
        );
        let catalog_id = doc.add_object(dictionary! {
            "Type" => "Catalog",
            "Pages" => pages_id,
        });
        doc.trailer.set("Root", catalog_id);

        let mut editor = LopdfEditor::from_bytes(&to_bytes(&mut doc)?)?;
        // Apply separately with start_number=1 so both pages render identical label "1".
        add_page_numbers(&mut editor, &[0], "{n}", position, 12.0, 24.0, 1)?;
        add_page_numbers(&mut editor, &[1], "{n}", position, 12.0, 24.0, 1)?;

        let target = dir.path().join(format!("user_unit_{position}.pdf"));
        editor.save(&target)?;
        assert_eq!(engine_lopdf::validate(&target)?, 2);

        let saved = Document::load(&target)?;
        let pids = page_ids(&saved);
        let p0_suffix = contents_refs(&saved, pids[0])?[2];
        let p1_suffix = contents_refs(&saved, pids[1])?[2];

        let (fs0, x0, y0) = extract_tf_size_and_tm_pos(&saved, p0_suffix)?;
        let (fs1, x1, y1) = extract_tf_size_and_tm_pos(&saved, p1_suffix)?;

        assert!(
            (fs0 - 12.0).abs() < 1e-4 && (fs1 - fs0 * 0.5).abs() < 1e-4,
            "position={position} font sizes: fs0={fs0}, fs1={fs1}"
        );
        assert!(
            (x1 - x0 * 0.5).abs() < 1e-3,
            "position={position} x coords: x0={x0}, x1={x1}"
        );
        assert!(
            (y1 - y0 * 0.5).abs() < 1e-3,
            "position={position} y coords: y0={y0}, y1={y1}"
        );
    }
    Ok(())
}

#[test]
fn invalid_second_page_leaves_document_and_first_page_unchanged() -> TestResult {
    let mut raw_doc = multi_page_doc(&[0, 0, 0], None);
    let raw_pids = page_ids(&raw_doc);
    // Make page 2 (index 1) have a zero-width MediaBox, which loads through the
    // page tree parser but fails overlay geometry validation.
    raw_doc
        .get_dictionary_mut(raw_pids[1])?
        .set("MediaBox", vec![0.into(), 0.into(), 0.into(), 700.into()]);

    let mut editor = LopdfEditor::from_bytes(&to_bytes(&mut raw_doc)?)?;
    let pids = page_ids(editor.document());
    let before_objects_len = editor.document().objects.len();
    let before_max_id = editor.document().max_id;
    let before_p0_contents = editor
        .document()
        .get_dictionary(pids[0])?
        .get(b"Contents")?
        .clone();
    let before_p0_resources = editor
        .document()
        .get_dictionary(pids[0])?
        .get(b"Resources")?
        .clone();
    let before_p0_resources_deref = editor
        .document()
        .get_dictionary(pids[0])?
        .get_deref(b"Resources", editor.document())?
        .clone();

    let num_err = add_page_numbers(
        &mut editor,
        &[0, 1, 2],
        "{n} / {total}",
        "bottom_center",
        12.0,
        24.0,
        1,
    );
    assert!(
        num_err.is_err(),
        "expected error on invalid page 2 MediaBox"
    );
    assert_eq!(editor.document().objects.len(), before_objects_len);
    assert_eq!(editor.document().max_id, before_max_id);
    assert_eq!(
        editor
            .document()
            .get_dictionary(pids[0])?
            .get(b"Contents")?,
        &before_p0_contents
    );
    assert_eq!(
        editor
            .document()
            .get_dictionary(pids[0])?
            .get(b"Resources")?,
        &before_p0_resources
    );
    assert_eq!(
        editor
            .document()
            .get_dictionary(pids[0])?
            .get_deref(b"Resources", editor.document())?,
        &before_p0_resources_deref
    );

    let wm_err = add_text_watermark(
        &mut editor,
        &[0, 1, 2],
        "CONFIDENTIAL",
        36.0,
        [0.5, 0.5, 0.5],
        0.3,
        45.0,
        "center",
    );
    assert!(wm_err.is_err(), "expected error on invalid page 2 MediaBox");
    assert_eq!(editor.document().objects.len(), before_objects_len);
    assert_eq!(editor.document().max_id, before_max_id);
    assert_eq!(
        editor
            .document()
            .get_dictionary(pids[0])?
            .get(b"Contents")?,
        &before_p0_contents
    );
    assert_eq!(
        editor
            .document()
            .get_dictionary(pids[0])?
            .get(b"Resources")?,
        &before_p0_resources
    );
    assert_eq!(
        editor
            .document()
            .get_dictionary(pids[0])?
            .get_deref(b"Resources", editor.document())?,
        &before_p0_resources_deref
    );

    Ok(())
}
