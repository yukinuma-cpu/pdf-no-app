use std::collections::HashSet;
use std::error::Error as StdError;
use std::io::Write;

use flate2::write::ZlibEncoder;
use flate2::Compression;
use lopdf::{
    dictionary, Dictionary, Document, EncryptionState, EncryptionVersion, Object, ObjectId,
    Permissions, Stream,
};
use pdf_optimize::{optimize, verify_pdf_equivalence, Error, Options};

type TestResult<T = ()> = Result<T, Box<dyn StdError>>;

fn save_classic_bytes(doc: &mut Document) -> TestResult<Vec<u8>> {
    doc.reference_table.cross_reference_type = lopdf::xref::XrefType::CrossReferenceTable;
    let mut bytes = Vec::new();
    doc.save_to(&mut bytes)?;
    Ok(bytes)
}

fn flate_with_level(data: &[u8], level: Compression) -> TestResult<Vec<u8>> {
    let mut encoder = ZlibEncoder::new(Vec::new(), level);
    encoder.write_all(data)?;
    Ok(encoder.finish()?)
}

fn base_single_page_doc(content_stream: Stream) -> (Document, ObjectId, ObjectId, ObjectId) {
    let mut doc = Document::with_version("1.4");
    let pages_id = doc.new_object_id();
    let font_id = doc.add_object(dictionary! {
        "Type" => "Font",
        "Subtype" => "Type1",
        "BaseFont" => "Helvetica",
    });
    let resources = dictionary! {
        "Font" => dictionary! { "F1" => font_id },
    };
    let content_id = doc.add_object(content_stream);
    let page_id = doc.add_object(dictionary! {
        "Type" => "Page",
        "Parent" => pages_id,
        "MediaBox" => vec![0.into(), 0.into(), 612.into(), 792.into()],
        "Resources" => resources,
        "Contents" => content_id,
    });
    doc.objects.insert(
        pages_id,
        dictionary! {
            "Type" => "Pages",
            "Kids" => vec![Object::Reference(page_id)],
            "Count" => 1,
        }
        .into(),
    );
    let catalog_id = doc.add_object(dictionary! {
        "Type" => "Catalog",
        "Pages" => pages_id,
    });
    doc.trailer.set("Root", catalog_id);
    (doc, catalog_id, page_id, content_id)
}

#[test]
fn recompresses_uncompressed_and_weakly_compressed_streams() -> TestResult {
    let repeated_ops = "BT /F1 12 Tf 72 720 Td (Hello lossless optimization!) Tj ET\n".repeat(120);
    let raw_bytes = repeated_ops.into_bytes();

    // Uncompressed content stream shrinks significantly.
    let (mut doc, _, _, _) =
        base_single_page_doc(Stream::new(Dictionary::new(), raw_bytes.clone()));
    let input = save_classic_bytes(&mut doc)?;

    let (output, report) = optimize(&input, Options::default())?;
    assert!(!report.kept_original);
    assert_eq!(report.input_size, input.len());
    assert_eq!(report.output_size, output.len());
    assert!(report.output_size < report.input_size);
    assert_eq!(report.recompressed_streams, 1);

    let reloaded = Document::load_mem(&output)?;
    assert_eq!(reloaded.get_pages().len(), 1);
    assert_eq!(engine_lopdf::validate_bytes(&output)?, 1);

    let dir = tempfile::tempdir()?;
    let out_path = dir.path().join("optimized.pdf");
    std::fs::write(&out_path, &output)?;
    assert_eq!(engine_lopdf::validate(&out_path)?, 1);

    // Weakly compressed (level 0 stored zlib) stream also recompresses and shrinks.
    let stored_zlib = flate_with_level(&raw_bytes, Compression::none())?;
    let mut weak_dict = Dictionary::new();
    weak_dict.set("Filter", "FlateDecode");
    let (mut weak_doc, _, _, _) = base_single_page_doc(Stream::new(weak_dict, stored_zlib));
    let weak_input = save_classic_bytes(&mut weak_doc)?;

    let (weak_out, weak_report) = optimize(&weak_input, Options::default())?;
    assert!(!weak_report.kept_original);
    assert!(weak_report.output_size < weak_report.input_size);
    assert_eq!(weak_report.recompressed_streams, 1);
    assert_eq!(engine_lopdf::validate_bytes(&weak_out)?, 1);
    Ok(())
}

#[test]
fn removes_unreferenced_objects_while_preserving_root_and_info() -> TestResult {
    let content = b"BT /F1 12 Tf 10 20 Td (Keep me) Tj ET".to_vec();
    let (mut doc, _, _, _) = base_single_page_doc(Stream::new(Dictionary::new(), content));

    // Reachable /Info dictionary must be kept.
    let info_id = doc.add_object(dictionary! {
        "Title" => Object::string_literal("Important Title"),
        "Author" => Object::string_literal("Author Name"),
    });
    doc.trailer.set("Info", info_id);

    // Add 3 unreferenced objects including a bulky unused stream.
    let _unused_dict = doc.add_object(dictionary! {
        "UnusedKey" => Object::string_literal("orphan dictionary"),
    });
    let _unused_array = doc.add_object(Object::Array(vec![1.into(), 2.into(), 3.into()]));
    let _unused_stream = doc.add_object(Stream::new(Dictionary::new(), vec![b'X'; 4096]));

    let input = save_classic_bytes(&mut doc)?;
    let (output, report) = optimize(&input, Options::default())?;

    assert!(!report.kept_original);
    assert_eq!(report.removed_objects, 3);
    assert!(report.output_size < report.input_size);

    let reloaded = Document::load_mem(&output)?;
    let info_ref = reloaded.trailer.get(b"Info")?.as_reference()?;
    let info = reloaded.get_dictionary(info_ref)?;
    assert_eq!(info.get(b"Title")?.as_str()?, b"Important Title");
    assert_eq!(engine_lopdf::validate_bytes(&output)?, 1);
    Ok(())
}

#[test]
fn deduplicates_identical_images_and_fonts_and_rewires_references() -> TestResult {
    let mut doc = Document::with_version("1.4");
    let pages_id = doc.new_object_id();

    // Two identical embedded font pipelines (FontFile2 + FontDescriptor + Widths + Font).
    let fake_ttf = [0x00, 0x01, 0x00, 0x00, b'T', b'E', b'S', b'T'].repeat(256);
    let make_font = |doc: &mut Document| -> ObjectId {
        let font_file = doc.add_object(Stream::new(
            dictionary! { "Length1" => fake_ttf.len() as i64 },
            fake_ttf.clone(),
        ));
        let descriptor = doc.add_object(dictionary! {
            "Type" => "FontDescriptor",
            "FontName" => "TestEmbeddedFont",
            "Flags" => 32,
            "FontBBox" => vec![0.into(), (-200).into(), 1000.into(), 800.into()],
            "ItalicAngle" => 0,
            "Ascent" => 800,
            "Descent" => -200,
            "CapHeight" => 700,
            "StemV" => 80,
            "FontFile2" => font_file,
        });
        let widths = doc.add_object(Object::Array(vec![500.into(), 600.into(), 550.into()]));
        doc.add_object(dictionary! {
            "Type" => "Font",
            "Subtype" => "TrueType",
            "BaseFont" => "TestEmbeddedFont",
            "FirstChar" => 65,
            "LastChar" => 67,
            "Widths" => widths,
            "FontDescriptor" => descriptor,
        })
    };

    let font_a = make_font(&mut doc);
    let font_b = make_font(&mut doc);
    assert_ne!(font_a, font_b);

    // Two identical Image XObjects + one image with identical bytes but different /Height (must stay distinct).
    let pixel_data = (0u8..=255).cycle().take(16 * 16 * 3).collect::<Vec<u8>>();
    let make_image = |doc: &mut Document, height: i64| -> ObjectId {
        doc.add_object(Stream::new(
            dictionary! {
                "Type" => "XObject",
                "Subtype" => "Image",
                "Width" => 16,
                "Height" => height,
                "ColorSpace" => "DeviceRGB",
                "BitsPerComponent" => 8,
            },
            pixel_data.clone(),
        ))
    };

    let img_a = make_image(&mut doc, 16);
    let img_b = make_image(&mut doc, 16);
    let img_distinct = make_image(&mut doc, 8);
    assert_ne!(img_a, img_b);

    let content1 = doc.add_object(Stream::new(
        Dictionary::new(),
        b"BT /F1 12 Tf 10 20 Td (ABC) Tj ET q 16 0 0 16 0 0 cm /Im1 Do Q".to_vec(),
    ));
    let content2 = doc.add_object(Stream::new(
        Dictionary::new(),
        b"BT /F1 12 Tf 10 20 Td (CBA) Tj ET q 16 0 0 16 0 0 cm /Im1 Do /Im2 Do Q".to_vec(),
    ));

    let page1 = doc.add_object(dictionary! {
        "Type" => "Page",
        "Parent" => pages_id,
        "MediaBox" => vec![0.into(), 0.into(), 612.into(), 792.into()],
        "Resources" => dictionary! {
            "Font" => dictionary! { "F1" => font_a },
            "XObject" => dictionary! { "Im1" => img_a },
        },
        "Contents" => content1,
    });
    let page2 = doc.add_object(dictionary! {
        "Type" => "Page",
        "Parent" => pages_id,
        "MediaBox" => vec![0.into(), 0.into(), 612.into(), 792.into()],
        "Resources" => dictionary! {
            "Font" => dictionary! { "F1" => font_b },
            "XObject" => dictionary! { "Im1" => img_b, "Im2" => img_distinct },
        },
        "Contents" => content2,
    });
    doc.objects.insert(
        pages_id,
        dictionary! {
            "Type" => "Pages",
            "Kids" => vec![Object::Reference(page1), Object::Reference(page2)],
            "Count" => 2,
        }
        .into(),
    );
    let catalog_id = doc.add_object(dictionary! {
        "Type" => "Catalog",
        "Pages" => pages_id,
    });
    doc.trailer.set("Root", catalog_id);

    let input = save_classic_bytes(&mut doc)?;
    let (output, report) = optimize(&input, Options::default())?;

    assert!(!report.kept_original);
    assert!(report.output_size < report.input_size);
    // FontFile2 + FontDescriptor + Widths + Font + Image = 5 deduplicated objects.
    assert!(
        report.deduplicated_objects >= 5,
        "expected >= 5 deduplicated objects, got {}",
        report.deduplicated_objects
    );

    let reloaded = Document::load_mem(&output)?;
    let pages: Vec<ObjectId> = reloaded.get_pages().values().copied().collect();
    assert_eq!(pages.len(), 2);

    let p1 = reloaded.get_dictionary(pages[0])?;
    let p2 = reloaded.get_dictionary(pages[1])?;
    let p1_res = p1.get_deref(b"Resources", &reloaded)?.as_dict()?;
    let p2_res = p2.get_deref(b"Resources", &reloaded)?.as_dict()?;

    let p1_font = p1_res
        .get_deref(b"Font", &reloaded)?
        .as_dict()?
        .get(b"F1")?
        .as_reference()?;
    let p2_font = p2_res
        .get_deref(b"Font", &reloaded)?
        .as_dict()?
        .get(b"F1")?
        .as_reference()?;
    assert_eq!(p1_font, p2_font, "identical fonts must share one ObjectId");

    let p1_im1 = p1_res
        .get_deref(b"XObject", &reloaded)?
        .as_dict()?
        .get(b"Im1")?
        .as_reference()?;
    let p2_xobj = p2_res.get_deref(b"XObject", &reloaded)?.as_dict()?;
    let p2_im1 = p2_xobj.get(b"Im1")?.as_reference()?;
    let p2_im2 = p2_xobj.get(b"Im2")?.as_reference()?;
    assert_eq!(p1_im1, p2_im1, "identical images must share one ObjectId");
    assert_ne!(
        p1_im1, p2_im2,
        "images with different dictionaries must stay distinct"
    );

    assert_eq!(engine_lopdf::validate_bytes(&output)?, 2);
    Ok(())
}

#[test]
fn leaves_jpeg_and_predictor_streams_untouched() -> TestResult {
    // Repetitive bytes that WOULD shrink dramatically if Flate-compressed,
    // proving these streams were genuinely skipped rather than merely failing a size check.
    let jpeg_payload = [0xFF, 0xD8, 0xFF, 0xE0]
        .into_iter()
        .chain(std::iter::repeat_n(0x42u8, 2048))
        .chain([0xFF, 0xD9])
        .collect::<Vec<u8>>();

    // A Flate stream with PNG predictor /DecodeParms (encoded at level 0 so recompression would shrink it if touched).
    let predictor_plain = [0u8, 10, 20, 30, 40].repeat(400);
    let predictor_encoded = flate_with_level(&predictor_plain, Compression::none())?;

    // Uncompressed content stream so overall PDF still shrinks (kept_original == false).
    let content_ops = "BT /F1 12 Tf 10 20 Td (Keep JPEG and Predictor!) Tj ET\n".repeat(120);
    let (mut doc, _, page_id, _) =
        base_single_page_doc(Stream::new(Dictionary::new(), content_ops.into_bytes()));

    let jpeg_id = doc.add_object(Stream::new(
        dictionary! {
            "Type" => "XObject",
            "Subtype" => "Image",
            "Width" => 32,
            "Height" => 32,
            "ColorSpace" => "DeviceRGB",
            "BitsPerComponent" => 8,
            "Filter" => "DCTDecode",
        },
        jpeg_payload.clone(),
    ));
    let predictor_id = doc.add_object(Stream::new(
        dictionary! {
            "Type" => "XObject",
            "Subtype" => "Image",
            "Width" => 4,
            "Height" => 400,
            "ColorSpace" => "DeviceGray",
            "BitsPerComponent" => 8,
            "Filter" => "FlateDecode",
            "DecodeParms" => dictionary! {
                "Predictor" => 12,
                "Colors" => 1,
                "BitsPerComponent" => 8,
                "Columns" => 4,
            },
        },
        predictor_encoded.clone(),
    ));
    let unknown_filter_payload = vec![b'Z'; 1024];
    let unknown_id = doc.add_object(Stream::new(
        dictionary! {
            "Filter" => "CustomVendorFilter",
        },
        unknown_filter_payload.clone(),
    ));

    let jpx_payload = [0x00, 0x00, 0x00, 0x0C, 0x6A, 0x50, 0x20, 0x20].repeat(256);
    let jbig2_payload = [0x97, 0x4A, 0x42, 0x32].repeat(512);
    let ccitt_payload = vec![0xAA; 2048];
    let jpx_id = doc.add_object(Stream::new(
        dictionary! {
            "Type" => "XObject",
            "Subtype" => "Image",
            "Width" => 16,
            "Height" => 16,
            "ColorSpace" => "DeviceRGB",
            "BitsPerComponent" => 8,
            "Filter" => "JPXDecode",
        },
        jpx_payload.clone(),
    ));
    let jbig2_id = doc.add_object(Stream::new(
        dictionary! {
            "Type" => "XObject",
            "Subtype" => "Image",
            "Width" => 16,
            "Height" => 16,
            "ColorSpace" => "DeviceGray",
            "BitsPerComponent" => 1,
            "Filter" => "JBIG2Decode",
        },
        jbig2_payload.clone(),
    ));
    let ccitt_id = doc.add_object(Stream::new(
        dictionary! {
            "Type" => "XObject",
            "Subtype" => "Image",
            "Width" => 16,
            "Height" => 16,
            "ColorSpace" => "DeviceGray",
            "BitsPerComponent" => 1,
            "Filter" => "CCITTFaxDecode",
        },
        ccitt_payload.clone(),
    ));

    let page_dict = doc.get_dictionary_mut(page_id)?;
    let res = page_dict.get_mut(b"Resources")?.as_dict_mut()?;
    res.set(
        "XObject",
        dictionary! {
            "ImJpeg" => jpeg_id,
            "ImJpx" => jpx_id,
            "ImJbig2" => jbig2_id,
            "ImCcitt" => ccitt_id,
            "ImPred" => predictor_id,
        },
    );
    res.set("ExtCustom", unknown_id);

    let input = save_classic_bytes(&mut doc)?;
    let (output, report) = optimize(&input, Options::default())?;

    assert!(!report.kept_original);
    // Only the uncompressed content stream should have been recompressed.
    assert_eq!(report.recompressed_streams, 1);

    let reloaded = Document::load_mem(&output)?;
    let out_page =
        reloaded.get_dictionary(*reloaded.get_pages().values().next().ok_or("no page")?)?;
    let out_res = out_page.get_deref(b"Resources", &reloaded)?.as_dict()?;
    let out_xobj = out_res.get_deref(b"XObject", &reloaded)?.as_dict()?;

    let out_jpeg = out_xobj.get_deref(b"ImJpeg", &reloaded)?.as_stream()?;
    assert_eq!(out_jpeg.dict.get(b"Filter")?.as_name()?, b"DCTDecode");
    assert_eq!(out_jpeg.content, jpeg_payload);

    let out_jpx = out_xobj.get_deref(b"ImJpx", &reloaded)?.as_stream()?;
    assert_eq!(out_jpx.dict.get(b"Filter")?.as_name()?, b"JPXDecode");
    assert_eq!(out_jpx.content, jpx_payload);

    let out_jbig2 = out_xobj.get_deref(b"ImJbig2", &reloaded)?.as_stream()?;
    assert_eq!(out_jbig2.dict.get(b"Filter")?.as_name()?, b"JBIG2Decode");
    assert_eq!(out_jbig2.content, jbig2_payload);

    let out_ccitt = out_xobj.get_deref(b"ImCcitt", &reloaded)?.as_stream()?;
    assert_eq!(out_ccitt.dict.get(b"Filter")?.as_name()?, b"CCITTFaxDecode");
    assert_eq!(out_ccitt.content, ccitt_payload);

    let out_pred = out_xobj.get_deref(b"ImPred", &reloaded)?.as_stream()?;
    assert_eq!(out_pred.dict.get(b"Filter")?.as_name()?, b"FlateDecode");
    assert!(out_pred.dict.has(b"DecodeParms"));
    assert_eq!(out_pred.content, predictor_encoded);

    let out_unknown = out_res.get_deref(b"ExtCustom", &reloaded)?.as_stream()?;
    assert_eq!(
        out_unknown.dict.get(b"Filter")?.as_name()?,
        b"CustomVendorFilter"
    );
    assert_eq!(out_unknown.content, unknown_filter_payload);

    assert_eq!(engine_lopdf::validate_bytes(&output)?, 1);
    Ok(())
}

#[test]
fn rejects_encrypted_and_digitally_signed_pdfs() -> TestResult {
    // 1. Encrypted PDF (with password).
    let (mut enc_doc, _, _, _) =
        base_single_page_doc(Stream::new(Dictionary::new(), b"BT ET".to_vec()));
    enc_doc.trailer.set(
        "ID",
        vec![
            Object::string_literal("0123456789abcdef"),
            Object::string_literal("0123456789abcdef"),
        ],
    );
    let state = EncryptionState::try_from(EncryptionVersion::V2 {
        document: &enc_doc,
        owner_password: "owner",
        user_password: "user",
        key_length: 16,
        permissions: Permissions::all(),
    })?;
    enc_doc.encrypt(&state)?;
    let enc_bytes = save_classic_bytes(&mut enc_doc)?;
    assert!(matches!(
        optimize(&enc_bytes, Options::default()),
        Err(Error::Encrypted)
    ));

    // 2. Encrypted PDF with empty user password (auto-decrypted by lopdf on load).
    let (mut empty_pw_doc, _, _, _) =
        base_single_page_doc(Stream::new(Dictionary::new(), b"BT ET".to_vec()));
    empty_pw_doc.trailer.set(
        "ID",
        vec![
            Object::string_literal("fedcba9876543210"),
            Object::string_literal("fedcba9876543210"),
        ],
    );
    let state_empty = EncryptionState::try_from(EncryptionVersion::V2 {
        document: &empty_pw_doc,
        owner_password: "owner",
        user_password: "",
        key_length: 16,
        permissions: Permissions::all(),
    })?;
    empty_pw_doc.encrypt(&state_empty)?;
    let empty_pw_bytes = save_classic_bytes(&mut empty_pw_doc)?;
    assert!(matches!(
        optimize(&empty_pw_bytes, Options::default()),
        Err(Error::Encrypted)
    ));

    // 3. Digitally signed PDF with /Type /Sig and /ByteRange.
    let (mut sig_doc, catalog_id, page_id, _) =
        base_single_page_doc(Stream::new(Dictionary::new(), b"BT ET".to_vec()));
    let sig_id = sig_doc.add_object(dictionary! {
        "Type" => "Sig",
        "Filter" => "Adobe.PPKLite",
        "ByteRange" => vec![0.into(), 100.into(), 200.into(), 300.into()],
        "Contents" => Object::String(vec![0u8; 32], lopdf::StringFormat::Hexadecimal),
    });
    let field_id = sig_doc.add_object(dictionary! {
        "Type" => "Annot",
        "Subtype" => "Widget",
        "FT" => "Sig",
        "T" => Object::string_literal("Signature1"),
        "V" => sig_id,
        "P" => page_id,
        "Rect" => vec![0.into(), 0.into(), 0.into(), 0.into()],
    });
    sig_doc
        .get_dictionary_mut(page_id)?
        .set("Annots", vec![Object::Reference(field_id)]);
    sig_doc.get_dictionary_mut(catalog_id)?.set(
        "AcroForm",
        dictionary! {
            "Fields" => vec![Object::Reference(field_id)],
            "SigFlags" => 3,
        },
    );
    let sig_bytes = save_classic_bytes(&mut sig_doc)?;
    assert!(matches!(
        optimize(&sig_bytes, Options::default()),
        Err(Error::DigitallySigned)
    ));

    // 4. Digitally signed PDF with /ByteRange omitting optional /Type /Sig.
    let (mut sig_no_type, catalog_id2, _, _) =
        base_single_page_doc(Stream::new(Dictionary::new(), b"BT ET".to_vec()));
    let sig_id2 = sig_no_type.add_object(dictionary! {
        "Filter" => "Adobe.PPKLite",
        "ByteRange" => vec![0.into(), 50.into(), 100.into(), 150.into()],
    });
    sig_no_type
        .get_dictionary_mut(catalog_id2)?
        .set("CustomSig", sig_id2);
    let sig_bytes2 = save_classic_bytes(&mut sig_no_type)?;
    assert!(matches!(
        optimize(&sig_bytes2, Options::default()),
        Err(Error::DigitallySigned)
    ));
    Ok(())
}

#[test]
fn preserves_or_strips_metadata_and_piece_info_per_options() -> TestResult {
    let content = "BT /F1 12 Tf 10 20 Td (Metadata test) Tj ET\n".repeat(100);
    let (mut doc, catalog_id, page_id, _) =
        base_single_page_doc(Stream::new(Dictionary::new(), content.into_bytes()));

    let info_id = doc.add_object(dictionary! {
        "Title" => Object::string_literal("Doc Info Kept"),
    });
    doc.trailer.set("Info", info_id);

    let xmp_xml = format!(
        "<?xpacket begin=''?><x:xmpmeta>{}</x:xmpmeta><?xpacket end='w'?>",
        "<rdf:li>padding</rdf:li>".repeat(150)
    );
    let metadata_id = doc.add_object(Stream::new(
        dictionary! {
            "Type" => "Metadata",
            "Subtype" => "XML",
        },
        xmp_xml.into_bytes(),
    ));
    let piece_payload = doc.add_object(Stream::new(Dictionary::new(), vec![b'P'; 3072]));
    let piece_info = dictionary! {
        "MyApp" => dictionary! {
            "Private" => piece_payload,
        },
    };

    doc.get_dictionary_mut(catalog_id)?
        .set("Metadata", metadata_id);
    doc.get_dictionary_mut(page_id)?
        .set("PieceInfo", piece_info);

    let input = save_classic_bytes(&mut doc)?;

    // Default: both /Metadata and /PieceInfo are preserved.
    let (kept_out, kept_report) = optimize(&input, Options::default())?;
    assert!(!kept_report.kept_original);
    let kept_doc = Document::load_mem(&kept_out)?;
    assert!(kept_doc.catalog()?.has(b"Metadata"));
    let kept_page =
        kept_doc.get_dictionary(*kept_doc.get_pages().values().next().ok_or("no page")?)?;
    assert!(kept_page.has(b"PieceInfo"));
    assert!(kept_doc.trailer.has(b"Info"));

    // strip_metadata only: /Metadata removed, /PieceInfo and /Info kept.
    let (no_meta_out, no_meta_report) = optimize(
        &input,
        Options {
            strip_metadata: true,
            ..Options::default()
        },
    )?;
    assert!(!no_meta_report.kept_original);
    assert!(no_meta_report.removed_objects >= 1);
    let no_meta_doc = Document::load_mem(&no_meta_out)?;
    assert!(!no_meta_doc.catalog()?.has(b"Metadata"));
    let no_meta_page =
        no_meta_doc.get_dictionary(*no_meta_doc.get_pages().values().next().ok_or("no page")?)?;
    assert!(no_meta_page.has(b"PieceInfo"));
    assert!(no_meta_doc.trailer.has(b"Info"));
    assert_eq!(engine_lopdf::validate_bytes(&no_meta_out)?, 1);

    // strip_piece_info only: /PieceInfo removed, /Metadata and /Info kept.
    let (no_piece_out, no_piece_report) = optimize(
        &input,
        Options {
            strip_piece_info: true,
            ..Options::default()
        },
    )?;
    assert!(!no_piece_report.kept_original);
    assert!(no_piece_report.removed_objects >= 1);
    let no_piece_doc = Document::load_mem(&no_piece_out)?;
    assert!(no_piece_doc.catalog()?.has(b"Metadata"));
    let no_piece_page =
        no_piece_doc.get_dictionary(*no_piece_doc.get_pages().values().next().ok_or("no page")?)?;
    assert!(!no_piece_page.has(b"PieceInfo"));
    assert!(no_piece_doc.trailer.has(b"Info"));
    assert_eq!(engine_lopdf::validate_bytes(&no_piece_out)?, 1);

    // Both stripped should be smaller than keeping both.
    let (both_out, _) = optimize(
        &input,
        Options {
            strip_metadata: true,
            strip_piece_info: true,
            ..Options::default()
        },
    )?;
    assert!(both_out.len() < kept_out.len());
    assert_eq!(engine_lopdf::validate_bytes(&both_out)?, 1);
    Ok(())
}

#[test]
fn detects_intentional_content_and_structure_corruption() -> TestResult {
    let original_ops = b"BT /F1 12 Tf 10 20 Td (Exact Content) Tj ET".to_vec();
    let (mut doc1, _, _, content_id) =
        base_single_page_doc(Stream::new(Dictionary::new(), original_ops.clone()));
    let original_bytes = save_classic_bytes(&mut doc1)?;

    // Valid optimized PDF passes equivalence check.
    let (optimized, _) = optimize(&original_bytes, Options::default())?;
    verify_pdf_equivalence(&original_bytes, &optimized, 1024 * 1024)?;

    // 1. Alter one byte of /Contents -> ContentMismatch.
    let mut tampered = doc1.clone();
    tampered.objects.insert(
        content_id,
        Stream::new(
            Dictionary::new(),
            b"BT /F1 12 Tf 10 20 Td (Exact ContenT) Tj ET".to_vec(),
        )
        .into(),
    );
    let tampered_bytes = save_classic_bytes(&mut tampered)?;
    assert!(matches!(
        verify_pdf_equivalence(&original_bytes, &tampered_bytes, 1024 * 1024),
        Err(Error::ContentMismatch(_))
    ));

    // 2. Corrupt Flate stream in /Contents -> ContentMismatch (never silently accepted).
    let mut corrupt_flate = doc1.clone();
    corrupt_flate.objects.insert(
        content_id,
        Stream::new(
            dictionary! { "Filter" => "FlateDecode" },
            vec![0x78, 0x9C, 0xFF, 0xFF, 0x00, 0x01],
        )
        .into(),
    );
    let corrupt_flate_bytes = save_classic_bytes(&mut corrupt_flate)?;
    assert!(matches!(
        verify_pdf_equivalence(&original_bytes, &corrupt_flate_bytes, 1024 * 1024),
        Err(Error::ContentMismatch(_))
    ));

    // 3. Different page count -> ContentMismatch.
    let mut two_page = Document::with_version("1.4");
    let pages_id = two_page.new_object_id();
    let c1 = two_page.add_object(Stream::new(Dictionary::new(), original_ops.clone()));
    let c2 = two_page.add_object(Stream::new(Dictionary::new(), original_ops));
    let p1 = two_page.add_object(dictionary! {
        "Type" => "Page",
        "Parent" => pages_id,
        "MediaBox" => vec![0.into(), 0.into(), 612.into(), 792.into()],
        "Contents" => c1,
    });
    let p2 = two_page.add_object(dictionary! {
        "Type" => "Page",
        "Parent" => pages_id,
        "MediaBox" => vec![0.into(), 0.into(), 612.into(), 792.into()],
        "Contents" => c2,
    });
    two_page.objects.insert(
        pages_id,
        dictionary! {
            "Type" => "Pages",
            "Kids" => vec![Object::Reference(p1), Object::Reference(p2)],
            "Count" => 2,
        }
        .into(),
    );
    let cat = two_page.add_object(dictionary! { "Type" => "Catalog", "Pages" => pages_id });
    two_page.trailer.set("Root", cat);
    let two_page_bytes = save_classic_bytes(&mut two_page)?;
    assert!(matches!(
        verify_pdf_equivalence(&original_bytes, &two_page_bytes, 1024 * 1024),
        Err(Error::ContentMismatch(_))
    ));

    // 4. Truncated/broken PDF -> ValidationFailed.
    let truncated = &original_bytes[..original_bytes.len() / 2];
    assert!(matches!(
        verify_pdf_equivalence(&original_bytes, truncated, 1024 * 1024),
        Err(Error::ValidationFailed(_))
    ));
    Ok(())
}

#[test]
fn returns_original_bytes_when_optimized_output_would_be_larger() -> TestResult {
    // Hand-craft a minimal compact valid PDF (no binary comment line, minimal whitespace)
    // so lopdf's serialization (which adds binary marker + formatting) is strictly larger.
    let mut pdf = Vec::new();
    pdf.extend_from_slice(b"%PDF-1.4\n");
    let off1 = pdf.len();
    pdf.extend_from_slice(b"1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n");
    let off2 = pdf.len();
    pdf.extend_from_slice(b"2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj\n");
    let off3 = pdf.len();
    pdf.extend_from_slice(b"3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 10 10]>>endobj\n");
    let xref_off = pdf.len();
    pdf.extend_from_slice(
        format!(
            "xref\n0 4\n0000000000 65535 f \n{off1:010} 00000 n \n{off2:010} 00000 n \n{off3:010} 00000 n \ntrailer<</Size 4/Root 1 0 R>>\nstartxref\n{xref_off}\n%%EOF"
        )
        .as_bytes(),
    );

    // Ensure hand-crafted PDF is valid first.
    assert_eq!(engine_lopdf::validate_bytes(&pdf)?, 1);

    let (output, report) = optimize(&pdf, Options::default())?;
    assert!(report.kept_original);
    assert_eq!(output, pdf);
    assert_eq!(report.input_size, pdf.len());
    assert_eq!(report.output_size, pdf.len());
    assert_eq!(report.removed_objects, 0);
    assert_eq!(report.recompressed_streams, 0);
    assert_eq!(report.deduplicated_objects, 0);
    Ok(())
}

#[test]
fn saves_multi_object_pdf_with_object_streams_and_xref_stream() -> TestResult {
    let mut doc = Document::with_version("1.4");
    let pages_id = doc.new_object_id();
    let mut kids = Vec::new();
    for i in 0..20 {
        let font = doc.add_object(dictionary! {
            "Type" => "Font",
            "Subtype" => "Type1",
            "BaseFont" => format!("Font{i}"),
        });
        let content = doc.add_object(Stream::new(
            Dictionary::new(),
            format!("BT /F1 12 Tf 10 20 Td (Page {i} text content) Tj ET").into_bytes(),
        ));
        let page = doc.add_object(dictionary! {
            "Type" => "Page",
            "Parent" => pages_id,
            "MediaBox" => vec![0.into(), 0.into(), 612.into(), 792.into()],
            "Resources" => dictionary! { "Font" => dictionary! { "F1" => font } },
            "Contents" => content,
        });
        kids.push(Object::Reference(page));
    }
    doc.objects.insert(
        pages_id,
        dictionary! {
            "Type" => "Pages",
            "Kids" => kids,
            "Count" => 20,
        }
        .into(),
    );
    let catalog = doc.add_object(dictionary! { "Type" => "Catalog", "Pages" => pages_id });
    doc.trailer.set("Root", catalog);

    let input = save_classic_bytes(&mut doc)?;
    let (output, report) = optimize(&input, Options::default())?;

    assert!(!report.kept_original);
    assert!(report.output_size < report.input_size);

    let reloaded = Document::load_mem(&output)?;
    assert_eq!(reloaded.get_pages().len(), 20);
    assert!(matches!(
        reloaded.reference_table.cross_reference_type,
        lopdf::xref::XrefType::CrossReferenceStream
    ));
    let has_objstm = reloaded
        .objects
        .values()
        .any(|obj| matches!(obj.type_name(), Ok(b"ObjStm")));
    assert!(has_objstm, "expected PDF 1.5 ObjStm in optimized output");

    // Re-optimizing an already-optimized ObjStm/XRef PDF must not miscount structural streams.
    let (_, report2) = optimize(&output, Options::default())?;
    assert_eq!(report2.removed_objects, 0);

    // Every page must stay distinct and valid under engine_lopdf.
    let unique_pages: HashSet<ObjectId> = reloaded.get_pages().values().copied().collect();
    assert_eq!(unique_pages.len(), 20);
    assert_eq!(engine_lopdf::validate_bytes(&output)?, 20);
    Ok(())
}

#[test]
fn guards_against_decompression_bombs() -> TestResult {
    // 200 KiB of zeros compresses to ~250 bytes of Flate data (huge expansion ratio).
    let bomb_plain = vec![b' '; 200 * 1024];
    let bomb_compressed = flate_with_level(&bomb_plain, Compression::best())?;
    assert!(bomb_compressed.len() < 1024);

    let (mut doc, _, _, _) = base_single_page_doc(Stream::new(
        dictionary! { "Filter" => "FlateDecode" },
        bomb_compressed,
    ));
    let input = save_classic_bytes(&mut doc)?;

    let err = optimize(
        &input,
        Options {
            max_stream_decompressed_bytes: 16 * 1024,
            ..Options::default()
        },
    );
    assert!(matches!(
        err,
        Err(Error::DecompressionLimitExceeded { limit: 16384 })
    ));

    // Also guard against a non-content stream bomb (e.g. Form XObject) during recompression.
    let bomb_xobj_compressed = flate_with_level(&bomb_plain, Compression::best())?;
    let (mut doc2, _, page_id2, _) =
        base_single_page_doc(Stream::new(Dictionary::new(), b"BT ET".to_vec()));
    let xobj_id = doc2.add_object(Stream::new(
        dictionary! {
            "Type" => "XObject",
            "Subtype" => "Form",
            "BBox" => vec![0.into(), 0.into(), 10.into(), 10.into()],
            "Filter" => "FlateDecode",
        },
        bomb_xobj_compressed,
    ));
    doc2.get_dictionary_mut(page_id2)?
        .get_mut(b"Resources")?
        .as_dict_mut()?
        .set("XObject", dictionary! { "FmBomb" => xobj_id });
    let input2 = save_classic_bytes(&mut doc2)?;
    let err2 = optimize(
        &input2,
        Options {
            max_stream_decompressed_bytes: 16 * 1024,
            ..Options::default()
        },
    );
    assert!(matches!(
        err2,
        Err(Error::DecompressionLimitExceeded { limit: 16384 })
    ));
    Ok(())
}

#[test]
fn leaves_incompressible_streams_unmodified_and_handles_array_contents() -> TestResult {
    // High-entropy pseudo-random bytes that cannot shrink under Flate compression.
    let mut state = 0x1234_5678_9ABC_DEF0u64;
    let mut random_bytes = Vec::with_capacity(512);
    for _ in 0..512 {
        state = state
            .wrapping_mul(6_364_136_223_846_793_005)
            .wrapping_add(1_442_695_040_888_963_407);
        random_bytes.push((state >> 56) as u8);
    }

    let mut doc = Document::with_version("1.4");
    let pages_id = doc.new_object_id();
    let font_id = doc.add_object(dictionary! {
        "Type" => "Font",
        "Subtype" => "Type1",
        "BaseFont" => "Helvetica",
    });
    let incompressible_id = doc.add_object(Stream::new(Dictionary::new(), random_bytes.clone()));
    let part1 = doc.add_object(Stream::new(
        Dictionary::new(),
        "BT /F1 12 Tf 10 20 Td (Part 1) Tj ET\n"
            .repeat(40)
            .into_bytes(),
    ));
    let part2 = doc.add_object(Stream::new(
        Dictionary::new(),
        "BT /F1 12 Tf 10 40 Td (Part 2) Tj ET\n"
            .repeat(40)
            .into_bytes(),
    ));
    let page_id = doc.add_object(dictionary! {
        "Type" => "Page",
        "Parent" => pages_id,
        "MediaBox" => vec![0.into(), 0.into(), 612.into(), 792.into()],
        "Resources" => dictionary! {
            "Font" => dictionary! { "F1" => font_id },
            "ExtraData" => incompressible_id,
        },
        "Contents" => vec![Object::Reference(part1), Object::Reference(part2)],
    });
    doc.objects.insert(
        pages_id,
        dictionary! {
            "Type" => "Pages",
            "Kids" => vec![Object::Reference(page_id)],
            "Count" => 1,
        }
        .into(),
    );
    let catalog = doc.add_object(dictionary! { "Type" => "Catalog", "Pages" => pages_id });
    doc.trailer.set("Root", catalog);

    let input = save_classic_bytes(&mut doc)?;
    let (output, report) = optimize(&input, Options::default())?;
    assert!(!report.kept_original);
    // Only part1 and part2 should be recompressed; incompressible_id stays uncompressed.
    assert_eq!(report.recompressed_streams, 2);

    let reloaded = Document::load_mem(&output)?;
    let out_page =
        reloaded.get_dictionary(*reloaded.get_pages().values().next().ok_or("no page")?)?;
    let extra = out_page
        .get_deref(b"Resources", &reloaded)?
        .as_dict()?
        .get_deref(b"ExtraData", &reloaded)?
        .as_stream()?;
    assert!(!extra.dict.has(b"Filter"));
    assert_eq!(extra.content, random_bytes);
    assert_eq!(engine_lopdf::validate_bytes(&output)?, 1);
    Ok(())
}

#[test]
fn preserves_catalog_trees_and_detects_corrupted_form() -> TestResult {
    let (mut input_doc, catalog, page, _) =
        base_single_page_doc(Stream::new(Dictionary::new(), b"/Fm Do\n".repeat(2048)));
    let form = input_doc.add_object(Stream::new(
        dictionary! {
            "Type" => "XObject", "Subtype" => "Form", "OC" => Object::Null,
            "BBox" => vec![0.into(), 0.into(), 10.into(), 10.into()],
        },
        b"q Q\n".repeat(2048),
    ));
    let group = input_doc.add_object(dictionary! {
        "Type" => "OCG", "Name" => Object::string_literal("Layer"),
    });
    input_doc
        .get_object_mut(form)?
        .as_stream_mut()?
        .dict
        .set("OC", group);
    let resources = dictionary! { "XObject" => dictionary! { "Fm" => form } };
    let field = input_doc.add_object(dictionary! {
        "Type" => "Annot", "Subtype" => "Widget", "FT" => "Tx",
        "T" => Object::string_literal("Field"), "P" => page,
        "Rect" => vec![0.into(), 0.into(), 10.into(), 10.into()],
        "AP" => dictionary! { "N" => form },
    });
    let page_dict = input_doc.get_dictionary_mut(page)?;
    page_dict.set("Resources", resources.clone());
    page_dict.set("Annots", vec![Object::Reference(field)]);

    let xfa = input_doc.add_object(Stream::new(Dictionary::new(), b"<template/>".to_vec()));
    let acroform = input_doc.add_object(dictionary! {
        "Fields" => vec![Object::Reference(field)], "DR" => resources,
        "XFA" => vec![Object::string_literal("template"), Object::Reference(xfa)],
    });
    let destination = vec![Object::Reference(page), Object::Name(b"Fit".to_vec())];
    let dests = input_doc.add_object(dictionary! {
        "Names" => vec![Object::string_literal("destination"), Object::Array(destination.clone())],
    });
    let embedded = input_doc.add_object(Stream::new(
        dictionary! { "Type" => "EmbeddedFile" },
        b"attachment\n".repeat(1024),
    ));
    let filespec = input_doc.add_object(dictionary! {
        "Type" => "Filespec", "F" => Object::string_literal("attachment.txt"),
        "EF" => dictionary! { "F" => embedded },
    });
    let embedded_files = input_doc.add_object(dictionary! {
        "Names" => vec![Object::string_literal("attachment.txt"), Object::Reference(filespec)],
    });
    let names =
        input_doc.add_object(dictionary! { "Dests" => dests, "EmbeddedFiles" => embedded_files });
    let ocprops = input_doc.add_object(dictionary! {
        "OCGs" => vec![Object::Reference(group)],
        "D" => dictionary! { "Order" => vec![Object::Reference(group)] },
    });
    let structure = input_doc.new_object_id();
    let element = input_doc.add_object(dictionary! {
        "Type" => "StructElem", "S" => "Document", "P" => structure, "Pg" => page,
    });
    input_doc.objects.insert(
        structure,
        dictionary! { "Type" => "StructTreeRoot", "K" => element }.into(),
    );
    let outlines = input_doc.new_object_id();
    let item = input_doc.add_object(dictionary! {
        "Title" => Object::string_literal("Bookmark"), "Parent" => outlines, "Dest" => destination,
    });
    input_doc.objects.insert(
        outlines,
        dictionary! {
            "Type" => "Outlines", "First" => item, "Last" => item, "Count" => 1,
        }
        .into(),
    );
    let input_catalog = input_doc.get_dictionary_mut(catalog)?;
    input_catalog.set("AcroForm", acroform);
    input_catalog.set("Names", names);
    input_catalog.set("OCProperties", ocprops);
    input_catalog.set("StructTreeRoot", structure);
    input_catalog.set("Outlines", outlines);

    let input = save_classic_bytes(&mut input_doc)?;
    let (output, report) = optimize(&input, Options::default())?;
    assert!(!report.kept_original);
    assert!(report.recompressed_streams >= 3);
    verify_pdf_equivalence(&input, &output, 1024 * 1024)?;

    let mut optimized = Document::load_mem(&output)?;
    let catalog = optimized.catalog()?;
    let acroform = catalog.get_deref(b"AcroForm", &optimized)?.as_dict()?;
    let (_, field) = optimized.dereference(&acroform.get(b"Fields")?.as_array()?[0])?;
    let appearance = field
        .as_dict()?
        .get(b"AP")?
        .as_dict()?
        .get(b"N")?
        .as_reference()?;
    let resource_form = acroform
        .get(b"DR")?
        .as_dict()?
        .get(b"XObject")?
        .as_dict()?
        .get(b"Fm")?
        .as_reference()?;
    assert_eq!(appearance, resource_form);
    let (_, xfa) = optimized.dereference(&acroform.get(b"XFA")?.as_array()?[1])?;
    assert_eq!(xfa.as_stream()?.content, b"<template/>");

    let names = catalog.get_deref(b"Names", &optimized)?.as_dict()?;
    let dests = names.get_deref(b"Dests", &optimized)?.as_dict()?;
    let page_ref = &dests.get(b"Names")?.as_array()?[1].as_array()?[0];
    assert!(optimized
        .dereference(page_ref)?
        .1
        .as_dict()?
        .has_type(b"Page"));
    let files = names.get_deref(b"EmbeddedFiles", &optimized)?.as_dict()?;
    let (_, filespec) = optimized.dereference(&files.get(b"Names")?.as_array()?[1])?;
    assert!(filespec
        .as_dict()?
        .get(b"EF")?
        .as_dict()?
        .get_deref(b"F", &optimized)?
        .as_stream()?
        .dict
        .has_type(b"EmbeddedFile"));
    let ocprops = catalog.get_deref(b"OCProperties", &optimized)?.as_dict()?;
    let (_, group) = optimized.dereference(&ocprops.get(b"OCGs")?.as_array()?[0])?;
    assert!(group.as_dict()?.has_type(b"OCG"));
    let structure = catalog
        .get_deref(b"StructTreeRoot", &optimized)?
        .as_dict()?;
    let element = structure.get_deref(b"K", &optimized)?.as_dict()?;
    assert!(element
        .get_deref(b"P", &optimized)?
        .as_dict()?
        .has_type(b"StructTreeRoot"));
    let outlines = catalog.get_deref(b"Outlines", &optimized)?.as_dict()?;
    assert_eq!(outlines.get(b"First")?, outlines.get(b"Last")?);
    assert_eq!(
        outlines
            .get_deref(b"First", &optimized)?
            .as_dict()?
            .get(b"Dest")?
            .as_array()?[0],
        *page_ref
    );

    let stream = optimized.get_object_mut(resource_form)?.as_stream_mut()?;
    stream.dict.remove(b"Filter");
    stream.set_content(b"q 1 0 0 1 2 3 cm Q".to_vec());
    let corrupted = save_classic_bytes(&mut optimized)?;
    assert!(matches!(
        verify_pdf_equivalence(&input, &corrupted, 1024 * 1024),
        Err(Error::ContentMismatch(_))
    ));
    Ok(())
}
