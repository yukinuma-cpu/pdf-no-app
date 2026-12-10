#![allow(clippy::unwrap_used)]

use std::collections::HashMap;

use annotations::encoding::{decode_pdf_text_string, encode_pdf_text_string};
use forms::{FieldKind, FieldValue, FormDocument, FormError, FormField};
use lopdf::content::Content;
use lopdf::{dictionary, Dictionary, Document, Object, ObjectId, Stream};

struct Fixture {
    doc: Document,
    ids: HashMap<&'static str, ObjectId>,
    page: ObjectId,
    form: ObjectId,
    widgets: Vec<Object>,
    roots: Vec<Object>,
}

impl Fixture {
    fn new() -> Self {
        let mut doc = Document::with_version("1.7");
        let pages = doc.new_object_id();
        let page = doc.add_object(dictionary! {
            "Type" => "Page",
            "Parent" => pages,
            "MediaBox" => vec![0.into(), 0.into(), 320.into(), 640.into()],
        });
        doc.objects.insert(
            pages,
            dictionary! {
                "Type" => "Pages",
                "Kids" => vec![Object::Reference(page)],
                "Count" => 1,
            }
            .into(),
        );
        let form = doc.new_object_id();
        let root = doc.add_object(dictionary! {
            "Type" => "Catalog",
            "Pages" => pages,
            "AcroForm" => form,
        });
        doc.trailer.set("Root", root);
        Self {
            doc,
            ids: HashMap::new(),
            page,
            form,
            widgets: Vec::new(),
            roots: Vec::new(),
        }
    }

    fn add(
        &mut self,
        key: &'static str,
        mut dict: Dictionary,
        size: Option<(i32, i32)>,
    ) -> ObjectId {
        if let Some((width, height)) = size {
            dict.set("Type", "Annot");
            dict.set("Subtype", "Widget");
            dict.set(
                "Rect",
                vec![
                    10.into(),
                    10.into(),
                    (10 + width).into(),
                    (10 + height).into(),
                ],
            );
        }
        let id = self.doc.add_object(dict);
        self.ids.insert(key, id);
        if size.is_some() {
            self.widgets.push(id.into());
        }
        id
    }

    fn field(&mut self, key: &'static str, dict: Dictionary, size: Option<(i32, i32)>) -> ObjectId {
        let id = self.add(key, dict, size);
        self.roots.push(id.into());
        id
    }

    fn finish(&mut self, sig_flags: i32) -> Vec<u8> {
        self.doc
            .get_dictionary_mut(self.page)
            .unwrap()
            .set("Annots", self.widgets.clone());
        self.doc.objects.insert(
            self.form,
            dictionary! {
                "Fields" => self.roots.clone(),
                "DA" => Object::string_literal("/Helv 0 Tf 0 g"),
                "NeedAppearances" => true,
                "SigFlags" => sig_flags,
            }
            .into(),
        );
        let mut bytes = Vec::new();
        self.doc.save_to(&mut bytes).unwrap();
        bytes
    }
}

fn fixture() -> Fixture {
    let mut f = Fixture::new();
    let parent = f.field(
        "parent",
        dictionary! {
            "T" => encode_pdf_text_string("住所"),
            "FT" => "Tx",
            "V" => encode_pdf_text_string("東京都"),
            "Ff" => 2,
            "DA" => Object::string_literal("/Helv 10 Tf 0.2 0.3 0.4 rg"),
            "Q" => 2,
        },
        None,
    );
    let leaf = f.add(
        "child",
        dictionary! {
            "T" => Object::string_literal(vec![b'C', b'a', b'f', 0xe9]),
            "Parent" => parent,
        },
        Some((140, 25)),
    );
    f.doc
        .get_dictionary_mut(parent)
        .unwrap()
        .set("Kids", vec![leaf.into()]);
    for (name, flags, width, height) in [
        ("multiline", 1 << 12, 44, 80),
        ("comb", 1 << 24, 150, 28),
        ("password", 1 << 13, 130, 24),
        ("readonly", 1, 100, 25),
    ] {
        f.field(
            name,
            dictionary! {
                "T" => Object::string_literal(name),
                "FT" => "Tx",
                "Ff" => flags,
                "DA" => Object::string_literal("/Helv 12 Tf 0 g"),
                "MaxLen" => 6,
            },
            Some((width, height)),
        );
    }

    let original_appearance = f.doc.add_object(Stream::new(
        dictionary! {
            "Type" => "XObject",
            "Subtype" => "Form",
            "BBox" => vec![0.into(), 0.into(), 20.into(), 20.into()],
        },
        b"q 1 w 2 2 16 16 re S Q\n".to_vec(),
    ));
    f.field(
        "check",
        dictionary! {
            "T" => Object::string_literal("check"),
            "FT" => "Btn",
            "V" => "Off",
            "AS" => "Off",
            "AP" => dictionary! { "N" => dictionary! { "Marked" => original_appearance } },
        },
        Some((20, 20)),
    );
    f.ids.insert("original_appearance", original_appearance);

    let radio = f.field(
        "radio",
        dictionary! {
            "T" => Object::string_literal("radio"),
            "FT" => "Btn",
            "Ff" => 1 << 15,
            "Opt" => vec![encode_pdf_text_string("東京"), encode_pdf_text_string("大阪")],
            "V" => "Off",
        },
        None,
    );
    let a = f.add(
        "radio_a",
        dictionary! { "Parent" => radio, "AS" => "Off" },
        Some((16, 16)),
    );
    let b = f.add(
        "radio_b",
        dictionary! { "Parent" => radio, "AP" => dictionary! {
            "N" => dictionary! { "Osaka" => original_appearance },
        } },
        Some((20, 20)),
    );
    f.doc
        .get_dictionary_mut(radio)
        .unwrap()
        .set("Kids", vec![a.into(), b.into()]);

    let group = f.field(
        "choices",
        dictionary! {
            "FT" => "Ch",
            "T" => Object::string_literal("choices"),
            "Opt" => vec![
                Object::Array(vec![Object::string_literal("jp"), encode_pdf_text_string("日本")]),
                Object::Array(vec![Object::string_literal("us"), Object::string_literal("US")]),
                Object::string_literal("Other"),
            ],
        },
        None,
    );
    let combo = f.add(
        "combo",
        dictionary! {
            "T" => Object::string_literal("combo"),
            "Ff" => (1 << 17) | (1 << 18),
            "Parent" => group,
        },
        Some((160, 24)),
    );
    let list = f.add(
        "list",
        dictionary! {
            "T" => Object::string_literal("list"),
            "Ff" => 1 << 21,
            "V" => vec![Object::string_literal("us")],
            "Parent" => group,
        },
        Some((160, 80)),
    );
    f.doc
        .get_dictionary_mut(group)
        .unwrap()
        .set("Kids", vec![combo.into(), list.into()]);
    f.field(
        "signature",
        dictionary! {
            "FT" => "Sig",
            "T" => Object::string_literal("signature"),
        },
        None,
    );
    f.field(
        "push",
        dictionary! {
            "FT" => "Btn",
            "Ff" => 1 << 16,
            "T" => Object::string_literal("push"),
        },
        Some((20, 20)),
    );
    f.field(
        "unknown",
        dictionary! {
            "FT" => "Other",
            "T" => Object::string_literal("unknown"),
        },
        None,
    );
    f
}

fn field(fields: &[FormField], name: &str) -> FormField {
    fields
        .iter()
        .find(|field| field.name == name)
        .unwrap()
        .clone()
}

fn get<'a>(doc: &'a Document, dict: &'a Dictionary, key: &[u8]) -> &'a Object {
    dict.get_deref(key, doc).unwrap()
}

fn normal(doc: &Document, id: ObjectId) -> &Object {
    let widget = doc.get_dictionary(id).unwrap();
    get(doc, get(doc, widget, b"AP").as_dict().unwrap(), b"N")
}

fn form_stream(doc: &Document, id: ObjectId) -> &Stream {
    normal(doc, id).as_stream().unwrap()
}

fn content(stream: &Stream) -> Content {
    Content::decode(&stream.content).unwrap()
}

fn unicode_map(doc: &Document, stream: &Stream) -> HashMap<Vec<u8>, String> {
    let resources = get(doc, &stream.dict, b"Resources").as_dict().unwrap();
    let fonts = get(doc, resources, b"Font").as_dict().unwrap();
    let (name, _) = fonts.iter().next().unwrap();
    let font = get(doc, fonts, name).as_dict().unwrap();
    assert_eq!(get(doc, font, b"Subtype").as_name().unwrap(), b"Type0");
    assert_eq!(
        get(doc, font, b"Encoding").as_name().unwrap(),
        b"Identity-H"
    );
    let descendants = get(doc, font, b"DescendantFonts").as_array().unwrap();
    let descendant = doc
        .dereference(&descendants[0])
        .unwrap()
        .1
        .as_dict()
        .unwrap();
    assert!(descendant.has(b"W"));
    let descriptor = get(doc, descendant, b"FontDescriptor").as_dict().unwrap();
    let font_file = get(doc, descriptor, b"FontFile3").as_stream().unwrap();
    assert_eq!(
        font_file.dict.get(b"Subtype").unwrap().as_name().unwrap(),
        b"CIDFontType0C"
    );

    let cmap = get(doc, font, b"ToUnicode").as_stream().unwrap();
    let cmap = std::str::from_utf8(&cmap.content).unwrap();
    let mut mapping = HashMap::new();
    for block in cmap.split("beginbfchar").skip(1) {
        for line in block
            .split("endbfchar")
            .next()
            .unwrap()
            .lines()
            .filter(|line| !line.is_empty())
        {
            let mut tokens = line.split_whitespace();
            let code = tokens.next().unwrap().trim_matches(['<', '>']);
            let value = tokens.next().unwrap().trim_matches(['<', '>']);
            let bytes = |hex: &str| -> Vec<u8> {
                hex.as_bytes()
                    .as_chunks::<2>()
                    .0
                    .iter()
                    .map(|pair| u8::from_str_radix(std::str::from_utf8(pair).unwrap(), 16).unwrap())
                    .collect()
            };
            let mut text = vec![0xfe, 0xff];
            text.extend(bytes(value));
            mapping.insert(bytes(code), decode_pdf_text_string(&text));
        }
    }
    mapping
}

fn displayed(doc: &Document, stream: &Stream) -> Vec<String> {
    let mapping = unicode_map(doc, stream);
    content(stream)
        .operations
        .iter()
        .filter(|op| op.operator == "Tj")
        .map(|op| {
            op.operands[0]
                .as_str()
                .unwrap()
                .as_chunks::<2>()
                .0
                .iter()
                .map(|code| mapping[code.as_slice()].as_str())
                .collect()
        })
        .collect()
}

#[test]
fn reads_inherited_fields_and_pdf_text_strings() {
    let mut f = fixture();
    let fields = FormDocument::open(&f.finish(0)).unwrap().fields();
    assert_eq!(fields.len(), 12);
    let child = field(&fields, "住所.Café");
    assert_eq!(child.kind, FieldKind::Text);
    assert!(child.flags.required);
    assert_eq!(child.value, FieldValue::Text("東京都".into()));
    assert_eq!(child.widgets[0].page, Some(0));
    assert_eq!(child.widgets[0].rect, Some([10., 10., 150., 35.]));
    assert!(field(&fields, "multiline").flags.multiline);
    assert!(field(&fields, "comb").flags.comb);
    assert!(field(&fields, "password").flags.password);
    assert_eq!(field(&fields, "comb").flags.max_len, Some(6));
    let combo = field(&fields, "choices.combo");
    assert_eq!(combo.kind, FieldKind::Combo);
    assert!(combo.flags.edit);
    assert_eq!(combo.options[0].display_name, "日本");
    assert_eq!(combo.options[0].export_value, "jp");
    let list = field(&fields, "choices.list");
    assert_eq!(list.kind, FieldKind::List);
    assert!(list.flags.multi_select);
    assert_eq!(list.value, FieldValue::Choice(vec!["us".into()]));
    assert_eq!(field(&fields, "signature").kind, FieldKind::Signature);
    assert_eq!(field(&fields, "push").kind, FieldKind::PushButton);
    assert_eq!(field(&fields, "unknown").kind, FieldKind::Unknown);
}

#[test]
fn text_appearances_roundtrip_with_embedded_unicode_and_password_mask() {
    let mut f = fixture();
    let mut forms = FormDocument::open(&f.finish(0)).unwrap();
    forms.set_text("住所.Café", "日本A1𠮷").unwrap();
    forms.set_text("multiline", "日本語入力\n").unwrap();
    forms.set_text("comb", "A日本𠮷2").unwrap();
    forms.set_text("password", "秘𠮷A").unwrap();
    let saved = forms.save().unwrap();
    assert_eq!(FormDocument::open(&saved).unwrap().fields(), forms.fields());
    let doc = Document::load_mem(&saved).unwrap();
    let single = form_stream(&doc, f.ids["child"]);
    assert_eq!(displayed(&doc, single), ["日本A1𠮷"]);
    let single_ops = content(single).operations;
    assert!(single_ops
        .iter()
        .any(|op| op.operator == "rg" && (op.operands[0].as_float().unwrap() - 0.2).abs() < 0.001));
    assert!(single_ops
        .iter()
        .any(|op| op.operator == "Tf" && matches!(op.operands[1].as_i64(), Ok(10))));
    assert!(single_ops
        .iter()
        .any(|op| op.operator == "Tm" && op.operands[4].as_float().unwrap() > 60.0));
    let multi = displayed(&doc, form_stream(&doc, f.ids["multiline"]));
    assert!(multi.len() >= 2);
    assert_eq!(multi.concat(), "日本語入力");
    assert_eq!(
        displayed(&doc, form_stream(&doc, f.ids["comb"])),
        ["A", "日", "本", "𠮷", "2"]
    );
    let password = form_stream(&doc, f.ids["password"]);
    assert_eq!(displayed(&doc, password), ["•••"]);
    assert!(unicode_map(&doc, password).values().all(|text| text == "•"));
    let form = doc.get_dictionary(f.form).unwrap();
    assert!(get(&doc, form, b"NeedAppearances").as_bool().unwrap());
    assert!(!doc.get_dictionary(f.ids["readonly"]).unwrap().has(b"AP"));
}

fn assert_state(doc: &Document, widget: ObjectId, expected: &[u8]) {
    let dict = doc.get_dictionary(widget).unwrap();
    assert_eq!(get(doc, dict, b"AS").as_name().unwrap(), expected);
    let normal = normal(doc, widget).as_dict().unwrap();
    let stream = get(doc, normal, expected).as_stream().unwrap();
    assert!(!content(stream).operations.is_empty());
}

#[test]
fn button_states_choice_values_and_appearances_roundtrip() {
    let mut f = fixture();
    let mut forms = FormDocument::open(&f.finish(0)).unwrap();
    forms.set_checked("check", true).unwrap();
    forms.set_radio("radio", "大阪").unwrap();
    forms
        .set_choice("choices.combo", &["jp".to_owned()])
        .unwrap();
    forms
        .set_choice("choices.list", &["Other".to_owned(), "jp".to_owned()])
        .unwrap();
    let saved = forms.save().unwrap();
    let mut reopened = FormDocument::open(&saved).unwrap();
    assert_eq!(reopened.fields(), forms.fields());
    let fields = reopened.fields();
    assert_eq!(
        field(&fields, "check").value,
        FieldValue::Button(Some(b"Marked".to_vec()))
    );
    let radio = field(&fields, "radio");
    assert_eq!(radio.value, FieldValue::Button(Some(b"1".to_vec())));
    assert_eq!(radio.radio_export_value.as_deref(), Some("大阪"));
    assert_eq!(
        field(&fields, "choices.list").value,
        FieldValue::Choice(vec!["jp".into(), "Other".into()])
    );

    let doc = Document::load_mem(&saved).unwrap();
    assert_state(&doc, f.ids["check"], b"Marked");
    assert_state(&doc, f.ids["radio_a"], b"Off");
    assert_state(&doc, f.ids["radio_b"], b"Osaka");
    assert_eq!(
        normal(&doc, f.ids["check"])
            .as_dict()
            .unwrap()
            .get(b"Marked")
            .unwrap()
            .as_reference()
            .unwrap(),
        f.ids["original_appearance"]
    );
    assert_eq!(displayed(&doc, form_stream(&doc, f.ids["combo"])), ["日本"]);
    let list = form_stream(&doc, f.ids["list"]);
    assert_eq!(displayed(&doc, list), ["日本", "US", "Other"]);
    assert_eq!(
        content(list)
            .operations
            .iter()
            .filter(|op| op.operator == "f")
            .count(),
        2
    );
    let list_dict = doc.get_dictionary(f.ids["list"]).unwrap();
    let indices: Vec<_> = get(&doc, list_dict, b"I")
        .as_array()
        .unwrap()
        .iter()
        .map(|value| value.as_i64().unwrap())
        .collect();
    assert_eq!(indices, [0, 2]);

    reopened.set_checked("check", false).unwrap();
    reopened.set_radio("radio", "東京").unwrap();
    reopened
        .set_choice("choices.combo", &["custom 𠮷".to_owned()])
        .unwrap();
    reopened.set_choice("choices.list", &[]).unwrap();
    let saved = reopened.save().unwrap();
    assert_eq!(
        FormDocument::open(&saved).unwrap().fields(),
        reopened.fields()
    );
    let doc = Document::load_mem(&saved).unwrap();
    assert_state(&doc, f.ids["check"], b"Off");
    assert_state(&doc, f.ids["radio_a"], b"0");
    assert_state(&doc, f.ids["radio_b"], b"Off");
    assert_eq!(
        displayed(&doc, form_stream(&doc, f.ids["combo"])),
        ["custom 𠮷"]
    );
}

#[test]
fn rejects_disallowed_edits_and_signed_documents() {
    let mut f = fixture();
    let mut forms = FormDocument::open(&f.finish(0)).unwrap();
    let before = forms.fields();
    assert!(matches!(
        forms.set_text("comb", "abcdef𠮷"),
        Err(FormError::InvalidProperty(_))
    ));
    assert!(matches!(
        forms.set_text("readonly", "x"),
        Err(FormError::InvalidProperty(_))
    ));
    assert!(forms.set_text("signature", "x").is_err());
    assert!(forms.set_checked("push", true).is_err());
    assert!(forms.set_text("unknown", "x").is_err());
    assert!(forms.set_radio("radio", "invalid").is_err());
    assert!(forms
        .set_choice("choices.list", &["invalid".into()])
        .is_err());
    assert!(forms
        .set_choice("choices.combo", &["jp".into(), "us".into()])
        .is_err());
    assert_eq!(forms.fields(), before);

    assert!(matches!(
        FormDocument::open(&f.finish(1)),
        Err(FormError::DigitallySigned)
    ));
    assert!(matches!(
        FormDocument::open(&f.finish(2)),
        Err(FormError::DigitallySigned)
    ));
    let signature = f.doc.add_object(Dictionary::new());
    f.doc
        .get_dictionary_mut(f.ids["signature"])
        .unwrap()
        .set("V", signature);
    assert!(matches!(
        FormDocument::open(&f.finish(0)),
        Err(FormError::DigitallySigned)
    ));
}

#[test]
fn save_preserves_preexisting_dangling_references_and_validated_bytes() {
    let mut f = fixture();
    let missing = (9999, 0);
    let nearby = (f.doc.max_id + 2, 0);
    f.doc
        .get_dictionary_mut(f.ids["child"])
        .unwrap()
        .set("Private", missing);
    f.doc
        .get_dictionary_mut(f.ids["child"])
        .unwrap()
        .set("NearPrivate", nearby);
    let dir = std::path::Path::new(env!("CARGO_TARGET_TMPDIR"))
        .join(format!("pdf-no-app-forms-{}", std::process::id()));
    std::fs::create_dir(&dir).unwrap();
    let source = dir.join("source.pdf");
    std::fs::write(&source, f.finish(0)).unwrap();
    let mut forms = FormDocument::open_in(&source, &dir.join("journal")).unwrap();
    forms
        .set_text("\u{4f4f}\u{6240}.Caf\u{e9}", "changed")
        .unwrap();
    let validated = forms.save().unwrap();
    forms.save_to_path(&source).unwrap();
    let written = std::fs::read(&source).unwrap();
    std::fs::remove_dir_all(&dir).unwrap();
    assert_eq!(written, validated);
    let doc = Document::load_mem(&written).unwrap();
    assert_eq!(
        doc.get_dictionary(f.ids["child"])
            .unwrap()
            .get(b"Private")
            .unwrap()
            .as_reference()
            .unwrap(),
        missing
    );
    assert!(!doc.objects.contains_key(&missing));
    assert!(!doc.objects.contains_key(&nearby));
}

fn serialize(doc: &mut Document) -> Vec<u8> {
    let mut bytes = Vec::new();
    doc.save_to(&mut bytes).unwrap();
    bytes
}

fn numbers(values: &[Object]) -> Vec<f32> {
    values
        .iter()
        .map(|value| value.as_float().unwrap())
        .collect()
}

#[test]
fn split_widget_uses_local_da_q_and_rotated_decorations() {
    let mut f = Fixture::new();
    let field_id = f.field(
        "name",
        dictionary! {
            "T" => Object::string_literal("name"),
            "FT" => "Tx",
            "DA" => Object::string_literal("/Parent 10 Tf 0 g"),
            "Q" => 0,
        },
        None,
    );
    let widget = f.add("widget", dictionary! {
        "FT" => "Tx",
        "Parent" => field_id,
        "DA" => Object::string_literal("0.5 g/Widget 8 Tf"),
        "Q" => 2,
        "MK" => dictionary! { "R" => 90, "BG" => vec![0.9.into()], "BC" => vec![1.into(), 0.into(), 0.into()] },
        "BS" => dictionary! { "W" => 2, "S" => "D", "D" => vec![3.into(), 2.into()] },
        "AP" => dictionary! { "D" => Object::Null, "R" => Object::Null },
    }, Some((120, 30)));
    f.doc.get_dictionary_mut(f.page).unwrap().set("Rotate", 270);
    f.doc
        .get_dictionary_mut(field_id)
        .unwrap()
        .set("Kids", vec![widget.into(), widget.into()]);
    let mut forms = FormDocument::open(&f.finish(0)).unwrap();
    assert_eq!(forms.fields().len(), 1);
    assert_eq!(forms.fields()[0].widgets.len(), 1);
    forms
        .set_text("name", "wide text clipped from left")
        .unwrap();
    let doc = Document::load_mem(&forms.save().unwrap()).unwrap();
    let stream = form_stream(&doc, widget);
    assert_eq!(
        numbers(stream.dict.get(b"BBox").unwrap().as_array().unwrap()),
        [0., 0., 30., 120.]
    );
    assert_eq!(
        numbers(stream.dict.get(b"Matrix").unwrap().as_array().unwrap()),
        [0., 1., -1., 0., 120., 0.]
    );
    let ap = get(&doc, doc.get_dictionary(widget).unwrap(), b"AP")
        .as_dict()
        .unwrap();
    assert!(!ap.has(b"D") && !ap.has(b"R"));
    let ops = content(stream).operations;
    let op = |name| ops.iter().find(|op| op.operator == name).unwrap();
    assert_eq!(op("Tf").operands[1].as_float().unwrap(), 8.0);
    assert!(ops
        .iter()
        .any(|op| op.operator == "rg" && numbers(&op.operands) == [0.5; 3]));
    assert_eq!(numbers(&op("g").operands), [0.9]);
    assert_eq!(numbers(&op("RG").operands), [1., 0., 0.]);
    assert_eq!(numbers(&op("w").operands), [2.]);
    assert_eq!(numbers(op("d").operands[0].as_array().unwrap()), [3., 2.]);
    assert!(op("Tm").operands[4].as_float().unwrap() < 0.0);
    assert_eq!(displayed(&doc, stream), ["wide text clipped from left"]);
    let form = doc.get_dictionary(f.form).unwrap();
    let fonts = get(&doc, get(&doc, form, b"DR").as_dict().unwrap(), b"Font")
        .as_dict()
        .unwrap();
    let font_name = op("Tf").operands[0].as_name().unwrap();
    let ap_fonts = get(
        &doc,
        get(&doc, &stream.dict, b"Resources").as_dict().unwrap(),
        b"Font",
    )
    .as_dict()
    .unwrap();
    assert_eq!(
        ap_fonts.get(font_name).unwrap().as_reference().unwrap(),
        fonts.get(font_name).unwrap().as_reference().unwrap()
    );
    for id in [widget, field_id] {
        let da = get(&doc, doc.get_dictionary(id).unwrap(), b"DA")
            .as_str()
            .unwrap();
        assert_eq!(
            da.split(|&byte| byte == b' ').next().unwrap()[1..],
            *font_name
        );
    }
}

#[test]
fn button_reads_as_and_respects_individual_names_and_radio_unison() {
    let mut f = fixture();
    let check = f.ids["check"];
    let old = f.ids["original_appearance"];
    f.doc.get_dictionary_mut(check).unwrap().remove(b"V");
    f.doc.get_dictionary_mut(check).unwrap().set("AS", "Marked");
    let check_b = f.add(
        "check_b",
        dictionary! {
            "Parent" => check, "FT" => "Btn",
            "AP" => dictionary! { "N" => dictionary! { "Other" => old } },
        },
        Some((34, 16)),
    );
    f.doc
        .get_dictionary_mut(check)
        .unwrap()
        .set("Kids", vec![check_b.into()]);

    let radio = f.ids["radio"];
    let [a, b] = [f.ids["radio_a"], f.ids["radio_b"]];
    let dict = f.doc.get_dictionary_mut(radio).unwrap();
    dict.set("Opt", vec![Object::string_literal("same"); 2]);
    dict.set("Ff", (1 << 15) | (1 << 25));
    dict.remove(b"V");
    f.doc.get_dictionary_mut(b).unwrap().set("AS", "Osaka");
    let mut forms = FormDocument::open(&f.finish(0)).unwrap();
    assert_eq!(
        field(&forms.fields(), "radio").value,
        FieldValue::Button(Some(b"1".to_vec()))
    );
    assert_eq!(
        field(&forms.fields(), "check").value,
        FieldValue::Button(Some(b"Marked".to_vec()))
    );
    forms.set_radio("radio", "same").unwrap();
    forms.set_checked("check", true).unwrap();
    let doc = Document::load_mem(&forms.save().unwrap()).unwrap();
    assert_eq!(
        field(&forms.fields(), "radio").value,
        FieldValue::Button(Some(b"0".to_vec()))
    );
    assert!(!field(&forms.fields(), "radio").flags.multiline);
    assert_state(&doc, a, b"0");
    assert_state(&doc, b, b"Osaka");
    assert_state(&doc, check, b"Marked");
    assert_state(&doc, check_b, b"Off");
    let off = get(&doc, normal(&doc, check_b).as_dict().unwrap(), b"Off")
        .as_stream()
        .unwrap();
    let ops = content(off).operations;
    let cm = ops.iter().find(|op| op.operator == "cm").unwrap();
    assert_eq!(numbers(&cm.operands), [16., 0., 0., 16., 9., 0.]);

    f.doc.get_dictionary_mut(radio).unwrap().set("Ff", 1 << 15);
    f.doc.get_dictionary_mut(check).unwrap().set("V", "Invalid");
    let mut forms = FormDocument::open(&f.finish(0)).unwrap();
    forms.set_checked("check", true).unwrap();
    forms.set_radio_by_index("radio", 1).unwrap();
    let doc = Document::load_mem(&forms.save().unwrap()).unwrap();
    assert_state(&doc, check, b"Marked");
    assert_state(&doc, check_b, b"Off");
    assert_state(&doc, a, b"Off");
    assert_state(&doc, b, b"Osaka");
}

#[test]
fn cyclic_fields_parents_and_pages_terminate_and_duplicates_are_skipped() {
    let mut f = fixture();
    let parent = f.ids["parent"];
    let leaf = f.ids["child"];
    f.roots.push(parent.into());
    let cycle = f.doc.new_object_id();
    f.doc.objects.insert(cycle, cycle.into());
    f.roots.push(cycle.into());
    f.doc.get_dictionary_mut(parent).unwrap().set(
        "Kids",
        vec![parent.into(), leaf.into(), leaf.into(), cycle.into()],
    );
    f.doc
        .get_dictionary_mut(parent)
        .unwrap()
        .set("Parent", leaf);
    let pages = f
        .doc
        .get_dictionary(f.page)
        .unwrap()
        .get(b"Parent")
        .unwrap()
        .as_reference()
        .unwrap();
    f.doc
        .get_dictionary_mut(pages)
        .unwrap()
        .set("Kids", vec![pages.into(), f.page.into(), f.page.into()]);
    let mut forms = FormDocument::open(&f.finish(0)).unwrap();
    let fields = forms.fields();
    let children: Vec<_> = fields
        .iter()
        .filter(|field| field.name.ends_with(".Caf\u{e9}"))
        .collect();
    assert_eq!(children.len(), 1);
    assert_eq!(children[0].widgets[0].page, Some(0));
    forms.set_text(&children[0].name, "cycle-safe").unwrap();
    let saved = forms.save().unwrap();
    assert_eq!(FormDocument::open(&saved).unwrap().fields(), forms.fields());
}

#[test]
fn streams_rich_value_and_line_endings_roundtrip() {
    let mut f = fixture();
    let multiline = f.ids["multiline"];
    let child = f.ids["child"];
    let mut value = Stream::new(Dictionary::new(), b"A\r\nB\nC\rD".to_vec());
    value.compress().unwrap();
    let value = f.doc.add_object(value);
    f.doc.get_dictionary_mut(multiline).unwrap().set("V", value);
    f.doc
        .get_dictionary_mut(multiline)
        .unwrap()
        .remove(b"MaxLen");
    f.doc
        .get_dictionary_mut(child)
        .unwrap()
        .set("RV", Object::string_literal("obsolete rich value"));
    let mut forms = FormDocument::open(&f.finish(0)).unwrap();
    assert_eq!(
        field(&forms.fields(), "multiline").value,
        FieldValue::Text("A\nB\nC\nD".into())
    );
    forms.set_text("multiline", "a\r\nb\nc\rd").unwrap();
    forms
        .set_text("\u{4f4f}\u{6240}.Caf\u{e9}", "a\r\nb\nc\rd")
        .unwrap();
    let saved = forms.save().unwrap();
    let doc = Document::load_mem(&saved).unwrap();
    for (id, expected) in [(multiline, "a\rb\rc\rd"), (child, "a b c d")] {
        let dict = doc.get_dictionary(id).unwrap();
        assert!(!dict.has(b"RV"));
        assert_eq!(
            decode_pdf_text_string(get(&doc, dict, b"V").as_str().unwrap()),
            expected
        );
    }
    assert_eq!(FormDocument::open(&saved).unwrap().fields(), forms.fields());
}

#[test]
fn autosize_and_invalid_sizes_are_bounded_and_comb_alignment_uses_cells() {
    let mut f = Fixture::new();
    for (name, size, flags, width, height, q) in [
        ("single", "0", 0, 80, 80, 0),
        ("short_line", "0", 0, 80, 10, 0),
        ("long_multi", "0", 1 << 12, 24, 12, 0),
        ("short_multi", "0", 1 << 12, 80, 80, 0),
        ("huge", "1e38", 0, 80, 10, 0),
        ("non_finite", "inf", 0, 80, 10, 0),
        ("comb_left", "0", 1 << 24, 70, 20, 0),
        ("comb_right", "0", 1 << 24, 70, 20, 2),
    ] {
        f.field(name, dictionary! {
            "T" => Object::string_literal(name),
            "FT" => "Tx", "Ff" => flags, "Q" => q,
            "MaxLen" => if flags == 1 << 24 { 4 } else { 500 },
            "DA" => Object::string_literal(format!("(ignored /Fake 99 Tf) 0 g/F {size} Tf% trailing comment")),
        }, Some((width, height)));
    }
    let mut forms = FormDocument::open(&f.finish(0)).unwrap();
    for &name in f.ids.keys() {
        let value = if name == "long_multi" {
            "W".repeat(200)
        } else {
            "W".into()
        };
        forms.set_text(name, &value).unwrap();
    }
    let doc = Document::load_mem(&forms.save().unwrap()).unwrap();
    let operand = |name, op, index: usize| {
        content(form_stream(&doc, f.ids[name]))
            .operations
            .into_iter()
            .find(|item| item.operator == op)
            .unwrap()
            .operands[index]
            .as_float()
            .unwrap()
    };
    for name in ["single", "short_multi", "huge", "non_finite"] {
        assert!((operand(name, "Tf", 1) - 12.0).abs() < 0.002);
    }
    assert!((4.0..12.0).contains(&operand("short_line", "Tf", 1)));
    assert_eq!(operand("long_multi", "Tf", 1), 4.0);
    assert_eq!(
        operand("comb_left", "Tf", 1),
        operand("comb_right", "Tf", 1)
    );
    assert!(
        (operand("comb_right", "Tm", 4) - operand("comb_left", "Tm", 4) - 3.0 * (70.0 - 4.0) / 4.0)
            .abs()
            < 0.002
    );
}

#[test]
fn choice_indices_disambiguate_duplicate_exports_and_scroll_to_selected_row() {
    let mut f = Fixture::new();
    let id = f.field("list", dictionary! {
        "FT" => "Ch", "T" => Object::string_literal("list"), "Ff" => 1 << 21,
        "DA" => Object::string_literal("/Helv 12 Tf 0 g"),
        "Opt" => vec![
            Object::Array(vec![Object::string_literal("same"), Object::string_literal("first")]),
            Object::string_literal("middle"),
            Object::Array(vec![Object::string_literal("same"), Object::string_literal("last")]),
        ],
        "I" => vec![Object::Integer(2)],
        "TI" => 0,
    }, Some((70, 24)));
    let mut forms = FormDocument::open(&f.finish(0)).unwrap();
    assert_eq!(forms.fields()[0].selected_indices, [2]);
    assert_eq!(
        forms.fields()[0].value,
        FieldValue::Choice(vec!["same".into()])
    );
    forms.set_choice("list", &["same".into()]).unwrap();
    let doc = Document::load_mem(&forms.save().unwrap()).unwrap();
    let dict = doc.get_dictionary(id).unwrap();
    assert_eq!(get(&doc, dict, b"TI").as_i64().unwrap(), 2);
    assert_eq!(numbers(get(&doc, dict, b"I").as_array().unwrap()), [2.]);
    assert_eq!(displayed(&doc, form_stream(&doc, id)), ["last"]);
    assert!(forms.set_choice_by_indices("list", &[1, 1]).is_err());
    forms.set_choice_by_indices("list", &[2, 0]).unwrap();
    let reopened = FormDocument::open(&forms.save().unwrap()).unwrap();
    assert_eq!(reopened.fields()[0].selected_indices, [0, 2]);
    assert_eq!(
        reopened.fields()[0].value,
        FieldValue::Choice(vec!["same".into(), "same".into()])
    );
}

#[test]
fn xfa_is_readable_but_cannot_be_changed_or_saved() {
    let mut f = fixture();
    f.finish(0);
    f.doc
        .get_dictionary_mut(f.form)
        .unwrap()
        .set("XFA", vec![Object::string_literal("template")]);
    let mut forms = FormDocument::open(&serialize(&mut f.doc)).unwrap();
    assert!(!forms.fields().is_empty());
    assert!(matches!(
        forms.set_text("multiline", "change"),
        Err(FormError::InvalidProperty(_))
    ));
    assert!(matches!(forms.save(), Err(FormError::InvalidProperty(_))));
}

#[test]
fn reuses_identical_subsets_and_prunes_replaced_generated_objects_after_reopen() {
    let mut f = fixture();
    let child = f.ids["child"];
    let comb = f.ids["comb"];
    let mut forms = FormDocument::open(&f.finish(0)).unwrap();
    forms.set_text("\u{4f4f}\u{6240}.Caf\u{e9}", "ABC").unwrap();
    forms.set_text("comb", "CBA").unwrap();
    let bytes = forms.save().unwrap();
    let doc = Document::load_mem(&bytes).unwrap();
    let font_id = |doc: &Document, id| {
        let stream = form_stream(doc, id);
        let fonts = get(
            doc,
            get(doc, &stream.dict, b"Resources").as_dict().unwrap(),
            b"Font",
        )
        .as_dict()
        .unwrap();
        fonts.iter().next().unwrap().1.as_reference().unwrap()
    };
    let original_font = font_id(&doc, child);
    assert_eq!(original_font, font_id(&doc, comb));
    assert_eq!(displayed(&doc, form_stream(&doc, child)), ["ABC"]);
    assert_eq!(displayed(&doc, form_stream(&doc, comb)), ["C", "B", "A"]);
    let old_normal = |doc: &Document, id| {
        get(doc, doc.get_dictionary(id).unwrap(), b"AP")
            .as_dict()
            .unwrap()
            .get(b"N")
            .unwrap()
            .as_reference()
            .unwrap()
    };
    let old_child = old_normal(&doc, child);
    let old_comb = old_normal(&doc, comb);
    let mut forms = FormDocument::open(&bytes).unwrap();
    forms.set_text("\u{4f4f}\u{6240}.Caf\u{e9}", "DEF").unwrap();
    let intermediate = Document::load_mem(&forms.save().unwrap()).unwrap();
    assert!(!intermediate.objects.contains_key(&old_child));
    assert!(intermediate.objects.contains_key(&original_font));
    forms.set_text("comb", "FED").unwrap();
    let doc = Document::load_mem(&forms.save().unwrap()).unwrap();
    assert!(!doc.objects.contains_key(&old_comb));
    assert!(!doc.objects.contains_key(&original_font));
    assert_eq!(font_id(&doc, child), font_id(&doc, comb));
}

#[test]
fn ignores_type_specific_flags_on_other_field_types_and_bounds_tree_depth() {
    let mut f = Fixture::new();
    let id = f.field(
        "check",
        dictionary! {
            "T" => Object::string_literal("check"), "FT" => "Btn",
            // Choice and text flags have no meaning for a button.
            "Ff" => (1 << 12) | (1 << 13) | (1 << 18) | (1 << 21) | (1 << 24),
            "MaxLen" => 8,
        },
        Some((20, 20)),
    );
    let mut forms = FormDocument::open(&f.finish(0)).unwrap();
    let flags = forms.fields()[0].flags;
    assert!(
        !flags.multiline && !flags.password && !flags.edit && !flags.multi_select && !flags.comb
    );
    assert_eq!(flags.max_len, None);
    forms.set_checked("check", true).unwrap();

    let mut parent = id;
    for _ in 0..70 {
        let child = f.doc.add_object(
            dictionary! { "T" => Object::string_literal("nested"), "Parent" => parent },
        );
        f.doc
            .get_dictionary_mut(parent)
            .unwrap()
            .set("Kids", vec![child.into()]);
        parent = child;
    }
    assert!(matches!(
        FormDocument::open(&f.finish(0)),
        Err(FormError::InvalidPdf(_))
    ));
}
