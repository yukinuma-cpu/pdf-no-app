use std::{env, error::Error, fs, path::PathBuf};

use annotations::encoding::encode_pdf_text_string;
use forms::FormDocument;
use lopdf::{dictionary, Dictionary, Document, Object, ObjectId};

const PAGE1_BOX: [i32; 4] = [0, 0, 420, 560];
const PAGE2_BOX: [i32; 4] = [0, 0, 320, 420];
const DEFAULT_DA: &str = "/Helv 12 Tf 0 g";
const SINGLE_TEXT: &str = "日本語テスト ABC123 𠮷";
const MULTILINE_TEXT: &str = "1行目テスト\n2行目日本語";
const COMB_TEXT: &str = "A1日本B2";
const RIGHT_TEXT: &str = "右寄せ 123";
const MK_ROT_TEXT: &str = "回転欄テスト";
const ROT_PAGE_TEXT: &str = "回転ページ欄";

struct ManifestEntry {
    sample: &'static str,
    name: &'static str,
    kind: &'static str,
    expected_value: &'static str,
    expected_display: Option<&'static str>,
    widget_state: Option<&'static str>,
    page: u32,
    crop_box: [i32; 4],
    rotation: i32,
    field_rotation: i32,
    alignment: i32,
    rect: [i32; 4],
    expect_ink: bool,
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

fn base_document() -> (Document, ObjectId, ObjectId, ObjectId) {
    let mut doc = Document::with_version("1.7");
    let pages = doc.new_object_id();
    let page1 = doc.add_object(dictionary! {
        "Type" => "Page",
        "Parent" => pages,
        "MediaBox" => rect_array(PAGE1_BOX),
        "CropBox" => rect_array(PAGE1_BOX),
        "Rotate" => 0,
        "Resources" => dictionary! {},
    });
    let page2 = doc.add_object(dictionary! {
        "Type" => "Page",
        "Parent" => pages,
        "MediaBox" => rect_array(PAGE2_BOX),
        "CropBox" => rect_array(PAGE2_BOX),
        "Rotate" => 90,
        "Resources" => dictionary! {},
    });
    doc.objects.insert(
        pages,
        dictionary! {
            "Type" => "Pages",
            "Kids" => vec![Object::Reference(page1), Object::Reference(page2)],
            "Count" => 2,
        }
        .into(),
    );
    let catalog = doc.add_object(dictionary! {
        "Type" => "Catalog",
        "Pages" => pages,
    });
    doc.trailer.set("Root", catalog);
    (doc, catalog, page1, page2)
}

fn save_document(doc: &mut Document) -> Result<Vec<u8>, Box<dyn Error>> {
    let mut bytes = Vec::new();
    doc.save_to(&mut bytes)?;
    Ok(bytes)
}

fn add_widget_field(
    doc: &mut Document,
    page: ObjectId,
    annots: &mut Vec<Object>,
    roots: &mut Vec<Object>,
    mut dict: Dictionary,
    rect: [i32; 4],
) -> ObjectId {
    dict.set("Type", "Annot");
    dict.set("Subtype", "Widget");
    dict.set("F", 4);
    dict.set("P", page);
    dict.set("Rect", rect_array(rect));
    let id = doc.add_object(dict);
    annots.push(id.into());
    roots.push(id.into());
    id
}

fn build_form_template() -> Result<(Vec<u8>, Vec<ManifestEntry>), Box<dyn Error>> {
    let (mut doc, catalog, page1, page2) = base_document();
    let mut page1_annots = Vec::new();
    let mut page2_annots = Vec::new();
    let mut roots = Vec::new();
    let mut entries = Vec::new();

    // Page 1: single-line text (Japanese + ASCII + surrogate pair).
    let single_rect = [24, 500, 244, 528];
    add_widget_field(
        &mut doc,
        page1,
        &mut page1_annots,
        &mut roots,
        dictionary! {
            "FT" => "Tx",
            "T" => Object::string_literal("text_single"),
            "DA" => Object::string_literal(DEFAULT_DA),
        },
        single_rect,
    );
    entries.push(ManifestEntry {
        sample: "text_single",
        name: "text_single",
        kind: "text",
        expected_value: SINGLE_TEXT,
        expected_display: Some(SINGLE_TEXT),
        widget_state: None,
        page: 1,
        crop_box: PAGE1_BOX,
        rotation: 0,
        field_rotation: 0,
        alignment: 0,
        rect: single_rect,
        expect_ink: true,
    });

    // Page 1: multiline text.
    let multiline_rect = [24, 412, 244, 480];
    add_widget_field(
        &mut doc,
        page1,
        &mut page1_annots,
        &mut roots,
        dictionary! {
            "FT" => "Tx",
            "T" => Object::string_literal("text_multiline"),
            "Ff" => 1 << 12,
            "DA" => Object::string_literal(DEFAULT_DA),
        },
        multiline_rect,
    );
    entries.push(ManifestEntry {
        sample: "text_multiline",
        name: "text_multiline",
        kind: "text",
        expected_value: MULTILINE_TEXT,
        expected_display: Some(MULTILINE_TEXT),
        widget_state: None,
        page: 1,
        crop_box: PAGE1_BOX,
        rotation: 0,
        field_rotation: 0,
        alignment: 0,
        rect: multiline_rect,
        expect_ink: true,
    });

    // Page 1: comb text (MaxLen = 6).
    let comb_rect = [24, 364, 244, 392];
    add_widget_field(
        &mut doc,
        page1,
        &mut page1_annots,
        &mut roots,
        dictionary! {
            "FT" => "Tx",
            "T" => Object::string_literal("text_comb"),
            "Ff" => 1 << 24,
            "MaxLen" => 6,
            "DA" => Object::string_literal(DEFAULT_DA),
        },
        comb_rect,
    );
    entries.push(ManifestEntry {
        sample: "text_comb",
        name: "text_comb",
        kind: "comb",
        expected_value: COMB_TEXT,
        expected_display: Some(COMB_TEXT),
        widget_state: None,
        page: 1,
        crop_box: PAGE1_BOX,
        rotation: 0,
        field_rotation: 0,
        alignment: 0,
        rect: comb_rect,
        expect_ink: true,
    });

    // Page 1: right-aligned text (/Q 2).
    let right_rect = [24, 316, 244, 344];
    add_widget_field(
        &mut doc,
        page1,
        &mut page1_annots,
        &mut roots,
        dictionary! {
            "FT" => "Tx",
            "T" => Object::string_literal("text_right"),
            "Q" => 2,
            "DA" => Object::string_literal(DEFAULT_DA),
        },
        right_rect,
    );
    entries.push(ManifestEntry {
        sample: "text_right",
        name: "text_right",
        kind: "text",
        expected_value: RIGHT_TEXT,
        expected_display: Some(RIGHT_TEXT),
        widget_state: None,
        page: 1,
        crop_box: PAGE1_BOX,
        rotation: 0,
        field_rotation: 0,
        alignment: 2,
        rect: right_rect,
        expect_ink: true,
    });

    // Page 1: checkbox ON.
    let check_on_rect = [24, 268, 52, 296];
    add_widget_field(
        &mut doc,
        page1,
        &mut page1_annots,
        &mut roots,
        dictionary! {
            "FT" => "Btn",
            "T" => Object::string_literal("check_on"),
            "V" => "Off",
            "AS" => "Off",
        },
        check_on_rect,
    );
    entries.push(ManifestEntry {
        sample: "check_on",
        name: "check_on",
        kind: "checkbox",
        expected_value: "Yes",
        expected_display: None,
        widget_state: Some("Yes"),
        page: 1,
        crop_box: PAGE1_BOX,
        rotation: 0,
        field_rotation: 0,
        alignment: 0,
        rect: check_on_rect,
        expect_ink: true,
    });

    // Page 1: checkbox OFF (starts ON, then toggled OFF via set_checked(false)).
    let check_off_rect = [84, 268, 112, 296];
    add_widget_field(
        &mut doc,
        page1,
        &mut page1_annots,
        &mut roots,
        dictionary! {
            "FT" => "Btn",
            "T" => Object::string_literal("check_off"),
            "V" => "Yes",
            "AS" => "Yes",
        },
        check_off_rect,
    );
    entries.push(ManifestEntry {
        sample: "check_off",
        name: "check_off",
        kind: "checkbox",
        expected_value: "Off",
        expected_display: None,
        widget_state: Some("Off"),
        page: 1,
        crop_box: PAGE1_BOX,
        rotation: 0,
        field_rotation: 0,
        alignment: 0,
        rect: check_off_rect,
        expect_ink: false,
    });

    // Page 1: 3-option radio group (option "1" selected; "0" and "2" unselected).
    let radio_parent = doc.add_object(dictionary! {
        "FT" => "Btn",
        "Ff" => 1 << 15,
        "T" => Object::string_literal("radio"),
        "V" => "Off",
    });
    roots.push(radio_parent.into());
    let radio_rects = [
        ("radio_0", [24, 216, 52, 244], "Off", false),
        ("radio_1", [84, 216, 112, 244], "1", true),
        ("radio_2", [144, 216, 172, 244], "Off", false),
    ];
    let mut radio_kids = Vec::new();
    for (sample, rect, state, expect_ink) in radio_rects {
        let kid = doc.add_object(dictionary! {
            "Type" => "Annot",
            "Subtype" => "Widget",
            "F" => 4,
            "P" => page1,
            "Parent" => radio_parent,
            "Rect" => rect_array(rect),
            "AS" => "Off",
        });
        page1_annots.push(kid.into());
        radio_kids.push(kid.into());
        entries.push(ManifestEntry {
            sample,
            name: "radio",
            kind: "radio",
            expected_value: "1",
            expected_display: None,
            widget_state: Some(state),
            page: 1,
            crop_box: PAGE1_BOX,
            rotation: 0,
            field_rotation: 0,
            alignment: 0,
            rect,
            expect_ink,
        });
    }
    doc.get_dictionary_mut(radio_parent)?
        .set("Kids", radio_kids);

    // Page 1: combo box with [export, display] pairs.
    let combo_rect = [24, 164, 244, 192];
    add_widget_field(
        &mut doc,
        page1,
        &mut page1_annots,
        &mut roots,
        dictionary! {
            "FT" => "Ch",
            "Ff" => 1 << 17,
            "T" => Object::string_literal("combo"),
            "DA" => Object::string_literal(DEFAULT_DA),
            "Opt" => vec![
                Object::Array(vec![
                    Object::string_literal("jp"),
                    encode_pdf_text_string("日本語選択"),
                ]),
                Object::Array(vec![
                    Object::string_literal("us"),
                    encode_pdf_text_string("英語選択"),
                ]),
                Object::Array(vec![
                    Object::string_literal("de"),
                    encode_pdf_text_string("ドイツ語"),
                ]),
            ],
        },
        combo_rect,
    );
    entries.push(ManifestEntry {
        sample: "combo",
        name: "combo",
        kind: "combo",
        expected_value: "jp",
        expected_display: Some("日本語選択"),
        widget_state: None,
        page: 1,
        crop_box: PAGE1_BOX,
        rotation: 0,
        field_rotation: 0,
        alignment: 0,
        rect: combo_rect,
        expect_ink: true,
    });

    // Page 1: list box with 3 options, second selected.
    let list_rect = [24, 64, 244, 144];
    add_widget_field(
        &mut doc,
        page1,
        &mut page1_annots,
        &mut roots,
        dictionary! {
            "FT" => "Ch",
            "Ff" => 0,
            "T" => Object::string_literal("list"),
            "DA" => Object::string_literal(DEFAULT_DA),
            "Opt" => vec![
                Object::Array(vec![
                    Object::string_literal("opt1"),
                    encode_pdf_text_string("選択肢一"),
                ]),
                Object::Array(vec![
                    Object::string_literal("opt2"),
                    encode_pdf_text_string("選択肢二"),
                ]),
                Object::Array(vec![
                    Object::string_literal("opt3"),
                    encode_pdf_text_string("選択肢三"),
                ]),
            ],
        },
        list_rect,
    );
    entries.push(ManifestEntry {
        sample: "list",
        name: "list",
        kind: "list",
        expected_value: "opt2",
        expected_display: Some("選択肢一\n選択肢二\n選択肢三"),
        widget_state: None,
        page: 1,
        crop_box: PAGE1_BOX,
        rotation: 0,
        field_rotation: 0,
        alignment: 0,
        rect: list_rect,
        expect_ink: true,
    });

    // Page 1: field rotated via /MK /R 90.
    let mk_rot_rect = [300, 280, 336, 480];
    add_widget_field(
        &mut doc,
        page1,
        &mut page1_annots,
        &mut roots,
        dictionary! {
            "FT" => "Tx",
            "T" => Object::string_literal("text_mk_rot90"),
            "DA" => Object::string_literal(DEFAULT_DA),
            "MK" => dictionary! { "R" => 90 },
        },
        mk_rot_rect,
    );
    entries.push(ManifestEntry {
        sample: "text_mk_rot90",
        name: "text_mk_rot90",
        kind: "text",
        expected_value: MK_ROT_TEXT,
        expected_display: Some(MK_ROT_TEXT),
        widget_state: None,
        page: 1,
        crop_box: PAGE1_BOX,
        rotation: 0,
        field_rotation: 90,
        alignment: 0,
        rect: mk_rot_rect,
        expect_ink: true,
    });

    // Page 2 (/Rotate 90): text field + checked/unchecked checkboxes.
    let rot_text_rect = [40, 260, 240, 290];
    add_widget_field(
        &mut doc,
        page2,
        &mut page2_annots,
        &mut roots,
        dictionary! {
            "FT" => "Tx",
            "T" => Object::string_literal("rot_page_text"),
            "DA" => Object::string_literal(DEFAULT_DA),
        },
        rot_text_rect,
    );
    entries.push(ManifestEntry {
        sample: "rot_page_text",
        name: "rot_page_text",
        kind: "text",
        expected_value: ROT_PAGE_TEXT,
        expected_display: Some(ROT_PAGE_TEXT),
        widget_state: None,
        page: 2,
        crop_box: PAGE2_BOX,
        rotation: 90,
        field_rotation: 0,
        alignment: 0,
        rect: rot_text_rect,
        expect_ink: true,
    });

    let rot_check_on_rect = [40, 180, 68, 208];
    add_widget_field(
        &mut doc,
        page2,
        &mut page2_annots,
        &mut roots,
        dictionary! {
            "FT" => "Btn",
            "T" => Object::string_literal("rot_page_check_on"),
            "V" => "Off",
            "AS" => "Off",
        },
        rot_check_on_rect,
    );
    entries.push(ManifestEntry {
        sample: "rot_page_check_on",
        name: "rot_page_check_on",
        kind: "checkbox",
        expected_value: "Yes",
        expected_display: None,
        widget_state: Some("Yes"),
        page: 2,
        crop_box: PAGE2_BOX,
        rotation: 90,
        field_rotation: 0,
        alignment: 0,
        rect: rot_check_on_rect,
        expect_ink: true,
    });

    let rot_check_off_rect = [100, 180, 128, 208];
    add_widget_field(
        &mut doc,
        page2,
        &mut page2_annots,
        &mut roots,
        dictionary! {
            "FT" => "Btn",
            "T" => Object::string_literal("rot_page_check_off"),
            "V" => "Yes",
            "AS" => "Yes",
        },
        rot_check_off_rect,
    );
    entries.push(ManifestEntry {
        sample: "rot_page_check_off",
        name: "rot_page_check_off",
        kind: "checkbox",
        expected_value: "Off",
        expected_display: None,
        widget_state: Some("Off"),
        page: 2,
        crop_box: PAGE2_BOX,
        rotation: 90,
        field_rotation: 0,
        alignment: 0,
        rect: rot_check_off_rect,
        expect_ink: false,
    });

    doc.get_dictionary_mut(page1)?.set("Annots", page1_annots);
    doc.get_dictionary_mut(page2)?.set("Annots", page2_annots);
    let acroform = doc.add_object(dictionary! {
        "Fields" => roots,
        "DA" => Object::string_literal(DEFAULT_DA),
        "NeedAppearances" => false,
    });
    doc.get_dictionary_mut(catalog)?.set("AcroForm", acroform);

    Ok((save_document(&mut doc)?, entries))
}

fn format_manifest(entries: &[ManifestEntry]) -> String {
    let rows: Vec<String> = entries
        .iter()
        .map(|entry| {
            format!(
                concat!(
                    "    {{\"sample\":{},\"name\":{},\"kind\":{},\"expected_value\":{},",
                    "\"expected_display\":{},\"widget_state\":{},\"page\":{},",
                    "\"crop_box\":[{},{},{},{}],\"rotation\":{},\"field_rotation\":{},",
                    "\"alignment\":{},\"rect\":[{},{},{},{}],\"expect_ink\":{}}}"
                ),
                json_string(entry.sample),
                json_string(entry.name),
                json_string(entry.kind),
                json_string(entry.expected_value),
                json_opt_string(entry.expected_display),
                json_opt_string(entry.widget_state),
                entry.page,
                entry.crop_box[0],
                entry.crop_box[1],
                entry.crop_box[2],
                entry.crop_box[3],
                entry.rotation,
                entry.field_rotation,
                entry.alignment,
                entry.rect[0],
                entry.rect[1],
                entry.rect[2],
                entry.rect[3],
                entry.expect_ink,
            )
        })
        .collect();
    format!(
        "{{\n  \"pdf\": \"forms.pdf\",\n  \"baseline\": \"forms-baseline.pdf\",\n  \"need_appearances\": false,\n  \"fields\": [\n{}\n  ]\n}}\n",
        rows.join(",\n")
    )
}

fn main() -> Result<(), Box<dyn Error>> {
    let output = PathBuf::from(
        env::args_os()
            .nth(1)
            .ok_or("usage: compat_forms OUTPUT_DIR")?,
    );
    fs::create_dir_all(&output)?;

    let (mut baseline_doc, _, _, _) = base_document();
    fs::write(
        output.join("forms-baseline.pdf"),
        save_document(&mut baseline_doc)?,
    )?;

    let (template, entries) = build_form_template()?;
    let mut forms = FormDocument::open(&template)?;
    forms.set_text("text_single", SINGLE_TEXT)?;
    forms.set_text("text_multiline", MULTILINE_TEXT)?;
    forms.set_text("text_comb", COMB_TEXT)?;
    forms.set_text("text_right", RIGHT_TEXT)?;
    forms.set_checked("check_on", true)?;
    forms.set_checked("check_off", false)?;
    forms.set_radio("radio", "1")?;
    forms.set_choice("combo", &["jp".to_owned()])?;
    forms.set_choice("list", &["opt2".to_owned()])?;
    forms.set_text("text_mk_rot90", MK_ROT_TEXT)?;
    forms.set_text("rot_page_text", ROT_PAGE_TEXT)?;
    forms.set_checked("rot_page_check_on", true)?;
    forms.set_checked("rot_page_check_off", false)?;

    let saved = forms.save()?;
    // Verify the saved bytes roundtrip cleanly through FormDocument.
    let reopened = FormDocument::open(&saved)?;
    if reopened.fields() != forms.fields() {
        return Err("reopened form fields differ from saved state".into());
    }

    fs::write(output.join("forms.pdf"), saved)?;
    fs::write(
        output.join("forms_manifest.json"),
        format_manifest(&entries),
    )?;
    Ok(())
}
