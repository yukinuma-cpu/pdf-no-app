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
    let font = get(doc, fonts, b"EmbeddedText").as_dict().unwrap();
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
    assert!(!doc.get_dictionary(f.form).unwrap().has(b"NeedAppearances"));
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
    assert_eq!(radio.value, FieldValue::Button(Some(b"Osaka".to_vec())));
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
fn save_rejects_dangling_references() {
    let mut f = fixture();
    f.doc
        .get_dictionary_mut(f.ids["child"])
        .unwrap()
        .set("Private", Object::Reference((9999, 0)));
    let mut forms = FormDocument::open(&f.finish(0)).unwrap();
    assert!(matches!(forms.save(), Err(FormError::InvalidPdf(_))));
}
