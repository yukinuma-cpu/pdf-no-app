use std::error::Error;

use engine_lopdf::LopdfEditor;
use lopdf::content::Content;
use lopdf::{dictionary, Dictionary, Document, Object, ObjectId, Stream};
use page_imposition::{
    adjust_margins, booklet, booklet_page_pairs, n_up, BookletBinding, PageOrder, PagesPerSheet,
    SheetOrientation, SheetSize, MAX_OUTPUT_PAGES,
};
use pdfapp_core::editor::{EditError, PdfEditor};

type TestResult<T = ()> = Result<T, Box<dyn Error>>;

fn to_bytes(doc: &mut Document) -> TestResult<Vec<u8>> {
    let mut out = Vec::new();
    doc.save_to(&mut out)?;
    Ok(out)
}

fn page_ids(doc: &Document) -> Vec<ObjectId> {
    doc.get_pages().into_values().collect()
}

fn decode_stream(doc: &Document, id: ObjectId) -> TestResult<String> {
    let stream = doc.get_object(id)?.as_stream()?;
    let bytes = if stream.dict.has(b"Filter") {
        stream.decompressed_content()?
    } else {
        stream.content.clone()
    };
    Ok(String::from_utf8(bytes)?)
}

fn operand_f64(obj: &Object) -> TestResult<f64> {
    Ok(match obj {
        Object::Integer(v) => *v as f64,
        Object::Real(v) => *v,
        _ => return Err("expected numeric operand".into()),
    })
}

fn read_rect(doc: &Document, dict: &Dictionary, key: &[u8]) -> TestResult<[f64; 4]> {
    let arr = dict.get_deref(key, doc)?.as_array()?;
    assert_eq!(arr.len(), 4);
    Ok([
        operand_f64(doc.dereference(&arr[0])?.1)?,
        operand_f64(doc.dereference(&arr[1])?.1)?,
        operand_f64(doc.dereference(&arr[2])?.1)?,
        operand_f64(doc.dereference(&arr[3])?.1)?,
    ])
}

fn read_matrix(doc: &Document, dict: &Dictionary, key: &[u8]) -> TestResult<[f64; 6]> {
    let arr = dict.get_deref(key, doc)?.as_array()?;
    assert_eq!(arr.len(), 6);
    Ok([
        operand_f64(doc.dereference(&arr[0])?.1)?,
        operand_f64(doc.dereference(&arr[1])?.1)?,
        operand_f64(doc.dereference(&arr[2])?.1)?,
        operand_f64(doc.dereference(&arr[3])?.1)?,
        operand_f64(doc.dereference(&arr[4])?.1)?,
        operand_f64(doc.dereference(&arr[5])?.1)?,
    ])
}

fn apply_matrix(m: [f64; 6], (x, y): (f64, f64)) -> (f64, f64) {
    (m[0] * x + m[2] * y + m[4], m[1] * x + m[3] * y + m[5])
}

fn concatenate(outer: [f64; 6], [a, b, c, d, e, f]: [f64; 6]) -> [f64; 6] {
    let [g, h, i, j, k, l] = outer;
    [
        g * a + i * b,
        h * a + j * b,
        g * c + i * d,
        h * c + j * d,
        g * e + i * f + k,
        h * e + j * f + l,
    ]
}

fn assert_approx(actual: f64, expected: f64, tol: f64) {
    assert!(
        (actual - expected).abs() <= tol,
        "expected {expected} +- {tol}, got {actual}"
    );
}

fn build_numbered_pdf(count: usize, width: f64, height: f64) -> Document {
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

    let mut kids = Vec::with_capacity(count);
    for idx in 0..count {
        let content_id = doc.add_object(Stream::new(
            Dictionary::new(),
            format!("BT /F1 18 Tf 20 40 Td (Page {}) Tj ET\n", idx + 1).into_bytes(),
        ));
        let page_id = doc.add_object(dictionary! {
            "Type" => "Page",
            "Parent" => pages_id,
            "MediaBox" => vec![0.into(), 0.into(), width.into(), height.into()],
            "Resources" => resources_id,
            "Contents" => content_id,
        });
        kids.push(Object::Reference(page_id));
    }

    doc.objects.insert(
        pages_id,
        Object::Dictionary(dictionary! {
            "Type" => "Pages",
            "Kids" => kids,
            "Count" => count as i64,
        }),
    );
    let catalog_id = doc.add_object(dictionary! {
        "Type" => "Catalog",
        "Pages" => pages_id,
    });
    doc.trailer.set("Root", catalog_id);
    doc
}

/// Extract `(xobject_name, cm_matrix)` pairs for `/P* Do` calls on a sheet page.
fn extract_sheet_placements(
    doc: &Document,
    page_id: ObjectId,
) -> TestResult<Vec<(String, [f64; 6])>> {
    let page = doc.get_dictionary(page_id)?;
    let Ok(contents_obj) = page.get(b"Contents") else {
        return Ok(Vec::new());
    };
    let content_id = contents_obj.as_reference()?;
    let stream_text = decode_stream(doc, content_id)?;
    let parsed = Content::decode(stream_text.as_bytes())?;

    let mut placements = Vec::new();
    let mut last_cm: Option<[f64; 6]> = None;
    for op in parsed.operations {
        match op.operator.as_str() {
            "cm" if op.operands.len() == 6 => {
                last_cm = Some([
                    operand_f64(&op.operands[0])?,
                    operand_f64(&op.operands[1])?,
                    operand_f64(&op.operands[2])?,
                    operand_f64(&op.operands[3])?,
                    operand_f64(&op.operands[4])?,
                    operand_f64(&op.operands[5])?,
                ]);
            }
            "Do" if op.operands.len() == 1 => {
                let name = String::from_utf8(op.operands[0].as_name()?.to_vec())?;
                if name.starts_with('P') {
                    let cm = last_cm.ok_or("Do without preceding cm")?;
                    placements.push((name, cm));
                }
            }
            _ => {}
        }
    }
    Ok(placements)
}

fn form_content_for_name(doc: &Document, page_id: ObjectId, name: &str) -> TestResult<String> {
    let form_id = sheet_xobjects(doc, page_id)?
        .get(name.as_bytes())?
        .as_reference()?;
    decode_stream(doc, form_id)
}

fn sheet_xobjects(doc: &Document, page_id: ObjectId) -> TestResult<&Dictionary> {
    let page = doc.get_dictionary(page_id)?;
    Ok(page
        .get_deref(b"Resources", doc)?
        .as_dict()?
        .get_deref(b"XObject", doc)?
        .as_dict()?)
}

#[test]
fn nup_two_four_nine_page_counts_and_placement_matrices() -> TestResult {
    let dir = tempfile::tempdir()?;
    let mut raw = build_numbered_pdf(10, 595.28, 841.89);
    let editor = LopdfEditor::from_bytes(&to_bytes(&mut raw)?)?;
    let all_pages: Vec<usize> = (0..10).collect();

    // 2-up on A4 Auto -> Landscape (841.89 x 595.28), 2x1 grid, 10 pages -> 5 sheets.
    let mut res2 = n_up(
        &editor,
        &all_pages,
        PagesPerSheet::Two,
        SheetSize::A4,
        SheetOrientation::Auto,
        PageOrder::LeftToRightTopToBottom,
        20.0,
        10.0,
        true,
    )?;
    assert_eq!(res2.editor.page_count(), 5);
    assert_eq!(res2.excluded_annotations, 0);
    let path2 = dir.path().join("nup2.pdf");
    res2.editor.save(&path2)?;
    assert_eq!(engine_lopdf::validate(&path2)?, 5);

    let saved2 = Document::load(&path2)?;
    let pids2 = page_ids(&saved2);
    let mb2 = read_rect(&saved2, saved2.get_dictionary(pids2[0])?, b"MediaBox")?;
    assert_approx(mb2[2], 841.89, 1e-2);
    assert_approx(mb2[3], 595.28, 1e-2);

    let pl2 = extract_sheet_placements(&saved2, pids2[0])?;
    assert_eq!(pl2.len(), 2);
    let cell_w2: f64 = (841.89 - 40.0 - 10.0) / 2.0;
    let cell_h2: f64 = 595.28 - 40.0;
    let expected_scale2 = (cell_w2 / 595.28).min(cell_h2 / 841.89);
    let placed_w2 = 595.28 * expected_scale2;
    let placed_h2 = 841.89 * expected_scale2;
    // Left cell (col 0)
    assert_approx(pl2[0].1[0], expected_scale2, 1e-5);
    assert_approx(pl2[0].1[3], expected_scale2, 1e-5);
    assert_approx(pl2[0].1[4], 20.0 + (cell_w2 - placed_w2) * 0.5, 1e-3);
    assert_approx(pl2[0].1[5], 20.0 + (cell_h2 - placed_h2) * 0.5, 1e-3);
    // Right cell (col 1)
    assert_approx(
        pl2[1].1[4],
        20.0 + cell_w2 + 10.0 + (cell_w2 - placed_w2) * 0.5,
        1e-3,
    );
    assert!(form_content_for_name(&saved2, pids2[0], &pl2[0].0)?.contains("(Page 1)"));
    assert!(form_content_for_name(&saved2, pids2[0], &pl2[1].0)?.contains("(Page 2)"));

    // Verify border drawing (`re S`) is emitted when border == true.
    let sheet0_stream = decode_stream(
        &saved2,
        saved2
            .get_dictionary(pids2[0])?
            .get(b"Contents")?
            .as_reference()?,
    )?;
    assert_eq!(sheet0_stream.matches(" re S\n").count(), 2);

    // 4-up on A4 Auto -> Portrait (595.28 x 841.89), 2x2 grid, 10 pages -> 3 sheets.
    let mut res4 = n_up(
        &editor,
        &all_pages,
        PagesPerSheet::Four,
        SheetSize::A4,
        SheetOrientation::Auto,
        PageOrder::RightToLeftTopToBottom,
        0.0,
        0.0,
        false,
    )?;
    assert_eq!(res4.editor.page_count(), 3);
    let path4 = dir.path().join("nup4.pdf");
    res4.editor.save(&path4)?;
    assert_eq!(engine_lopdf::validate(&path4)?, 3);

    let saved4 = Document::load(&path4)?;
    let pids4 = page_ids(&saved4);
    let mb4 = read_rect(&saved4, saved4.get_dictionary(pids4[0])?, b"MediaBox")?;
    assert_approx(mb4[2], 595.28, 1e-2);
    assert_approx(mb4[3], 841.89, 1e-2);

    let pl4 = extract_sheet_placements(&saved4, pids4[0])?;
    assert_eq!(pl4.len(), 4);
    // RightToLeftTopToBottom: slot 0 = top-right, slot 1 = top-left, slot 2 = bottom-right, slot 3 = bottom-left.
    let expected_positions = [
        (595.28 * 0.5, 841.89 * 0.5),
        (0.0, 841.89 * 0.5),
        (595.28 * 0.5, 0.0),
        (0.0, 0.0),
    ];
    for (idx, &(ex, ey)) in expected_positions.iter().enumerate() {
        assert_approx(pl4[idx].1[0], 0.5, 1e-5);
        assert_approx(pl4[idx].1[3], 0.5, 1e-5);
        assert_approx(pl4[idx].1[4], ex, 1e-2);
        assert_approx(pl4[idx].1[5], ey, 1e-2);
    }
    // Last sheet has remaining 2 pages.
    assert_eq!(extract_sheet_placements(&saved4, pids4[2])?.len(), 2);

    // 9-up on A4 Portrait -> 3x3 grid, TopToBottomLeftToRight, 10 pages -> 2 sheets (9 + 1).
    let mut res9 = n_up(
        &editor,
        &all_pages,
        PagesPerSheet::Nine,
        SheetSize::A4,
        SheetOrientation::Portrait,
        PageOrder::TopToBottomLeftToRight,
        0.0,
        0.0,
        false,
    )?;
    assert_eq!(res9.editor.page_count(), 2);
    let path9 = dir.path().join("nup9.pdf");
    res9.editor.save(&path9)?;
    assert_eq!(engine_lopdf::validate(&path9)?, 2);

    let saved9 = Document::load(&path9)?;
    let pids9 = page_ids(&saved9);
    let pl9_s0 = extract_sheet_placements(&saved9, pids9[0])?;
    let pl9_s1 = extract_sheet_placements(&saved9, pids9[1])?;
    assert_eq!(pl9_s0.len(), 9);
    assert_eq!(pl9_s1.len(), 1);
    let cell_w9 = 595.28 / 3.0;
    let cell_h9 = 841.89 / 3.0;
    // TopToBottomLeftToRight: slot 0 = (col 0, top), slot 1 = (col 0, mid), slot 2 = (col 0, bottom), slot 3 = (col 1, top)
    assert_approx(pl9_s0[0].1[0], 1.0 / 3.0, 1e-5);
    assert_approx(pl9_s0[0].1[4], 0.0, 1e-2);
    assert_approx(pl9_s0[0].1[5], cell_h9 * 2.0, 1e-2);
    assert_approx(pl9_s0[1].1[4], 0.0, 1e-2);
    assert_approx(pl9_s0[1].1[5], cell_h9, 1e-2);
    assert_approx(pl9_s0[2].1[4], 0.0, 1e-2);
    assert_approx(pl9_s0[2].1[5], 0.0, 1e-2);
    assert_approx(pl9_s0[3].1[4], cell_w9, 1e-2);
    assert_approx(pl9_s0[3].1[5], cell_h9 * 2.0, 1e-2);

    // 6-up (Letter) and 16-up (A3, Source) sanity checks.
    let mut res6 = n_up(
        &editor,
        &all_pages,
        PagesPerSheet::Six,
        SheetSize::Letter,
        SheetOrientation::Landscape,
        PageOrder::LeftToRightTopToBottom,
        12.0,
        6.0,
        false,
    )?;
    assert_eq!(res6.editor.page_count(), 2);
    let path6 = dir.path().join("nup6.pdf");
    res6.editor.save(&path6)?;
    assert_eq!(engine_lopdf::validate(&path6)?, 2);

    let mut res16 = n_up(
        &editor,
        &all_pages,
        PagesPerSheet::Sixteen,
        SheetSize::A3,
        SheetOrientation::Portrait,
        PageOrder::LeftToRightTopToBottom,
        10.0,
        5.0,
        false,
    )?;
    assert_eq!(res16.editor.page_count(), 1);
    let path16 = dir.path().join("nup16.pdf");
    res16.editor.save(&path16)?;
    assert_eq!(engine_lopdf::validate(&path16)?, 1);

    let mut res_src = n_up(
        &editor,
        &[0, 1],
        PagesPerSheet::Two,
        SheetSize::Source,
        SheetOrientation::Portrait,
        PageOrder::LeftToRightTopToBottom,
        0.0,
        0.0,
        false,
    )?;
    let path_src = dir.path().join("nup_src.pdf");
    res_src.editor.save(&path_src)?;
    assert_eq!(engine_lopdf::validate(&path_src)?, 1);
    let saved_src = Document::load(&path_src)?;
    let mb_src = read_rect(
        &saved_src,
        saved_src.get_dictionary(page_ids(&saved_src)[0])?,
        b"MediaBox",
    )?;
    assert_approx(mb_src[2], 595.28, 1e-2);
    assert_approx(mb_src[3], 841.89, 1e-2);

    Ok(())
}

#[test]
fn nup_rotated_crop_box_offset_and_user_unit() -> TestResult {
    let dir = tempfile::tempdir()?;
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

    // MediaBox [0, 0, 500, 700], CropBox [40, 60, 440, 660] -> 400 x 600 user units.
    // With UserUnit = 2.0 -> 800 x 1200 pt (rot 0/180) or 1200 x 800 pt (rot 90/270).
    let rotations = [0i64, 90, 180, 270];
    let mut kids = Vec::new();
    for (idx, &rot) in rotations.iter().enumerate() {
        let content_id = doc.add_object(Stream::new(
            Dictionary::new(),
            format!("BT /F1 12 Tf 50 70 Td (Rot {rot} #{idx}) Tj ET\n").into_bytes(),
        ));
        let page_id = doc.add_object(dictionary! {
            "Type" => "Page",
            "Parent" => pages_id,
            "MediaBox" => vec![0.into(), 0.into(), 500.into(), 700.into()],
            "CropBox" => vec![40.into(), 60.into(), 440.into(), 660.into()],
            "Rotate" => rot,
            "UserUnit" => 2.0,
            "Resources" => resources_id,
            "Contents" => content_id,
        });
        kids.push(Object::Reference(page_id));
    }
    doc.objects.insert(
        pages_id,
        Object::Dictionary(dictionary! {
            "Type" => "Pages",
            "Kids" => kids,
            "Count" => 4,
        }),
    );
    let catalog_id = doc.add_object(dictionary! {
        "Type" => "Catalog",
        "Pages" => pages_id,
    });
    doc.trailer.set("Root", catalog_id);

    let editor = LopdfEditor::from_bytes(&to_bytes(&mut doc)?)?;
    let mut res = n_up(
        &editor,
        &[0, 1, 2, 3],
        PagesPerSheet::Four,
        SheetSize::A4,
        SheetOrientation::Portrait,
        PageOrder::LeftToRightTopToBottom,
        0.0,
        0.0,
        false,
    )?;
    assert_eq!(res.editor.page_count(), 1);
    let target = dir.path().join("rot_crop_uu.pdf");
    res.editor.save(&target)?;
    assert_eq!(engine_lopdf::validate(&target)?, 1);

    let saved = Document::load(&target)?;
    let sheet_id = page_ids(&saved)[0];
    let xobjects = saved
        .get_dictionary(sheet_id)?
        .get_deref(b"Resources", &saved)?
        .as_dict()?
        .get_deref(b"XObject", &saved)?
        .as_dict()?;

    let placements = extract_sheet_placements(&saved, sheet_id)?;
    assert_eq!(placements.len(), 4);

    let cell_w = 595.28 * 0.5;
    let cell_h = 841.89 * 0.5;

    for (idx, &rot) in rotations.iter().enumerate() {
        let name = format!("P{idx}");
        let form_id = xobjects.get(name.as_bytes())?.as_reference()?;
        let form = saved.get_object(form_id)?.as_stream()?;
        assert_eq!(form.dict.get(b"Type")?.as_name()?, b"XObject");
        assert_eq!(form.dict.get(b"Subtype")?.as_name()?, b"Form");

        let bbox = read_rect(&saved, &form.dict, b"BBox")?;
        assert_eq!(bbox, [40.0, 60.0, 440.0, 660.0]);

        let matrix = read_matrix(&saved, &form.dict, b"Matrix")?;
        let (disp_w_pt, disp_h_pt, src_bl, src_tr) = match rot {
            0 => (800.0, 1200.0, (40.0, 60.0), (440.0, 660.0)),
            90 => (1200.0, 800.0, (440.0, 60.0), (40.0, 660.0)),
            180 => (800.0, 1200.0, (440.0, 660.0), (40.0, 60.0)),
            270 => (1200.0, 800.0, (40.0, 660.0), (440.0, 60.0)),
            _ => unreachable!(),
        };

        let bl = apply_matrix(matrix, src_bl);
        let tr = apply_matrix(matrix, src_tr);
        assert_approx(bl.0, 0.0, 1e-4);
        assert_approx(bl.1, 0.0, 1e-4);
        assert_approx(tr.0, disp_w_pt, 1e-4);
        assert_approx(tr.1, disp_h_pt, 1e-4);

        // Verify cell scale preserves aspect ratio and centers inside cell.
        let expected_scale = (cell_w / disp_w_pt).min(cell_h / disp_h_pt);
        let cm = placements[idx].1;
        assert_approx(cm[0], expected_scale, 1e-5);
        assert_approx(cm[3], expected_scale, 1e-5);
    }
    Ok(())
}

#[test]
fn booklet_eight_and_ten_pages_left_and_right_binding() -> TestResult {
    let dir = tempfile::tempdir()?;

    // Verify exact mathematical pair tables first.
    assert_eq!(
        booklet_page_pairs(8, BookletBinding::Left),
        vec![
            (Some(7), Some(0)),
            (Some(1), Some(6)),
            (Some(5), Some(2)),
            (Some(3), Some(4)),
        ]
    );
    assert_eq!(
        booklet_page_pairs(8, BookletBinding::Right),
        vec![
            (Some(0), Some(7)),
            (Some(6), Some(1)),
            (Some(2), Some(5)),
            (Some(4), Some(3)),
        ]
    );
    assert_eq!(
        booklet_page_pairs(10, BookletBinding::Left),
        vec![
            (None, Some(0)),
            (Some(1), None),
            (Some(9), Some(2)),
            (Some(3), Some(8)),
            (Some(7), Some(4)),
            (Some(5), Some(6)),
        ]
    );
    assert_eq!(
        booklet_page_pairs(10, BookletBinding::Right),
        vec![
            (Some(0), None),
            (None, Some(1)),
            (Some(2), Some(9)),
            (Some(8), Some(3)),
            (Some(4), Some(7)),
            (Some(6), Some(5)),
        ]
    );

    // End-to-end verification of saved PDFs for 8 and 10 pages, Left and Right binding.
    for (page_count, binding, filename) in [
        (8usize, BookletBinding::Left, "booklet_8_left.pdf"),
        (8usize, BookletBinding::Right, "booklet_8_right.pdf"),
        (10usize, BookletBinding::Left, "booklet_10_left.pdf"),
        (10usize, BookletBinding::Right, "booklet_10_right.pdf"),
        (1usize, BookletBinding::Left, "booklet_1_left.pdf"),
    ] {
        let mut raw = build_numbered_pdf(page_count, 595.28, 841.89);
        let editor = LopdfEditor::from_bytes(&to_bytes(&mut raw)?)?;
        let indices: Vec<usize> = (0..page_count).collect();
        let mut res = booklet(&editor, &indices, SheetSize::A4, binding)?;
        let expected_pairs = booklet_page_pairs(page_count, binding);
        assert_eq!(res.editor.page_count(), expected_pairs.len());

        let path = dir.path().join(filename);
        res.editor.save(&path)?;
        assert_eq!(engine_lopdf::validate(&path)?, expected_pairs.len());

        let saved = Document::load(&path)?;
        let pids = page_ids(&saved);
        for (sheet_idx, &(exp_left, exp_right)) in expected_pairs.iter().enumerate() {
            let pid = pids[sheet_idx];
            let mb = read_rect(&saved, saved.get_dictionary(pid)?, b"MediaBox")?;
            assert_approx(mb[2], 841.89, 1e-2);
            assert_approx(mb[3], 595.28, 1e-2);
            let half_w = mb[2] * 0.5;

            let placements = extract_sheet_placements(&saved, pid)?;
            let mut actual_left: Option<String> = None;
            let mut actual_right: Option<String> = None;
            for (name, cm) in placements {
                let text = form_content_for_name(&saved, pid, &name)?;
                if cm[4] < half_w - 1e-3 {
                    actual_left = Some(text);
                } else {
                    actual_right = Some(text);
                }
            }
            match exp_left {
                Some(idx) => {
                    let marker = format!("(Page {})", idx + 1);
                    assert!(
                        actual_left
                            .as_deref()
                            .is_some_and(|text| text.contains(&marker)),
                        "{filename} sheet {sheet_idx} left expected {marker}, got {actual_left:?}"
                    );
                }
                None => assert!(
                    actual_left.is_none(),
                    "{filename} sheet {sheet_idx} left expected blank"
                ),
            }
            match exp_right {
                Some(idx) => {
                    let marker = format!("(Page {})", idx + 1);
                    assert!(
                        actual_right
                            .as_deref()
                            .is_some_and(|text| text.contains(&marker)),
                        "{filename} sheet {sheet_idx} right expected {marker}, got {actual_right:?}"
                    );
                }
                None => assert!(
                    actual_right.is_none(),
                    "{filename} sheet {sheet_idx} right expected blank"
                ),
            }
        }
    }
    Ok(())
}

#[test]
fn adjust_margins_expand_trim_rotated_user_unit_and_secondary_boxes() -> TestResult {
    let dir = tempfile::tempdir()?;
    let mut doc = Document::with_version("1.7");
    let pages_id = doc.new_object_id();
    let content_bytes = b"0 0 m 100 100 l S\n".to_vec();

    let mut kids = Vec::new();
    for (rot, uu) in [(0i64, 1.0f64), (90, 2.0), (180, 1.0), (270, 1.0)] {
        let cid = doc.add_object(Stream::new(Dictionary::new(), content_bytes.clone()));
        let pid = doc.add_object(dictionary! {
            "Type" => "Page",
            "Parent" => pages_id,
            "MediaBox" => vec![0.into(), 0.into(), 400.into(), 600.into()],
            "TrimBox" => vec![10.into(), 10.into(), 390.into(), 590.into()],
            "ArtBox" => vec![5.into(), 5.into(), 15.into(), 15.into()],
            "Rotate" => rot,
            "UserUnit" => uu,
            "Resources" => Dictionary::new(),
            "Contents" => cid,
        });
        kids.push(Object::Reference(pid));
    }
    doc.objects.insert(
        pages_id,
        Object::Dictionary(dictionary! {
            "Type" => "Pages",
            "Kids" => kids,
            "Count" => 4,
        }),
    );
    let catalog_id = doc.add_object(dictionary! {
        "Type" => "Catalog",
        "Pages" => pages_id,
    });
    doc.trailer.set("Root", catalog_id);

    let mut editor = LopdfEditor::from_bytes(&to_bytes(&mut doc)?)?;

    // Page 0 (rot 0, uu 1): positive margins expand both MediaBox and CropBox.
    adjust_margins(&mut editor, &[0], 20.0, 10.0, 30.0, 40.0)?;
    let p0_id = page_ids(editor.document())[0];
    let p0 = editor.document().get_dictionary(p0_id)?;
    assert_eq!(
        read_rect(editor.document(), p0, b"MediaBox")?,
        [-30.0, -10.0, 440.0, 620.0]
    );
    assert_eq!(
        read_rect(editor.document(), p0, b"CropBox")?,
        [-30.0, -10.0, 440.0, 620.0]
    );
    // Content stream is untouched (content is not moved).
    let p0_cid = p0.get(b"Contents")?.as_reference()?;
    assert_eq!(
        editor.document().get_object(p0_cid)?.as_stream()?.content,
        content_bytes
    );

    // Page 0: negative margins shrink CropBox without shrinking MediaBox.
    adjust_margins(&mut editor, &[0], -50.0, -40.0, -60.0, -70.0)?;
    let p0 = editor.document().get_dictionary(p0_id)?;
    assert_eq!(
        read_rect(editor.document(), p0, b"MediaBox")?,
        [-30.0, -10.0, 440.0, 620.0]
    );
    assert_eq!(
        read_rect(editor.document(), p0, b"CropBox")?,
        [30.0, 30.0, 370.0, 570.0]
    );
    // TrimBox clamped to new CropBox; ArtBox [5,5,15,15] lies entirely outside and is removed.
    assert_eq!(
        read_rect(editor.document(), p0, b"TrimBox")?,
        [30.0, 30.0, 370.0, 570.0]
    );
    assert!(!p0.has(b"ArtBox"));

    // Page 1 (rot 90, uu 2.0): top=+20pt (dt=10 -> pdf_l -= 10), bottom=+40pt (db=20 -> pdf_r += 20),
    // left=-60pt (dl=-30 -> pdf_b += 30), right=-80pt (dr=-40 -> pdf_t -= 40).
    adjust_margins(&mut editor, &[1], 20.0, 40.0, -60.0, -80.0)?;
    let p1_id = page_ids(editor.document())[1];
    let p1 = editor.document().get_dictionary(p1_id)?;
    assert_eq!(
        read_rect(editor.document(), p1, b"CropBox")?,
        [-10.0, 30.0, 420.0, 560.0]
    );
    assert_eq!(
        read_rect(editor.document(), p1, b"MediaBox")?,
        [-10.0, 0.0, 420.0, 600.0]
    );

    // Page 2 (rot 180, uu 1): top=+10 (pdf_b -= 10), bottom=+20 (pdf_t += 20),
    // left=+30 (pdf_r += 30), right=+40 (pdf_l -= 40).
    adjust_margins(&mut editor, &[2], 10.0, 20.0, 30.0, 40.0)?;
    let p2_id = page_ids(editor.document())[2];
    let p2 = editor.document().get_dictionary(p2_id)?;
    assert_eq!(
        read_rect(editor.document(), p2, b"CropBox")?,
        [-40.0, -10.0, 430.0, 620.0]
    );

    // Page 3 (rot 270, uu 1): top=+10 (pdf_r += 10), bottom=+20 (pdf_l -= 20),
    // left=+30 (pdf_t += 30), right=+40 (pdf_b -= 40).
    adjust_margins(&mut editor, &[3], 10.0, 20.0, 30.0, 40.0)?;
    let p3_id = page_ids(editor.document())[3];
    let p3 = editor.document().get_dictionary(p3_id)?;
    assert_eq!(
        read_rect(editor.document(), p3, b"CropBox")?,
        [-20.0, -40.0, 410.0, 630.0]
    );

    let target = dir.path().join("margins.pdf");
    editor.save(&target)?;
    assert_eq!(engine_lopdf::validate(&target)?, 4);
    let _reloaded = Document::load(&target)?;
    Ok(())
}

#[test]
fn margins_preserve_secondary_boxes_until_trimming() -> TestResult {
    let mut doc = build_numbered_pdf(1, 400.0, 600.0);
    let pid = page_ids(&doc)[0];
    let bleed = doc.add_object(Object::Array(vec![
        40.into(),
        60.into(),
        300.into(),
        500.into(),
    ]));
    let page = doc.get_dictionary_mut(pid)?;
    page.set(
        "CropBox",
        vec![20.into(), 20.into(), 380.into(), 580.into()],
    );
    page.set("TrimBox", vec![0.into(), 0.into(), 400.into(), 600.into()]);
    page.set("BleedBox", bleed);
    page.set("ArtBox", vec![10.into(), 10.into(), 50.into(), 100.into()]);
    let mut editor = LopdfEditor::from_bytes(&to_bytes(&mut doc)?)?;
    let before = editor.document().objects.clone();
    let original = editor.document().get_dictionary(pid)?.clone();

    adjust_margins(&mut editor, &[0], 0.0, -0.0, 0.0, 0.0)?;
    assert_eq!(editor.document().objects, before);

    adjust_margins(&mut editor, &[0], 5.0, 5.0, 5.0, 5.0)?;
    let doc = editor.document();
    let page = doc.get_dictionary(pid)?;
    assert_eq!(
        read_rect(doc, page, b"CropBox")?,
        [15.0, 15.0, 385.0, 585.0]
    );
    for key in [b"MediaBox".as_slice(), b"TrimBox", b"BleedBox", b"ArtBox"] {
        assert_eq!(page.get(key)?, original.get(key)?);
    }

    adjust_margins(&mut editor, &[0], -15.0, -15.0, -15.0, -15.0)?;
    let doc = editor.document();
    let page = doc.get_dictionary(pid)?;
    assert_eq!(
        read_rect(doc, page, b"CropBox")?,
        [30.0, 30.0, 370.0, 570.0]
    );
    assert_eq!(
        read_rect(doc, page, b"TrimBox")?,
        [30.0, 30.0, 370.0, 570.0]
    );
    assert_eq!(read_rect(doc, page, b"ArtBox")?, [30.0, 30.0, 50.0, 100.0]);
    assert_eq!(page.get(b"BleedBox")?, original.get(b"BleedBox")?);
    assert_eq!(page.get(b"MediaBox")?, original.get(b"MediaBox")?);
    Ok(())
}

#[test]
fn inherited_resources_and_multi_stream_contents_preserved_and_shared() -> TestResult {
    let dir = tempfile::tempdir()?;
    let mut doc = Document::with_version("1.7");
    let pages_id = doc.new_object_id();

    let font_id = doc.add_object(dictionary! {
        "Type" => "Font",
        "Subtype" => "Type1",
        "BaseFont" => "Courier",
    });
    let nested_xobj_id = doc.add_object(Stream::new(
        dictionary! {
            "Type" => "XObject",
            "Subtype" => "Form",
            "BBox" => vec![0.into(), 0.into(), 20.into(), 20.into()],
            "Resources" => Dictionary::new(),
        },
        b"0 0 20 20 re f\n".to_vec(),
    ));
    let inherited_res_id = doc.add_object(dictionary! {
        "Font" => dictionary! { "F1" => font_id },
        "XObject" => dictionary! { "Im0" => nested_xobj_id },
    });

    let mut kids = Vec::new();
    for idx in 0..2 {
        let mut s1 = Stream::new(
            Dictionary::new(),
            format!("q BT /F1 12 Tf 10 20 Td (PartA {idx}) Tj ET").into_bytes(),
        );
        s1.compress()?;
        let s1_id = doc.add_object(s1);
        let s2_id = doc.add_object(Stream::new(
            Dictionary::new(),
            format!("/Im0 Do Q % PartB {idx}").into_bytes(),
        ));
        // Deliberately omit Resources, MediaBox, CropBox, Rotate on child Page so all are inherited!
        let pid = doc.add_object(dictionary! {
            "Type" => "Page",
            "Parent" => pages_id,
            "Contents" => vec![Object::Reference(s1_id), Object::Reference(s2_id)],
        });
        kids.push(Object::Reference(pid));
    }
    doc.objects.insert(
        pages_id,
        Object::Dictionary(dictionary! {
            "Type" => "Pages",
            "Kids" => kids,
            "Count" => 2,
            "Resources" => inherited_res_id,
            "MediaBox" => vec![0.into(), 0.into(), 400.into(), 600.into()],
            "CropBox" => vec![10.into(), 20.into(), 390.into(), 580.into()],
            "Rotate" => 0,
        }),
    );
    let catalog_id = doc.add_object(dictionary! {
        "Type" => "Catalog",
        "Pages" => pages_id,
    });
    doc.trailer.set("Root", catalog_id);

    let editor = LopdfEditor::from_bytes(&to_bytes(&mut doc)?)?;
    let mut res = n_up(
        &editor,
        &[0, 1],
        PagesPerSheet::Two,
        SheetSize::A4,
        SheetOrientation::Landscape,
        PageOrder::LeftToRightTopToBottom,
        0.0,
        0.0,
        false,
    )?;
    let target = dir.path().join("inherited.pdf");
    res.editor.save(&target)?;
    assert_eq!(engine_lopdf::validate(&target)?, 1);

    let saved = Document::load(&target)?;
    let sheet_id = page_ids(&saved)[0];
    let xobjects = saved
        .get_dictionary(sheet_id)?
        .get_deref(b"Resources", &saved)?
        .as_dict()?
        .get_deref(b"XObject", &saved)?
        .as_dict()?;

    let f0_id = xobjects.get(b"P0")?.as_reference()?;
    let f1_id = xobjects.get(b"P1")?.as_reference()?;
    let f0 = saved.get_object(f0_id)?.as_stream()?;
    let f1 = saved.get_object(f1_id)?.as_stream()?;

    // Both Form XObjects should share the same remapped indirect /Resources object.
    let f0_res_id = f0.dict.get(b"Resources")?.as_reference()?;
    let f1_res_id = f1.dict.get(b"Resources")?.as_reference()?;
    assert_eq!(f0_res_id, f1_res_id);

    let res_dict = saved.get_dictionary(f0_res_id)?;
    let font_ref = res_dict
        .get_deref(b"Font", &saved)?
        .as_dict()?
        .get(b"F1")?
        .as_reference()?;
    assert_eq!(
        saved
            .get_dictionary(font_ref)?
            .get(b"BaseFont")?
            .as_name()?,
        b"Courier"
    );
    assert!(res_dict
        .get_deref(b"XObject", &saved)?
        .as_dict()?
        .has(b"Im0"));

    // Multi-stream contents were concatenated cleanly.
    let f0_body = decode_stream(&saved, f0_id)?;
    assert!(f0_body.contains("(PartA 0)"));
    assert!(f0_body.contains("/Im0 Do Q % PartB 0"));
    Ok(())
}

#[test]
fn annotations_links_widgets_outlines_and_dests_policy() -> TestResult {
    let dir = tempfile::tempdir()?;
    let mut doc = Document::with_version("1.7");
    let pages_id = doc.new_object_id();
    let page0_id = doc.new_object_id();
    let page1_id = doc.new_object_id();

    let highlight_ap_id = doc.add_object(Stream::new(
        dictionary! {
            "Type" => "XObject",
            "Subtype" => "Form",
            "BBox" => vec![100.into(), 200.into(), 300.into(), 220.into()],
            "Resources" => Dictionary::new(),
        },
        b"1 1 0 rg 100 200 200 20 re f\n".to_vec(),
    ));
    let freetext_ap_id = doc.add_object(Stream::new(
        dictionary! {
            "Type" => "XObject",
            "Subtype" => "Form",
            "BBox" => vec![0.into(), 0.into(), 120.into(), 40.into()],
            "Resources" => Dictionary::new(),
        },
        b"0 0 1 rg 0 0 120 40 re f\n".to_vec(),
    ));
    let hidden_ap_id = doc.add_object(Stream::new(
        dictionary! {
            "Type" => "XObject",
            "Subtype" => "Form",
            "BBox" => vec![0.into(), 0.into(), 20.into(), 20.into()],
            "Resources" => Dictionary::new(),
        },
        b"1 0 0 rg 0 0 20 20 re f\n".to_vec(),
    ));

    let link_id = doc.add_object(dictionary! {
        "Type" => "Annot",
        "Subtype" => "Link",
        "Rect" => vec![10.into(), 10.into(), 100.into(), 30.into()],
        "Dest" => vec![Object::Reference(page1_id), Object::Name(b"Fit".to_vec())],
    });
    let widget_id = doc.add_object(dictionary! {
        "Type" => "Annot",
        "Subtype" => "Widget",
        "FT" => "Tx",
        "T" => Object::string_literal("field1"),
        "P" => page0_id,
        "Rect" => vec![10.into(), 50.into(), 150.into(), 70.into()],
        "AP" => dictionary! { "N" => hidden_ap_id },
    });
    let popup_id = doc.add_object(dictionary! {
        "Type" => "Annot",
        "Subtype" => "Popup",
        "Rect" => vec![200.into(), 200.into(), 350.into(), 300.into()],
    });
    let hidden_annot_id = doc.add_object(dictionary! {
        "Type" => "Annot",
        "Subtype" => "Stamp",
        "F" => 2, // Hidden
        "Rect" => vec![20.into(), 20.into(), 40.into(), 40.into()],
        "AP" => dictionary! { "N" => hidden_ap_id },
    });
    let no_ap_text_id = doc.add_object(dictionary! {
        "Type" => "Annot",
        "Subtype" => "Text",
        "Rect" => vec![50.into(), 50.into(), 70.into(), 70.into()],
        "Contents" => Object::string_literal("no appearance"),
    });
    let highlight_id = doc.add_object(dictionary! {
        "Type" => "Annot",
        "Subtype" => "Highlight",
        "Rect" => vec![100.into(), 200.into(), 300.into(), 220.into()],
        "AP" => dictionary! { "N" => highlight_ap_id },
    });
    let freetext_id = doc.add_object(dictionary! {
        "Type" => "Annot",
        "Subtype" => "FreeText",
        "Rect" => vec![40.into(), 400.into(), 160.into(), 440.into()],
        "AS" => "On",
        "AP" => dictionary! {
            "N" => dictionary! { "On" => freetext_ap_id },
        },
    });

    let c0 = doc.add_object(Stream::new(Dictionary::new(), b"0 0 10 10 re f\n".to_vec()));
    let c1 = doc.add_object(Stream::new(Dictionary::new(), b"0 0 20 20 re f\n".to_vec()));
    doc.objects.insert(
        page0_id,
        Object::Dictionary(dictionary! {
            "Type" => "Page",
            "Parent" => pages_id,
            "MediaBox" => vec![0.into(), 0.into(), 400.into(), 600.into()],
            "Resources" => Dictionary::new(),
            "Contents" => c0,
            "Annots" => vec![
                Object::Reference(link_id),
                Object::Reference(widget_id),
                Object::Reference(popup_id),
                Object::Reference(hidden_annot_id),
                Object::Reference(no_ap_text_id),
                Object::Reference(highlight_id),
            ],
        }),
    );
    doc.objects.insert(
        page1_id,
        Object::Dictionary(dictionary! {
            "Type" => "Page",
            "Parent" => pages_id,
            "MediaBox" => vec![0.into(), 0.into(), 400.into(), 600.into()],
            "Resources" => Dictionary::new(),
            "Contents" => c1,
            "Annots" => vec![Object::Reference(freetext_id)],
        }),
    );
    doc.objects.insert(
        pages_id,
        Object::Dictionary(dictionary! {
            "Type" => "Pages",
            "Kids" => vec![Object::Reference(page0_id), Object::Reference(page1_id)],
            "Count" => 2,
        }),
    );

    let outline_item_id = doc.new_object_id();
    let outlines_id = doc.add_object(dictionary! {
        "Type" => "Outlines",
        "First" => outline_item_id,
        "Last" => outline_item_id,
        "Count" => 1,
    });
    doc.objects.insert(
        outline_item_id,
        Object::Dictionary(dictionary! {
            "Title" => Object::string_literal("Chapter 1"),
            "Parent" => outlines_id,
            "Dest" => vec![Object::Reference(page0_id), Object::Name(b"Fit".to_vec())],
        }),
    );
    let dests_tree_id = doc.add_object(dictionary! {
        "Names" => vec![
            Object::string_literal("p1"),
            Object::Array(vec![Object::Reference(page0_id), Object::Name(b"Fit".to_vec())]),
        ],
    });
    let catalog_id = doc.add_object(dictionary! {
        "Type" => "Catalog",
        "Pages" => pages_id,
        "Outlines" => outlines_id,
        "Names" => dictionary! { "Dests" => dests_tree_id },
        "AcroForm" => dictionary! { "Fields" => vec![Object::Reference(widget_id)] },
    });
    doc.trailer.set("Root", catalog_id);

    let editor = LopdfEditor::from_bytes(&to_bytes(&mut doc)?)?;
    let mut res = n_up(
        &editor,
        &[0, 1],
        PagesPerSheet::Two,
        SheetSize::A4,
        SheetOrientation::Landscape,
        PageOrder::LeftToRightTopToBottom,
        0.0,
        0.0,
        false,
    )?;
    // Excluded: Link, Widget, Popup, Hidden, Text-without-AP = 5.
    // Flattened: Highlight, FreeText = 2.
    assert_eq!(res.excluded_annotations, 5);
    assert_eq!(res.flattened_annotations, 2);

    let target = dir.path().join("annots_policy.pdf");
    res.editor.save(&target)?;
    assert_eq!(engine_lopdf::validate(&target)?, 1);

    let saved = Document::load(&target)?;
    let catalog = saved.catalog()?;
    assert!(!catalog.has(b"Outlines"));
    assert!(!catalog.has(b"Names"));
    assert!(!catalog.has(b"Dests"));
    assert!(!catalog.has(b"AcroForm"));

    let sheet_id = page_ids(&saved)[0];
    let sheet_dict = saved.get_dictionary(sheet_id)?;
    assert!(!sheet_dict.has(b"Annots"));

    let xobjects = sheet_dict
        .get_deref(b"Resources", &saved)?
        .as_dict()?
        .get_deref(b"XObject", &saved)?
        .as_dict()?;
    assert!(xobjects.has(b"P0"));
    assert!(xobjects.has(b"P1"));
    assert!(xobjects.has(b"A0"));
    assert!(xobjects.has(b"A1"));
    assert!(!xobjects.has(b"A2"));

    let a0_body = decode_stream(&saved, xobjects.get(b"A0")?.as_reference()?)?;
    let a1_body = decode_stream(&saved, xobjects.get(b"A1")?.as_reference()?)?;
    assert!(a0_body.contains("1 1 0 rg 100 200 200 20 re f"));
    assert!(a1_body.contains("0 0 1 rg 0 0 120 40 re f"));

    let sheet_stream = decode_stream(&saved, sheet_dict.get(b"Contents")?.as_reference()?)?;
    assert!(sheet_stream.contains("/A0 Do"));
    assert!(sheet_stream.contains("/A1 Do"));
    assert!(sheet_stream.contains("re W n"));
    Ok(())
}

#[test]
fn invalid_inputs_and_atomic_immutability_on_failure() -> TestResult {
    // PagesPerSheet validation
    for valid in [2u8, 4, 6, 9, 16] {
        assert_eq!(PagesPerSheet::from_count(valid)?.count(), valid as usize);
    }
    for bad in [0u8, 1, 3, 5, 7, 8, 12, 32, 255] {
        assert!(PagesPerSheet::from_count(bad).is_err());
    }

    // Two pages with different sizes: page 0 is 500x700, page 1 is 200x200.
    let mut doc = Document::with_version("1.7");
    let pages_id = doc.new_object_id();
    let p0 = doc.add_object(dictionary! {
        "Type" => "Page",
        "Parent" => pages_id,
        "MediaBox" => vec![0.into(), 0.into(), 500.into(), 700.into()],
        "Resources" => Dictionary::new(),
    });
    let p1 = doc.add_object(dictionary! {
        "Type" => "Page",
        "Parent" => pages_id,
        "MediaBox" => vec![0.into(), 0.into(), 200.into(), 200.into()],
        "Resources" => Dictionary::new(),
    });
    doc.objects.insert(
        pages_id,
        Object::Dictionary(dictionary! {
            "Type" => "Pages",
            "Kids" => vec![Object::Reference(p0), Object::Reference(p1)],
            "Count" => 2,
        }),
    );
    let catalog_id = doc.add_object(dictionary! {
        "Type" => "Catalog",
        "Pages" => pages_id,
    });
    doc.trailer.set("Root", catalog_id);

    let mut editor = LopdfEditor::from_bytes(&to_bytes(&mut doc)?)?;
    let before_objects = editor.document().objects.clone();
    let before_max_id = editor.document().max_id;

    // n_up error cases
    assert!(matches!(
        n_up(
            &editor,
            &[],
            PagesPerSheet::Two,
            SheetSize::A4,
            SheetOrientation::Auto,
            PageOrder::LeftToRightTopToBottom,
            0.0,
            0.0,
            false,
        ),
        Err(EditError::EmptyDocument)
    ));
    assert!(n_up(
        &editor,
        &[0, 0],
        PagesPerSheet::Two,
        SheetSize::A4,
        SheetOrientation::Auto,
        PageOrder::LeftToRightTopToBottom,
        0.0,
        0.0,
        false,
    )
    .is_err());
    assert!(n_up(
        &editor,
        &[5],
        PagesPerSheet::Two,
        SheetSize::A4,
        SheetOrientation::Auto,
        PageOrder::LeftToRightTopToBottom,
        0.0,
        0.0,
        false,
    )
    .is_err());
    for (margin, gap) in [
        (f64::NAN, 0.0),
        (f64::INFINITY, 0.0),
        (-1.0, 0.0),
        (0.0, f64::NAN),
        (0.0, -5.0),
        (500.0, 0.0),  // 2 * 500 > A4 short side
        (0.0, 1000.0), // gap > A4
    ] {
        assert!(n_up(
            &editor,
            &[0, 1],
            PagesPerSheet::Four,
            SheetSize::A4,
            SheetOrientation::Portrait,
            PageOrder::LeftToRightTopToBottom,
            margin,
            gap,
            false,
        )
        .is_err());
    }

    // booklet error cases
    assert!(matches!(
        booklet(&editor, &[], SheetSize::A4, BookletBinding::Left),
        Err(EditError::EmptyDocument)
    ));
    assert!(booklet(&editor, &[0, 0], SheetSize::A4, BookletBinding::Left).is_err());
    assert!(booklet(&editor, &[2], SheetSize::A4, BookletBinding::Right).is_err());

    // adjust_margins error cases: page 0 would survive -120 each side (500 - 240 = 260),
    // but page 1 collapses (200 - 240 = -40). Must fail atomically leaving page 0 untouched!
    assert!(adjust_margins(&mut editor, &[0, 1], 0.0, 0.0, -120.0, -120.0).is_err());
    assert!(adjust_margins(&mut editor, &[0], f64::NAN, 0.0, 0.0, 0.0).is_err());
    assert!(adjust_margins(&mut editor, &[0], 0.0, f64::INFINITY, 0.0, 0.0).is_err());
    assert!(adjust_margins(&mut editor, &[0], 0.0, 0.0, 20_000.0, 0.0).is_err());
    assert!(adjust_margins(&mut editor, &[0, 0], 10.0, 10.0, 10.0, 10.0).is_err());
    assert!(adjust_margins(&mut editor, &[2], 10.0, 10.0, 10.0, 10.0).is_err());

    assert_eq!(editor.document().objects, before_objects);
    assert_eq!(editor.document().max_id, before_max_id);

    // Output page limit check: MAX_OUTPUT_PAGES + 1 sheets must be rejected.
    let too_many_pages = MAX_OUTPUT_PAGES * 2 + 1; // 20_001 pages -> 10_001 2-up sheets & 10_002 booklet pages
    let big_editor = LopdfEditor::new_blank(100.0, 100.0, too_many_pages)?;
    let big_indices: Vec<usize> = (0..too_many_pages).collect();
    assert!(n_up(
        &big_editor,
        &big_indices,
        PagesPerSheet::Two,
        SheetSize::A4,
        SheetOrientation::Auto,
        PageOrder::LeftToRightTopToBottom,
        0.0,
        0.0,
        false,
    )
    .is_err());
    assert!(booklet(
        &big_editor,
        &big_indices,
        SheetSize::A4,
        BookletBinding::Left
    )
    .is_err());

    Ok(())
}

#[test]
fn nup_annotation_corners_land_in_cell_and_share_appearance() -> TestResult {
    let mut raw = build_numbered_pdf(4, 500.0, 700.0);
    let appearance = raw.add_object(Stream::new(
        dictionary! {
            "Subtype" => "Form",
            "BBox" => vec![10.into(), 20.into(), 50.into(), 80.into()],
            "Matrix" => vec![0.into(), 1.into(), (-1).into(), 0.into(), 90.into(), 7.into()],
            "Resources" => Dictionary::new(),
        },
        b"10 20 40 60 re f".to_vec(),
    ));
    let group =
        raw.add_object(dictionary! { "S" => "Transparency", "I" => true, "CS" => "DeviceRGB" });
    for (idx, pid) in page_ids(&raw).into_iter().enumerate() {
        let x = 60 + 20 * idx as i64;
        let normal = if idx % 2 == 0 {
            Object::Reference(appearance)
        } else {
            dictionary! { "On" => appearance }.into()
        };
        let annot = raw.add_object(dictionary! {
            "Subtype" => "Stamp",
            "Rect" => vec![x.into(), 90.into(), (x + 80).into(), 130.into()],
            "AS" => "On",
            "AP" => dictionary! { "N" => normal },
        });
        let page = raw.get_dictionary_mut(pid)?;
        page.set(
            "CropBox",
            vec![40.into(), 60.into(), 440.into(), 660.into()],
        );
        page.set("Rotate", 90);
        page.set("UserUnit", 2);
        page.set("Group", group);
        page.set("Annots", vec![Object::Reference(annot)]);
    }

    let editor = LopdfEditor::from_bytes(&to_bytes(&mut raw)?)?;
    for (per_sheet, cols, rows) in [(PagesPerSheet::Two, 1, 2), (PagesPerSheet::Four, 2, 2)] {
        let selected: Vec<_> = (0..per_sheet.count()).collect();
        let margin = 20.0;
        let gap = 12.0;
        let result = n_up(
            &editor,
            &selected,
            per_sheet,
            SheetSize::Letter,
            SheetOrientation::Portrait,
            PageOrder::LeftToRightTopToBottom,
            margin,
            gap,
            false,
        )?;
        assert_eq!(result.flattened_annotations, selected.len());
        let doc = result.editor.document();
        let sheet_id = page_ids(doc)[0];
        let xobjects = sheet_xobjects(doc, sheet_id)?;
        let appearance_id = xobjects.get(b"A0")?.as_reference()?;
        let cell_w = (612.0 - 2.0 * margin - (cols - 1) as f64 * gap) / cols as f64;
        let cell_h = (792.0 - 2.0 * margin - (rows - 1) as f64 * gap) / rows as f64;
        let sheet = doc.get_dictionary(sheet_id)?;
        let stream = decode_stream(doc, sheet.get(b"Contents")?.as_reference()?)?;
        let mut stack = Vec::new();
        let mut ctm = [1.0, 0.0, 0.0, 1.0, 0.0, 0.0];
        let mut slot = 0;
        for op in Content::decode(stream.as_bytes())?.operations {
            match op.operator.as_str() {
                "q" => stack.push(ctm),
                "Q" => ctm = stack.pop().ok_or("unbalanced Q")?,
                "cm" => {
                    let mut matrix = [0.0; 6];
                    assert_eq!(op.operands.len(), matrix.len());
                    for (coefficient, operand) in matrix.iter_mut().zip(&op.operands) {
                        *coefficient = operand_f64(operand)?;
                    }
                    ctm = concatenate(ctm, matrix);
                }
                "Do" => {
                    let name = op.operands[0].as_name()?;
                    let form = xobjects.get_deref(name, doc)?.as_stream()?;
                    if name.starts_with(b"P") {
                        let group = form.dict.get_deref(b"Group", doc)?.as_dict()?;
                        assert_eq!(group.get(b"S")?.as_name()?, b"Transparency");
                        assert_eq!(group.get(b"I")?, &Object::Boolean(true));
                        assert_eq!(group.get(b"CS")?.as_name()?, b"DeviceRGB");
                        continue;
                    }
                    assert_eq!(name, format!("A{slot}").as_bytes());
                    assert_eq!(xobjects.get(name)?.as_reference()?, appearance_id);
                    let left = margin + (slot % cols) as f64 * (cell_w + gap);
                    let bottom = margin + (rows - 1 - slot / cols) as f64 * (cell_h + gap);
                    let [l, b, r, t] = read_rect(doc, &form.dict, b"BBox")?;
                    let transform = concatenate(ctm, read_matrix(doc, &form.dict, b"Matrix")?);
                    let scale = (cell_w / 1200.0).min(cell_h / 800.0);
                    let placed_x = left + (cell_w - 1200.0 * scale) / 2.0;
                    let placed_y = bottom + (cell_h - 800.0 * scale) / 2.0;
                    // The appearance matrix rotates the corners into the annotation Rect.
                    let rect_x = 60.0 + 20.0 * slot as f64;
                    for ((x, y), (src_x, src_y)) in
                        [(l, b), (r, b), (l, t), (r, t)].into_iter().zip([
                            (rect_x + 80.0, 90.0),
                            (rect_x + 80.0, 130.0),
                            (rect_x, 90.0),
                            (rect_x, 130.0),
                        ])
                    {
                        let (px, py) = apply_matrix(transform, (x, y));
                        assert!((left..=left + cell_w).contains(&px));
                        assert!((bottom..=bottom + cell_h).contains(&py));
                        // Sheet operands are rounded when serialized to PDF.
                        assert_approx(px, placed_x + 2.0 * (src_y - 60.0) * scale, 1e-3);
                        assert_approx(py, placed_y + 2.0 * (440.0 - src_x) * scale, 1e-3);
                    }
                    slot += 1;
                }
                _ => {}
            }
        }
        assert!(stack.is_empty());
        assert_eq!(slot, selected.len());

        // Keep just one annotation on a source copy and compare total output objects.
        let mut baseline = raw.clone();
        for pid in page_ids(&baseline).into_iter().skip(1) {
            baseline.get_dictionary_mut(pid)?.remove(b"Annots");
        }
        let baseline = LopdfEditor::from_bytes(&to_bytes(&mut baseline)?)?;
        let baseline = n_up(
            &baseline,
            &selected,
            per_sheet,
            SheetSize::Letter,
            SheetOrientation::Portrait,
            PageOrder::LeftToRightTopToBottom,
            margin,
            gap,
            false,
        )?;
        assert_eq!(doc.objects.len(), baseline.editor.document().objects.len());
    }

    // A copied source page and multiple annotations can share one appearance
    // across both sides of a booklet.
    let pids = page_ids(&raw);
    let first_page = raw.get_dictionary(pids[0])?;
    let first_annot = first_page.get(b"Annots")?.as_array()?[0].as_reference()?;
    let mut second_annot = raw.get_dictionary(first_annot)?.clone();
    second_annot.set("Rect", vec![100.into(), 140.into(), 180.into(), 180.into()]);
    let second_annot = raw.add_object(second_annot);
    let first_page = raw.get_dictionary_mut(pids[0])?;
    first_page.set(
        "Annots",
        vec![
            Object::Reference(first_annot),
            Object::Reference(second_annot),
        ],
    );
    let copy = first_page.clone();
    *raw.get_dictionary_mut(pids[1])? = copy;
    let editor = LopdfEditor::from_bytes(&to_bytes(&mut raw)?)?;
    let result = booklet(
        &editor,
        &[0, 1, 2, 3],
        SheetSize::Letter,
        BookletBinding::Left,
    )?;
    assert_eq!(result.flattened_annotations, 6);
    let output = result.editor.document();
    let sheets = page_ids(output);
    let front = sheet_xobjects(output, sheets[0])?;
    let back = sheet_xobjects(output, sheets[1])?;
    for name in [b"A0", b"A1", b"A2"] {
        assert_eq!(front.get(name)?, front.get(b"A0")?);
        assert_eq!(back.get(name)?, front.get(b"A0")?);
    }
    Ok(())
}
