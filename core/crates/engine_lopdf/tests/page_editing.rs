use std::error::Error;
use std::path::Path;
use std::time::{Duration, Instant};

use engine_lopdf::LopdfEditor;
use lopdf::{
    dictionary, Dictionary, Document, EncryptionState, EncryptionVersion, Object, Permissions,
    Stream,
};
use pdfapp_core::editor::{BlankPageSize, EditError, PdfEditor};

type TestResult<T = ()> = Result<T, Box<dyn Error>>;

fn fixture(widths: &[i64], font: &str) -> Document {
    let mut document = Document::with_version("1.7");
    let root = document.new_object_id();
    let branch = document.new_object_id();
    let font = document.add_object(dictionary! {
        "Type" => "Font", "Subtype" => "Type1", "BaseFont" => font,
    });
    let resources = document.add_object(dictionary! { "Font" => dictionary! { "F1" => font } });
    let kids = widths
        .iter()
        .map(|width| {
            let content = document.add_object(Stream::new(
                Dictionary::new(),
                format!("BT /F1 12 Tf 10 20 Td (page {width}) Tj ET").into_bytes(),
            ));
            let mut page =
                dictionary! { "Type" => "Page", "Parent" => branch, "Contents" => content };
            if *width != 100 {
                page.set(
                    "MediaBox",
                    vec![0.into(), 0.into(), (*width).into(), 400.into()],
                );
            }
            Object::Reference(document.add_object(page))
        })
        .collect::<Vec<_>>();
    document.objects.insert(
        branch,
        dictionary! {
            "Type" => "Pages", "Parent" => root, "Kids" => kids, "Count" => widths.len() as i64,
            "Resources" => resources,
            "MediaBox" => vec![0.into(), 0.into(), 100.into(), 400.into()],
            "CropBox" => vec![5.into(), 5.into(), 95.into(), 395.into()],
            "Rotate" => 90,
        }
        .into(),
    );
    document.objects.insert(root, dictionary! {
        "Type" => "Pages", "Kids" => vec![Object::Reference(branch)], "Count" => widths.len() as i64,
    }.into());
    let catalog = document.add_object(dictionary! { "Type" => "Catalog", "Pages" => root });
    document.trailer.set("Root", catalog);
    document
}

fn bytes(document: &mut Document) -> TestResult<Vec<u8>> {
    let mut bytes = Vec::new();
    document.save_to(&mut bytes)?;
    Ok(bytes)
}

fn editor(widths: &[i64], font: &str) -> TestResult<LopdfEditor> {
    Ok(LopdfEditor::from_bytes(&bytes(&mut fixture(
        widths, font,
    ))?)?)
}

fn round_trip(editor: &mut LopdfEditor, path: &Path) -> TestResult<Document> {
    editor.save(path)?;
    let document = Document::load(path)?;
    assert_eq!(document.get_pages().len(), editor.page_count());
    assert_eq!(document.xref_section_count, 1);
    Ok(document)
}

fn page_geometry(document: &Document) -> TestResult<Vec<(f32, i64)>> {
    document
        .get_pages()
        .values()
        .map(|&id| {
            let page = document.get_dictionary(id)?;
            let bounds = page.get_deref(b"MediaBox", document)?.as_array()?;
            let width = bounds[2].as_float()? - bounds[0].as_float()?;
            let rotation = page
                .get_deref(b"Rotate", document)
                .and_then(Object::as_i64)
                .unwrap_or(0);
            Ok((width, rotation))
        })
        .collect()
}

#[test]
fn rotate_reorder_and_delete_round_trip() -> TestResult {
    let dir = tempfile::tempdir()?;
    let target = dir.path().join("edited.pdf");
    let mut editor = editor(&[100, 200, 300], "Helvetica")?;
    assert_eq!(editor.page_count(), 3);
    editor.rotate_pages(&[0, 2], -180)?;
    assert_eq!(
        page_geometry(&round_trip(&mut editor, &target)?)?,
        [(100.0, 270), (200.0, 90), (300.0, 270)]
    );

    editor.reorder_pages(&[2, 0, 1])?;
    let document = round_trip(&mut editor, &target)?;
    assert_eq!(
        page_geometry(&document)?,
        [(300.0, 270), (100.0, 270), (200.0, 90)]
    );
    assert!(document.extract_text(&[1])?.contains("page 300"));

    editor.delete_pages(&[0, 2])?;
    let document = round_trip(&mut editor, &target)?;
    assert_eq!(page_geometry(&document)?, [(100.0, 270)]);
    assert!(document.extract_text(&[1])?.contains("page 100"));
    assert!(!document
        .objects
        .values()
        .any(|object| matches!(object, Object::Stream(stream)
        if stream.content.windows(b"page 300".len()).any(|window| window == b"page 300"))));
    assert_eq!(std::fs::read_dir(dir.path())?.count(), 1);
    Ok(())
}

#[test]
fn insert_blank_with_explicit_and_adjacent_sizes() -> TestResult {
    let dir = tempfile::tempdir()?;
    let mut editor = editor(&[100, 200], "Helvetica")?;
    editor.insert_blank_page(0, BlankPageSize::MatchAdjacent)?;
    editor.insert_blank_page(3, BlankPageSize::MatchAdjacent)?;
    editor.insert_blank_page(
        2,
        BlankPageSize::Points {
            width: 612.5,
            height: 792.0,
        },
    )?;
    let document = round_trip(&mut editor, &dir.path().join("blank.pdf"))?;
    assert_eq!(
        page_geometry(&document)?,
        [
            (100.0, 90),
            (100.0, 90),
            (612.5, 0),
            (200.0, 90),
            (200.0, 90)
        ]
    );
    let ids = document.get_pages();
    for page in [1, 3, 5] {
        assert!(!document.get_dictionary(ids[&page])?.has(b"Contents"));
    }
    let matched = document.get_dictionary(ids[&1])?;
    assert_eq!(
        matched.get_deref(b"CropBox", &document)?.as_array()?[0].as_i64()?,
        5
    );
    let explicit = document.get_dictionary(ids[&3])?;
    assert!(!explicit.has(b"CropBox"));
    assert_eq!(
        explicit.get_deref(b"MediaBox", &document)?.as_array()?[3].as_float()?,
        792.0
    );
    Ok(())
}

#[test]
fn extract_and_merge_keep_order_and_isolate_resources() -> TestResult {
    let dir = tempfile::tempdir()?;
    let source = editor(&[100, 200, 300], "Helvetica")?;
    let other = editor(&[400], "Courier")?;
    let mut extracted = source.extract_pages(&[2, 0])?;
    assert_eq!(source.page_count(), 3);
    let document = round_trip(&mut extracted, &dir.path().join("extracted.pdf"))?;
    assert_eq!(page_geometry(&document)?, [(300.0, 90), (100.0, 90)]);
    assert!(document.extract_text(&[2])?.contains("page 100"));

    let mut merged = LopdfEditor::merge(&[&extracted, &other, &other])?;
    let document = round_trip(&mut merged, &dir.path().join("merged.pdf"))?;
    assert_eq!(
        page_geometry(&document)?,
        [(300.0, 90), (100.0, 90), (400.0, 90), (400.0, 90)]
    );
    let mut font_ids = Vec::new();
    for (&page, &id) in &document.get_pages() {
        let page_dict = document.get_dictionary(id)?;
        let resources = page_dict.get_deref(b"Resources", &document)?.as_dict()?;
        let fonts = resources.get_deref(b"Font", &document)?.as_dict()?;
        let font_id = fonts.get(b"F1")?.as_reference()?;
        let name = document
            .get_dictionary(font_id)?
            .get(b"BaseFont")?
            .as_name()?;
        assert_eq!(
            name,
            if page < 3 {
                b"Helvetica".as_slice()
            } else {
                b"Courier"
            }
        );
        font_ids.push(font_id);
    }
    assert_eq!(font_ids[0], font_ids[1]);
    assert_ne!(font_ids[0], font_ids[2]);
    assert_ne!(font_ids[2], font_ids[3]);
    assert!(document.extract_text(&[3])?.contains("page 400"));
    Ok(())
}

#[test]
fn rejects_invalid_edits_without_partial_changes() -> TestResult {
    let dir = tempfile::tempdir()?;
    let mut editor = editor(&[100, 200], "Helvetica")?;
    assert!(matches!(
        editor.rotate_pages(&[0, 2], 90),
        Err(EditError::PageOutOfRange { index: 2, .. })
    ));
    assert!(matches!(
        editor.rotate_pages(&[0], 45),
        Err(EditError::InvalidRotation)
    ));
    assert!(matches!(
        editor.rotate_pages(&[0, 0], 90),
        Err(EditError::DuplicatePage(0))
    ));
    assert!(matches!(
        editor.delete_pages(&[0, 1]),
        Err(EditError::EmptyDocument)
    ));
    assert!(matches!(
        editor.reorder_pages(&[0]),
        Err(EditError::InvalidOrder)
    ));
    assert!(matches!(
        editor.reorder_pages(&[1, 1]),
        Err(EditError::DuplicatePage(1))
    ));
    assert!(matches!(
        editor.extract_pages(&[]),
        Err(EditError::EmptyDocument)
    ));
    assert!(matches!(
        LopdfEditor::merge(&[]),
        Err(EditError::EmptyDocument)
    ));
    assert!(matches!(
        editor.insert_blank_page(3, BlankPageSize::MatchAdjacent),
        Err(EditError::PageOutOfRange { .. })
    ));
    for width in [0.0, -1.0, f32::NAN, f32::INFINITY] {
        assert!(matches!(
            editor.insert_blank_page(
                0,
                BlankPageSize::Points {
                    width,
                    height: 30.0
                }
            ),
            Err(EditError::InvalidSize)
        ));
    }
    assert!(matches!(
        editor.save(&dir.path().join("missing/out.pdf")),
        Err(EditError::Save(_))
    ));
    assert_eq!(
        page_geometry(&round_trip(&mut editor, &dir.path().join("valid.pdf"))?)?,
        [(100.0, 90), (200.0, 90)]
    );
    Ok(())
}

#[test]
fn rejects_corruption_and_encryption() -> TestResult {
    assert!(matches!(
        LopdfEditor::from_bytes(b"invalid PDF"),
        Err(EditError::InvalidPdf(_))
    ));
    let mut broken = fixture(&[100, 200], "Helvetica");
    let root = broken.catalog()?.get(b"Pages")?.as_reference()?;
    broken.get_dictionary_mut(root)?.set("Count", 3);
    assert!(matches!(
        LopdfEditor::from_bytes(&bytes(&mut broken)?),
        Err(EditError::InvalidPdf(_))
    ));

    let mut broken = fixture(&[100], "Helvetica");
    let page = broken.get_pages()[&1];
    broken.get_dictionary_mut(page)?.set("Contents", (123, 0));
    assert!(matches!(
        LopdfEditor::from_bytes(&bytes(&mut broken)?),
        Err(EditError::InvalidPdf(_))
    ));

    for user_password in ["", "required"] {
        let mut document = fixture(&[100], "Helvetica");
        document
            .trailer
            .set("ID", vec![Object::string_literal("fixture"); 2]);
        let state = EncryptionState::try_from(EncryptionVersion::V1 {
            document: &document,
            owner_password: "owner",
            user_password,
            permissions: Permissions::all(),
        })?;
        document.encrypt(&state)?;
        assert!(matches!(
            LopdfEditor::from_bytes(&bytes(&mut document)?),
            Err(EditError::Encrypted)
        ));
    }
    Ok(())
}

fn generated_300_page_fixture() -> TestResult<Vec<u8>> {
    let widths = (100..400).collect::<Vec<_>>();
    bytes(&mut fixture(&widths, "Helvetica"))
}

fn edit_generated_300_pages(document: &mut LopdfEditor) -> TestResult {
    document.reorder_pages(&(0..300).rev().collect::<Vec<_>>())?;
    document.rotate_pages(&[0, 299], 90)?;
    Ok(())
}

#[test]
fn generated_300_page_edit_round_trips() -> TestResult {
    let dir = tempfile::tempdir()?;
    let mut document = LopdfEditor::from_bytes(&generated_300_page_fixture()?)?;
    edit_generated_300_pages(&mut document)?;
    let output = round_trip(&mut document, &dir.path().join("large.pdf"))?;
    let expected: Vec<_> = (100..400)
        .rev()
        .map(|width| {
            let rotation = if width == 100 || width == 399 {
                180
            } else {
                90
            };
            (width as f32, rotation)
        })
        .collect();
    assert_eq!(page_geometry(&output)?, expected);
    Ok(())
}

#[test]
#[ignore = "perf: run with --ignored in the perf job"]
fn generated_300_page_timing() -> TestResult {
    let data = generated_300_page_fixture()?;
    let mut loads = [Duration::ZERO; 5];
    let mut edits = [Duration::ZERO; 5];
    let mut saves = [Duration::ZERO; 5];
    for i in 0..5 {
        let dir = tempfile::tempdir()?;
        let started = Instant::now();
        let mut document = LopdfEditor::from_bytes(&data)?;
        loads[i] = started.elapsed();
        let started = Instant::now();
        edit_generated_300_pages(&mut document)?;
        edits[i] = started.elapsed();
        let started = Instant::now();
        let _output = round_trip(&mut document, &dir.path().join("large.pdf"))?;
        saves[i] = started.elapsed();
    }
    for (phase, mut samples) in [
        ("load", loads),
        ("edit", edits),
        ("atomic save and reload", saves),
    ] {
        samples.sort_unstable();
        eprintln!(
            "300 pages, {phase}: median {:?}, min {:?}, max {:?}",
            samples[2], samples[0], samples[4]
        );
    }
    Ok(())
}

#[test]
fn full_save_replaces_incremental_history() -> TestResult {
    let dir = tempfile::tempdir()?;
    let base = bytes(&mut fixture(&[100], "Helvetica"))?;
    let previous = Document::load_mem(&base)?;
    let page = previous.get_pages()[&1];
    let mut updated = previous.get_dictionary(page)?.clone();
    updated.set("Rotate", 180);
    let mut incremental = lopdf::IncrementalDocument::create_from(base, previous);
    incremental.new_document.set_object(page, updated);
    let mut data = Vec::new();
    incremental.save_to(&mut data)?;
    assert_eq!(Document::load_mem(&data)?.xref_section_count, 2);
    let input = dir.path().join("incremental.pdf");
    std::fs::write(&input, data)?;
    let mut editor = LopdfEditor::open(&input)?;
    let saved = round_trip(&mut editor, &input)?;
    assert_eq!(page_geometry(&saved)?, [(100.0, 180)]);
    Ok(())
}

#[test]
fn projected_documents_drop_navigation() -> TestResult {
    let dir = tempfile::tempdir()?;
    let mut source = fixture(&[100, 200], "Helvetica");
    let pages = source.get_pages();
    let dest = vec![Object::Reference(pages[&2]), Object::Name(b"Fit".to_vec())];
    let annotation = source.add_object(dictionary! {
        "Type" => "Annot", "Subtype" => "Link", "Dest" => dest,
        "Rect" => vec![0.into(), 0.into(), 30.into(), 30.into()],
    });
    source
        .get_dictionary_mut(pages[&1])?
        .set("Annots", vec![Object::Reference(annotation)]);
    let outlines = source.add_object(dictionary! { "Type" => "Outlines", "Count" => 0 });
    source.catalog_mut()?.set("Outlines", outlines);

    let mut editor = LopdfEditor::from_bytes(&bytes(&mut source)?)?;
    let preserved = round_trip(&mut editor, &dir.path().join("preserved.pdf"))?;
    assert!(preserved.catalog()?.has(b"Outlines"));
    assert!(preserved
        .get_dictionary(preserved.get_pages()[&1])?
        .has(b"Annots"));

    let mut extracted = editor.extract_pages(&[0])?;
    let output = round_trip(&mut extracted, &dir.path().join("projected.pdf"))?;
    assert!(!output.catalog()?.has(b"Outlines"));
    assert!(!output
        .get_dictionary(output.get_pages()[&1])?
        .has(b"Annots"));
    Ok(())
}

#[test]
fn in_place_edits_preserve_document_and_clean_deleted_targets() -> TestResult {
    let dir = tempfile::tempdir()?;
    let target = dir.path().join("rich.pdf");
    let mut source = fixture(&[100, 200, 300], "Helvetica");
    let pages = source.get_pages();
    let [first, deleted, last] = [pages[&1], pages[&2], pages[&3]];
    let dest = |page| vec![Object::Reference(page), Object::Name(b"Fit".to_vec())];
    let info = source.add_object(dictionary! { "Title" => Object::string_literal("Original") });
    source.trailer.set("Info", info);
    let metadata = source.add_object(Stream::new(
        dictionary! { "Type" => "Metadata", "Subtype" => "XML" },
        b"<metadata/>".to_vec(),
    ));
    let structure = source.add_object(dictionary! { "Type" => "StructTreeRoot" });

    let outlines = source.new_object_id();
    let keep_outline = source.new_object_id();
    let lose_outline = source.new_object_id();
    let deleted_action = source.add_object(dictionary! { "S" => "GoTo", "D" => dest(deleted) });
    source.set_object(
        keep_outline,
        dictionary! {
            "Title" => Object::string_literal("Keep"), "Parent" => outlines,
            "Next" => lose_outline, "Dest" => dest(last),
        },
    );
    source.set_object(
        lose_outline,
        dictionary! {
            "Title" => Object::string_literal("Disable"), "Parent" => outlines,
            "Prev" => keep_outline, "A" => deleted_action,
        },
    );
    source.set_object(
        outlines,
        dictionary! {
            "Type" => "Outlines", "First" => keep_outline, "Last" => lose_outline, "Count" => 2,
        },
    );

    let annotation = |page| {
        dictionary! {
            "Type" => "Annot", "P" => page, "Rect" => vec![0.into(), 0.into(), 30.into(), 30.into()],
        }
    };
    let mut keep_link = annotation(first);
    keep_link.set("Subtype", "Link");
    keep_link.set("Dest", dest(last));
    let keep_link = source.add_object(keep_link);
    let mut lose_link = annotation(first);
    lose_link.set("Subtype", "Link");
    lose_link.set("Dest", Object::string_literal("deleted"));
    let lose_link = source.add_object(lose_link);
    let mut dead_direct_link = annotation(first);
    dead_direct_link.set("Subtype", "Link");
    dead_direct_link.set("Dest", dest(deleted));
    let dead_direct_link = source.add_object(dead_direct_link);

    let parent = source.new_object_id();
    let mut keep_widget = annotation(last);
    keep_widget.set("Subtype", "Widget");
    keep_widget.set("Parent", parent);
    let keep_widget = source.add_object(keep_widget);
    let mut lose_widget = annotation(deleted);
    lose_widget.set("Subtype", "Widget");
    lose_widget.set("Parent", parent);
    let lose_widget = source.add_object(lose_widget);
    let mut lose_field = annotation(deleted);
    lose_field.set("Subtype", "Widget");
    lose_field.set("FT", "Tx");
    lose_field.set("T", Object::string_literal("Discarded"));
    let lose_field = source.add_object(lose_field);
    let kids = source.add_object(vec![
        Object::Reference(keep_widget),
        Object::Reference(lose_widget),
    ]);
    source.set_object(
        parent,
        dictionary! {
            "FT" => "Tx", "T" => Object::string_literal("Shared"), "Kids" => kids,
        },
    );
    let fields = source.add_object(vec![
        Object::Reference(parent),
        Object::Reference(lose_field),
    ]);
    let form = source.add_object(dictionary! { "Fields" => fields });

    for (page, annots) in [
        (first, vec![keep_link, lose_link, dead_direct_link]),
        (deleted, vec![lose_widget, lose_field]),
        (last, vec![keep_widget]),
    ] {
        source.get_dictionary_mut(page)?.set(
            "Annots",
            annots
                .into_iter()
                .map(Object::Reference)
                .collect::<Vec<_>>(),
        );
    }
    let name_leaf = source.add_object(dictionary! { "Names" => vec![
        Object::string_literal("deleted"), dest(deleted).into(),
        Object::string_literal("retained"), dictionary! { "D" => dest(last) }.into(),
    ], "Limits" => vec![Object::string_literal("deleted"), Object::string_literal("retained")] });
    let names = source.add_object(dictionary! {
        "Dests" => dictionary! { "Kids" => vec![Object::Reference(name_leaf)] },
        "JavaScript" => dictionary! { "Names" => Vec::<Object>::new() },
    });
    let catalog = source.catalog_mut()?;
    catalog.set("Outlines", outlines);
    catalog.set("AcroForm", form);
    catalog.set("Metadata", metadata);
    catalog.set("StructTreeRoot", structure);
    catalog.set("Names", names);
    catalog.set(
        "Dests",
        dictionary! { "old" => dest(deleted), "keep" => dest(last) },
    );

    let mut editor = LopdfEditor::from_bytes(&bytes(&mut source)?)?;
    editor.rotate_pages(&[0], 90)?;
    editor.insert_blank_page(3, BlankPageSize::MatchAdjacent)?;
    editor.reorder_pages(&[2, 1, 0, 3])?;
    let reordered = round_trip(&mut editor, &target)?;
    assert_eq!(reordered.get_pages()[&1], last);
    assert_eq!(reordered.trailer.get(b"Info")?.as_reference()?, info);
    assert_eq!(reordered.catalog()?.get(b"AcroForm")?.as_reference()?, form);
    assert_eq!(
        reordered
            .get_dictionary(lose_outline)?
            .get(b"A")?
            .as_reference()?,
        deleted_action
    );

    editor.delete_pages(&[1])?;
    let saved = round_trip(&mut editor, &target)?;
    LopdfEditor::open(&target)?;
    let saved_pages = saved.get_pages();
    assert_eq!(saved_pages[&1], last);
    assert_eq!(saved_pages[&2], first);
    assert_eq!(
        saved.get_dictionary(info)?.get(b"Title")?.as_str()?,
        b"Original"
    );
    let catalog = saved.catalog()?;
    assert_eq!(catalog.get(b"AcroForm")?.as_reference()?, form);
    assert_eq!(catalog.get(b"Metadata")?.as_reference()?, metadata);
    assert_eq!(catalog.get(b"StructTreeRoot")?.as_reference()?, structure);
    assert_eq!(catalog.get(b"Outlines")?.as_reference()?, outlines);
    for id in [keep_outline, keep_link] {
        assert_eq!(
            saved.get_dictionary(id)?.get(b"Dest")?.as_array()?[0],
            Object::Reference(last)
        );
    }
    assert!(!saved.get_dictionary(lose_outline)?.has(b"A"));
    for id in [lose_link, dead_direct_link] {
        assert!(!saved.get_dictionary(id)?.has(b"Dest"));
    }
    let retained_names = catalog.get_deref(b"Names", &saved)?.as_dict()?;
    assert!(retained_names.has(b"JavaScript"));
    let pairs = retained_names
        .get(b"Dests")?
        .as_dict()?
        .get(b"Names")?
        .as_array()?;
    assert_eq!(pairs.len(), 2);
    assert_eq!(pairs[0].as_str()?, b"retained");
    assert_eq!(pairs[1].as_dict()?.get(b"D")?.as_array()?, &dest(last));
    let legacy = catalog.get_deref(b"Dests", &saved)?.as_dict()?;
    assert!(!legacy.has(b"old"));
    assert_eq!(legacy.get(b"keep")?.as_array()?, &dest(last));
    assert_eq!(
        saved.get_object(fields)?.as_array()?,
        &[Object::Reference(parent)]
    );
    assert_eq!(
        saved.get_object(kids)?.as_array()?,
        &[Object::Reference(keep_widget)]
    );
    assert_eq!(
        saved
            .get_dictionary(keep_widget)?
            .get(b"P")?
            .as_reference()?,
        last
    );
    for id in [deleted, deleted_action, lose_widget, lose_field] {
        assert!(!saved.objects.contains_key(&id));
    }
    Ok(())
}

#[test]
fn blank_document_has_requested_dimensions_and_count() -> TestResult {
    let dir = tempfile::tempdir()?;
    let path = dir.path().join("blank.pdf");
    let mut editor = LopdfEditor::new_blank(595.5, 842.25, 3)?;
    let saved = round_trip(&mut editor, &path)?;
    assert_eq!(engine_lopdf::validate(&path)?, 3);
    for &id in saved.get_pages().values() {
        let page = saved.get_dictionary(id)?;
        let media_box = page.get(b"MediaBox")?.as_array()?;
        assert_eq!(media_box[2].as_float()?, 595.5);
        assert_eq!(media_box[3].as_float()?, 842.25);
        assert!(!page.has(b"Contents"));
    }
    assert!(matches!(
        LopdfEditor::new_blank(1., 1., 0),
        Err(EditError::EmptyDocument)
    ));
    assert!(matches!(
        LopdfEditor::new_blank(f32::NAN, 1., 1),
        Err(EditError::InvalidSize)
    ));
    Ok(())
}

#[test]
fn signed_document_is_detectable_and_cannot_open_for_editing() -> TestResult {
    let dir = tempfile::tempdir()?;
    let path = dir.path().join("signed.pdf");
    let mut document = fixture(&[100], "Helvetica");
    let signature = document.add_object(dictionary! {
        "Type" => "Sig", "ByteRange" => vec![Object::from(0), 12.into(), 24.into(), 10.into()],
    });
    let field = document.add_object(dictionary! { "FT" => "Sig", "V" => signature });
    document.catalog_mut()?.set(
        "AcroForm",
        dictionary! { "Fields" => vec![Object::Reference(field)] },
    );
    let original = bytes(&mut document)?;
    std::fs::write(&path, &original)?;
    assert!(engine_lopdf::has_digital_signature(&path)?);
    assert_eq!(engine_lopdf::validate(&path)?, 1);
    assert!(matches!(
        LopdfEditor::open(&path),
        Err(EditError::DigitallySigned)
    ));
    assert_eq!(std::fs::read(path)?, original);
    Ok(())
}

#[test]
fn semantic_validation_blocks_save_before_replacing_original() -> TestResult {
    let dir = tempfile::tempdir()?;
    let source = dir.path().join("source.pdf");
    let target = dir.path().join("target.pdf");
    let workspace = dir.path().join("workspace");
    let original = bytes(&mut fixture(&[100], "Helvetica"))?;
    std::fs::write(&target, &original)?;

    for broken in ["outline", "link", "name", "form", "unreachable reference"] {
        let mut document = fixture(&[100], "Helvetica");
        let absent_name = Object::string_literal("no such destination");
        let page = document.get_pages()[&1];
        match broken {
            "outline" => {
                let outline = document.add_object(dictionary! { "Dest" => absent_name });
                document
                    .catalog_mut()?
                    .set("Outlines", dictionary! { "First" => outline });
            }
            "link" => {
                let link =
                    document.add_object(dictionary! { "Subtype" => "Link", "Dest" => absent_name });
                document
                    .get_dictionary_mut(page)?
                    .set("Annots", vec![Object::Reference(link)]);
            }
            "name" => {
                let orphan = document.add_object(dictionary! { "Type" => "Page" });
                document.catalog_mut()?.set("Dests", dictionary! { "orphan" => vec![Object::Reference(orphan), Object::Name(b"Fit".to_vec())] });
            }
            "form" => {
                let not_a_field = document.add_object(7);
                document.catalog_mut()?.set(
                    "AcroForm",
                    dictionary! { "Fields" => vec![Object::Reference(not_a_field)] },
                );
            }
            _ => {
                document.add_object(dictionary! { "Unused" => Object::Reference((9999, 0)) });
            }
        }
        std::fs::write(&source, bytes(&mut document)?)?;
        assert!(
            matches!(
                engine_lopdf::validate(&source),
                Err(EditError::InvalidPdf(_))
            ),
            "{broken}"
        );
        if broken != "unreachable reference" {
            let mut editor = LopdfEditor::open_in(&source, &workspace)?;
            assert!(
                matches!(
                    editor.save(&target),
                    Err(EditError::Save(pdfapp_core::storage::SaveError::Verify(_)))
                ),
                "{broken}"
            );
        }
        assert_eq!(std::fs::read(&target)?, original);
        assert!(pdfapp_core::recovery::recover_pending(&workspace)?.is_empty());
    }
    Ok(())
}

#[cfg(windows)]
#[test]
#[ignore = "requires the P01 PDFium 8125 Windows DLL in the sibling pdf-no-app-oss checkout"]
fn pdfium_opens_verified_output() -> TestResult {
    let dir = tempfile::tempdir()?;
    let path = dir.path().join("verified.pdf");
    let mut editor = LopdfEditor::new_blank(595.5, 842.25, 3)?;
    editor.save(&path)?;
    assert_eq!(engine_lopdf::validate(&path)?, 3);
    let dll = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../../../pdf-no-app-oss/bin/pdfium-8125/bin/pdfium.dll")
        .canonicalize()?;
    // Run the optional PDFium smoke test in its own process.
    let status = std::process::Command::new("powershell.exe")
        .args([
            "-NoProfile",
            "-NonInteractive",
            "-Command",
            r#"
$ErrorActionPreference = 'Stop'
$dll = $env:PDFAPP_TEST_PDFIUM
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class PdfiumSmoke {
    [DllImport(@"$dll", CallingConvention = CallingConvention.Cdecl)]
    public static extern void FPDF_InitLibrary();
    [DllImport(@"$dll", CallingConvention = CallingConvention.Cdecl)]
    public static extern IntPtr FPDF_LoadMemDocument(IntPtr data, int size, IntPtr password);
    [DllImport(@"$dll", CallingConvention = CallingConvention.Cdecl)]
    public static extern int FPDF_GetPageCount(IntPtr document);
    [DllImport(@"$dll", CallingConvention = CallingConvention.Cdecl)]
    public static extern void FPDF_CloseDocument(IntPtr document);
    [DllImport(@"$dll", CallingConvention = CallingConvention.Cdecl)]
    public static extern void FPDF_DestroyLibrary();
}
"@
$pdf = [IO.File]::ReadAllBytes($env:PDFAPP_TEST_INPUT)
$pinned = [Runtime.InteropServices.GCHandle]::Alloc($pdf, [Runtime.InteropServices.GCHandleType]::Pinned)
[PdfiumSmoke]::FPDF_InitLibrary()
try {
    $doc = [PdfiumSmoke]::FPDF_LoadMemDocument($pinned.AddrOfPinnedObject(), $pdf.Length, [IntPtr]::Zero)
    if ($doc -eq [IntPtr]::Zero) { throw 'PDFium could not open the output' }
    try {
        if ([PdfiumSmoke]::FPDF_GetPageCount($doc) -ne 3) { throw 'Unexpected PDFium page count' }
    } finally { [PdfiumSmoke]::FPDF_CloseDocument($doc) }
} finally {
    [PdfiumSmoke]::FPDF_DestroyLibrary()
    $pinned.Free()
}
"#,
        ])
        .env("PDFAPP_TEST_INPUT", &path)
        .env("PDFAPP_TEST_PDFIUM", dll)
        .status()?;
    assert!(status.success());
    Ok(())
}

#[test]
fn duplicate_copies_annotations_and_repairs_relationships() -> TestResult {
    let mut input = fixture(&[100, 200], "Helvetica");
    let page_id = input.get_pages()[&1];
    let annotation = input.new_object_id();
    let popup = input.add_object(dictionary! {
        "Subtype" => "Popup", "Parent" => annotation, "P" => page_id,
    });
    input.objects.insert(
        annotation,
        dictionary! {
            "Subtype" => "Text", "Popup" => popup, "P" => page_id,
        }
        .into(),
    );
    let reply = input.add_object(dictionary! {
        "Subtype" => "Text", "IRT" => annotation, "P" => page_id, "Popup" => Object::Null,
    });
    let widget = input.add_object(dictionary! {
        "Subtype" => "Widget", "FT" => "Tx", "P" => page_id,
    });
    input.catalog_mut()?.set(
        "AcroForm",
        dictionary! { "Fields" => vec![Object::Reference(widget)] },
    );
    let orphan = input.add_object(dictionary! { "Subtype" => "Popup", "Parent" => widget });
    let indirect_null = input.add_object(Object::Null);
    let page = input.get_dictionary_mut(page_id)?;
    page.set(
        "Annots",
        [annotation, popup, reply, widget, orphan, indirect_null]
            .into_iter()
            .map(Object::Reference)
            .chain([Object::Null])
            .collect::<Vec<_>>(),
    );
    page.set("StructParents", 2);
    page.set("B", vec![Object::Reference(annotation)]);

    let directory = tempfile::tempdir()?;
    let mut editor = LopdfEditor::from_bytes(&bytes(&mut input)?)?;
    assert_eq!(editor.duplicate(&[])?, 0);
    assert_eq!(editor.duplicate(&[0])?, 1);
    let path = directory.path().join("duplicate.pdf");
    let output = round_trip(&mut editor, &path)?;
    assert_eq!(engine_lopdf::validate(&path)?, 3);
    let ids = output.get_pages();
    let original = output.get_dictionary(ids[&1])?;
    let duplicate = output.get_dictionary(ids[&2])?;
    assert_ne!(ids[&1], ids[&2]);
    for key in [b"Contents".as_slice(), b"Resources"] {
        assert_eq!(
            original.get(key)?.as_reference()?,
            duplicate.get(key)?.as_reference()?
        );
    }
    assert!(!duplicate.has(b"StructParents"));
    assert!(original.has(b"B"));
    assert!(!duplicate.has(b"B"));
    let annots = duplicate.get(b"Annots")?.as_array()?;
    assert_eq!(annots.len(), 3);
    let new_ids = annots
        .iter()
        .map(Object::as_reference)
        .collect::<Result<Vec<_>, _>>()?;
    let copies = new_ids
        .iter()
        .map(|&id| output.get_dictionary(id))
        .collect::<Result<Vec<_>, _>>()?;
    for (new, original) in new_ids.iter().zip([annotation, popup, reply]) {
        assert_ne!(*new, original);
    }
    assert_eq!(original.get(b"Annots")?.as_array()?.len(), 7);
    for copy in &copies {
        assert_eq!(copy.get(b"P")?.as_reference()?, ids[&2]);
        assert_ne!(copy.get(b"Subtype")?.as_name()?, b"Widget");
    }
    assert_eq!(copies[0].get(b"Popup")?.as_reference()?, new_ids[1]);
    assert_eq!(copies[1].get(b"Parent")?.as_reference()?, new_ids[0]);
    assert_eq!(copies[2].get(b"IRT")?.as_reference()?, new_ids[0]);
    assert!(!copies[2].has(b"Popup"));
    Ok(())
}

#[test]
fn page_export_reports_omitted_form_widgets_and_ink() -> TestResult {
    let mut input = fixture(&[100, 200], "Helvetica");
    let page_id = input.get_pages()[&1];
    let rect = vec![0.into(), 0.into(), 20.into(), 20.into()];
    let widget = input.add_object(dictionary! {
        "Subtype" => "Widget", "FT" => "Tx", "P" => page_id,
        "T" => Object::string_literal("Name"), "V" => Object::string_literal("Sample"),
        "Rect" => rect.clone(),
    });
    input.catalog_mut()?.set(
        "AcroForm",
        dictionary! { "Fields" => vec![Object::Reference(widget)] },
    );
    let ink = input.add_object(dictionary! {
        "Subtype" => "Ink", "Rect" => rect.clone(),
        "InkList" => vec![Object::Array(vec![0.into(), 0.into(), 10.into(), 10.into()])],
    });
    let link = input.add_object(dictionary! {
        "Subtype" => "Link", "Rect" => rect,
        "A" => dictionary! { "S" => "URI", "URI" => Object::string_literal("https://example.com") },
    });
    let annots = input.add_object(vec![
        Object::Reference(widget),
        Object::Reference(ink),
        Object::Reference(link),
    ]);
    input.get_dictionary_mut(page_id)?.set("Annots", annots);
    let mut editor = LopdfEditor::from_bytes(&bytes(&mut input)?)?;
    let counts = [("Ink".to_owned(), 1), ("Widget".to_owned(), 1)].into();
    assert_eq!(editor.omitted_page_annotations(&[0])?, counts);
    assert!(editor.omitted_page_annotations(&[1])?.is_empty());
    editor.reorder_pages(&[1, 0])?;
    assert_eq!(editor.omitted_page_annotations(&[1])?, counts);

    let extracted = editor.extract_pages(&[1])?;
    let merged = LopdfEditor::merge(&[&editor, &editor])?;
    let directory = tempfile::tempdir()?;
    let range = 1..2;
    let parts = editor.split(std::slice::from_ref(&range), directory.path(), "part")?;
    let part = LopdfEditor::open(&parts[0])?;
    for (output, page_index) in [(&extracted, 0), (&merged, 1), (&part, 0)] {
        let document = output.document();
        assert!(!document.catalog()?.has(b"AcroForm"));
        let id = output.select_page_ids(&[page_index])?[0];
        let annotations = document.get_dictionary(id)?.get(b"Annots")?.as_array()?;
        assert_eq!(annotations.len(), 1);
        let (_, annotation) = document.dereference(&annotations[0])?;
        assert_eq!(annotation.as_dict()?.get(b"Subtype")?.as_name()?, b"Link");
    }
    Ok(())
}

#[test]
fn split_preserves_existing_outputs_and_validates_every_part() -> TestResult {
    let directory = tempfile::tempdir()?;
    let existing = directory.path().join("sample (1).pdf");
    std::fs::write(&existing, b"existing")?;
    let editor = editor(&[100, 200, 300, 400, 500], "Helvetica")?;
    let files = editor.split(&[0..2, 2..5], directory.path(), "sample")?;
    assert_eq!(
        files,
        [
            directory.path().join("sample (2).pdf"),
            directory.path().join("sample (3).pdf")
        ]
    );
    assert_eq!(std::fs::read(existing)?, b"existing");
    assert_eq!(engine_lopdf::validate(&files[0])?, 2);
    assert_eq!(engine_lopdf::validate(&files[1])?, 3);
    assert!(editor
        .split(&[0..2, 2..9], directory.path(), "bad")
        .is_err());
    assert_eq!(std::fs::read_dir(directory.path())?.count(), 3);
    for name in [".hidden".to_owned(), "あ".repeat(67)] {
        assert!(editor
            .split(&[0..1, 1..2], directory.path(), &name)
            .is_err());
    }
    assert_eq!(std::fs::read_dir(directory.path())?.count(), 3);
    Ok(())
}

#[test]
fn split_number_limit_rolls_back_published_parts() -> TestResult {
    let directory = tempfile::tempdir()?;
    for number in 2..=10_000 {
        std::fs::File::create(directory.path().join(format!("limit ({number}).pdf")))?;
    }
    let editor = editor(&[100, 200], "Helvetica")?;
    let result = editor.split(&[0..1, 1..2], directory.path(), "limit");
    assert!(
        matches!(&result, Err(error) if error.to_string().contains("split output number limit")),
        "{result:?}"
    );
    assert!(!directory.path().join("limit (1).pdf").exists());
    assert!(!directory.path().join("limit (10001).pdf").exists());
    assert_eq!(std::fs::read_dir(directory.path())?.count(), 9_999);
    Ok(())
}

fn numeric_array(document: &Document, dictionary: &Dictionary, key: &[u8]) -> TestResult<Vec<f32>> {
    dictionary
        .get_deref(key, document)?
        .as_array()?
        .iter()
        .map(|object| Ok(object.as_float()?))
        .collect()
}

#[test]
fn crop_converts_rotated_coordinates_and_clamps_boxes() -> TestResult {
    let mut input = fixture(&[100], "Helvetica");
    let page = input.get_dictionary_mut(input.get_pages()[&1])?;
    for key in ["TrimBox", "BleedBox"] {
        page.set(key, vec![Object::from(0), 0.into(), 100.into(), 400.into()]);
    }
    page.set(
        "ArtBox",
        vec![Object::from(0), 0.into(), 10.into(), 10.into()],
    );
    let directory = tempfile::tempdir()?;
    let path = directory.path().join("crop.pdf");
    let mut editor = LopdfEditor::from_bytes(&bytes(&mut input)?)?;
    for rect in [[0.0, 500.0, 10.0, 600.0], [0.0, 0.0, 0.0, 20.0]] {
        assert!(matches!(
            editor.set_crop_box(&[0], rect),
            Err(EditError::InvalidSize)
        ));
    }
    editor.set_crop_box(&[0], [10.0, 20.0, 500.0, 80.0])?;
    let output = round_trip(&mut editor, &path)?;
    let page = output.get_dictionary(output.get_pages()[&1])?;
    for key in [b"CropBox".as_slice(), b"TrimBox", b"BleedBox"] {
        assert_eq!(
            numeric_array(&output, page, key)?,
            [25.0, 15.0, 85.0, 400.0]
        );
    }
    assert!(!page.has(b"ArtBox"));
    editor.reset_crop_box(&[0])?;
    let reset = round_trip(&mut editor, &path)?;
    let page = reset.get_dictionary(reset.get_pages()[&1])?;
    assert!(!page.has(b"CropBox"));
    assert!(!page.has(b"ArtBox"));
    assert_eq!(
        numeric_array(&reset, page, b"TrimBox")?,
        [25.0, 15.0, 85.0, 400.0]
    );
    Ok(())
}

#[test]
fn resize_wraps_content_array_and_moves_annotation_geometry() -> TestResult {
    let mut input = fixture(&[100], "Helvetica");
    let id = input.get_pages()[&1];
    let first = input.get_dictionary(id)?.get(b"Contents")?.as_reference()?;
    let second = input.add_object(Stream::new(
        Dictionary::new(),
        b"Q % trailing comment".to_vec(),
    ));
    let points = vec![Object::from(10), 20.into(), 30.into(), 40.into()];
    let annotation = input.add_object(dictionary! {
        "Subtype" => "Ink", "P" => id, "Rect" => points.clone(),
        "QuadPoints" => [points.clone(), points.clone()].concat(),
        "L" => points.clone(), "Vertices" => points.clone(), "CL" => points.clone(),
        "RD" => vec![Object::from(1), 2.into(), 3.into(), 4.into()],
        "InkList" => vec![Object::Array(points)],
    });
    let page = input.get_dictionary_mut(id)?;
    page.set(
        "Contents",
        vec![Object::Reference(first), Object::Reference(second)],
    );
    page.set("Annots", vec![Object::Reference(annotation)]);
    page.set(
        "TrimBox",
        vec![Object::from(-100), (-20).into(), 80.into(), 390.into()],
    );
    let directory = tempfile::tempdir()?;
    let path = directory.path().join("resize.pdf");
    let mut editor = LopdfEditor::from_bytes(&bytes(&mut input)?)?;
    editor.resize_pages(&[0], 800.0, 300.0, "contain")?;
    let output = round_trip(&mut editor, &path)?;
    let page = output.get_dictionary(output.get_pages()[&1])?;
    assert_eq!(
        numeric_array(&output, page, b"MediaBox")?,
        [0.0, 0.0, 300.0, 800.0]
    );
    assert_eq!(
        numeric_array(&output, page, b"CropBox")?,
        [60.0, 10.0, 240.0, 790.0]
    );
    assert_eq!(
        numeric_array(&output, page, b"TrimBox")?,
        [0.0, 0.0, 210.0, 780.0]
    );
    let streams = page.get(b"Contents")?.as_array()?;
    assert_eq!(streams.len(), 4);
    assert_eq!(streams[1].as_reference()?, first);
    assert_eq!(streams[2].as_reference()?, second);
    assert_eq!(
        output
            .get_object(streams[0].as_reference()?)?
            .as_stream()?
            .content,
        b"q 2 0 0 2 50 0 cm\n"
    );
    assert_eq!(
        output
            .get_object(streams[3].as_reference()?)?
            .as_stream()?
            .content,
        b"\nQ\n"
    );
    let annotation = output.get_dictionary(annotation)?;
    let moved = [70.0, 40.0, 110.0, 80.0];
    for key in [b"Rect".as_slice(), b"L", b"Vertices", b"CL"] {
        assert_eq!(numeric_array(&output, annotation, key)?, moved);
    }
    assert_eq!(
        numeric_array(&output, annotation, b"RD")?,
        [2.0, 4.0, 6.0, 8.0]
    );
    assert_eq!(
        numeric_array(&output, annotation, b"QuadPoints")?,
        [moved, moved].concat()
    );
    let ink = annotation.get(b"InkList")?.as_array()?[0].as_array()?;
    assert_eq!(
        ink.iter()
            .map(Object::as_float)
            .collect::<Result<Vec<_>, _>>()?,
        moved
    );

    editor.resize_pages(&[0], 400.0, 500.0, "none")?;
    let resized = round_trip(&mut editor, &path)?;
    let page = resized.get_dictionary(resized.get_pages()[&1])?;
    assert_eq!(page.get(b"Contents")?, &Object::Array(streams.clone()));
    assert_eq!(
        numeric_array(&resized, page, b"MediaBox")?,
        [-200.0, 0.0, 300.0, 400.0]
    );
    assert_eq!(
        numeric_array(&resized, page, b"CropBox")?,
        [60.0, 10.0, 240.0, 400.0]
    );
    Ok(())
}

#[test]
fn resize_rejects_invalid_page_geometry_without_applying_other_pages() -> TestResult {
    for (key, value) in [
        (
            "MediaBox",
            Object::Array(vec![0.into(), 0.into(), 0.into(), 400.into()]),
        ),
        (
            "MediaBox",
            Object::Array(vec![0.into(), 400.into(), 200.into(), 0.into()]),
        ),
        (
            "CropBox",
            Object::Array(vec![20.into(), 0.into(), 10.into(), 400.into()]),
        ),
        ("UserUnit", Object::Real(1e-310)),
        ("UserUnit", Object::Real(0.0)),
    ] {
        let mut input = fixture(&[100, 200], "Helvetica");
        input
            .get_dictionary_mut(input.get_pages()[&2])?
            .set(key, value);
        let mut editor = LopdfEditor::from_bytes(&bytes(&mut input)?)?;
        assert!(
            matches!(
                editor.resize_pages(&[0, 1], 800.0, 300.0, "contain"),
                Err(EditError::InvalidSize)
            ),
            "{key}"
        );
        if key == "UserUnit" {
            assert!(matches!(
                editor.set_crop_box(&[1], [0.0, 0.0, 100.0, 100.0]),
                Err(EditError::InvalidSize)
            ));
        }
        let directory = tempfile::tempdir()?;
        let output = round_trip(&mut editor, &directory.path().join("unchanged.pdf"))?;
        let first = output.get_dictionary(output.get_pages()[&1])?;
        assert_eq!(
            numeric_array(&output, first, b"MediaBox")?,
            [0.0, 0.0, 100.0, 400.0]
        );
        assert!(matches!(first.get(b"Contents")?, Object::Reference(_)));
    }
    Ok(())
}

#[test]
fn resize_writes_a_small_scale_in_fixed_decimal() -> TestResult {
    let directory = tempfile::tempdir()?;
    let mut editor = editor(&[100], "Helvetica")?;
    editor.resize_pages(&[0], 0.00001, 0.0000025, "contain")?;
    let output = round_trip(&mut editor, &directory.path().join("fixed.pdf"))?;
    let page = output.get_dictionary(output.get_pages()[&1])?;
    let prefix = page.get(b"Contents")?.as_array()?[0].as_reference()?;
    assert_eq!(
        output.get_object(prefix)?.as_stream()?.content,
        b"q 0.000000025 0 0 0.000000025 0 0 cm\n"
    );
    Ok(())
}

#[test]
fn resize_isolates_shared_annotations_and_their_hidden_popup() -> TestResult {
    let mut input = fixture(&[100, 200], "Helvetica");
    let pages = input.get_pages();
    let parent = input.new_object_id();
    let rect = vec![Object::from(10), 20.into(), 30.into(), 40.into()];
    let popup = input.add_object(dictionary! {
        "Subtype" => "Popup", "Parent" => parent, "Rect" => rect.clone(), "P" => pages[&2],
    });
    input.objects.insert(
        parent,
        dictionary! {
            "Subtype" => "Text", "Popup" => popup, "Rect" => rect, "P" => pages[&2],
        }
        .into(),
    );
    for id in pages.values() {
        input
            .get_dictionary_mut(*id)?
            .set("Annots", vec![Object::Reference(parent)]);
    }
    let directory = tempfile::tempdir()?;
    let mut editor = LopdfEditor::from_bytes(&bytes(&mut input)?)?;
    editor.resize_pages(&[0], 800.0, 300.0, "contain")?;
    let output = round_trip(&mut editor, &directory.path().join("shared.pdf"))?;
    let page = output.get_dictionary(pages[&1])?;
    let annotations = page.get(b"Annots")?.as_array()?;
    assert_eq!(annotations.len(), 1);
    let new_parent = annotations[0].as_reference()?;
    assert_ne!(new_parent, parent);
    let new_popup = output
        .get_dictionary(new_parent)?
        .get(b"Popup")?
        .as_reference()?;
    assert_ne!(new_popup, popup);
    assert_eq!(
        output
            .get_dictionary(new_popup)?
            .get(b"Parent")?
            .as_reference()?,
        new_parent
    );
    for id in [new_parent, new_popup] {
        let annotation = output.get_dictionary(id)?;
        assert_eq!(annotation.get(b"P")?.as_reference()?, pages[&1]);
        assert_eq!(
            numeric_array(&output, annotation, b"Rect")?,
            [70.0, 40.0, 110.0, 80.0]
        );
    }
    let other = output.get_dictionary(pages[&2])?;
    assert_eq!(
        other.get(b"Annots")?.as_array()?,
        &[Object::Reference(parent)]
    );
    for id in [parent, popup] {
        assert_eq!(
            numeric_array(&output, output.get_dictionary(id)?, b"Rect")?,
            [10.0, 20.0, 30.0, 40.0]
        );
    }
    Ok(())
}

#[test]
fn resize_without_fit_anchors_display_lower_left_at_each_rotation() -> TestResult {
    let mut input = fixture(&[100; 4], "Helvetica");
    for (id, rotation) in input.get_pages().into_values().zip([0, 90, 180, 270]) {
        let page = input.get_dictionary_mut(id)?;
        let media = vec![Object::from(10), 20.into(), 110.into(), 420.into()];
        page.set("MediaBox", media.clone());
        page.set("CropBox", media);
        page.set("Rotate", rotation);
        page.set("UserUnit", 2);
    }
    let directory = tempfile::tempdir()?;
    let mut editor = LopdfEditor::from_bytes(&bytes(&mut input)?)?;
    editor.resize_pages(&[0, 1, 2, 3], 600.0, 400.0, "none")?;
    let output = round_trip(&mut editor, &directory.path().join("rotations.pdf"))?;
    let bounds = [
        [10.0, 20.0, 310.0, 220.0],
        [-90.0, 20.0, 110.0, 320.0],
        [-190.0, 220.0, 110.0, 420.0],
        [10.0, 120.0, 210.0, 420.0],
    ];
    for (id, expected) in output.get_pages().into_values().zip(bounds) {
        let page = output.get_dictionary(id)?;
        assert_eq!(numeric_array(&output, page, b"MediaBox")?, expected);
        assert_eq!(numeric_array(&output, page, b"CropBox")?, expected);
    }
    Ok(())
}
