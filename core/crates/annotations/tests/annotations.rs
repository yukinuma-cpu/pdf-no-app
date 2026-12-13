use std::collections::HashSet;
use std::error::Error;
use std::path::Path;
use std::time::{Duration, Instant};

use annotations::{
    add_annotation, delete_annotation, delete_annotation_on_page, list_annotations,
    list_page_annotations, Annotation, AnnotationDocument, AnnotationError, AnnotationKind,
    LineEnding, Point, QuadPoints, Rect, RgbColor, StampPreset, TextIcon, JAPANESE_FONT_NAME,
};
use lopdf::{
    dictionary, Dictionary, Document, EncryptionState, EncryptionVersion, Object, ObjectId,
    Permissions, Stream, StringFormat,
};

type TestResult<T = ()> = Result<T, Box<dyn Error>>;

fn make_blank_pdf(page_count: usize) -> TestResult<Vec<u8>> {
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

    let mut kids = Vec::with_capacity(page_count);
    for idx in 0..page_count {
        let content = doc.add_object(Stream::new(
            Dictionary::new(),
            format!("BT /F1 12 Tf 50 750 Td (Page {}) Tj ET", idx + 1).into_bytes(),
        ));
        let page_id = doc.add_object(dictionary! {
            "Type" => "Page",
            "Parent" => pages_id,
            "MediaBox" => vec![0.into(), 0.into(), 595.into(), 842.into()],
            "Resources" => resources_id,
            "Contents" => content,
        });
        kids.push(Object::Reference(page_id));
    }

    doc.objects.insert(
        pages_id,
        Object::Dictionary(dictionary! {
            "Type" => "Pages",
            "Kids" => kids,
            "Count" => page_count as i64,
        }),
    );
    let catalog_id = doc.add_object(dictionary! {
        "Type" => "Catalog",
        "Pages" => pages_id,
    });
    doc.trailer.set("Root", catalog_id);

    let mut bytes = Vec::new();
    doc.save_to(&mut bytes)?;
    Ok(bytes)
}

#[test]
fn page_geometry_resolves_inherited_boxes_and_rotation() -> TestResult {
    let mut doc = AnnotationDocument::from_bytes(&make_blank_pdf(2)?)?;
    let pdf = doc.document_mut();
    let pages = pdf.get_pages();
    let first = pages[&1];
    let second = pages[&2];
    let parent = pdf.get_dictionary(first)?.get(b"Parent")?.as_reference()?;
    let crop = pdf.add_object(vec![100.into(), 200.into(), 400.into(), 650.into()]);
    let parent = pdf.get_dictionary_mut(parent)?;
    parent.set(
        "MediaBox",
        vec![10.into(), 20.into(), 595.into(), 842.into()],
    );
    parent.set("CropBox", crop);
    parent.set("Rotate", 90);
    pdf.get_dictionary_mut(first)?.remove(b"MediaBox");
    let second_page = pdf.get_dictionary_mut(second)?;
    second_page.set("CropBox", vec![0.into(), 0.into(), 600.into(), 850.into()]);
    second_page.set("Rotate", -90);

    let mut geometries = doc.page_geometries().into_iter();
    let first_geometry = geometries.next().ok_or("missing first page")??;
    assert_eq!(
        first_geometry.crop_box,
        Rect::new(100.0, 200.0, 400.0, 650.0)
    );
    assert_eq!(first_geometry.rotation, 90);
    let second_geometry = geometries.next().ok_or("missing second page")??;
    assert_eq!(second_geometry.crop_box, Rect::new(0.0, 0.0, 595.0, 842.0));
    assert_eq!(second_geometry.rotation, 270);

    let pdf = doc.document_mut();
    let parent = pdf.get_dictionary(first)?.get(b"Parent")?.as_reference()?;
    let parent = pdf.get_dictionary_mut(parent)?;
    parent.remove(b"CropBox");
    parent.remove(b"Rotate");
    let fallback = doc.page_geometries().remove(0)?;
    assert_eq!(fallback.crop_box, Rect::new(10.0, 20.0, 595.0, 842.0));
    assert_eq!(fallback.rotation, 0);
    assert!(geometries.next().is_none());
    Ok(())
}

fn find_annot_dict_by_nm<'a>(doc: &'a Document, nm: &str) -> Option<&'a Dictionary> {
    for obj in doc.objects.values() {
        let Ok(dict) = obj.as_dict() else {
            continue;
        };
        let Ok(Object::String(bytes, _)) = dict.get_deref(b"NM", doc) else {
            continue;
        };
        if annotations::encoding::decode_pdf_text_string(bytes) == nm {
            return Some(dict);
        }
    }
    None
}

fn assert_all_references_valid(doc: &Document) -> TestResult {
    let mut stack: Vec<&Object> = doc
        .trailer
        .iter()
        .map(|(_, v)| v)
        .chain(doc.objects.values())
        .collect();
    while let Some(obj) = stack.pop() {
        match obj {
            Object::Reference(id) => {
                assert!(
                    doc.objects.contains_key(id),
                    "dangling indirect reference found: {id:?}"
                );
            }
            Object::Array(items) => stack.extend(items),
            Object::Dictionary(dict) => stack.extend(dict.iter().map(|(_, v)| v)),
            Object::Stream(stream) => stack.extend(stream.dict.iter().map(|(_, v)| v)),
            _ => {}
        }
    }
    Ok(())
}

fn assert_has_valid_ap_n(doc: &Document, nm: &str) -> TestResult<ObjectId> {
    let annot = find_annot_dict_by_nm(doc, nm).ok_or("annotation dict not found")?;
    let ap = annot.get_deref(b"AP", doc)?.as_dict()?;
    let ap_n_id = ap.get(b"N")?.as_reference()?;
    let stream = doc.get_object(ap_n_id)?.as_stream()?;
    assert_eq!(stream.dict.get(b"Type")?.as_name()?, b"XObject");
    assert_eq!(stream.dict.get(b"Subtype")?.as_name()?, b"Form");
    assert!(stream.dict.has(b"BBox"));
    let content = stream
        .decompressed_content()
        .unwrap_or_else(|_| stream.content.clone());
    assert!(
        !content.is_empty(),
        "/AP /N stream content must not be empty"
    );
    Ok(ap_n_id)
}

#[test]
fn round_trip_all_supported_annotation_kinds() -> TestResult {
    let dir = tempfile::tempdir()?;
    let workspace = dir.path().join("workspace");
    let target = dir.path().join("all_kinds.pdf");

    let base_bytes = make_blank_pdf(2)?;
    let mut doc = AnnotationDocument::from_bytes(&base_bytes)?;
    doc = AnnotationDocument::from_document_in(doc.into_document(), &workspace);

    let hl_rect = Rect::new(50.0, 700.0, 250.0, 720.0);
    let ul_rect = Rect::new(50.0, 660.0, 250.0, 676.0);
    let so_rect = Rect::new(50.0, 620.0, 250.0, 636.0);
    let ink_strokes = vec![
        vec![
            Point::new(60.0, 520.0),
            Point::new(90.0, 560.0),
            Point::new(130.0, 530.0),
        ],
        vec![Point::new(160.0, 540.0)],
    ];
    let ink_rect =
        Annotation::suggested_ink_rect(&ink_strokes, 2.5).ok_or("ink rect calculation failed")?;
    let line_start = Point::new(60.0, 120.0);
    let line_end = Point::new(260.0, 190.0);
    let line_endings = (LineEnding::OpenArrow, LineEnding::ClosedArrow);
    let line_rect = Annotation::suggested_line_rect(line_start, line_end, 2.0, &line_endings);

    let expected = vec![
        Annotation {
            id: "rt-highlight".to_owned(),
            page: 0,
            rect: hl_rect,
            color: Some(RgbColor::YELLOW),
            opacity: 0.55,
            author: Some("山田太郎".to_owned()),
            modified: Some("D:20261209120000+09'00'".to_owned()),
            contents: Some("重要な箇所".to_owned()),
            kind: AnnotationKind::Highlight {
                quad_points: vec![QuadPoints::from_rect(hl_rect)],
            },
        },
        Annotation {
            id: "rt-underline".to_owned(),
            page: 0,
            rect: ul_rect,
            color: Some(RgbColor::GREEN),
            opacity: 0.9,
            author: Some("Alice".to_owned()),
            modified: Some("D:20261209120100Z".to_owned()),
            contents: Some("Underline note".to_owned()),
            kind: AnnotationKind::Underline {
                quad_points: vec![QuadPoints::from_rect(ul_rect)],
                border_width: 2.0,
            },
        },
        Annotation {
            id: "rt-strikeout".to_owned(),
            page: 0,
            rect: so_rect,
            color: Some(RgbColor::RED),
            opacity: 0.85,
            author: Some("Bob".to_owned()),
            modified: Some("D:20261209120200Z".to_owned()),
            contents: None,
            kind: AnnotationKind::StrikeOut {
                quad_points: vec![QuadPoints::from_rect(so_rect)],
                border_width: 3.0,
            },
        },
        Annotation {
            id: "rt-ink".to_owned(),
            page: 0,
            rect: ink_rect,
            color: Some(RgbColor::BLUE),
            opacity: 0.8,
            author: Some("手書き太郎".to_owned()),
            modified: Some("D:20261209120300Z".to_owned()),
            contents: Some("自由手書き".to_owned()),
            kind: AnnotationKind::Ink {
                strokes: ink_strokes,
                border_width: 2.5,
            },
        },
        Annotation {
            id: "rt-text".to_owned(),
            page: 0,
            rect: Rect::new(300.0, 700.0, 324.0, 724.0),
            color: Some(RgbColor::YELLOW),
            opacity: 1.0,
            author: Some("付箋テスト".to_owned()),
            modified: Some("D:20261209120400Z".to_owned()),
            contents: Some("これは日本語の付箋メモです。".to_owned()),
            kind: AnnotationKind::Text {
                icon: TextIcon::Comment,
                open: true,
            },
        },
        Annotation {
            id: "rt-freetext-jp".to_owned(),
            page: 0,
            rect: Rect::new(300.0, 560.0, 520.0, 650.0),
            color: Some(RgbColor::new(1.0, 0.98, 0.9)),
            opacity: 0.95,
            author: Some("佐藤花子".to_owned()),
            modified: Some("D:20261209120500Z".to_owned()),
            contents: Some("日本語テキスト注釈\n2行目のテスト".to_owned()),
            kind: AnnotationKind::FreeText {
                text: "日本語テキスト注釈\n2行目のテスト".to_owned(),
                font_size: 14.0,
                text_color: RgbColor::new(0.1, 0.2, 0.5),
                border_color: Some(RgbColor::new(0.2, 0.2, 0.2)),
                border_width: 1.5,
            },
        },
        Annotation {
            id: "rt-freetext-ascii".to_owned(),
            page: 1,
            rect: Rect::new(60.0, 600.0, 260.0, 660.0),
            color: None,
            opacity: 1.0,
            author: Some("Carol".to_owned()),
            modified: Some("D:20261209120600Z".to_owned()),
            contents: Some("Plain ASCII FreeText".to_owned()),
            kind: AnnotationKind::FreeText {
                text: "Plain ASCII FreeText".to_owned(),
                font_size: 11.0,
                text_color: RgbColor::BLACK,
                border_color: None,
                border_width: 0.0,
            },
        },
        Annotation {
            id: "rt-square".to_owned(),
            page: 1,
            rect: Rect::new(60.0, 420.0, 200.0, 520.0),
            color: Some(RgbColor::RED),
            opacity: 0.7,
            author: Some("図形担当".to_owned()),
            modified: Some("D:20261209120700Z".to_owned()),
            contents: Some("四角形".to_owned()),
            kind: AnnotationKind::Square {
                border_width: 2.0,
                interior_color: Some(RgbColor::new(1.0, 0.9, 0.9)),
            },
        },
        Annotation {
            id: "rt-circle".to_owned(),
            page: 1,
            rect: Rect::new(240.0, 420.0, 380.0, 520.0),
            color: Some(RgbColor::BLUE),
            opacity: 0.65,
            author: Some("図形担当".to_owned()),
            modified: Some("D:20261209120800Z".to_owned()),
            contents: Some("楕円".to_owned()),
            kind: AnnotationKind::Circle {
                border_width: 3.0,
                interior_color: Some(RgbColor::new(0.85, 0.92, 1.0)),
            },
        },
        Annotation {
            id: "rt-line".to_owned(),
            page: 1,
            rect: line_rect,
            color: Some(RgbColor::GREEN),
            opacity: 1.0,
            author: Some("矢印担当".to_owned()),
            modified: Some("D:20261209120900Z".to_owned()),
            contents: Some("矢印ライン".to_owned()),
            kind: AnnotationKind::Line {
                start: line_start,
                end: line_end,
                line_endings,
                border_width: 2.0,
                interior_color: Some(RgbColor::YELLOW),
            },
        },
    ];

    for annot in &expected {
        let assigned_id = doc.add(annot)?;
        assert_eq!(assigned_id, annot.id);
    }

    doc.save(&target)?;

    // Reload via safe working copy path and verify every single annotation matches.
    let reloaded = AnnotationDocument::open_in(&target, &workspace)?;
    let listed = reloaded.list();
    assert_eq!(listed, expected);

    // Verify per-page listing.
    assert_eq!(reloaded.list_page(0)?.len(), 6);
    assert_eq!(reloaded.list_page(1)?.len(), 4);

    let raw = reloaded.document();
    for (id, subtype, color, opacity, width) in [
        (
            "rt-underline",
            b"Underline".as_slice(),
            RgbColor::GREEN,
            0.9,
            2.0,
        ),
        (
            "rt-strikeout",
            b"StrikeOut".as_slice(),
            RgbColor::RED,
            0.85,
            3.0,
        ),
    ] {
        let dict = find_annot_dict_by_nm(raw, id).ok_or("markup annotation missing")?;
        assert_eq!(dict.get(b"Subtype")?.as_name()?, subtype);
        assert_eq!(dict.get_deref(b"QuadPoints", raw)?.as_array()?.len(), 8);
        assert!((dict.get(b"CA")?.as_float()? - opacity).abs() < 1e-4);
        let actual_color = dict.get(b"C")?.as_array()?;
        for (actual, expected) in actual_color.iter().zip([color.r, color.g, color.b]) {
            assert!((actual.as_float()? - expected).abs() < 1e-4);
        }
        let bs = dict.get_deref(b"BS", raw)?.as_dict()?;
        assert!((bs.get(b"W")?.as_float()? - width).abs() < 1e-4);

        let ap_id = assert_has_valid_ap_n(raw, id)?;
        let ap = raw.get_object(ap_id)?.as_stream()?;
        let ap_content = ap.decompressed_content()?;
        let content = String::from_utf8_lossy(&ap_content);
        assert!(
            content.contains(&format!("{width} w")),
            "unexpected AP width: {content}"
        );
        let expected_stroke = format!("{} {} {} RG", color.r, color.g, color.b);
        assert!(
            content.contains(&expected_stroke),
            "unexpected AP color: {content}"
        );
    }

    // Verify /AP /N exists for every annotation and check Highlight Multiply & FreeText CID font.
    let raw = reloaded.document();
    for annot in &expected {
        let ap_id = assert_has_valid_ap_n(raw, &annot.id)?;
        let ap_stream = raw.get_object(ap_id)?.as_stream()?;
        let resources = ap_stream.dict.get_deref(b"Resources", raw)?.as_dict()?;
        let ext_gs_map = resources.get_deref(b"ExtGState", raw)?.as_dict()?;
        let gs = ext_gs_map.get_deref(b"GS0", raw)?.as_dict()?;
        let ca = gs.get(b"ca")?.as_float()?;
        let ca_upper = gs.get(b"CA")?.as_float()?;
        assert!((ca - annot.opacity).abs() < 1e-4);
        assert!((ca_upper - annot.opacity).abs() < 1e-4);

        if matches!(annot.kind, AnnotationKind::Highlight { .. }) {
            assert_eq!(gs.get(b"BM")?.as_name()?, b"Multiply");
        }
    }

    // Verify Japanese FreeText uses unembedded Adobe-Japan1 CID font + /DA + /DS.
    let jp_annot = find_annot_dict_by_nm(raw, "rt-freetext-jp")
        .ok_or("Japanese FreeText annotation missing")?;
    let da = annotations::encoding::decode_pdf_text_string(jp_annot.get(b"DA")?.as_str()?);
    let ds = annotations::encoding::decode_pdf_text_string(jp_annot.get(b"DS")?.as_str()?);
    assert!(da.contains(JAPANESE_FONT_NAME), "unexpected /DA: {da}");
    assert!(da.contains("14 Tf"), "unexpected /DA: {da}");
    assert!(ds.contains(JAPANESE_FONT_NAME), "unexpected /DS: {ds}");
    assert!(ds.contains("14pt"), "unexpected /DS: {ds}");

    let jp_ap_id = jp_annot
        .get_deref(b"AP", raw)?
        .as_dict()?
        .get(b"N")?
        .as_reference()?;
    let jp_ap = raw.get_object(jp_ap_id)?.as_stream()?;
    let jp_fonts = jp_ap
        .dict
        .get_deref(b"Resources", raw)?
        .as_dict()?
        .get_deref(b"Font", raw)?
        .as_dict()?;
    let type0 = jp_fonts
        .get_deref(JAPANESE_FONT_NAME.as_bytes(), raw)?
        .as_dict()?;
    assert_eq!(type0.get(b"Subtype")?.as_name()?, b"Type0");
    assert_eq!(type0.get(b"Encoding")?.as_name()?, b"UniJIS-UTF16-H");
    let descendants = type0.get_deref(b"DescendantFonts", raw)?.as_array()?;
    let cid = raw.dereference(&descendants[0])?.1.as_dict()?;
    assert_eq!(cid.get(b"Subtype")?.as_name()?, b"CIDFontType0");
    let csi = cid.get_deref(b"CIDSystemInfo", raw)?.as_dict()?;
    assert_eq!(csi.get(b"Registry")?.as_str()?, b"Adobe");
    assert_eq!(csi.get(b"Ordering")?.as_str()?, b"Japan1");
    let descriptor = cid.get_deref(b"FontDescriptor", raw)?.as_dict()?;
    assert!(!descriptor.has(b"FontFile"));
    assert!(!descriptor.has(b"FontFile2"));
    assert!(!descriptor.has(b"FontFile3"));

    assert_all_references_valid(raw)?;
    Ok(())
}

#[test]
fn update_by_nm_updates_properties_and_moves_page() -> TestResult {
    let dir = tempfile::tempdir()?;
    let workspace = dir.path().join("workspace");
    let target = dir.path().join("updated.pdf");

    let mut doc = AnnotationDocument::from_bytes(&make_blank_pdf(2)?)?;
    doc = AnnotationDocument::from_document_in(doc.into_document(), &workspace);

    // Auto-generated /NM when id is empty.
    let id = doc.add(&Annotation {
        id: String::new(),
        page: 0,
        rect: Rect::new(10.0, 10.0, 110.0, 60.0),
        color: Some(RgbColor::RED),
        opacity: 1.0,
        author: Some("Author1".to_owned()),
        modified: Some("D:20261209100000Z".to_owned()),
        contents: Some("Before".to_owned()),
        kind: AnnotationKind::Square {
            border_width: 1.0,
            interior_color: None,
        },
    })?;
    assert!(!id.is_empty());

    let updated = Annotation {
        id: id.clone(),
        page: 1,
        rect: Rect::new(50.0, 100.0, 200.0, 220.0),
        color: Some(RgbColor::BLUE),
        opacity: 0.5,
        author: Some("更新者".to_owned()),
        modified: Some("D:20261209110000Z".to_owned()),
        contents: Some("After".to_owned()),
        kind: AnnotationKind::Circle {
            border_width: 3.0,
            interior_color: Some(RgbColor::YELLOW),
        },
    };
    doc.update(&updated)?;
    doc.save(&target)?;

    let reloaded = AnnotationDocument::open_in(&target, &workspace)?;
    assert!(reloaded.list_page(0)?.is_empty());
    let page1 = reloaded.list_page(1)?;
    assert_eq!(page1, vec![updated]);
    assert_has_valid_ap_n(reloaded.document(), &id)?;
    assert_all_references_valid(reloaded.document())?;

    // Updating non-existent ID fails cleanly.
    let mut doc_mut = reloaded;
    let missing = Annotation {
        id: "does-not-exist".to_owned(),
        page: 0,
        rect: Rect::new(0.0, 0.0, 10.0, 10.0),
        color: None,
        opacity: 1.0,
        author: None,
        modified: None,
        contents: None,
        kind: AnnotationKind::Text {
            icon: TextIcon::Note,
            open: false,
        },
    };
    assert!(matches!(
        doc_mut.update(&missing),
        Err(AnnotationError::NotFound(_))
    ));
    Ok(())
}

#[test]
fn adding_annotations_preserves_existing_annots_forms_outlines_and_links() -> TestResult {
    let dir = tempfile::tempdir()?;
    let workspace = dir.path().join("workspace");
    let target = dir.path().join("preserved.pdf");

    let mut raw = Document::load_mem(&make_blank_pdf(2)?)?;
    let pages: Vec<ObjectId> = raw.get_pages().values().copied().collect();
    let p0 = pages[0];
    let p1 = pages[1];

    // Existing Link annotation on page 0 jumping to page 1.
    let link_id = raw.add_object(dictionary! {
        "Type" => "Annot",
        "Subtype" => "Link",
        "Rect" => vec![20.into(), 20.into(), 120.into(), 40.into()],
        "NM" => Object::String(b"existing-link".to_vec(), StringFormat::Literal),
        "Dest" => vec![Object::Reference(p1), Object::Name(b"Fit".to_vec())],
    });

    // Existing standard Approved stamp on page 0.
    let stamp_id = raw.add_object(dictionary! {
        "Type" => "Annot",
        "Subtype" => "Stamp",
        "Name" => "Approved",
        "Rect" => vec![200.into(), 200.into(), 320.into(), 260.into()],
        "NM" => Object::String(b"existing-stamp".to_vec(), StringFormat::Literal),
        "Contents" => Object::String(b"Pre-existing stamp".to_vec(), StringFormat::Literal),
    });

    // Existing AcroForm Widget on page 0.
    let widget_id = raw.add_object(dictionary! {
        "Type" => "Annot",
        "Subtype" => "Widget",
        "FT" => "Tx",
        "T" => Object::String(b"CustomerName".to_vec(), StringFormat::Literal),
        "V" => Object::String(b"Initial Value".to_vec(), StringFormat::Literal),
        "Rect" => vec![50.into(), 300.into(), 250.into(), 325.into()],
        "P" => p0,
        "NM" => Object::String(b"existing-widget".to_vec(), StringFormat::Literal),
    });

    raw.get_dictionary_mut(p0)?.set(
        "Annots",
        vec![
            Object::Reference(link_id),
            Object::Reference(stamp_id),
            Object::Reference(widget_id),
        ],
    );

    // Existing Outlines (bookmark pointing to page 1).
    let outline_root = raw.new_object_id();
    let outline_item = raw.add_object(dictionary! {
        "Title" => Object::String(b"Chapter 2".to_vec(), StringFormat::Literal),
        "Parent" => outline_root,
        "Dest" => vec![Object::Reference(p1), Object::Name(b"Fit".to_vec())],
    });
    raw.objects.insert(
        outline_root,
        Object::Dictionary(dictionary! {
            "Type" => "Outlines",
            "First" => outline_item,
            "Last" => outline_item,
            "Count" => 1,
        }),
    );

    let acro_form = raw.add_object(dictionary! {
        "Fields" => vec![Object::Reference(widget_id)],
    });

    let catalog = raw.catalog_mut()?;
    catalog.set("Outlines", outline_root);
    catalog.set("AcroForm", acro_form);

    let mut initial_bytes = Vec::new();
    raw.save_to(&mut initial_bytes)?;

    let mut doc = AnnotationDocument::from_bytes(&initial_bytes)?;
    doc = AnnotationDocument::from_document_in(doc.into_document(), &workspace);

    // Unsupported existing annotations must be listed with subtype name and rect.
    let before = doc.list();
    assert_eq!(before.len(), 3);
    assert_eq!(
        before[0].kind,
        AnnotationKind::Unsupported {
            subtype: "Link".to_owned()
        }
    );
    assert_eq!(before[0].rect, Rect::new(20.0, 20.0, 120.0, 40.0));
    assert_eq!(
        before[1].kind,
        AnnotationKind::Stamp {
            preset: StampPreset::Approved,
        }
    );
    assert_eq!(before[1].rect, Rect::new(200.0, 200.0, 320.0, 260.0));
    assert_eq!(
        before[2].kind,
        AnnotationKind::Unsupported {
            subtype: "Widget".to_owned()
        }
    );

    // Add a new Highlight annotation and save safely.
    let new_hl = Annotation {
        id: "added-hl".to_owned(),
        page: 0,
        rect: Rect::new(50.0, 740.0, 180.0, 760.0),
        color: Some(RgbColor::YELLOW),
        opacity: 0.5,
        author: Some("Reviewer".to_owned()),
        modified: Some("D:20261209130000Z".to_owned()),
        contents: None,
        kind: AnnotationKind::Highlight {
            quad_points: vec![QuadPoints::from_rect(Rect::new(50.0, 740.0, 180.0, 760.0))],
        },
    };
    doc.add(&new_hl)?;
    doc.save(&target)?;

    // Reload and verify all pre-existing annotations and structures are unchanged.
    let reloaded = AnnotationDocument::open_in(&target, &workspace)?;
    let after = reloaded.list();
    assert_eq!(after.len(), 4);
    assert_eq!(&after[0..3], before.as_slice());
    assert_eq!(after[3], new_hl);

    // Verify Outlines, AcroForm, and Link destination survived verbatim.
    let saved = reloaded.document();
    let saved_catalog = saved.catalog()?;
    let saved_outlines = saved_catalog.get_deref(b"Outlines", saved)?.as_dict()?;
    assert_eq!(saved_outlines.get(b"Count")?.as_i64()?, 1);
    let saved_form = saved_catalog.get_deref(b"AcroForm", saved)?.as_dict()?;
    let fields = saved_form.get_deref(b"Fields", saved)?.as_array()?;
    assert_eq!(fields.len(), 1);
    let field_dict = saved.dereference(&fields[0])?.1.as_dict()?;
    assert_eq!(field_dict.get(b"V")?.as_str()?, b"Initial Value");

    let saved_link = find_annot_dict_by_nm(saved, "existing-link").ok_or("link lost")?;
    assert!(saved_link.has(b"Dest"));
    let saved_stamp = find_annot_dict_by_nm(saved, "existing-stamp").ok_or("stamp lost")?;
    assert_eq!(saved_stamp.get(b"Name")?.as_name()?, b"Approved");

    assert_all_references_valid(saved)?;
    Ok(())
}

#[test]
fn delete_cleans_annots_popup_and_irt_without_dangling_references() -> TestResult {
    let dir = tempfile::tempdir()?;
    let workspace = dir.path().join("workspace");
    let target = dir.path().join("after_delete.pdf");

    let mut raw = Document::load_mem(&make_blank_pdf(2)?)?;
    let page_id = *raw.get_pages().values().nth(1).ok_or("missing page")?;

    // Add primary annotation via our API.
    let primary_id_nm = add_annotation(
        &mut raw,
        &Annotation {
            id: "primary-note".to_owned(),
            page: 1,
            rect: Rect::new(100.0, 500.0, 124.0, 524.0),
            color: Some(RgbColor::YELLOW),
            opacity: 1.0,
            author: Some("Alice".to_owned()),
            modified: None,
            contents: Some("Parent note".to_owned()),
            kind: AnnotationKind::Text {
                icon: TextIcon::Note,
                open: false,
            },
        },
    )?;

    // Add reply annotation via our API.
    let reply_id_nm = add_annotation(
        &mut raw,
        &Annotation {
            id: "reply-note".to_owned(),
            page: 1,
            rect: Rect::new(100.0, 460.0, 124.0, 484.0),
            color: Some(RgbColor::GREEN),
            opacity: 1.0,
            author: Some("Bob".to_owned()),
            modified: None,
            contents: Some("Reply to parent".to_owned()),
            kind: AnnotationKind::Text {
                icon: TextIcon::Comment,
                open: false,
            },
        },
    )?;

    // Locate object IDs for primary and reply annotations.
    let page_annots = raw
        .get_dictionary(page_id)?
        .get_deref(b"Annots", &raw)?
        .as_array()?
        .clone();
    let primary_oid = page_annots[0].as_reference()?;
    let reply_oid = page_annots[1].as_reference()?;

    // Attach a /Popup to primary AND link reply via /IRT -> primary (with /RT /R).
    let popup_oid = raw.add_object(dictionary! {
        "Type" => "Annot",
        "Subtype" => "Popup",
        "Rect" => vec![140.into(), 450.into(), 320.into(), 540.into()],
        "Parent" => primary_oid,
        "Open" => false,
    });
    // Also attach a second reverse-only Popup (points to primary via /Parent without primary /Popup).
    let reverse_popup_oid = raw.add_object(dictionary! {
        "Type" => "Annot",
        "Subtype" => "Popup",
        "Rect" => vec![140.into(), 350.into(), 320.into(), 440.into()],
        "Parent" => primary_oid,
        "Open" => false,
    });

    raw.get_dictionary_mut(primary_oid)?.set("Popup", popup_oid);
    raw.get_dictionary_mut(reply_oid)?.set("IRT", primary_oid);
    raw.get_dictionary_mut(reply_oid)?.set("RT", "R");

    if let Object::Array(annots) = raw.get_dictionary_mut(page_id)?.get_mut(b"Annots")? {
        annots.push(Object::Reference(popup_oid));
        annots.push(Object::Reference(reverse_popup_oid));
    }

    let mut doc = AnnotationDocument::from_document_in(raw, &workspace);
    let original = doc.list_page(1)?;
    assert_eq!(original.len(), 4);

    // Delete primary annotation.
    doc.delete(&primary_id_nm)?;
    assert_all_references_valid(doc.document())?;
    assert!(doc.undo()?);
    assert_eq!(doc.list_page(1)?, original);
    assert!(doc.list_page(0)?.is_empty());
    assert_all_references_valid(doc.document())?;
    let restored = doc.document();
    assert_eq!(
        restored
            .get_dictionary(primary_oid)?
            .get(b"Popup")?
            .as_reference()?,
        popup_oid
    );
    assert_eq!(
        restored
            .get_dictionary(reply_oid)?
            .get(b"IRT")?
            .as_reference()?,
        primary_oid
    );
    assert_eq!(
        restored.get_dictionary(reply_oid)?.get(b"RT")?.as_name()?,
        b"R"
    );
    assert!(doc.redo()?);
    doc.save(&target)?;

    let reloaded = AnnotationDocument::open_in(&target, &workspace)?;
    let remaining = reloaded.list();
    assert_eq!(remaining.len(), 1);
    assert_eq!(remaining[0].id, reply_id_nm);

    // Verify no /Popup or /IRT or /RT dangling refs remain anywhere.
    let saved_raw = reloaded.document();
    assert_all_references_valid(saved_raw)?;
    let reply_dict = find_annot_dict_by_nm(saved_raw, &reply_id_nm).ok_or("reply missing")?;
    assert!(!reply_dict.has(b"IRT"), "/IRT must be cleared on reply");
    assert!(!reply_dict.has(b"RT"), "/RT must be cleared with /IRT");

    // Ensure neither popup object remains.
    for obj in saved_raw.objects.values() {
        if let Ok(dict) = obj.as_dict() {
            assert_ne!(
                dict.get(b"Subtype").and_then(Object::as_name).ok(),
                Some(b"Popup".as_slice()),
                "orphaned /Popup should have been removed"
            );
        }
    }

    // Deleting the last remaining annotation removes /Annots cleanly.
    let mut doc_final = reloaded;
    doc_final.delete(&reply_id_nm)?;
    doc_final.save(&target)?;
    let empty_reloaded = AnnotationDocument::open_in(&target, &workspace)?;
    assert!(empty_reloaded.list().is_empty());
    let final_page_id = *empty_reloaded
        .document()
        .get_pages()
        .values()
        .nth(1)
        .ok_or("missing page")?;
    assert!(!empty_reloaded
        .document()
        .get_dictionary(final_page_id)?
        .has(b"Annots"));
    assert_all_references_valid(empty_reloaded.document())?;

    Ok(())
}

#[test]
fn broken_annots_never_panic_on_list_add_or_delete() -> TestResult {
    // Case 1: /Annots is a non-array (Integer, Dictionary, Name).
    for broken_value in [
        Object::Integer(42),
        Object::Dictionary(dictionary! { "Foo" => "Bar" }),
        Object::Name(b"NotAnArray".to_vec()),
        Object::Null,
    ] {
        let mut doc = Document::load_mem(&make_blank_pdf(1)?)?;
        let page_id = *doc.get_pages().values().next().ok_or("missing page")?;
        doc.get_dictionary_mut(page_id)?.set("Annots", broken_value);

        assert!(list_annotations(&doc).is_empty());
        assert!(list_page_annotations(&doc, 0)?.is_empty());
        assert!(matches!(
            delete_annotation(&mut doc, "missing"),
            Err(AnnotationError::NotFound(_))
        ));
        // Adding to a page with broken non-array /Annots returns InvalidPdf without overwriting.
        let err = add_annotation(
            &mut doc,
            &Annotation {
                id: "recovered".to_owned(),
                page: 0,
                rect: Rect::new(10.0, 10.0, 50.0, 50.0),
                color: Some(RgbColor::RED),
                opacity: 1.0,
                author: None,
                modified: None,
                contents: None,
                kind: AnnotationKind::Square {
                    border_width: 1.0,
                    interior_color: None,
                },
            },
        );
        assert!(matches!(err, Err(AnnotationError::InvalidPdf(_))));
        assert!(list_annotations(&doc).is_empty());
    }

    // Case 2: /Annots itself is a circular indirect reference (a -> b -> a).
    {
        let mut doc = Document::load_mem(&make_blank_pdf(1)?)?;
        let page_id = *doc.get_pages().values().next().ok_or("missing page")?;
        let cyc_a = doc.new_object_id();
        let cyc_b = doc.new_object_id();
        doc.objects.insert(cyc_a, Object::Reference(cyc_b));
        doc.objects.insert(cyc_b, Object::Reference(cyc_a));
        doc.get_dictionary_mut(page_id)?
            .set("Annots", Object::Reference(cyc_a));

        assert!(list_annotations(&doc).is_empty());
        let err = add_annotation(
            &mut doc,
            &Annotation {
                id: "cyc-fail".to_owned(),
                page: 0,
                rect: Rect::new(10.0, 10.0, 50.0, 50.0),
                color: Some(RgbColor::RED),
                opacity: 1.0,
                author: None,
                modified: None,
                contents: None,
                kind: AnnotationKind::Square {
                    border_width: 1.0,
                    interior_color: None,
                },
            },
        );
        assert!(matches!(err, Err(AnnotationError::InvalidPdf(_))));
    }

    // Case 3: /Annots array mixes circular ref, self-ref, missing ref, primitives, and a valid annot.
    {
        let mut doc = Document::load_mem(&make_blank_pdf(1)?)?;
        let page_id = *doc.get_pages().values().next().ok_or("missing page")?;
        let self_ref = doc.new_object_id();
        doc.objects.insert(self_ref, Object::Reference(self_ref));

        let cyc1 = doc.new_object_id();
        let cyc2 = doc.new_object_id();
        doc.objects.insert(cyc1, Object::Reference(cyc2));
        doc.objects.insert(cyc2, Object::Reference(cyc1));

        let missing_ref: ObjectId = (99_999, 0);
        let valid_annot = doc.add_object(dictionary! {
            "Type" => "Annot",
            "Subtype" => "Text",
            "Rect" => vec![10.into(), 20.into(), 34.into(), 44.into()],
            "NM" => Object::String(b"surviving".to_vec(), StringFormat::Literal),
            "Contents" => Object::String(b"Still readable".to_vec(), StringFormat::Literal),
        });

        doc.get_dictionary_mut(page_id)?.set(
            "Annots",
            vec![
                Object::Reference(self_ref),
                Object::Reference(cyc1),
                Object::Reference(missing_ref),
                Object::Integer(123),
                Object::Null,
                Object::Reference(valid_annot),
                // Duplicate reference to same annotation should not duplicate output.
                Object::Reference(valid_annot),
            ],
        );

        let annots = list_annotations(&doc);
        assert_eq!(annots.len(), 1);
        assert_eq!(annots[0].id, "surviving");
        assert_eq!(annots[0].contents.as_deref(), Some("Still readable"));

        delete_annotation(&mut doc, "surviving")?;
        assert!(list_annotations(&doc).is_empty());
    }

    Ok(())
}

fn huge_ink_fixture(workspace: &Path) -> TestResult<(AnnotationDocument, Annotation)> {
    let mut doc = AnnotationDocument::from_bytes(&make_blank_pdf(1)?)?;
    doc = AnnotationDocument::from_document_in(doc.into_document(), workspace);

    // 10 strokes x 1,000 points = 10,000 points on a single page.
    let mut strokes = Vec::with_capacity(10);
    for s in 0..10 {
        let mut pts = Vec::with_capacity(1_000);
        let y_base = 80.0 + (s as f32) * 70.0;
        for i in 0..1_000 {
            let x = 30.0 + (i as f32) * 0.53;
            let y = y_base + ((i as f32) * 0.08).sin() * 20.0;
            pts.push(Point::new(x, y));
        }
        strokes.push(pts);
    }
    let total_points: usize = strokes.iter().map(Vec::len).sum();
    assert_eq!(total_points, 10_000);

    let ink_rect =
        Annotation::suggested_ink_rect(&strokes, 1.5).ok_or("failed to compute ink rect")?;
    let ink = Annotation {
        id: "huge-ink-10k".to_owned(),
        page: 0,
        rect: ink_rect,
        color: Some(RgbColor::BLUE),
        opacity: 0.9,
        author: Some("PerfTest".to_owned()),
        modified: Some("D:20261209140000Z".to_owned()),
        contents: None,
        kind: AnnotationKind::Ink {
            strokes,
            border_width: 1.5,
        },
    };

    Ok((doc, ink))
}

#[test]
fn huge_ink_10000_points_round_trips() -> TestResult {
    let dir = tempfile::tempdir()?;
    let workspace = dir.path().join("workspace");
    let target = dir.path().join("huge_ink.pdf");
    let (mut doc, ink) = huge_ink_fixture(&workspace)?;
    doc.add(&ink)?;
    doc.save(&target)?;

    // Verify all 10,000 points survive round-trip cleanly.
    let reloaded = AnnotationDocument::open_in(&target, &workspace)?;
    let list = reloaded.list();
    assert_eq!(list.len(), 1);
    match &list[0].kind {
        AnnotationKind::Ink { strokes, .. } => {
            let count: usize = strokes.iter().map(Vec::len).sum();
            assert_eq!(count, 10_000);
        }
        other => return Err(format!("expected Ink, got {other:?}").into()),
    }
    assert_has_valid_ap_n(reloaded.document(), "huge-ink-10k")?;
    Ok(())
}

#[test]
#[ignore = "perf: run with --ignored in the perf job"]
fn huge_ink_10000_points_saves_within_one_second() -> TestResult {
    let mut samples = [Duration::ZERO; 5];
    for sample in &mut samples {
        let dir = tempfile::tempdir()?;
        let workspace = dir.path().join("workspace");
        let target = dir.path().join("huge_ink.pdf");
        let (mut doc, ink) = huge_ink_fixture(&workspace)?;
        let start = Instant::now();
        doc.add(&ink)?;
        doc.save(&target)?;
        *sample = start.elapsed();
    }
    samples.sort_unstable();
    let median = samples[2];
    let limit = Duration::from_secs(if cfg!(debug_assertions) { 3 } else { 1 });
    eprintln!(
        "saving 10,000-point Ink: median {median:?}, min {:?}, max {:?}",
        samples[0], samples[4]
    );
    assert!(median < limit, "median {median:?} must be below {limit:?}");
    Ok(())
}

#[test]
fn rejects_encrypted_and_digitally_signed_pdfs_and_invalid_inputs() -> TestResult {
    // Encrypted PDF
    let mut enc_doc = Document::load_mem(&make_blank_pdf(1)?)?;
    enc_doc.trailer.set(
        "ID",
        vec![
            Object::String(b"0123456789abcdef".to_vec(), StringFormat::Literal),
            Object::String(b"0123456789abcdef".to_vec(), StringFormat::Literal),
        ],
    );
    let state = EncryptionState::try_from(EncryptionVersion::V2 {
        document: &enc_doc,
        owner_password: "owner",
        user_password: "user",
        key_length: 128,
        permissions: Permissions::all(),
    })?;
    enc_doc.encrypt(&state)?;
    let mut enc_bytes = Vec::new();
    enc_doc.save_to(&mut enc_bytes)?;
    assert!(matches!(
        AnnotationDocument::from_bytes(&enc_bytes),
        Err(AnnotationError::Encrypted)
    ));

    // Digitally signed PDF (/Type /Sig + /ByteRange)
    let mut signed_doc = Document::load_mem(&make_blank_pdf(1)?)?;
    let sig_id = signed_doc.add_object(dictionary! {
        "Type" => "Sig",
        "Filter" => "Adobe.PPKLite",
        "ByteRange" => vec![0.into(), 10.into(), 20.into(), 30.into()],
    });
    let page_id = *signed_doc
        .get_pages()
        .values()
        .next()
        .ok_or("missing page")?;
    let widget_id = signed_doc.add_object(dictionary! {
        "Type" => "Annot",
        "Subtype" => "Widget",
        "FT" => "Sig",
        "V" => sig_id,
        "Rect" => vec![0.into(), 0.into(), 100.into(), 30.into()],
        "P" => page_id,
    });
    signed_doc
        .get_dictionary_mut(page_id)?
        .set("Annots", vec![Object::Reference(widget_id)]);
    let mut signed_bytes = Vec::new();
    signed_doc.save_to(&mut signed_bytes)?;
    assert!(matches!(
        AnnotationDocument::from_bytes(&signed_bytes),
        Err(AnnotationError::DigitallySigned)
    ));

    // Input validation checks
    let mut doc = AnnotationDocument::from_bytes(&make_blank_pdf(1)?)?;
    // Duplicate /NM
    let sample = Annotation {
        id: "dup-id".to_owned(),
        page: 0,
        rect: Rect::new(10.0, 10.0, 40.0, 40.0),
        color: Some(RgbColor::RED),
        opacity: 1.0,
        author: None,
        modified: None,
        contents: None,
        kind: AnnotationKind::Text {
            icon: TextIcon::Note,
            open: false,
        },
    };
    doc.add(&sample)?;
    assert!(matches!(
        doc.add(&sample),
        Err(AnnotationError::DuplicateId(_))
    ));

    // Out-of-range page
    let mut oob = sample.clone();
    oob.id = "oob".to_owned();
    oob.page = 5;
    assert!(matches!(
        doc.add(&oob),
        Err(AnnotationError::PageOutOfRange { .. })
    ));

    // Invalid opacity
    let mut bad_opacity = sample.clone();
    bad_opacity.id = "bad-op".to_owned();
    bad_opacity.opacity = 1.5;
    assert!(matches!(
        doc.add(&bad_opacity),
        Err(AnnotationError::InvalidProperty(_))
    ));

    // Unsupported kind cannot be added
    let mut unsupported = sample;
    unsupported.id = "unsup".to_owned();
    unsupported.kind = AnnotationKind::Unsupported {
        subtype: "Stamp".to_owned(),
    };
    assert!(matches!(
        doc.add(&unsupported),
        Err(AnnotationError::UnsupportedKind(_))
    ));

    Ok(())
}

#[test]
fn indirect_annots_array_and_inline_annot_crud() -> TestResult {
    let dir = tempfile::tempdir()?;
    let workspace = dir.path().join("workspace");
    let target = dir.path().join("indirect_annots.pdf");

    let mut raw = Document::load_mem(&make_blank_pdf(1)?)?;
    let page_id = *raw.get_pages().values().next().ok_or("missing page")?;

    // Store an inline annotation dictionary inside an indirect /Annots array object.
    let inline_dict = Object::Dictionary(dictionary! {
        "Type" => "Annot",
        "Subtype" => "Text",
        "Rect" => vec![10.into(), 20.into(), 34.into(), 44.into()],
        "NM" => Object::String(b"inline-note".to_vec(), StringFormat::Literal),
        "Contents" => Object::String(b"Inline original".to_vec(), StringFormat::Literal),
    });
    let annots_array_id = raw.add_object(Object::Array(vec![inline_dict]));
    raw.get_dictionary_mut(page_id)?
        .set("Annots", Object::Reference(annots_array_id));

    let mut doc = AnnotationDocument::from_document_in(raw, &workspace);
    assert_eq!(doc.list().len(), 1);
    assert_eq!(doc.list()[0].id, "inline-note");

    // Add a second annotation into the indirect /Annots array.
    let second_id = doc.add(&Annotation {
        id: "second-note".to_owned(),
        page: 0,
        rect: Rect::new(50.0, 50.0, 74.0, 74.0),
        color: Some(RgbColor::BLUE),
        opacity: 1.0,
        author: None,
        modified: None,
        contents: Some("Second".to_owned()),
        kind: AnnotationKind::Text {
            icon: TextIcon::Help,
            open: false,
        },
    })?;
    assert_eq!(second_id, "second-note");

    // Update the inline annotation (promotes it to an indirect object cleanly).
    doc.update(&Annotation {
        id: "inline-note".to_owned(),
        page: 0,
        rect: Rect::new(15.0, 25.0, 39.0, 49.0),
        color: Some(RgbColor::GREEN),
        opacity: 0.8,
        author: Some("Updater".to_owned()),
        modified: None,
        contents: Some("Updated inline".to_owned()),
        kind: AnnotationKind::Text {
            icon: TextIcon::Key,
            open: true,
        },
    })?;

    doc.save(&target)?;
    let mut reloaded = AnnotationDocument::open_in(&target, &workspace)?;
    assert_eq!(reloaded.list().len(), 2);
    assert_eq!(
        reloaded.list()[0].contents.as_deref(),
        Some("Updated inline")
    );

    // Delete both annotations and verify /Annots is cleaned up.
    reloaded.delete("inline-note")?;
    reloaded.delete("second-note")?;
    reloaded.save(&target)?;
    let empty = AnnotationDocument::open_in(&target, &workspace)?;
    assert!(empty.list().is_empty());
    assert_all_references_valid(empty.document())?;
    Ok(())
}

#[test]
fn line_endings_all_styles_and_encoding_edge_cases() -> TestResult {
    let dir = tempfile::tempdir()?;
    let workspace = dir.path().join("workspace");
    let target = dir.path().join("line_endings.pdf");

    let mut doc = AnnotationDocument::from_bytes(&make_blank_pdf(1)?)?;
    doc = AnnotationDocument::from_document_in(doc.into_document(), &workspace);

    let pairs = [
        (LineEnding::None, LineEnding::OpenArrow),
        (LineEnding::ClosedArrow, LineEnding::ROpenArrow),
        (LineEnding::RClosedArrow, LineEnding::Square),
        (LineEnding::Circle, LineEnding::Diamond),
        (LineEnding::Butt, LineEnding::Slash),
    ];

    for (idx, endings) in pairs.into_iter().enumerate() {
        let y = 100.0 + (idx as f32) * 80.0;
        let start = Point::new(60.0, y);
        let end = Point::new(260.0, y + 25.0);
        doc.add(&Annotation {
            id: format!("line-{idx}"),
            page: 0,
            rect: Annotation::suggested_line_rect(start, end, 2.0, &endings),
            color: Some(RgbColor::BLUE),
            opacity: 0.9,
            author: Some("矢印テスト€—".to_owned()),
            modified: None,
            contents: Some(format!("Line {idx}: 日本語と絵文字😀")),
            kind: AnnotationKind::Line {
                start,
                end,
                line_endings: endings,
                border_width: 2.0,
                interior_color: Some(RgbColor::YELLOW),
            },
        })?;
    }

    doc.save(&target)?;
    let reloaded = AnnotationDocument::open_in(&target, &workspace)?;
    let items = reloaded.list();
    assert_eq!(items.len(), 5);
    assert_eq!(items[0].author.as_deref(), Some("矢印テスト€—"));
    assert_eq!(
        items[0].contents.as_deref(),
        Some("Line 0: 日本語と絵文字😀")
    );
    for idx in 0..5 {
        assert_has_valid_ap_n(reloaded.document(), &format!("line-{idx}"))?;
    }

    // Encoding edge cases: PDFDocEncoding Euro, UTF-8 BOM, malformed UTF-16BE.
    assert_eq!(
        annotations::encoding::decode_pdf_text_string(&[0xA0, 0x84]),
        "€—"
    );
    assert_eq!(
        annotations::encoding::decode_pdf_text_string(
            b"\xEF\xBB\xBF\xE6\x97\xA5\xE6\x9C\xAC\xE8\xAA\x9E"
        ),
        "日本語"
    );
    // Odd trailing byte / lone surrogate in UTF-16BE must not panic.
    let malformed = annotations::encoding::decode_pdf_text_string(&[0xFE, 0xFF, 0xD8, 0x00, 0x30]);
    assert_eq!(malformed, "\u{FFFD}");

    Ok(())
}

#[test]
fn interoperates_with_engine_lopdf_editor_safe_save() -> TestResult {
    use engine_lopdf::LopdfEditor;
    use pdfapp_core::editor::PdfEditor as _;

    let dir = tempfile::tempdir()?;
    let workspace = dir.path().join("workspace");
    let target = dir.path().join("interop.pdf");

    // 1. Create a blank PDF using engine_lopdf::LopdfEditor.
    let mut editor = LopdfEditor::new_blank_in(595.0, 842.0, 2, &workspace)?;
    editor.save(&target)?;

    // 2. Add an annotation via AnnotationDocument and save safely.
    let mut annot_doc = AnnotationDocument::open_in(&target, &workspace)?;
    let id = annot_doc.add(&Annotation {
        id: "interop-note".to_owned(),
        page: 0,
        rect: Rect::new(40.0, 700.0, 200.0, 760.0),
        color: Some(RgbColor::YELLOW),
        opacity: 1.0,
        author: Some("編集者".to_owned()),
        modified: Some("D:20261209150000Z".to_owned()),
        contents: Some("エンジン連携確認".to_owned()),
        kind: AnnotationKind::FreeText {
            text: "エンジン連携確認".to_owned(),
            font_size: 12.0,
            text_color: RgbColor::BLACK,
            border_color: None,
            border_width: 0.0,
        },
    })?;
    annot_doc.save(&target)?;

    // 3. Reopen with LopdfEditor, rotate page 0, and save safely again.
    let mut editor2 = LopdfEditor::open_in(&target, &workspace)?;
    editor2.rotate_pages(&[0], 90)?;
    editor2.save(&target)?;

    // 4. Verify the annotation survived LopdfEditor's save intact.
    let reloaded = AnnotationDocument::open_in(&target, &workspace)?;
    let items = reloaded.list();
    assert_eq!(items.len(), 1);
    assert_eq!(items[0].id, id);
    assert_eq!(items[0].contents.as_deref(), Some("エンジン連携確認"));
    Ok(())
}

#[test]
fn p05_sample_pdf_generation_and_validation() -> TestResult {
    let dir = tempfile::tempdir()?;
    let workspace = dir.path().join("workspace");
    let out_path = match std::env::var_os("P05_SAMPLE_OUT") {
        Some(path) => std::path::PathBuf::from(path),
        None => dir.path().join("p05_annotations_sample.pdf"),
    };

    let mut doc = AnnotationDocument::from_bytes(&make_blank_pdf(1)?)?;
    doc = AnnotationDocument::from_document_in(doc.into_document(), &workspace);

    let items = vec![
        Annotation {
            id: "sample-hl".to_owned(),
            page: 0,
            rect: Rect::new(50.0, 740.0, 220.0, 758.0),
            color: Some(RgbColor::YELLOW),
            opacity: 0.6,
            author: Some("P05テスト".to_owned()),
            modified: Some("D:20261209120000Z".to_owned()),
            contents: Some("蛍光ペン".to_owned()),
            kind: AnnotationKind::Highlight {
                quad_points: vec![QuadPoints::from_rect(Rect::new(50.0, 740.0, 220.0, 758.0))],
            },
        },
        Annotation {
            id: "sample-ft".to_owned(),
            page: 0,
            rect: Rect::new(50.0, 620.0, 300.0, 700.0),
            color: Some(RgbColor::new(1.0, 0.98, 0.88)),
            opacity: 1.0,
            author: Some("P05テスト".to_owned()),
            modified: Some("D:20261209120000Z".to_owned()),
            contents: Some("日本語フリーテキスト表示確認".to_owned()),
            kind: AnnotationKind::FreeText {
                text: "日本語フリーテキスト表示確認".to_owned(),
                font_size: 13.0,
                text_color: RgbColor::BLACK,
                border_color: Some(RgbColor::BLUE),
                border_width: 1.0,
            },
        },
    ];

    for item in &items {
        doc.add(item)?;
    }
    doc.save(&out_path)?;

    let validated_pages = engine_lopdf::validate(&out_path)?;
    assert_eq!(validated_pages, 1);

    let reloaded = AnnotationDocument::open_in(&out_path, &workspace)?;
    let nms: HashSet<String> = reloaded.list().into_iter().map(|a| a.id).collect();
    assert!(nms.contains("sample-hl"));
    assert!(nms.contains("sample-ft"));
    Ok(())
}

#[test]
fn save_conflict_detection_prevents_overwriting_external_changes() -> TestResult {
    let dir = tempfile::tempdir()?;
    let workspace = dir.path().join("workspace");
    let target = dir.path().join("shared.pdf");
    std::fs::write(&target, &make_blank_pdf(1)?)?;

    let mut session_a = AnnotationDocument::open_in(&target, &workspace)?;
    let mut session_b = AnnotationDocument::open_in(&target, &workspace)?;

    session_a.add(&Annotation {
        id: "from-a".to_owned(),
        page: 0,
        rect: Rect::new(20.0, 20.0, 80.0, 80.0),
        color: Some(RgbColor::RED),
        opacity: 1.0,
        author: None,
        modified: None,
        contents: Some("Session A".to_owned()),
        kind: AnnotationKind::Square {
            border_width: 1.0,
            interior_color: None,
        },
    })?;
    session_a.save(&target)?;

    session_b.add(&Annotation {
        id: "from-b".to_owned(),
        page: 0,
        rect: Rect::new(100.0, 100.0, 160.0, 160.0),
        color: Some(RgbColor::BLUE),
        opacity: 1.0,
        author: None,
        modified: None,
        contents: Some("Session B".to_owned()),
        kind: AnnotationKind::Square {
            border_width: 1.0,
            interior_color: None,
        },
    })?;
    assert!(matches!(
        session_b.save(&target),
        Err(AnnotationError::Conflict)
    ));

    // Disk file must still contain Session A's annotation, not Session B's.
    let on_disk = AnnotationDocument::open_in(&target, &workspace)?;
    let ids: Vec<String> = on_disk.list().into_iter().map(|a| a.id).collect();
    assert_eq!(ids, vec!["from-a"]);

    // Session A can continue saving sequentially because its source hash updated.
    session_a.add(&Annotation {
        id: "from-a-2".to_owned(),
        page: 0,
        rect: Rect::new(200.0, 200.0, 260.0, 260.0),
        color: Some(RgbColor::GREEN),
        opacity: 1.0,
        author: None,
        modified: None,
        contents: None,
        kind: AnnotationKind::Square {
            border_width: 1.0,
            interior_color: None,
        },
    })?;
    session_a.save(&target)?;
    let after_second = AnnotationDocument::open_in(&target, &workspace)?;
    assert_eq!(after_second.list().len(), 2);
    Ok(())
}

#[test]
fn rejects_omitted_type_signatures_doctimestamp_perms_and_guards_all_save_paths() -> TestResult {
    let dir = tempfile::tempdir()?;
    let workspace = dir.path().join("workspace");
    let target = dir.path().join("should_not_exist.pdf");

    // 1. Signature omitting /Type /Sig (only /ByteRange + /Filter + /Contents)
    {
        let mut raw = Document::load_mem(&make_blank_pdf(1)?)?;
        let sig_id = raw.add_object(dictionary! {
            "Filter" => "Adobe.PPKLite",
            "ByteRange" => vec![0.into(), 10.into(), 20.into(), 30.into()],
            "Contents" => Object::String(vec![0x30, 0x82], StringFormat::Hexadecimal),
        });
        let page_id = *raw.get_pages().values().next().ok_or("missing page")?;
        let widget_id = raw.add_object(dictionary! {
            "Type" => "Annot",
            "Subtype" => "Widget",
            "FT" => "Sig",
            "V" => sig_id,
            "Rect" => vec![0.into(), 0.into(), 100.into(), 30.into()],
            "P" => page_id,
        });
        raw.get_dictionary_mut(page_id)?
            .set("Annots", vec![Object::Reference(widget_id)]);

        let mut bytes = Vec::new();
        raw.save_to(&mut bytes)?;
        assert!(matches!(
            AnnotationDocument::from_bytes(&bytes),
            Err(AnnotationError::DigitallySigned)
        ));

        // Even when wrapped via from_document_in, both save and save_to_bytes reject it.
        let mut wrapped = AnnotationDocument::from_document_in(raw, &workspace);
        assert!(matches!(
            wrapped.save(&target),
            Err(AnnotationError::DigitallySigned)
        ));
        assert!(matches!(
            wrapped.save_to_bytes(),
            Err(AnnotationError::DigitallySigned)
        ));
        assert!(!target.exists());
    }

    // 2. DocTimeStamp (/Type /DocTimeStamp + /SubFilter /ETSI.RFC3161)
    {
        let mut raw = Document::load_mem(&make_blank_pdf(1)?)?;
        let _ts_id = raw.add_object(dictionary! {
            "Type" => "DocTimeStamp",
            "SubFilter" => "ETSI.RFC3161",
            "ByteRange" => vec![0.into(), 10.into(), 20.into(), 30.into()],
        });
        let mut bytes = Vec::new();
        raw.save_to(&mut bytes)?;
        assert!(matches!(
            AnnotationDocument::from_bytes(&bytes),
            Err(AnnotationError::DigitallySigned)
        ));
    }

    // 3. Catalog /Perms (/DocMDP without /Type)
    {
        let mut raw = Document::load_mem(&make_blank_pdf(1)?)?;
        let mdp_id = raw.add_object(dictionary! {
            "Filter" => "Adobe.PPKLite",
        });
        let perms_id = raw.add_object(dictionary! {
            "DocMDP" => mdp_id,
        });
        raw.catalog_mut()?.set("Perms", perms_id);
        let mut bytes = Vec::new();
        raw.save_to(&mut bytes)?;
        assert!(matches!(
            AnnotationDocument::from_bytes(&bytes),
            Err(AnnotationError::DigitallySigned)
        ));
    }

    Ok(())
}

#[test]
fn ambiguous_nm_across_pages_requires_page_scoped_update_and_delete() -> TestResult {
    let mut raw = Document::load_mem(&make_blank_pdf(2)?)?;
    let pages: Vec<ObjectId> = raw.get_pages().values().copied().collect();
    for (idx, &page_id) in pages.iter().enumerate() {
        let annot_id = raw.add_object(dictionary! {
            "Type" => "Annot",
            "Subtype" => "Text",
            "Rect" => vec![10.into(), 20.into(), 34.into(), 44.into()],
            "NM" => Object::String(b"shared-nm".to_vec(), StringFormat::Literal),
            "Contents" => Object::String(format!("Page {idx}").into_bytes(), StringFormat::Literal),
        });
        raw.get_dictionary_mut(page_id)?
            .set("Annots", vec![Object::Reference(annot_id)]);
    }

    let mut doc = AnnotationDocument::from_document(raw);
    let updated_p1 = Annotation {
        id: "shared-nm".to_owned(),
        page: 1,
        rect: Rect::new(50.0, 50.0, 74.0, 74.0),
        color: Some(RgbColor::BLUE),
        opacity: 1.0,
        author: None,
        modified: None,
        contents: Some("Updated page 1".to_owned()),
        kind: AnnotationKind::Text {
            icon: TextIcon::Key,
            open: false,
        },
    };

    // Unscoped update/delete must fail as ambiguous.
    assert!(matches!(
        doc.update(&updated_p1),
        Err(AnnotationError::AmbiguousId(_))
    ));
    assert!(matches!(
        doc.delete("shared-nm"),
        Err(AnnotationError::AmbiguousId(_))
    ));

    // Page-scoped update and delete target the exact page.
    doc.update_on_page(1, &updated_p1)?;
    assert_eq!(doc.list_page(0)?[0].contents.as_deref(), Some("Page 0"));
    assert_eq!(
        doc.list_page(1)?[0].contents.as_deref(),
        Some("Updated page 1")
    );

    doc.delete_on_page(0, "shared-nm")?;
    assert!(doc.list_page(0)?.is_empty());
    assert_eq!(doc.list_page(1)?.len(), 1);
    Ok(())
}

#[test]
fn rejects_widget_and_unsupported_update_delete_and_preserves_flags() -> TestResult {
    let mut raw = Document::load_mem(&make_blank_pdf(1)?)?;
    let page_id = *raw.get_pages().values().next().ok_or("missing page")?;

    let widget_id = raw.add_object(dictionary! {
        "Type" => "Annot",
        "Subtype" => "Widget",
        "FT" => "Tx",
        "V" => Object::String(b"KeepMe".to_vec(), StringFormat::Literal),
        "Rect" => vec![50.into(), 300.into(), 200.into(), 325.into()],
        "NM" => Object::String(b"form-widget".to_vec(), StringFormat::Literal),
    });
    let square_id = raw.add_object(dictionary! {
        "Type" => "Annot",
        "Subtype" => "Square",
        "Rect" => vec![50.into(), 400.into(), 150.into(), 500.into()],
        "F" => 134, // Print (4) | Hidden (2) | Locked (128)
        "Subj" => Object::String(b"CustomSubject".to_vec(), StringFormat::Literal),
        "NM" => Object::String(b"flagged-square".to_vec(), StringFormat::Literal),
    });
    raw.get_dictionary_mut(page_id)?.set(
        "Annots",
        vec![Object::Reference(widget_id), Object::Reference(square_id)],
    );
    let acro_form = raw.add_object(dictionary! {
        "Fields" => vec![Object::Reference(widget_id)],
    });
    raw.catalog_mut()?.set("AcroForm", acro_form);

    let mut doc = AnnotationDocument::from_document(raw);

    // Deleting or updating a Widget must be rejected.
    assert!(matches!(
        doc.delete("form-widget"),
        Err(AnnotationError::UnsupportedKind(_))
    ));
    assert!(matches!(
        doc.update(&Annotation {
            id: "form-widget".to_owned(),
            page: 0,
            rect: Rect::new(50.0, 300.0, 200.0, 325.0),
            color: Some(RgbColor::RED),
            opacity: 1.0,
            author: None,
            modified: None,
            contents: None,
            kind: AnnotationKind::Square {
                border_width: 1.0,
                interior_color: None,
            },
        }),
        Err(AnnotationError::UnsupportedKind(_))
    ));

    // Updating Square preserves /F (134) and unmanaged /Subj.
    doc.update(&Annotation {
        id: "flagged-square".to_owned(),
        page: 0,
        rect: Rect::new(60.0, 410.0, 160.0, 510.0),
        color: Some(RgbColor::BLUE),
        opacity: 0.8,
        author: None,
        modified: None,
        contents: Some("Updated".to_owned()),
        kind: AnnotationKind::Square {
            border_width: 2.0,
            interior_color: None,
        },
    })?;

    let updated_dict =
        find_annot_dict_by_nm(doc.document(), "flagged-square").ok_or("square missing")?;
    assert_eq!(updated_dict.get(b"F")?.as_i64()?, 134);
    assert_eq!(updated_dict.get(b"Subj")?.as_str()?, b"CustomSubject");
    assert_all_references_valid(doc.document())?;
    Ok(())
}

#[test]
fn shared_indirect_annots_ref_chains_and_popup_validation() -> TestResult {
    let mut raw = Document::load_mem(&make_blank_pdf(2)?)?;
    let pages: Vec<ObjectId> = raw.get_pages().values().copied().collect();

    // Shared indirect /Annots array referenced by both page 0 and page 1,
    // containing a reference chain (wrapper_ref -> annot_id).
    let annot_id = raw.add_object(dictionary! {
        "Type" => "Annot",
        "Subtype" => "Text",
        "Rect" => vec![10.into(), 10.into(), 34.into(), 34.into()],
        "NM" => Object::String(b"chained-note".to_vec(), StringFormat::Literal),
    });
    let wrapper_ref = raw.add_object(Object::Reference(annot_id));
    let shared_annots = raw.add_object(Object::Array(vec![Object::Reference(wrapper_ref)]));
    raw.get_dictionary_mut(pages[0])?
        .set("Annots", Object::Reference(shared_annots));
    raw.get_dictionary_mut(pages[1])?
        .set("Annots", Object::Reference(shared_annots));

    // Add a malformed /Popup on annot_id pointing to an unrelated Popup whose /Parent is different.
    let other_annot = raw.add_object(dictionary! {
        "Type" => "Annot",
        "Subtype" => "Text",
        "Rect" => vec![50.into(), 50.into(), 74.into(), 74.into()],
        "NM" => Object::String(b"other-note".to_vec(), StringFormat::Literal),
    });
    let foreign_popup = raw.add_object(dictionary! {
        "Type" => "Annot",
        "Subtype" => "Popup",
        "Rect" => vec![80.into(), 80.into(), 180.into(), 140.into()],
        "Parent" => other_annot,
    });
    raw.get_dictionary_mut(annot_id)?
        .set("Popup", foreign_popup);

    // Delete on page 0 only: page 0 copies /Annots and removes wrapper_ref,
    // while page 1's shared_annots and foreign_popup remain intact!
    delete_annotation_on_page(&mut raw, 0, "chained-note")?;
    assert!(list_page_annotations(&raw, 0)?.is_empty());
    assert_eq!(list_page_annotations(&raw, 1)?.len(), 1);
    assert!(raw.objects.contains_key(&foreign_popup));
    assert_all_references_valid(&raw)?;
    Ok(())
}

#[test]
fn rect_bbox_alignment_oriented_quads_cropbox_and_encoding_extremes() -> TestResult {
    // 1. Degenerate rect and non-finite coords must be rejected.
    let mut doc = AnnotationDocument::from_bytes(&make_blank_pdf(1)?)?;
    let degenerate = Annotation {
        id: "degen".to_owned(),
        page: 0,
        rect: Rect::new(10.0, 10.0, 10.0, 50.0),
        color: Some(RgbColor::RED),
        opacity: 1.0,
        author: None,
        modified: None,
        contents: None,
        kind: AnnotationKind::Square {
            border_width: 1.0,
            interior_color: None,
        },
    };
    assert!(matches!(
        doc.add(&degenerate),
        Err(AnnotationError::InvalidGeometry(_))
    ));

    // 2. Sub-1pt rect must match /BBox dimensions 1:1.
    doc.add(&Annotation {
        id: "sub-1pt".to_owned(),
        page: 0,
        rect: Rect::new(10.0, 20.0, 10.5, 20.5),
        color: Some(RgbColor::RED),
        opacity: 1.0,
        author: None,
        modified: None,
        contents: None,
        kind: AnnotationKind::Square {
            border_width: 0.2,
            interior_color: None,
        },
    })?;
    let sub_dict = find_annot_dict_by_nm(doc.document(), "sub-1pt").ok_or("sub-1pt missing")?;
    let sub_ap_id = sub_dict
        .get_deref(b"AP", doc.document())?
        .as_dict()?
        .get(b"N")?
        .as_reference()?;
    let sub_bbox = doc
        .document()
        .get_object(sub_ap_id)?
        .as_stream()?
        .dict
        .get(b"BBox")?
        .as_array()?;
    assert!((sub_bbox[2].as_float()? - 0.5).abs() < 1e-4);
    assert!((sub_bbox[3].as_float()? - 0.5).abs() < 1e-4);

    // 3. Vertical / 90-degree rotated Underline QuadPoints draws along the vertical edge.
    let vert_quad = QuadPoints::new([
        Point::new(100.0, 500.0), // TL
        Point::new(100.0, 300.0), // TR (vertical downward)
        Point::new(116.0, 500.0), // BL
        Point::new(116.0, 300.0), // BR
    ]);
    doc.add(&Annotation {
        id: "vert-ul".to_owned(),
        page: 0,
        rect: vert_quad.bounding_rect(),
        color: Some(RgbColor::GREEN),
        opacity: 1.0,
        author: None,
        modified: None,
        contents: None,
        kind: AnnotationKind::Underline {
            quad_points: vec![vert_quad],
            border_width: 1.5,
        },
    })?;
    let ul_ap_id = assert_has_valid_ap_n(doc.document(), "vert-ul")?;
    let ul_stream = doc.document().get_object(ul_ap_id)?.as_stream()?;
    let ul_content = String::from_utf8_lossy(
        &ul_stream
            .decompressed_content()
            .unwrap_or_else(|_| ul_stream.content.clone()),
    )
    .into_owned();
    // Vertical line: y spans ~200pt (from 200 to 0 in local space), x stays near ~15pt.
    assert!(
        ul_content.contains(" 200 m ") || ul_content.contains(" 0 l S"),
        "expected vertical underline coordinates in stream: {ul_content}"
    );

    // 4. ISO 32000-1 CCW QuadPoints [BL, BR, TR, TL] reads back as canonical Z-order [TL, TR, BL, BR].
    let mut raw_ccw = Document::load_mem(&make_blank_pdf(1)?)?;
    let p0 = *raw_ccw.get_pages().values().next().ok_or("missing page")?;
    let ccw_annot = raw_ccw.add_object(dictionary! {
        "Type" => "Annot",
        "Subtype" => "Highlight",
        "Rect" => vec![50.into(), 700.into(), 200.into(), 720.into()],
        "QuadPoints" => vec![
            50.into(), 700.into(),  // BL
            200.into(), 700.into(), // BR
            200.into(), 720.into(), // TR
            50.into(), 720.into(),  // TL
        ],
        "NM" => Object::String(b"ccw-hl".to_vec(), StringFormat::Literal),
    });
    raw_ccw
        .get_dictionary_mut(p0)?
        .set("Annots", vec![Object::Reference(ccw_annot)]);
    let listed_ccw = list_annotations(&raw_ccw);
    assert_eq!(listed_ccw.len(), 1);
    assert_eq!(
        listed_ccw[0].kind,
        AnnotationKind::Highlight {
            quad_points: vec![QuadPoints::from_rect(Rect::new(50.0, 700.0, 200.0, 720.0))],
        }
    );

    // 5. Shifted CropBox (negative origin) round-trips cleanly.
    let mut raw_crop = Document::load_mem(&make_blank_pdf(1)?)?;
    let cp0 = *raw_crop.get_pages().values().next().ok_or("missing page")?;
    raw_crop.get_dictionary_mut(cp0)?.set(
        "CropBox",
        vec![(-100).into(), (-50).into(), 495.into(), 792.into()],
    );
    let mut crop_doc = AnnotationDocument::from_document(raw_crop);
    crop_doc.add(&Annotation {
        id: "crop-sq".to_owned(),
        page: 0,
        rect: Rect::new(-80.0, -30.0, 40.0, 60.0),
        color: Some(RgbColor::BLUE),
        opacity: 1.0,
        author: None,
        modified: None,
        contents: None,
        kind: AnnotationKind::Square {
            border_width: 2.0,
            interior_color: None,
        },
    })?;
    let crop_bytes = crop_doc.save_to_bytes()?;
    let reloaded_crop = AnnotationDocument::from_bytes(&crop_bytes)?;
    assert_eq!(
        reloaded_crop.list()[0].rect,
        Rect::new(-80.0, -30.0, 40.0, 60.0)
    );

    // 6. encoding::push_f32 extreme finite / non-finite values never produce "inf" or "NaN".
    for val in [
        f32::MAX,
        f32::MIN,
        f32::INFINITY,
        f32::NEG_INFINITY,
        f32::NAN,
    ] {
        let formatted = annotations::encoding::format_f32(val);
        assert!(!formatted.contains("inf"), "got inf for {val}: {formatted}");
        assert!(!formatted.contains("NaN"), "got NaN for {val}: {formatted}");
    }

    Ok(())
}

fn freetext_annotation(text: &str) -> Annotation {
    Annotation {
        id: "embedded-freetext".to_owned(),
        author: None,
        modified: None,
        contents: Some(text.to_owned()),
        page: 0,
        rect: Rect::new(20.0, 20.0, 220.0, 120.0),
        color: None,
        opacity: 1.0,
        kind: AnnotationKind::FreeText {
            text: text.to_owned(),
            font_size: 12.0,
            text_color: RgbColor::BLACK,
            border_color: Some(RgbColor::BLACK),
            border_width: 1.0,
        },
    }
}

fn noto_sans_jp() -> TestResult<std::sync::Arc<[u8]>> {
    let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../../app/rust/assets/fonts/NotoSansJP-Regular.otf");
    Ok(std::fs::read(path)?.into())
}

fn appearance_text<'a>(doc: &'a Document, id: &str) -> TestResult<(&'a Dictionary, Vec<Vec<u8>>)> {
    let stream = doc
        .get_object(assert_has_valid_ap_n(doc, id)?)?
        .as_stream()?;
    let fonts = stream
        .dict
        .get_deref(b"Resources", doc)?
        .as_dict()?
        .get(b"Font")?
        .as_dict()?;
    assert_eq!(fonts.len(), 1);
    let (resource_name, font_ref) = fonts.iter().next().ok_or("missing /Font resource")?;
    let font = doc.dereference(font_ref)?.1.as_dict()?;
    let content = lopdf::content::Content::decode(&stream.get_plain_content()?)?;
    let mut lines = Vec::new();
    for op in content.operations {
        if op.operator == "Tf" {
            assert_eq!(op.operands[0].as_name()?, resource_name);
        }
        if op.operator == "Tj" {
            lines.push(op.operands[0].as_str()?.to_vec());
        }
    }
    Ok((font, lines))
}

#[test]
fn shapes_and_stamps_round_trip_and_edit_on_rotated_crop_box() -> TestResult {
    let mut doc = AnnotationDocument::from_bytes(&make_blank_pdf(1)?)?;
    let pdf = doc.document_mut();
    let page = pdf.get_dictionary_mut(pdf.get_pages()[&1])?;
    page.set(
        "CropBox",
        vec![100.into(), 200.into(), 450.into(), 700.into()],
    );
    page.set("Rotate", 90);
    doc.set_text_font(noto_sans_jp()?);

    let start = Point::new(125.0, 225.0);
    let end = Point::new(180.0, 250.0);
    let kinds = [
        AnnotationKind::Square {
            border_width: 3.0,
            interior_color: Some(RgbColor::BLUE),
        },
        AnnotationKind::Circle {
            border_width: 2.0,
            interior_color: None,
        },
        AnnotationKind::Line {
            start,
            end,
            line_endings: (LineEnding::OpenArrow, LineEnding::ClosedArrow),
            border_width: 2.0,
            interior_color: None,
        },
    ]
    .into_iter()
    .chain(StampPreset::ALL.map(|preset| AnnotationKind::Stamp { preset }));

    let mut expected = Vec::new();
    for kind in kinds {
        let mut annotation = Annotation {
            id: String::new(),
            page: 0,
            rect: Rect::new(110.0, 210.0, 200.0, 260.0),
            color: Some(RgbColor::RED),
            opacity: 0.625,
            author: Some("著者".to_owned()),
            modified: None,
            contents: Some("コメント".to_owned()),
            kind,
        };
        annotation.id = doc.add(&annotation)?;
        assert!(!annotation.id.is_empty());
        expected.push(annotation);
    }
    let mut doc = AnnotationDocument::from_bytes(&doc.save_to_bytes()?)?;
    assert_eq!(doc.list(), expected);
    let geometry = doc
        .page_geometries()
        .into_iter()
        .next()
        .ok_or("missing page")??;
    assert_eq!(geometry.rotation, 90);
    assert_eq!(geometry.crop_box, Rect::new(100.0, 200.0, 450.0, 700.0));
    for original in expected {
        let raw = doc.document();
        let dictionary = find_annot_dict_by_nm(raw, &original.id).ok_or("missing annotation")?;
        let ap = raw
            .get_object(assert_has_valid_ap_n(raw, &original.id)?)?
            .as_stream()?;
        let bbox = ap.dict.get(b"BBox")?.as_array()?;
        assert_eq!(
            bbox.iter()
                .map(Object::as_float)
                .collect::<Result<Vec<_>, _>>()?,
            vec![0.0, 0.0, 90.0, 50.0]
        );
        if let AnnotationKind::Stamp { preset } = &original.kind {
            assert_eq!(
                dictionary
                    .get(b"Name")
                    .ok()
                    .and_then(|name| name.as_name().ok()),
                preset.pdf_name().map(str::as_bytes)
            );
            let (font, lines) = appearance_text(raw, &original.id)?;
            assert_eq!(lines[0].len(), preset.label().chars().count() * 2);
            let cmap = font
                .get_deref(b"ToUnicode", raw)?
                .as_stream()?
                .get_plain_content()?;
            let cmap = String::from_utf8(cmap)?;
            for ch in preset.label().chars() {
                assert!(cmap.contains(&format!("<{:04X}>", u32::from(ch))));
            }
        }
    }

    doc.set_text_font(noto_sans_jp()?);
    for original in doc.list() {
        let mut edited = original.clone();
        edited.opacity = 0.25;
        if matches!(edited.kind, AnnotationKind::Stamp { .. }) {
            edited.kind = AnnotationKind::Stamp {
                preset: StampPreset::Approved,
            };
        }
        doc.update(&edited)?;
        assert!(doc.list().contains(&edited));
        assert!(doc.undo()?);
        assert!(doc.list().contains(&original));
        assert!(doc.redo()?);
        assert!(doc.list().contains(&edited));
        doc.delete(&edited.id)?;
        assert!(!doc.list().iter().any(|item| item.id == edited.id));
        assert!(doc.undo()?);
        assert!(doc.list().contains(&edited));
        assert!(doc.redo()?);
        assert!(!doc.list().iter().any(|item| item.id == edited.id));
    }
    assert!(doc.list().is_empty());
    Ok(())
}

#[test]
fn zero_width_and_tiny_shape_appearances() -> TestResult {
    let mut doc = AnnotationDocument::from_bytes(&make_blank_pdf(1)?)?;
    for (id, kind, paint) in [
        (
            "square",
            AnnotationKind::Square {
                border_width: 0.0,
                interior_color: Some(RgbColor::BLUE),
            },
            Some("f"),
        ),
        (
            "circle",
            AnnotationKind::Circle {
                border_width: 12.0,
                interior_color: None,
            },
            Some("S"),
        ),
        (
            "line",
            AnnotationKind::Line {
                start: Point::new(0.0, 0.0),
                end: Point::new(1.0, 1.0),
                line_endings: (LineEnding::None, LineEnding::None),
                border_width: 0.0,
                interior_color: None,
            },
            None,
        ),
    ] {
        let annotation = Annotation {
            id: id.to_owned(),
            rect: Rect::new(0.0, 0.0, 0.0001, 0.0002),
            color: Some(RgbColor::RED),
            kind,
            ..freetext_annotation("")
        };
        doc.add(&annotation)?;
        let raw = doc.document();
        let stream = raw
            .get_object(assert_has_valid_ap_n(raw, id)?)?
            .as_stream()?;
        let content = lopdf::content::Content::decode(&stream.get_plain_content()?)?;
        let operations = &content.operations;
        assert_eq!(
            operations
                .iter()
                .find(|op| matches!(op.operator.as_str(), "f" | "S" | "B"))
                .map(|op| op.operator.as_str()),
            paint
        );
        for stroke in operations.iter().filter(|op| op.operator == "w") {
            let width = stroke.operands[0].as_float()?;
            assert!(width > 0.0 && width < annotation.rect.width());
        }
    }
    let saved = AnnotationDocument::from_bytes(&doc.save_to_bytes()?)?;
    assert_eq!(doc.list(), saved.list());
    Ok(())
}

#[test]
fn embedded_cff_survives_save_and_round_trip_with_supplementary_kanji() -> TestResult {
    use skrifa::raw::{ps::cff::CffFontRef, TableProvider};
    use skrifa::{FontRef, GlyphId, MetadataProvider};

    let bytes = noto_sans_jp()?;
    let original = FontRef::new(&bytes)?;
    let charmap = original.charmap();
    let hmtx = original.hmtx()?;
    let units_per_em = original.head()?.units_per_em();
    let text = "日本語ABC𠮷A";
    let annotation = freetext_annotation(text);
    let mut doc = AnnotationDocument::from_bytes(&make_blank_pdf(1)?)?;
    doc.set_text_font(bytes.clone());
    doc.add(&annotation)?;
    let doc = AnnotationDocument::from_bytes(&doc.save_to_bytes()?)?;
    assert_eq!(doc.list(), vec![annotation.clone()]);
    let raw = doc.document();
    let (font, lines) = appearance_text(raw, &annotation.id)?;
    assert_eq!(font.get(b"Subtype")?.as_name()?, b"Type0");
    assert_eq!(font.get(b"Encoding")?.as_name()?, b"Identity-H");
    let descendants = font.get(b"DescendantFonts")?.as_array()?;
    let cid_font = raw.dereference(&descendants[0])?.1.as_dict()?;
    assert_eq!(cid_font.get(b"Subtype")?.as_name()?, b"CIDFontType0");
    assert!(!cid_font.has(b"CIDToGIDMap"));
    let descriptor = cid_font.get_deref(b"FontDescriptor", raw)?.as_dict()?;
    let name = descriptor.get(b"FontName")?.as_name()?;
    assert!(name[..6].iter().all(u8::is_ascii_uppercase));
    assert_eq!(&name[6..], b"+NotoSansJP-Regular");
    assert_eq!(font.get(b"BaseFont")?.as_name()?, name);
    assert_eq!(cid_font.get(b"BaseFont")?.as_name()?, name);

    let font_file = descriptor.get_deref(b"FontFile3", raw)?.as_stream()?;
    assert_eq!(font_file.dict.get(b"Subtype")?.as_name()?, b"CIDFontType0C");
    let cff_bytes = font_file.get_plain_content()?;
    assert!(cff_bytes.len() < 200_000 && cff_bytes.len() * 10 < bytes.len());
    let cff = CffFontRef::new_cff(&cff_bytes, 0, None)?;
    assert!(cff.is_cid());
    let charset = cff.charset().ok_or("missing embedded CFF charset")?;

    assert_eq!(lines.len(), 1);
    let encoding = font.get_font_encoding(raw)?;
    assert!(matches!(encoding, lopdf::Encoding::UnicodeMapEncoding(_)));
    assert_eq!(encoding.bytes_to_string(&lines[0])?, text);
    let widths = cid_font.get(b"W")?.as_array()?;
    assert_eq!(widths.len(), 2 * text.chars().collect::<HashSet<_>>().len());
    let (codes, remainder) = lines[0].as_chunks::<2>();
    assert!(remainder.is_empty());
    assert_eq!(codes.len(), text.chars().count());
    let (widths, remainder) = widths.as_chunks::<2>();
    assert!(remainder.is_empty());
    for (code, ch) in codes.iter().zip(text.chars()) {
        let cid = u16::from_be_bytes(*code);
        assert_ne!(cid, 0);
        // subsetter uses identity in the rewritten CFF charset.
        assert_eq!(charset.string_id(GlyphId::from(cid))?.to_u16(), cid);
        let width = widths
            .iter()
            .find(|pair| pair[0].as_i64().ok() == Some(i64::from(cid)))
            .ok_or("missing CID width")?[1]
            .as_array()?[0]
            .as_float()?;
        let gid = charmap.map(ch).ok_or("missing source glyph")?;
        let expected = 1000.0 * f32::from(hmtx.advance(gid).ok_or("missing advance")?)
            / f32::from(units_per_em);
        assert!((width - expected).abs() < 0.01);
    }
    Ok(())
}

#[test]
fn embedded_freetext_updates_wraps_and_replaces_missing_glyphs() -> TestResult {
    let mut annotation = freetext_annotation("ASCII");
    annotation.rect = Rect::new(20.0, 20.0, 52.0, 160.0);
    let mut doc = AnnotationDocument::from_bytes(&make_blank_pdf(1)?)?;
    doc.add(&annotation)?;
    let (font, _) = appearance_text(doc.document(), &annotation.id)?;
    assert_eq!(font.get(b"BaseFont")?.as_name()?, b"Helvetica");

    doc.set_text_font(noto_sans_jp()?);
    doc.update(&annotation)?;
    let (font, _) = appearance_text(doc.document(), &annotation.id)?;
    assert_eq!(font.get(b"Encoding")?.as_name()?, b"Identity-H");
    let first_name = font.get(b"BaseFont")?.as_name()?.to_vec();

    let original = "IIIIII\r\nWWWW\r\u{10ffff}";
    let AnnotationKind::FreeText { text, .. } = &mut annotation.kind else {
        unreachable!();
    };
    *text = original.to_owned();
    annotation.contents = Some(original.to_owned());
    doc.update_on_page(0, &annotation)?;
    assert_eq!(doc.list(), vec![annotation.clone()]);
    let (font, lines) = appearance_text(doc.document(), &annotation.id)?;
    assert_ne!(font.get(b"BaseFont")?.as_name()?, first_name);
    let encoding = font.get_font_encoding(doc.document())?;
    let rendered = lines
        .iter()
        .map(|line| encoding.bytes_to_string(line))
        .collect::<Result<Vec<_>, _>>()?;
    assert_eq!(rendered, ["IIIIII", "WW", "WW", "？"]);
    Ok(())
}

#[test]
fn embedded_freetext_with_lone_carriage_return_does_not_panic() -> TestResult {
    let annotation = freetext_annotation("\u{3042}\r\u{3044}\r\n\u{3046}");
    let mut doc = AnnotationDocument::from_bytes(&make_blank_pdf(1)?)?;
    doc.set_text_font(noto_sans_jp()?);
    doc.add(&annotation)?;
    assert_has_valid_ap_n(doc.document(), &annotation.id)?;
    Ok(())
}

fn history_note() -> Annotation {
    Annotation {
        id: String::new(),
        page: 0,
        rect: Rect::new(20.0, 20.0, 40.0, 40.0),
        opacity: 1.0,
        color: Some(RgbColor::YELLOW),
        author: None,
        modified: None,
        contents: Some("original".to_owned()),
        kind: AnnotationKind::Text {
            icon: TextIcon::Note,
            open: false,
        },
    }
}

#[test]
fn text_flags_are_set_on_add_and_preserved_on_update_and_save() -> TestResult {
    let mut source = AnnotationDocument::from_bytes(&make_blank_pdf(1)?)?;
    let id = source.add(&history_note())?;
    assert_eq!(
        find_annot_dict_by_nm(source.document(), &id)
            .ok_or("missing new note")?
            .get(b"F")?
            .as_i64()?,
        28
    );

    let dir = tempfile::tempdir()?;
    for flags in [None, Some(4), Some(132)] {
        let mut raw = source.document().clone();
        let dictionary = raw
            .objects
            .values_mut()
            .filter_map(|object| object.as_dict_mut().ok())
            .find(|dict| dict.get(b"Subtype").and_then(Object::as_name).ok() == Some(b"Text"))
            .ok_or("missing note dictionary")?;
        if let Some(flags) = flags {
            dictionary.set("F", flags);
        } else {
            dictionary.remove(b"F");
        }
        let mut bytes = Vec::new();
        raw.save_to(&mut bytes)?;
        let mut loaded = AnnotationDocument::from_bytes(&bytes)?;
        let mut note = loaded.list().pop().ok_or("missing loaded note")?;
        note.contents = Some("updated".to_owned());
        loaded.update_on_page(0, &note)?;
        let path = dir.path().join(format!("flags-{flags:?}.pdf"));
        loaded.save(&path)?;
        let saved = Document::load(path)?;
        let dict = find_annot_dict_by_nm(&saved, &id).ok_or("missing saved note")?;
        assert_eq!(dict.get(b"F").and_then(Object::as_i64).ok(), flags);
    }
    Ok(())
}

#[test]
fn undo_redo_add_and_update_restores_values_and_page_order() -> TestResult {
    let mut doc = AnnotationDocument::from_bytes(&make_blank_pdf(2)?)?;
    assert!(!doc.undo()?);
    assert!(!doc.redo()?);
    let id = doc.add(&history_note())?;
    let first = doc.list();
    assert!(doc.can_undo());
    assert!(doc.undo()?);
    assert!(doc.list().is_empty());
    assert!(!doc.can_undo());
    assert!(doc.can_redo());
    assert!(doc.redo()?);
    assert_eq!(doc.list(), first);
    assert_eq!(first[0].id, id);

    doc.add(&history_note())?;
    let original = doc.list();
    let mut updated = original[0].clone();
    updated.contents = Some("updated".to_owned());
    doc.update(&updated)?;
    assert_eq!(doc.list()[0], updated);
    assert!(doc.undo()?);
    assert_eq!(doc.list(), original);
    assert!(doc.redo()?);
    assert_eq!(doc.list()[0], updated);

    let before_move = doc.list();
    updated.page = 1;
    doc.update_on_page(0, &updated)?;
    assert_eq!(doc.list_page(1)?, vec![updated]);
    let after_move = doc.list();
    assert!(doc.undo()?);
    assert_eq!(doc.list(), before_move);
    assert!(doc.redo()?);
    assert_eq!(doc.list(), after_move);
    assert_all_references_valid(doc.document())?;
    Ok(())
}

#[test]
fn history_keeps_latest_100_edits_and_new_edit_discards_redo() -> TestResult {
    let mut doc = AnnotationDocument::from_bytes(&make_blank_pdf(1)?)?;
    let first = doc.add(&history_note())?;
    for _ in 0..100 {
        doc.add(&history_note())?;
    }
    for _ in 0..100 {
        assert!(doc.undo()?);
    }
    assert!(!doc.undo()?);
    assert_eq!(doc.list().len(), 1);
    assert_eq!(doc.list()[0].id, first);
    assert!(doc.can_redo());

    assert!(doc.add(&doc.list()[0]).is_err());
    assert!(doc.can_redo());
    doc.add(&history_note())?;
    assert!(!doc.can_redo());
    assert!(!doc.redo()?);
    assert_all_references_valid(doc.document())?;
    Ok(())
}

#[test]
fn undo_restores_object_number_for_a_new_annotation() -> TestResult {
    let mut doc = AnnotationDocument::from_bytes(&make_blank_pdf(1)?)?;
    let before = doc.document().max_id;
    doc.add(&history_note())?;
    let after = doc.document().max_id;
    assert!(after > before);
    assert!(doc.undo()?);
    assert_eq!(doc.document().max_id, before);
    assert!(doc.redo()?);
    assert_eq!(doc.document().max_id, after);
    assert!(doc.undo()?);

    let mut replacement = history_note();
    replacement.contents = Some("replacement".to_owned());
    replacement.id = doc.add(&replacement)?;
    assert_eq!(doc.list(), vec![replacement]);
    assert_eq!(doc.document().max_id, after);
    assert!(!doc.can_redo());
    assert_all_references_valid(doc.document())?;
    Ok(())
}

#[test]
fn undo_preserves_existing_objects_when_input_max_id_is_too_small() -> TestResult {
    let mut raw = Document::load_mem(&make_blank_pdf(1)?)?;
    let existing = raw.objects.clone();
    let max_id = existing.keys().map(|id| id.0).max();
    raw.max_id = 0;
    let mut doc = AnnotationDocument::from_document(raw);
    assert_eq!(Some(doc.document().max_id), max_id);
    doc.add(&history_note())?;
    assert!(doc.undo()?);
    assert_eq!(doc.document().objects, existing);
    assert_eq!(Some(doc.document().max_id), max_id);
    assert_all_references_valid(doc.document())?;
    Ok(())
}

#[test]
fn undo_after_save_changes_only_memory_until_next_save() -> TestResult {
    let dir = tempfile::tempdir()?;
    let workspace = dir.path().join("workspace");
    let target = dir.path().join("history.pdf");
    let raw = Document::load_mem(&make_blank_pdf(1)?)?;
    let mut doc = AnnotationDocument::from_document_in(raw, &workspace);
    doc.save(&target)?;
    let original = Document::load(&target)?;
    let original_size = original.trailer.get(b"Size")?.as_i64()?;
    let id = doc.add(&history_note())?;
    doc.save(&target)?;
    assert!(Document::load(&target)?.trailer.get(b"Size")?.as_i64()? > original_size);
    assert!(doc.can_undo());
    assert!(doc.undo()?);
    assert!(doc.list().is_empty());
    assert_eq!(
        AnnotationDocument::open_in(&target, &workspace)?.list()[0].id,
        id
    );
    doc.save(&target)?;
    let saved = AnnotationDocument::open_in(&target, &workspace)?;
    assert_eq!(
        saved.document().trailer.get(b"Size")?.as_i64()?,
        original_size
    );
    assert!(saved.list().is_empty());
    assert!(!saved.can_undo());
    assert_all_references_valid(saved.document())?;
    assert!(doc.redo()?);
    assert_eq!(doc.list()[0].id, id);
    Ok(())
}

#[test]
fn signature_ink_has_portable_appearance_and_undo_redo() -> TestResult {
    let mut doc = AnnotationDocument::from_bytes(&make_blank_pdf(1)?)?;
    let annotation = Annotation {
        id: String::new(),
        page: 0,
        rect: Rect::new(20.0, 20.0, 110.0, 40.0),
        color: Some(RgbColor::new(0.125, 0.25, 0.5)),
        opacity: 1.0,
        author: Some(String::new()),
        modified: None,
        contents: Some("手書き署名".to_owned()),
        kind: AnnotationKind::Ink {
            strokes: vec![(0..=4999)
                .map(|i| {
                    Point::new(
                        20.0 + (i as f32 / 4999.0) * 90.0,
                        20.0 + (i as f32 / 4999.0) * 20.0,
                    )
                })
                .collect()],
            border_width: 12.0,
        },
    };
    doc.add(&annotation)?;
    let ordinary_ink = doc.list_page(0)?.remove(0);
    assert!(
        matches!(ordinary_ink.kind, AnnotationKind::Ink { strokes, .. } if strokes[0].len() == 5000)
    );
    assert!(doc.undo()?);

    let id = doc.add_with_ink_simplification(&annotation, true)?;
    let other_id = doc.add_with_ink_simplification(&annotation, true)?;
    assert_ne!(id, other_id);
    assert!(doc.undo()?);
    assert!(doc.undo()?);
    assert!(doc.list_page(0)?.is_empty());
    assert!(doc.redo()?);

    let dir = tempfile::tempdir()?;
    let target = dir.path().join("signature.pdf");
    doc.save(&target)?;
    let raw = Document::load(&target)?;
    let annot = find_annot_dict_by_nm(&raw, &id).ok_or("missing signature")?;
    assert_eq!(annot.get(b"Subtype")?.as_name()?, b"Ink");
    assert_eq!(annot.get(b"T")?.as_str()?, b"");
    let strokes = annot.get(b"InkList")?.as_array()?;
    assert_eq!(strokes.len(), 1);
    assert_eq!(strokes[0].as_array()?.len(), 4);
    let stream = raw
        .get_object(assert_has_valid_ap_n(&raw, &id)?)?
        .as_stream()?;
    let content = stream
        .decompressed_content()
        .unwrap_or_else(|_| stream.content.clone());
    let decoded = lopdf::content::Content::decode(&content)?;
    let operator = |name: &str| {
        decoded
            .operations
            .iter()
            .find(|op| op.operator == name)
            .map(|op| op.operands.as_slice())
    };
    assert_eq!(operator("J"), Some([1.into()].as_slice()));
    assert_eq!(operator("j"), Some([1.into()].as_slice()));
    assert_eq!(
        operator("w").ok_or("missing line width")?[0].as_float()?,
        12.0
    );
    assert_eq!(
        operator("RG"),
        Some([0.125_f32.into(), 0.25_f32.into(), 0.5_f32.into()].as_slice())
    );
    assert!(operator("S").is_some());
    let matrix = stream.dict.get(b"Matrix")?.as_array()?;
    let values = |items: &[Object]| {
        items
            .iter()
            .map(Object::as_float)
            .collect::<Result<Vec<_>, _>>()
    };
    assert_eq!(values(matrix)?, [1.0, 0.0, 0.0, 1.0, 0.0, 0.0]);
    let rect = values(annot.get(b"Rect")?.as_array()?)?;
    let bbox = values(stream.dict.get(b"BBox")?.as_array()?)?;
    assert_eq!(bbox, [0.0, 0.0, rect[2] - rect[0], rect[3] - rect[1]]);
    for (op, expected) in [("m", [6.0, 6.0]), ("l", [96.0, 26.0])] {
        let point = values(operator(op).ok_or("missing stroke endpoint")?)?;
        assert_eq!(point, expected);
        assert!(point[0] - bbox[0] >= 6.0 && bbox[2] - point[0] >= 6.0);
        assert!(point[1] - bbox[1] >= 6.0 && bbox[3] - point[1] >= 6.0);
    }

    assert_eq!(
        list_page_annotations(&raw, 0)?[0].contents.as_deref(),
        Some("手書き署名"),
    );
    Ok(())
}

#[test]
fn stamp_preset_changes_survive_save_and_reload() -> TestResult {
    let mut doc = AnnotationDocument::from_bytes(&make_blank_pdf(1)?)?;
    doc.set_text_font(noto_sans_jp()?);
    let mut stamp = Annotation {
        id: "stamp".to_owned(),
        page: 0,
        rect: Rect::new(100.0, 600.0, 220.0, 650.0),
        color: Some(RgbColor::RED),
        opacity: 1.0,
        author: None,
        modified: None,
        contents: None,
        kind: AnnotationKind::Stamp {
            preset: StampPreset::Approved,
        },
    };
    stamp.id = doc.add(&stamp)?;
    // Named -> unnamed -> named -> unnamed: the stored key must follow each change.
    for preset in [
        StampPreset::Confirmed,
        StampPreset::Draft,
        StampPreset::Important,
    ] {
        stamp.kind = AnnotationKind::Stamp { preset };
        doc.update(&stamp)?;
        let reloaded = AnnotationDocument::from_bytes(&doc.save_to_bytes()?)?;
        let found = reloaded
            .list()
            .into_iter()
            .find(|item| item.id == stamp.id)
            .ok_or("stamp missing after reload")?;
        assert_eq!(found.kind, AnnotationKind::Stamp { preset });
    }
    Ok(())
}
