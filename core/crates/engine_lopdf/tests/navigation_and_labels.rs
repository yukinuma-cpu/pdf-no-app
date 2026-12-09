use std::collections::BTreeMap;
use std::error::Error;
use std::path::Path;

use engine_lopdf::LopdfEditor;
use lopdf::{dictionary, Dictionary, Document, Object, ObjectId, Stream, StringFormat};
use pdfapp_core::editor::{BlankPageSize, EditError, PdfEditor};

type TestResult<T = ()> = Result<T, Box<dyn Error>>;

fn base_document(page_count: usize) -> Document {
    let mut document = Document::with_version("1.7");
    let root = document.new_object_id();
    let font = document.add_object(dictionary! {
        "Type" => "Font", "Subtype" => "Type1", "BaseFont" => "Helvetica",
    });
    let resources = document.add_object(dictionary! { "Font" => dictionary! { "F1" => font } });
    let mut kids = Vec::with_capacity(page_count);
    for i in 0..page_count {
        let content = document.add_object(Stream::new(
            Dictionary::new(),
            format!("BT /F1 12 Tf 10 20 Td (page {i}) Tj ET").into_bytes(),
        ));
        let page = document.add_object(dictionary! {
            "Type" => "Page",
            "Parent" => root,
            "Resources" => resources,
            "MediaBox" => vec![0.into(), 0.into(), 200.into(), 300.into()],
            "Contents" => content,
        });
        kids.push(Object::Reference(page));
    }
    document.objects.insert(
        root,
        dictionary! {
            "Type" => "Pages",
            "Kids" => kids,
            "Count" => page_count as i64,
        }
        .into(),
    );
    let catalog = document.add_object(dictionary! { "Type" => "Catalog", "Pages" => root });
    document.trailer.set("Root", catalog);
    document
}

fn to_bytes(document: &mut Document) -> TestResult<Vec<u8>> {
    let mut out = Vec::new();
    document.save_to(&mut out)?;
    Ok(out)
}

fn save_and_validate(editor: &mut LopdfEditor, path: &Path) -> TestResult<Document> {
    editor.save(path)?;
    assert_eq!(engine_lopdf::validate(path)?, editor.page_count());
    LopdfEditor::open(path)?;
    Ok(Document::load(path)?)
}

fn fit(page: ObjectId) -> Object {
    Object::Array(vec![Object::Reference(page), Object::Name(b"Fit".to_vec())])
}

fn read_tree_dests(document: &Document) -> TestResult<Vec<(Vec<u8>, Object)>> {
    let catalog = document.catalog()?;
    let names = catalog.get_deref(b"Names", document)?.as_dict()?;
    let dests = names.get_deref(b"Dests", document)?.as_dict()?;
    let pairs = dests.get_deref(b"Names", document)?.as_array()?;
    let mut out = Vec::new();
    for [key, val] in pairs.as_chunks::<2>().0 {
        let key_bytes = document.dereference(key)?.1.as_str()?.to_vec();
        let resolved_val = document.dereference(val)?.1.clone();
        out.push((key_bytes, resolved_val));
    }
    Ok(out)
}

fn read_legacy_dests(document: &Document) -> TestResult<BTreeMap<Vec<u8>, Object>> {
    let catalog = document.catalog()?;
    let dests = catalog.get_deref(b"Dests", document)?.as_dict()?;
    let mut out = BTreeMap::new();
    for (k, v) in dests.iter() {
        out.insert(k.clone(), document.dereference(v)?.1.clone());
    }
    Ok(out)
}

fn read_page_labels(document: &Document) -> TestResult<Vec<(i64, Dictionary)>> {
    let catalog = document.catalog()?;
    let labels = catalog.get_deref(b"PageLabels", document)?.as_dict()?;
    let nums = labels.get_deref(b"Nums", document)?.as_array()?;
    let mut out = Vec::new();
    for [key, val] in nums.as_chunks::<2>().0 {
        let index = document.dereference(key)?.1.as_i64()?;
        let dict = document.dereference(val)?.1.as_dict()?.clone();
        out.push((index, dict));
    }
    Ok(out)
}

fn outline_children(document: &Document, parent_id: ObjectId) -> TestResult<Vec<ObjectId>> {
    let parent = document.get_dictionary(parent_id)?;
    let Ok(mut current) = parent.get(b"First").and_then(Object::as_reference) else {
        return Ok(Vec::new());
    };
    let mut result = Vec::new();
    let mut prev = None;
    loop {
        let item = document.get_dictionary(current)?;
        assert_eq!(item.get(b"Parent")?.as_reference()?, parent_id);
        match prev {
            None => assert!(!item.has(b"Prev")),
            Some(prev_id) => assert_eq!(item.get(b"Prev")?.as_reference()?, prev_id),
        }
        result.push(current);
        prev = Some(current);
        match item.get(b"Next") {
            Ok(next) => current = next.as_reference()?,
            Err(_) => break,
        }
    }
    assert_eq!(
        parent.get(b"Last")?.as_reference()?,
        *result.last().ok_or("missing last outline item")?
    );
    Ok(result)
}

#[test]
fn extract_remaps_internal_links_keeps_uri_and_drops_excluded_and_other_annots() -> TestResult {
    let dir = tempfile::tempdir()?;
    let mut doc = base_document(3);
    let pages = doc.get_pages();
    let [p0, p1, p2] = [pages[&1], pages[&2], pages[&3]];

    let ap_stream = doc.add_object(Stream::new(
        dictionary! {
            "Type" => "XObject",
            "Subtype" => "Form",
            "BBox" => vec![0.into(), 0.into(), 20.into(), 10.into()],
            "Resources" => Dictionary::new(),
        },
        b"0 0 20 10 re S".to_vec(),
    ));

    // Link 1: explicit Dest to p2 (included) with /P, /Border, /AP
    let link_to_p2 = doc.add_object(dictionary! {
        "Type" => "Annot",
        "Subtype" => "Link",
        "P" => p0,
        "Rect" => vec![10.into(), 20.into(), 80.into(), 40.into()],
        "Border" => vec![0.into(), 0.into(), 1.into()],
        "AP" => dictionary! { "N" => ap_stream },
        "Dest" => vec![
            Object::Reference(p2),
            Object::Name(b"XYZ".to_vec()),
            10.into(),
            200.into(),
            0.into(),
        ],
    });
    // Link 2: GoTo action self-link to p0 (included)
    let link_self_goto = doc.add_object(dictionary! {
        "Type" => "Annot",
        "Subtype" => "Link",
        "Rect" => vec![10.into(), 50.into(), 80.into(), 70.into()],
        "A" => dictionary! { "S" => "GoTo", "D" => fit(p0) },
    });
    // Link 3: explicit Dest to p1 (excluded -> must be dropped)
    let link_excluded_dest = doc.add_object(dictionary! {
        "Type" => "Annot",
        "Subtype" => "Link",
        "Rect" => vec![10.into(), 80.into(), 80.into(), 100.into()],
        "Dest" => fit(p1),
    });
    // Link 4: GoTo action to p1 (excluded -> must be dropped)
    let link_excluded_goto = doc.add_object(dictionary! {
        "Type" => "Annot",
        "Subtype" => "Link",
        "Rect" => vec![10.into(), 110.into(), 80.into(), 130.into()],
        "A" => dictionary! { "S" => "GoTo", "D" => fit(p1) },
    });
    // Link 5: External URI with chained Next pointing to excluded GoTo (URI kept, Next dropped)
    let excluded_next = doc.add_object(dictionary! { "S" => "GoTo", "D" => fit(p1) });
    let link_uri = doc.add_object(dictionary! {
        "Type" => "Annot",
        "Subtype" => "Link",
        "Rect" => vec![10.into(), 140.into(), 80.into(), 160.into()],
        "A" => dictionary! {
            "S" => "URI",
            "URI" => Object::string_literal("https://example.com/docs"),
            "IsMap" => false,
            "Next" => excluded_next,
        },
    });
    // Link 6: Unsupported JavaScript action (-> dropped)
    let link_js = doc.add_object(dictionary! {
        "Type" => "Annot",
        "Subtype" => "Link",
        "Rect" => vec![10.into(), 170.into(), 80.into(), 190.into()],
        "A" => dictionary! { "S" => "JavaScript", "JS" => Object::string_literal("app.alert(1)") },
    });
    // Non-Link annotations: Widget, Popup, Text (-> all dropped)
    let widget = doc.add_object(dictionary! {
        "Type" => "Annot",
        "Subtype" => "Widget",
        "FT" => "Tx",
        "T" => Object::string_literal("field"),
        "P" => p0,
        "Rect" => vec![0.into(), 0.into(), 10.into(), 10.into()],
    });
    let popup = doc.add_object(dictionary! {
        "Type" => "Annot",
        "Subtype" => "Popup",
        "Rect" => vec![0.into(), 0.into(), 10.into(), 10.into()],
    });
    let text_note = doc.add_object(dictionary! {
        "Type" => "Annot",
        "Subtype" => "Text",
        "Contents" => Object::string_literal("note"),
        "Rect" => vec![0.into(), 0.into(), 10.into(), 10.into()],
    });

    doc.get_dictionary_mut(p0)?.set(
        "Annots",
        vec![
            link_to_p2,
            link_self_goto,
            link_excluded_dest,
            link_excluded_goto,
            link_uri,
            link_js,
            widget,
            popup,
            text_note,
        ]
        .into_iter()
        .map(Object::Reference)
        .collect::<Vec<_>>(),
    );

    let editor = LopdfEditor::from_bytes(&to_bytes(&mut doc)?)?;
    // Extract p2 first, then p0 (reversed order, p1 excluded)
    let mut extracted = editor.extract_pages(&[2, 0])?;
    let out = save_and_validate(&mut extracted, &dir.path().join("extracted_links.pdf"))?;
    let out_pages = out.get_pages();
    let [out_p0, out_p1] = [out_pages[&1], out_pages[&2]];

    assert!(!out.get_dictionary(out_p0)?.has(b"Annots"));
    let annots = out
        .get_dictionary(out_p1)?
        .get_deref(b"Annots", &out)?
        .as_array()?;
    assert_eq!(annots.len(), 3);

    // 1. Explicit Dest link to old p2 -> new out_p0
    let a0 = out.dereference(&annots[0])?.1.as_dict()?;
    assert_eq!(a0.get(b"Subtype")?.as_name()?, b"Link");
    assert_eq!(a0.get(b"P")?.as_reference()?, out_p1);
    assert_eq!(
        a0.get(b"Dest")?.as_array()?,
        &[
            Object::Reference(out_p0),
            Object::Name(b"XYZ".to_vec()),
            10.into(),
            200.into(),
            0.into(),
        ]
    );
    assert!(a0.has(b"AP"));
    assert_eq!(a0.get(b"Border")?.as_array()?.len(), 3);

    // 2. Self GoTo link to old p0 -> new out_p1
    let a1 = out.dereference(&annots[1])?.1.as_dict()?;
    let act1 = a1.get_deref(b"A", &out)?.as_dict()?;
    assert_eq!(act1.get(b"S")?.as_name()?, b"GoTo");
    assert_eq!(act1.get(b"D")?, &fit(out_p1));

    // 3. External URI link preserved, broken Next stripped
    let a2 = out.dereference(&annots[2])?.1.as_dict()?;
    let act2 = a2.get_deref(b"A", &out)?.as_dict()?;
    assert_eq!(act2.get(b"S")?.as_name()?, b"URI");
    assert_eq!(act2.get(b"URI")?.as_str()?, b"https://example.com/docs");
    assert!(!act2.get(b"IsMap")?.as_bool()?);
    assert!(!act2.has(b"Next"));

    Ok(())
}

#[test]
fn extract_preserves_named_destinations_and_filters_excluded() -> TestResult {
    let dir = tempfile::tempdir()?;
    let mut doc = base_document(3);
    let pages = doc.get_pages();
    let [p0, p1, p2] = [pages[&1], pages[&2], pages[&3]];

    // Multi-level Names/Dests tree
    let leaf1 = doc.add_object(dictionary! {
        "Names" => vec![
            Object::string_literal("a_p0"),
            fit(p0),
            Object::string_literal("b_p1"),
            dictionary! { "D" => fit(p1) }.into(),
        ],
        "Limits" => vec![Object::string_literal("a_p0"), Object::string_literal("b_p1")],
    });
    let leaf2 = doc.add_object(dictionary! {
        "Names" => vec![
            Object::string_literal("c_p2"),
            dictionary! {
                "D" => vec![Object::Reference(p2), Object::Name(b"FitH".to_vec()), 120.into()]
            }
            .into(),
        ],
        "Limits" => vec![Object::string_literal("c_p2"), Object::string_literal("c_p2")],
    });
    let names = doc.add_object(dictionary! {
        "Dests" => dictionary! { "Kids" => vec![Object::Reference(leaf1), Object::Reference(leaf2)] },
    });
    doc.catalog_mut()?.set("Names", names);
    doc.catalog_mut()?.set(
        "Dests",
        dictionary! {
            "leg_p0" => fit(p0),
            "leg_p1" => fit(p1),
            "leg_p2" => dictionary! { "D" => fit(p2) },
        },
    );

    let keep_tree_link = doc.add_object(dictionary! {
        "Type" => "Annot", "Subtype" => "Link",
        "Rect" => vec![0.into(), 0.into(), 10.into(), 10.into()],
        "Dest" => Object::string_literal("c_p2"),
    });
    let drop_tree_link = doc.add_object(dictionary! {
        "Type" => "Annot", "Subtype" => "Link",
        "Rect" => vec![0.into(), 0.into(), 10.into(), 10.into()],
        "A" => dictionary! { "S" => "GoTo", "D" => Object::string_literal("b_p1") },
    });
    let keep_legacy_link = doc.add_object(dictionary! {
        "Type" => "Annot", "Subtype" => "Link",
        "Rect" => vec![0.into(), 0.into(), 10.into(), 10.into()],
        "A" => dictionary! { "S" => "GoTo", "D" => Object::Name(b"leg_p2".to_vec()) },
    });
    let drop_legacy_link = doc.add_object(dictionary! {
        "Type" => "Annot", "Subtype" => "Link",
        "Rect" => vec![0.into(), 0.into(), 10.into(), 10.into()],
        "Dest" => Object::Name(b"leg_p1".to_vec()),
    });
    doc.get_dictionary_mut(p0)?.set(
        "Annots",
        vec![
            keep_tree_link,
            drop_tree_link,
            keep_legacy_link,
            drop_legacy_link,
        ]
        .into_iter()
        .map(Object::Reference)
        .collect::<Vec<_>>(),
    );

    let editor = LopdfEditor::from_bytes(&to_bytes(&mut doc)?)?;
    let mut extracted = editor.extract_pages(&[0, 2])?;
    let out = save_and_validate(&mut extracted, &dir.path().join("extracted_names.pdf"))?;
    let out_pages = out.get_pages();
    let [out_p0, out_p1] = [out_pages[&1], out_pages[&2]];

    let tree_dests = read_tree_dests(&out)?;
    assert_eq!(tree_dests.len(), 2);
    assert_eq!(tree_dests[0].0, b"a_p0");
    assert_eq!(tree_dests[0].1, fit(out_p0));
    assert_eq!(tree_dests[1].0, b"c_p2");
    assert_eq!(
        tree_dests[1].1.as_dict()?.get(b"D")?.as_array()?,
        &[
            Object::Reference(out_p1),
            Object::Name(b"FitH".to_vec()),
            120.into()
        ]
    );

    let legacy_dests = read_legacy_dests(&out)?;
    assert_eq!(legacy_dests.len(), 2);
    assert_eq!(legacy_dests.get(b"leg_p0".as_slice()), Some(&fit(out_p0)));
    assert_eq!(
        legacy_dests
            .get(b"leg_p2".as_slice())
            .ok_or("missing leg_p2")?
            .as_dict()?
            .get(b"D")?,
        &fit(out_p1)
    );
    assert!(!legacy_dests.contains_key(b"leg_p1".as_slice()));

    let annots = out
        .get_dictionary(out_p0)?
        .get_deref(b"Annots", &out)?
        .as_array()?;
    assert_eq!(annots.len(), 2);
    assert_eq!(
        out.dereference(&annots[0])?
            .1
            .as_dict()?
            .get(b"Dest")?
            .as_str()?,
        b"c_p2"
    );
    assert_eq!(
        out.dereference(&annots[1])?
            .1
            .as_dict()?
            .get_deref(b"A", &out)?
            .as_dict()?
            .get(b"D")?
            .as_name()?,
        b"leg_p2"
    );

    Ok(())
}

#[test]
fn extract_preserves_nested_outlines_promotes_surviving_children_and_recomputes_counts(
) -> TestResult {
    let dir = tempfile::tempdir()?;
    let mut doc = base_document(4);
    let pages = doc.get_pages();
    let [p0, p1, p2, p3] = [pages[&1], pages[&2], pages[&3], pages[&4]];

    let root = doc.new_object_id();
    let ch1 = doc.new_object_id();
    let sec1_1 = doc.new_object_id();
    let sub1_1_1 = doc.new_object_id();
    let sub1_1_2 = doc.new_object_id();
    let sec1_2 = doc.new_object_id();
    let part2 = doc.new_object_id();
    let sec2_1 = doc.new_object_id();
    let part3 = doc.new_object_id();
    let sec3_1 = doc.new_object_id();
    let external = doc.new_object_id();

    doc.set_object(
        sub1_1_1,
        dictionary! {
            "Title" => Object::string_literal("Sub1.1.1"),
            "Parent" => sec1_1,
            "Next" => sub1_1_2,
            "Dest" => fit(p2), // excluded
        },
    );
    doc.set_object(
        sub1_1_2,
        dictionary! {
            "Title" => Object::string_literal("Sub1.1.2"),
            "Parent" => sec1_1,
            "Prev" => sub1_1_1,
            "Dest" => fit(p1), // included
        },
    );
    doc.set_object(
        sec1_1,
        dictionary! {
            "Title" => Object::string_literal("Sec1.1"),
            "Parent" => ch1,
            "Next" => sec1_2,
            "First" => sub1_1_1,
            "Last" => sub1_1_2,
            "Count" => 2,
            "Dest" => fit(p1), // included
        },
    );
    doc.set_object(
        sec1_2,
        dictionary! {
            "Title" => Object::string_literal("Sec1.2"),
            "Parent" => ch1,
            "Prev" => sec1_1,
            "Dest" => fit(p2), // excluded
        },
    );
    doc.set_object(
        ch1,
        dictionary! {
            "Title" => Object::string_literal("Ch1"),
            "Parent" => root,
            "Next" => part2,
            "First" => sec1_1,
            "Last" => sec1_2,
            "Count" => 4,
            "Dest" => fit(p0), // excluded -> Sec1.1 promoted
        },
    );
    doc.set_object(
        sec2_1,
        dictionary! {
            "Title" => Object::string_literal("Sec2.1"),
            "Parent" => part2,
            "Dest" => fit(p3), // included
            "C" => vec![0.1f32.into(), 0.2f32.into(), 0.3f32.into()],
            "F" => 2,
        },
    );
    doc.set_object(
        part2,
        dictionary! {
            "Title" => Object::string_literal("Part2"),
            "Parent" => root,
            "Prev" => ch1,
            "Next" => part3,
            "First" => sec2_1,
            "Last" => sec2_1,
            "Count" => -1, // closed pure container
        },
    );
    doc.set_object(
        sec3_1,
        dictionary! {
            "Title" => Object::string_literal("Sec3.1"),
            "Parent" => part3,
            "Dest" => fit(p2), // excluded
        },
    );
    doc.set_object(
        part3,
        dictionary! {
            "Title" => Object::string_literal("Part3"),
            "Parent" => root,
            "Prev" => part2,
            "Next" => external,
            "First" => sec3_1,
            "Last" => sec3_1,
            "Count" => 1, // pure container whose only child is excluded -> dropped
        },
    );
    doc.set_object(
        external,
        dictionary! {
            "Title" => Object::string_literal("External"),
            "Parent" => root,
            "Prev" => part3,
            "A" => dictionary! { "S" => "URI", "URI" => Object::string_literal("https://example.org") },
        },
    );
    doc.set_object(
        root,
        dictionary! {
            "Type" => "Outlines",
            "First" => ch1,
            "Last" => external,
            "Count" => 9,
        },
    );
    doc.catalog_mut()?.set("Outlines", root);

    let editor = LopdfEditor::from_bytes(&to_bytes(&mut doc)?)?;
    let mut extracted = editor.extract_pages(&[1, 3])?;
    let out = save_and_validate(&mut extracted, &dir.path().join("extracted_outlines.pdf"))?;
    let out_pages = out.get_pages();
    let [out_p0, out_p1] = [out_pages[&1], out_pages[&2]];

    let out_root = out.catalog()?.get(b"Outlines")?.as_reference()?;
    assert_eq!(out.get_dictionary(out_root)?.get(b"Count")?.as_i64()?, 4);

    let top = outline_children(&out, out_root)?;
    assert_eq!(top.len(), 3);

    // 0: Sec1.1 (promoted from Ch1) -> child Sub1.1.2
    let d_sec1_1 = out.get_dictionary(top[0])?;
    assert_eq!(d_sec1_1.get(b"Title")?.as_str()?, b"Sec1.1");
    assert_eq!(d_sec1_1.get(b"Dest")?, &fit(out_p0));
    assert_eq!(d_sec1_1.get(b"Count")?.as_i64()?, 1);
    let sec1_1_kids = outline_children(&out, top[0])?;
    assert_eq!(sec1_1_kids.len(), 1);
    let d_sub = out.get_dictionary(sec1_1_kids[0])?;
    assert_eq!(d_sub.get(b"Title")?.as_str()?, b"Sub1.1.2");
    assert_eq!(d_sub.get(b"Dest")?, &fit(out_p0));

    // 1: Part2 (closed pure container) -> child Sec2.1
    let d_part2 = out.get_dictionary(top[1])?;
    assert_eq!(d_part2.get(b"Title")?.as_str()?, b"Part2");
    assert!(!d_part2.has(b"Dest"));
    assert!(!d_part2.has(b"A"));
    assert_eq!(d_part2.get(b"Count")?.as_i64()?, -1);
    let part2_kids = outline_children(&out, top[1])?;
    assert_eq!(part2_kids.len(), 1);
    let d_sec2_1 = out.get_dictionary(part2_kids[0])?;
    assert_eq!(d_sec2_1.get(b"Title")?.as_str()?, b"Sec2.1");
    assert_eq!(d_sec2_1.get(b"Dest")?, &fit(out_p1));
    assert_eq!(d_sec2_1.get(b"F")?.as_i64()?, 2);
    assert_eq!(d_sec2_1.get(b"C")?.as_array()?.len(), 3);

    // 2: External URI outline
    let d_ext = out.get_dictionary(top[2])?;
    assert_eq!(d_ext.get(b"Title")?.as_str()?, b"External");
    assert_eq!(
        d_ext
            .get_deref(b"A", &out)?
            .as_dict()?
            .get(b"URI")?
            .as_str()?,
        b"https://example.org"
    );

    Ok(())
}

#[test]
fn merge_resolves_named_destination_collisions_and_rewrites_links_and_outlines() -> TestResult {
    let dir = tempfile::tempdir()?;
    let utf16_name = vec![0xFE, 0xFF, 0x00, b'A'];
    let utf16_suffixed = vec![0xFE, 0xFF, 0x00, b'A', 0x00, b'_', 0x00, b'2'];

    // Document 1: 2 pages, has "shared", "shared_2", UTF-16BE "A", legacy "/home"
    let mut doc1 = base_document(2);
    let p1 = doc1.get_pages();
    let [a0, a1] = [p1[&1], p1[&2]];
    let names1 = doc1.add_object(dictionary! {
        "Dests" => dictionary! {
            "Names" => vec![
                Object::string_literal("shared"), fit(a0),
                Object::string_literal("shared_2"), fit(a1),
                Object::String(utf16_name.clone(), StringFormat::Hexadecimal), fit(a0),
            ],
        },
    });
    doc1.catalog_mut()?.set("Names", names1);
    doc1.catalog_mut()?
        .set("Dests", dictionary! { "home" => fit(a0) });
    let a_link1 = doc1.add_object(dictionary! {
        "Type" => "Annot", "Subtype" => "Link",
        "Rect" => vec![0.into(), 0.into(), 10.into(), 10.into()],
        "Dest" => Object::string_literal("shared"),
    });
    let a_link2 = doc1.add_object(dictionary! {
        "Type" => "Annot", "Subtype" => "Link",
        "Rect" => vec![0.into(), 0.into(), 10.into(), 10.into()],
        "Dest" => Object::Name(b"home".to_vec()),
    });
    doc1.get_dictionary_mut(a0)?.set(
        "Annots",
        vec![Object::Reference(a_link1), Object::Reference(a_link2)],
    );
    let o1_root = doc1.new_object_id();
    let o1_item = doc1.add_object(dictionary! {
        "Title" => Object::string_literal("Doc1"),
        "Parent" => o1_root,
        "Dest" => Object::string_literal("shared"),
    });
    doc1.set_object(
        o1_root,
        dictionary! { "Type" => "Outlines", "First" => o1_item, "Last" => o1_item, "Count" => 1 },
    );
    doc1.catalog_mut()?.set("Outlines", o1_root);

    // Document 2: 2 pages, collides on "shared", UTF-16BE "A", legacy "/home", plus "unique_b"
    let mut doc2 = base_document(2);
    let p2 = doc2.get_pages();
    let [b0, b1] = [p2[&1], p2[&2]];
    let names2 = doc2.add_object(dictionary! {
        "Dests" => dictionary! {
            "Names" => vec![
                Object::string_literal("shared"), fit(b0),
                Object::string_literal("unique_b"), fit(b1),
                Object::String(utf16_name.clone(), StringFormat::Hexadecimal), fit(b1),
            ],
        },
    });
    doc2.catalog_mut()?.set("Names", names2);
    doc2.catalog_mut()?
        .set("Dests", dictionary! { "home" => fit(b1) });
    let b_link_shared = doc2.add_object(dictionary! {
        "Type" => "Annot", "Subtype" => "Link",
        "Rect" => vec![0.into(), 0.into(), 10.into(), 10.into()],
        "A" => dictionary! { "S" => "GoTo", "D" => Object::string_literal("shared") },
    });
    let b_link_utf16 = doc2.add_object(dictionary! {
        "Type" => "Annot", "Subtype" => "Link",
        "Rect" => vec![0.into(), 0.into(), 10.into(), 10.into()],
        "Dest" => Object::String(utf16_name.clone(), StringFormat::Hexadecimal),
    });
    let b_link_legacy = doc2.add_object(dictionary! {
        "Type" => "Annot", "Subtype" => "Link",
        "Rect" => vec![0.into(), 0.into(), 10.into(), 10.into()],
        "A" => dictionary! { "S" => "GoTo", "D" => Object::Name(b"home".to_vec()) },
    });
    doc2.get_dictionary_mut(b0)?.set(
        "Annots",
        vec![
            Object::Reference(b_link_shared),
            Object::Reference(b_link_utf16),
            Object::Reference(b_link_legacy),
        ],
    );
    let o2_root = doc2.new_object_id();
    let o2_a = doc2.new_object_id();
    let o2_b = doc2.new_object_id();
    doc2.set_object(
        o2_a,
        dictionary! {
            "Title" => Object::string_literal("Doc2"),
            "Parent" => o2_root,
            "Next" => o2_b,
            "A" => dictionary! { "S" => "GoTo", "D" => Object::string_literal("shared") },
        },
    );
    doc2.set_object(
        o2_b,
        dictionary! {
            "Title" => Object::string_literal("Doc2 Legacy"),
            "Parent" => o2_root,
            "Prev" => o2_a,
            "Dest" => Object::Name(b"home".to_vec()),
        },
    );
    doc2.set_object(
        o2_root,
        dictionary! { "Type" => "Outlines", "First" => o2_a, "Last" => o2_b, "Count" => 2 },
    );
    doc2.catalog_mut()?.set("Outlines", o2_root);

    // Document 3: 1 page, collides on "shared" and "/home" again
    let mut doc3 = base_document(1);
    let c0 = doc3.get_pages()[&1];
    let names3 = doc3.add_object(dictionary! {
        "Dests" => dictionary! {
            "Names" => vec![Object::string_literal("shared"), fit(c0)],
        },
    });
    doc3.catalog_mut()?.set("Names", names3);
    doc3.catalog_mut()?
        .set("Dests", dictionary! { "home" => fit(c0) });
    let c_link = doc3.add_object(dictionary! {
        "Type" => "Annot", "Subtype" => "Link",
        "Rect" => vec![0.into(), 0.into(), 10.into(), 10.into()],
        "Dest" => Object::string_literal("shared"),
    });
    doc3.get_dictionary_mut(c0)?
        .set("Annots", vec![Object::Reference(c_link)]);
    let o3_root = doc3.new_object_id();
    let o3_item = doc3.add_object(dictionary! {
        "Title" => Object::string_literal("Doc3"),
        "Parent" => o3_root,
        "Dest" => Object::string_literal("shared"),
    });
    doc3.set_object(
        o3_root,
        dictionary! { "Type" => "Outlines", "First" => o3_item, "Last" => o3_item, "Count" => 1 },
    );
    doc3.catalog_mut()?.set("Outlines", o3_root);

    let e1 = LopdfEditor::from_bytes(&to_bytes(&mut doc1)?)?;
    let e2 = LopdfEditor::from_bytes(&to_bytes(&mut doc2)?)?;
    let e3 = LopdfEditor::from_bytes(&to_bytes(&mut doc3)?)?;

    let mut merged = LopdfEditor::merge(&[&e1, &e2, &e3])?;
    let out = save_and_validate(&mut merged, &dir.path().join("merged_collisions.pdf"))?;
    let out_pages = out.get_pages();
    let [op0, op1, op2, op3, op4] = [
        out_pages[&1],
        out_pages[&2],
        out_pages[&3],
        out_pages[&4],
        out_pages[&5],
    ];

    // Check Names/Dests entries are lexically sorted and conflict-free
    let tree_dests = read_tree_dests(&out)?;
    assert!(tree_dests.windows(2).all(|w| w[0].0 < w[1].0));
    let tree_map: BTreeMap<Vec<u8>, Object> = tree_dests.into_iter().collect();
    assert_eq!(tree_map.get(b"shared".as_slice()), Some(&fit(op0)));
    assert_eq!(tree_map.get(b"shared_2".as_slice()), Some(&fit(op1)));
    // Doc2 skipped shared_2 because Doc1 already owned it
    assert_eq!(tree_map.get(b"shared_3".as_slice()), Some(&fit(op2)));
    assert_eq!(tree_map.get(b"shared_4".as_slice()), Some(&fit(op4)));
    assert_eq!(tree_map.get(b"unique_b".as_slice()), Some(&fit(op3)));
    assert_eq!(tree_map.get(&utf16_name), Some(&fit(op0)));
    assert_eq!(tree_map.get(&utf16_suffixed), Some(&fit(op3)));

    // Check legacy Dests
    let legacy = read_legacy_dests(&out)?;
    assert_eq!(legacy.get(b"home".as_slice()), Some(&fit(op0)));
    assert_eq!(legacy.get(b"home_2".as_slice()), Some(&fit(op3)));
    assert_eq!(legacy.get(b"home_3".as_slice()), Some(&fit(op4)));

    // Check Doc2's rewritten links on op2 (b0)
    let b_annots = out
        .get_dictionary(op2)?
        .get_deref(b"Annots", &out)?
        .as_array()?;
    assert_eq!(b_annots.len(), 3);
    assert_eq!(
        out.dereference(&b_annots[0])?
            .1
            .as_dict()?
            .get_deref(b"A", &out)?
            .as_dict()?
            .get(b"D")?
            .as_str()?,
        b"shared_3"
    );
    assert_eq!(
        out.dereference(&b_annots[1])?
            .1
            .as_dict()?
            .get(b"Dest")?
            .as_str()?,
        utf16_suffixed.as_slice()
    );
    assert_eq!(
        out.dereference(&b_annots[2])?
            .1
            .as_dict()?
            .get_deref(b"A", &out)?
            .as_dict()?
            .get(b"D")?
            .as_name()?,
        b"home_2"
    );

    // Check Doc3's rewritten link on op4 (c0)
    let c_annots = out
        .get_dictionary(op4)?
        .get_deref(b"Annots", &out)?
        .as_array()?;
    assert_eq!(
        out.dereference(&c_annots[0])?
            .1
            .as_dict()?
            .get(b"Dest")?
            .as_str()?,
        b"shared_4"
    );

    // Check combined outlines and their rewritten targets
    let out_root = out.catalog()?.get(b"Outlines")?.as_reference()?;
    let top = outline_children(&out, out_root)?;
    assert_eq!(top.len(), 4);
    assert_eq!(
        out.get_dictionary(top[0])?.get(b"Dest")?.as_str()?,
        b"shared"
    );
    assert_eq!(
        out.get_dictionary(top[1])?
            .get_deref(b"A", &out)?
            .as_dict()?
            .get(b"D")?
            .as_str()?,
        b"shared_3"
    );
    assert_eq!(
        out.get_dictionary(top[2])?.get(b"Dest")?.as_name()?,
        b"home_2"
    );
    assert_eq!(
        out.get_dictionary(top[3])?.get(b"Dest")?.as_str()?,
        b"shared_4"
    );

    // Self-merge [&e3, &e3] must also deduplicate names and rewrite the 2nd copy
    let mut self_merged = LopdfEditor::merge(&[&e3, &e3])?;
    let self_out = save_and_validate(&mut self_merged, &dir.path().join("self_merged.pdf"))?;
    let sp = self_out.get_pages();
    let self_tree: BTreeMap<Vec<u8>, Object> = read_tree_dests(&self_out)?.into_iter().collect();
    assert_eq!(self_tree.get(b"shared".as_slice()), Some(&fit(sp[&1])));
    assert_eq!(self_tree.get(b"shared_2".as_slice()), Some(&fit(sp[&2])));
    let second_link = self_out
        .get_dictionary(sp[&2])?
        .get_deref(b"Annots", &self_out)?
        .as_array()?;
    assert_eq!(
        self_out
            .dereference(&second_link[0])?
            .1
            .as_dict()?
            .get(b"Dest")?
            .as_str()?,
        b"shared_2"
    );

    Ok(())
}

fn doc_with_page_labels() -> TestResult<Vec<u8>> {
    let mut doc = base_document(5);
    // Multi-level PageLabels tree:
    // 0: Cover (page 0)
    // 1: lowercase roman (pages 1, 2)
    // 3: decimal starting at 1 (pages 3, 4)
    let leaf1 = doc.add_object(dictionary! {
        "Nums" => vec![
            0.into(),
            dictionary! { "P" => Object::string_literal("Cover") }.into(),
            1.into(),
            dictionary! { "S" => "r" }.into(),
        ],
        "Limits" => vec![0.into(), 1.into()],
    });
    let leaf2 = doc.add_object(dictionary! {
        "Nums" => vec![
            3.into(),
            dictionary! { "S" => "D", "St" => 1 }.into(),
        ],
        "Limits" => vec![3.into(), 3.into()],
    });
    let page_labels = doc.add_object(dictionary! {
        "Kids" => vec![Object::Reference(leaf1), Object::Reference(leaf2)],
    });
    doc.catalog_mut()?.set("PageLabels", page_labels);
    to_bytes(&mut doc)
}

#[test]
fn page_labels_adjust_on_rotate_insert_delete_and_reorder() -> TestResult {
    let dir = tempfile::tempdir()?;
    let source = doc_with_page_labels()?;

    // 1. Rotate preserves valid PageLabels and Insert joins preceding range
    let mut editor = LopdfEditor::from_bytes(&source)?;
    editor.rotate_pages(&[0, 3], 90)?;
    // Insert at index 0 -> joins first range (Cover): [(0, Cover), (2, r), (4, D)]
    editor.insert_blank_page(0, BlankPageSize::MatchAdjacent)?;
    // Insert at index 2 (boundary right before r) -> joins preceding range (Cover): [(0, Cover), (3, r), (5, D)]
    editor.insert_blank_page(2, BlankPageSize::MatchAdjacent)?;
    // Insert at index 4 (inside r) -> joins preceding range (r): [(0, Cover), (3, r), (6, D)]
    editor.insert_blank_page(4, BlankPageSize::MatchAdjacent)?;
    // Insert at end (index 8) -> joins preceding range (D): [(0, Cover), (3, r), (6, D)]
    editor.insert_blank_page(8, BlankPageSize::MatchAdjacent)?;
    let out = save_and_validate(&mut editor, &dir.path().join("labels_insert.pdf"))?;
    let labels = read_page_labels(&out)?;
    assert_eq!(labels.len(), 3);
    assert_eq!(labels[0].0, 0);
    assert_eq!(labels[0].1.get(b"P")?.as_str()?, b"Cover");
    assert_eq!(labels[1].0, 3);
    assert_eq!(labels[1].1.get(b"S")?.as_name()?, b"r");
    assert_eq!(labels[2].0, 6);
    assert_eq!(labels[2].1.get(b"S")?.as_name()?, b"D");

    // 2. Delete trailing range (becomes out of range) and then delete first range
    let mut editor = LopdfEditor::from_bytes(&source)?;
    editor.delete_pages(&[3, 4])?;
    let out = save_and_validate(&mut editor, &dir.path().join("labels_del_tail.pdf"))?;
    let labels = read_page_labels(&out)?;
    assert_eq!(labels.len(), 2);
    assert_eq!(labels[0].0, 0);
    assert_eq!(labels[0].1.get(b"P")?.as_str()?, b"Cover");
    assert_eq!(labels[1].0, 1);
    assert_eq!(labels[1].1.get(b"S")?.as_name()?, b"r");

    editor.delete_pages(&[0])?;
    let out = save_and_validate(&mut editor, &dir.path().join("labels_del_head.pdf"))?;
    let labels = read_page_labels(&out)?;
    assert_eq!(labels.len(), 1);
    assert_eq!(labels[0].0, 0);
    assert_eq!(labels[0].1.get(b"S")?.as_name()?, b"r");

    // 3. Delete entire middle range -> trailing range shifts down
    let mut editor = LopdfEditor::from_bytes(&source)?;
    editor.delete_pages(&[1, 2])?;
    let out = save_and_validate(&mut editor, &dir.path().join("labels_del_mid.pdf"))?;
    let labels = read_page_labels(&out)?;
    assert_eq!(labels.len(), 2);
    assert_eq!(labels[0].0, 0);
    assert_eq!(labels[0].1.get(b"P")?.as_str()?, b"Cover");
    assert_eq!(labels[1].0, 1);
    assert_eq!(labels[1].1.get(b"S")?.as_name()?, b"D");

    // 4. Reorder sections: move body (3,4) before roman (1,2) and cover (0) to end
    let mut editor = LopdfEditor::from_bytes(&source)?;
    editor.reorder_pages(&[3, 4, 1, 2, 0])?;
    let out = save_and_validate(&mut editor, &dir.path().join("labels_reorder.pdf"))?;
    let labels = read_page_labels(&out)?;
    assert_eq!(labels.len(), 3);
    assert_eq!(labels[0].0, 0);
    assert_eq!(labels[0].1.get(b"S")?.as_name()?, b"D");
    assert_eq!(labels[1].0, 2);
    assert_eq!(labels[1].1.get(b"S")?.as_name()?, b"r");
    assert_eq!(labels[2].0, 4);
    assert_eq!(labels[2].1.get(b"P")?.as_str()?, b"Cover");

    Ok(())
}

#[test]
fn validation_rejects_out_of_range_page_labels_and_rotate_clamps_them() -> TestResult {
    let dir = tempfile::tempdir()?;
    let mut doc = base_document(2);
    doc.catalog_mut()?.set(
        "PageLabels",
        dictionary! {
            "Nums" => vec![
                0.into(), dictionary! { "S" => "D" }.into(),
                5.into(), dictionary! { "S" => "r" }.into(),
            ],
        },
    );
    let broken_path = dir.path().join("broken_labels.pdf");
    let raw = to_bytes(&mut doc)?;
    std::fs::write(&broken_path, &raw)?;
    assert!(matches!(
        engine_lopdf::validate(&broken_path),
        Err(EditError::InvalidPdf(_))
    ));

    // Rotate clamps out-of-range start index 5 so the saved PDF validates cleanly
    let mut editor = LopdfEditor::from_bytes(&raw)?;
    editor.rotate_pages(&[0], 90)?;
    let fixed = save_and_validate(&mut editor, &dir.path().join("fixed_labels.pdf"))?;
    let labels = read_page_labels(&fixed)?;
    assert_eq!(labels.len(), 1);
    assert_eq!(labels[0].0, 0);
    assert_eq!(labels[0].1.get(b"S")?.as_name()?, b"D");
    Ok(())
}

#[test]
fn extract_omits_empty_navigation_when_all_targets_are_excluded() -> TestResult {
    let dir = tempfile::tempdir()?;
    let mut doc = base_document(2);
    let pages = doc.get_pages();
    let [p0, p1] = [pages[&1], pages[&2]];

    let names = doc.add_object(dictionary! {
        "Dests" => dictionary! { "Names" => vec![Object::string_literal("only_p1"), fit(p1)] },
    });
    doc.catalog_mut()?.set("Names", names);
    doc.catalog_mut()?
        .set("Dests", dictionary! { "leg_p1" => fit(p1) });
    let link = doc.add_object(dictionary! {
        "Type" => "Annot", "Subtype" => "Link",
        "Rect" => vec![0.into(), 0.into(), 10.into(), 10.into()],
        "Dest" => Object::string_literal("only_p1"),
    });
    doc.get_dictionary_mut(p0)?
        .set("Annots", vec![Object::Reference(link)]);
    let o_root = doc.new_object_id();
    let o_item = doc.add_object(dictionary! {
        "Title" => Object::string_literal("Only P1"),
        "Parent" => o_root,
        "Dest" => fit(p1),
    });
    doc.set_object(
        o_root,
        dictionary! { "Type" => "Outlines", "First" => o_item, "Last" => o_item, "Count" => 1 },
    );
    doc.catalog_mut()?.set("Outlines", o_root);

    let editor = LopdfEditor::from_bytes(&to_bytes(&mut doc)?)?;
    let mut extracted = editor.extract_pages(&[0])?;
    let out = save_and_validate(&mut extracted, &dir.path().join("all_excluded.pdf"))?;
    let catalog = out.catalog()?;
    assert!(!catalog.has(b"Names"));
    assert!(!catalog.has(b"Dests"));
    assert!(!catalog.has(b"Outlines"));
    assert!(!out.get_dictionary(out.get_pages()[&1])?.has(b"Annots"));
    Ok(())
}

#[test]
fn merge_does_not_clobber_second_documents_own_suffixed_name() -> TestResult {
    let dir = tempfile::tempdir()?;

    // doc1 owns "sec"
    let mut doc1 = base_document(1);
    let a0 = doc1.get_pages()[&1];
    let names1 = doc1.add_object(dictionary! {
        "Dests" => dictionary! { "Names" => vec![Object::string_literal("sec"), fit(a0)] },
    });
    doc1.catalog_mut()?.set("Names", names1);

    // doc2 owns BOTH "sec" and "sec_2"
    let mut doc2 = base_document(2);
    let p2 = doc2.get_pages();
    let [b0, b1] = [p2[&1], p2[&2]];
    let names2 = doc2.add_object(dictionary! {
        "Dests" => dictionary! {
            "Names" => vec![
                Object::string_literal("sec"), fit(b0),
                Object::string_literal("sec_2"), fit(b1),
            ],
        },
    });
    doc2.catalog_mut()?.set("Names", names2);
    let link_sec = doc2.add_object(dictionary! {
        "Type" => "Annot", "Subtype" => "Link",
        "Rect" => vec![0.into(), 0.into(), 10.into(), 10.into()],
        "Dest" => Object::string_literal("sec"),
    });
    let link_sec_2 = doc2.add_object(dictionary! {
        "Type" => "Annot", "Subtype" => "Link",
        "Rect" => vec![0.into(), 0.into(), 10.into(), 10.into()],
        "Dest" => Object::string_literal("sec_2"),
    });
    doc2.get_dictionary_mut(b0)?.set(
        "Annots",
        vec![Object::Reference(link_sec), Object::Reference(link_sec_2)],
    );

    let e1 = LopdfEditor::from_bytes(&to_bytes(&mut doc1)?)?;
    let e2 = LopdfEditor::from_bytes(&to_bytes(&mut doc2)?)?;
    let mut merged = LopdfEditor::merge(&[&e1, &e2])?;
    let out = save_and_validate(&mut merged, &dir.path().join("no_clobber.pdf"))?;
    let op = out.get_pages();
    let map: BTreeMap<Vec<u8>, Object> = read_tree_dests(&out)?.into_iter().collect();
    assert_eq!(map.get(b"sec".as_slice()), Some(&fit(op[&1])));
    // doc2's own "sec_2" keeps its name; doc2's colliding "sec" gets "sec_3"
    assert_eq!(map.get(b"sec_2".as_slice()), Some(&fit(op[&3])));
    assert_eq!(map.get(b"sec_3".as_slice()), Some(&fit(op[&2])));

    let annots = out
        .get_dictionary(op[&2])?
        .get_deref(b"Annots", &out)?
        .as_array()?;
    assert_eq!(
        out.dereference(&annots[0])?
            .1
            .as_dict()?
            .get(b"Dest")?
            .as_str()?,
        b"sec_3"
    );
    assert_eq!(
        out.dereference(&annots[1])?
            .1
            .as_dict()?
            .get(b"Dest")?
            .as_str()?,
        b"sec_2"
    );
    Ok(())
}

#[test]
fn page_labels_reorder_preserves_within_range_offsets_when_split_or_reordered_internally(
) -> TestResult {
    let dir = tempfile::tempdir()?;

    // 1. Interleaving two ranges: [0: D St 1] (pages 0,1) and [2: r St 1] (pages 2,3)
    // Reordered to [0, 2, 1, 3] must produce 1, i, 2, ii (not 1, i, 1, i).
    let mut doc = base_document(4);
    doc.catalog_mut()?.set(
        "PageLabels",
        dictionary! {
            "Nums" => vec![
                0.into(), dictionary! { "S" => "D", "St" => 1 }.into(),
                2.into(), dictionary! { "S" => "r", "St" => 1 }.into(),
            ],
        },
    );
    let mut editor = LopdfEditor::from_bytes(&to_bytes(&mut doc)?)?;
    editor.reorder_pages(&[0, 2, 1, 3])?;
    let out = save_and_validate(&mut editor, &dir.path().join("labels_interleaved.pdf"))?;
    let labels = read_page_labels(&out)?;
    assert_eq!(labels.len(), 4);
    assert_eq!(labels[0].0, 0);
    assert_eq!(labels[0].1.get(b"S")?.as_name()?, b"D");
    assert_eq!(labels[0].1.get(b"St")?.as_i64()?, 1);
    assert_eq!(labels[1].0, 1);
    assert_eq!(labels[1].1.get(b"S")?.as_name()?, b"r");
    assert_eq!(labels[1].1.get(b"St")?.as_i64()?, 1);
    assert_eq!(labels[2].0, 2);
    assert_eq!(labels[2].1.get(b"S")?.as_name()?, b"D");
    assert_eq!(labels[2].1.get(b"St")?.as_i64()?, 2);
    assert_eq!(labels[3].0, 3);
    assert_eq!(labels[3].1.get(b"S")?.as_name()?, b"r");
    assert_eq!(labels[3].1.get(b"St")?.as_i64()?, 2);

    // 2. Intra-range reorder with prefix and non-1 /St:
    // [0: D, P "A-", St 10] (A-10, A-11, A-12) reordered to [2, 0, 1] -> A-12, A-10, A-11.
    let mut doc = base_document(3);
    doc.catalog_mut()?.set(
        "PageLabels",
        dictionary! {
            "Nums" => vec![
                0.into(),
                dictionary! {
                    "S" => "D",
                    "P" => Object::string_literal("A-"),
                    "St" => 10,
                }
                .into(),
            ],
        },
    );
    let mut editor = LopdfEditor::from_bytes(&to_bytes(&mut doc)?)?;
    editor.reorder_pages(&[2, 0, 1])?;
    let out = save_and_validate(&mut editor, &dir.path().join("labels_intra_range.pdf"))?;
    let labels = read_page_labels(&out)?;
    assert_eq!(labels.len(), 2);
    assert_eq!(labels[0].0, 0);
    assert_eq!(labels[0].1.get(b"S")?.as_name()?, b"D");
    assert_eq!(labels[0].1.get(b"P")?.as_str()?, b"A-");
    assert_eq!(labels[0].1.get(b"St")?.as_i64()?, 12);
    assert_eq!(labels[1].0, 1);
    assert_eq!(labels[1].1.get(b"S")?.as_name()?, b"D");
    assert_eq!(labels[1].1.get(b"P")?.as_str()?, b"A-");
    assert_eq!(labels[1].1.get(b"St")?.as_i64()?, 10);

    // 3. Implicit /St (= 1) split by reorder: [0: r] (i, ii, iii) -> [1, 2, 0] (ii, iii, i).
    let mut doc = base_document(3);
    doc.catalog_mut()?.set(
        "PageLabels",
        dictionary! {
            "Nums" => vec![0.into(), dictionary! { "S" => "r" }.into()],
        },
    );
    let mut editor = LopdfEditor::from_bytes(&to_bytes(&mut doc)?)?;
    editor.reorder_pages(&[1, 2, 0])?;
    let out = save_and_validate(&mut editor, &dir.path().join("labels_implicit_st.pdf"))?;
    let labels = read_page_labels(&out)?;
    assert_eq!(labels.len(), 2);
    assert_eq!(labels[0].0, 0);
    assert_eq!(labels[0].1.get(b"S")?.as_name()?, b"r");
    assert_eq!(labels[0].1.get(b"St")?.as_i64()?, 2);
    assert_eq!(labels[1].0, 2);
    assert_eq!(labels[1].1.get(b"S")?.as_name()?, b"r");
    assert!(labels[1].1.get(b"St").is_err());

    Ok(())
}

#[test]
fn indirect_kids_array_cycles_terminate_in_page_labels_tree_dests_and_validation() -> TestResult {
    let dir = tempfile::tempdir()?;

    // 1. PageLabels: direct dictionary inside an indirect /Kids array points back to the array.
    let mut doc = base_document(2);
    let kids_id = doc.new_object_id();
    doc.set_object(
        kids_id,
        Object::Array(vec![dictionary! {
            "Kids" => Object::Reference(kids_id),
            "Nums" => vec![0.into(), dictionary! { "S" => "D" }.into()],
        }
        .into()]),
    );
    doc.catalog_mut()?.set(
        "PageLabels",
        dictionary! { "Kids" => Object::Reference(kids_id) },
    );
    let raw = to_bytes(&mut doc)?;
    let broken_labels_path = dir.path().join("cyclic_page_labels_kids.pdf");
    std::fs::write(&broken_labels_path, &raw)?;
    assert!(matches!(
        engine_lopdf::validate(&broken_labels_path),
        Err(EditError::InvalidPdf(_))
    ));

    // All PageLabels-adjusting edits must terminate without hanging.
    let mut editor = LopdfEditor::from_bytes(&raw)?;
    editor.rotate_pages(&[0], 90)?;
    editor.reorder_pages(&[1, 0])?;
    editor.insert_blank_page(1, BlankPageSize::MatchAdjacent)?;
    editor.delete_pages(&[2])?;
    let out = save_and_validate(&mut editor, &dir.path().join("fixed_cyclic_labels.pdf"))?;
    let labels = read_page_labels(&out)?;
    assert!(!labels.is_empty());

    // 2. /Names/Dests: direct dictionary inside an indirect /Kids array points back to the array.
    let mut doc = base_document(2);
    let p0 = doc.get_pages()[&1];
    let dest_kids_id = doc.new_object_id();
    doc.set_object(
        dest_kids_id,
        Object::Array(vec![dictionary! {
            "Kids" => Object::Reference(dest_kids_id),
            "Names" => vec![Object::string_literal("ok_dest"), fit(p0)],
        }
        .into()]),
    );
    let names = doc.add_object(dictionary! {
        "Dests" => dictionary! { "Kids" => Object::Reference(dest_kids_id) },
    });
    doc.catalog_mut()?.set("Names", names);
    let raw = to_bytes(&mut doc)?;
    let broken_dests_path = dir.path().join("cyclic_dests_kids.pdf");
    std::fs::write(&broken_dests_path, &raw)?;
    assert!(matches!(
        engine_lopdf::validate(&broken_dests_path),
        Err(EditError::InvalidPdf(_))
    ));

    let editor = LopdfEditor::from_bytes(&raw)?;
    let mut extracted = editor.extract_pages(&[0])?;
    let out = save_and_validate(
        &mut extracted,
        &dir.path().join("extracted_cyclic_dests.pdf"),
    )?;
    let dests = read_tree_dests(&out)?;
    assert_eq!(dests.len(), 1);
    assert_eq!(dests[0].0, b"ok_dest");

    Ok(())
}

fn count_action_nodes(doc: &Document, obj: &Object) -> usize {
    let Ok((_, resolved)) = doc.dereference(obj) else {
        return 0;
    };
    match resolved {
        Object::Dictionary(dict) => {
            let mut count = 1;
            if let Ok(next) = dict.get(b"Next") {
                count += count_action_nodes(doc, next);
            }
            count
        }
        Object::Array(items) => items.iter().map(|item| count_action_nodes(doc, item)).sum(),
        _ => 0,
    }
}

#[test]
fn long_next_action_chain_and_shared_action_dag_terminate_within_bounds() -> TestResult {
    let dir = tempfile::tempdir()?;

    // 1. Long linear /Next chain (500 actions) must not overflow the stack.
    let mut doc = base_document(1);
    let p0 = doc.get_pages()[&1];
    let mut next_id = doc.add_object(dictionary! {
        "Type" => "Action",
        "S" => "URI",
        "URI" => Object::string_literal("https://example.test/499"),
    });
    for i in (0..499).rev() {
        next_id = doc.add_object(dictionary! {
            "Type" => "Action",
            "S" => "URI",
            "URI" => Object::string_literal(format!("https://example.test/{i}")),
            "Next" => next_id,
        });
    }
    let link = doc.add_object(dictionary! {
        "Type" => "Annot",
        "Subtype" => "Link",
        "Rect" => vec![0.into(), 0.into(), 10.into(), 10.into()],
        "A" => next_id,
    });
    doc.get_dictionary_mut(p0)?
        .set("Annots", vec![Object::Reference(link)]);

    let editor = LopdfEditor::from_bytes(&to_bytes(&mut doc)?)?;
    let mut extracted = editor.extract_pages(&[0])?;
    let out = save_and_validate(&mut extracted, &dir.path().join("long_next_chain.pdf"))?;
    let out_p0 = out.get_pages()[&1];
    let annots = out
        .get_dictionary(out_p0)?
        .get_deref(b"Annots", &out)?
        .as_array()?;
    let action = out.dereference(&annots[0])?.1.as_dict()?.get(b"A")?;
    let chain_count = count_action_nodes(&out, action);
    assert!(chain_count > 1 && chain_count <= 64);

    // 2. Exponential binary DAG (32 levels, 2^32 paths without cap) must terminate quickly.
    let mut doc = base_document(1);
    let p0 = doc.get_pages()[&1];
    let mut child_id = doc.add_object(dictionary! {
        "Type" => "Action",
        "S" => "URI",
        "URI" => Object::string_literal("https://example.test/leaf"),
    });
    for i in (0..32).rev() {
        child_id = doc.add_object(dictionary! {
            "Type" => "Action",
            "S" => "URI",
            "URI" => Object::string_literal(format!("https://example.test/dag/{i}")),
            "Next" => vec![Object::Reference(child_id), Object::Reference(child_id)],
        });
    }
    let link = doc.add_object(dictionary! {
        "Type" => "Annot",
        "Subtype" => "Link",
        "Rect" => vec![0.into(), 0.into(), 10.into(), 10.into()],
        "A" => child_id,
    });
    doc.get_dictionary_mut(p0)?
        .set("Annots", vec![Object::Reference(link)]);

    let editor = LopdfEditor::from_bytes(&to_bytes(&mut doc)?)?;
    let mut extracted = editor.extract_pages(&[0])?;
    let out = save_and_validate(&mut extracted, &dir.path().join("dag_next_action.pdf"))?;
    let out_p0 = out.get_pages()[&1];
    let annots = out
        .get_dictionary(out_p0)?
        .get_deref(b"Annots", &out)?
        .as_array()?;
    let action = out.dereference(&annots[0])?.1.as_dict()?.get(b"A")?;
    let dag_count = count_action_nodes(&out, action);
    assert!(dag_count > 1 && dag_count <= 256);

    Ok(())
}
