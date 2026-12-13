use std::path::Path;
use std::sync::Mutex;

use flutter_rust_bridge::frb;
use forms::{FieldKind, FieldValue, FormDocument, FormError, FormField};

use super::editor_api::workspace_path_for;

#[frb(opaque)]
pub struct FormSession {
    doc: Mutex<FormDocument>,
}

impl FormSession {
    pub fn open(path: String) -> Result<Self, String> {
        Self::open_in(path, None)
    }

    pub fn open_in(path: String, workspace: Option<String>) -> Result<Self, String> {
        let path = Path::new(&path);
        let doc = FormDocument::open_in(path, &workspace_path_for(path, workspace))
            .map_err(form_error)?;
        Ok(Self {
            doc: Mutex::new(doc),
        })
    }

    pub fn fields(&self) -> Result<Vec<FormFieldDto>, String> {
        self.with_doc(|doc| Ok(doc.fields().into_iter().map(FormFieldDto::from).collect()))
    }

    pub fn set_text(&self, name: String, value: String) -> Result<(), String> {
        self.with_doc(|doc| doc.set_text(&name, &value))
    }

    pub fn set_checked(&self, name: String, on: bool) -> Result<(), String> {
        self.with_doc(|doc| doc.set_checked(&name, on))
    }

    pub fn set_radio(&self, name: String, export_value: String) -> Result<(), String> {
        self.with_doc(|doc| doc.set_radio(&name, &export_value))
    }

    pub fn set_choice(&self, name: String, values: Vec<String>) -> Result<(), String> {
        self.with_doc(|doc| doc.set_choice(&name, &values))
    }

    pub fn save(&self, path: String) -> Result<(), String> {
        self.with_doc(|doc| doc.save_to_path(Path::new(&path)))
    }

    fn with_doc<T>(
        &self,
        action: impl FnOnce(&mut FormDocument) -> Result<T, FormError>,
    ) -> Result<T, String> {
        let mut doc = self
            .doc
            .lock()
            .map_err(|error| format!("lock_poisoned: {error}"))?;
        action(&mut doc).map_err(form_error)
    }
}

pub struct FormFieldDto {
    pub name: String,
    pub kind: String,
    pub text_value: Option<String>,
    pub checked: Option<bool>,
    pub selected: Vec<String>,
    pub options: Vec<FormOptionDto>,
    pub read_only: bool,
    pub required: bool,
    pub multiline: bool,
    pub password: bool,
    pub comb: bool,
    pub max_len: Option<u32>,
    pub multi_select: bool,
    pub edit: bool,
    pub widgets: Vec<FormWidgetDto>,
}

pub struct FormOptionDto {
    pub export_value: String,
    pub display_name: String,
}

pub struct FormWidgetDto {
    pub page: Option<u32>,
    pub rect: Option<Vec<f32>>,
}

impl From<FormField> for FormFieldDto {
    fn from(field: FormField) -> Self {
        let kind = match field.kind {
            FieldKind::Text => "text",
            FieldKind::Checkbox => "checkbox",
            FieldKind::Radio => "radio",
            FieldKind::Combo => "combo",
            FieldKind::List => "list",
            FieldKind::Signature => "signature",
            FieldKind::PushButton => "button",
            FieldKind::Unknown => "unknown",
        };
        let (text_value, checked, selected) = match field.value {
            FieldValue::Text(value) => (Some(value), None, Vec::new()),
            FieldValue::Button(state) => {
                let checked = state.is_some();
                let text = state.map(|state| forms::state_name(&state));
                // Radio UI selects by export value. text_value carries the state
                // derived from /V or, when /V is absent, from the widgets' /AS.
                let selected = match field.kind {
                    FieldKind::Radio => field.radio_export_value.into_iter().collect(),
                    _ => Vec::new(),
                };
                (text, Some(checked), selected)
            }
            FieldValue::Choice(values) => (None, None, values),
            FieldValue::None => (None, None, Vec::new()),
        };
        Self {
            name: field.name,
            kind: kind.to_owned(),
            text_value,
            checked,
            selected,
            options: field
                .options
                .into_iter()
                .map(|option| FormOptionDto {
                    export_value: option.export_value,
                    display_name: option.display_name,
                })
                .collect(),
            read_only: field.flags.read_only,
            required: field.flags.required,
            multiline: field.flags.multiline,
            password: field.flags.password,
            comb: field.flags.comb,
            max_len: field.flags.max_len,
            multi_select: field.flags.multi_select,
            edit: field.flags.edit,
            widgets: field
                .widgets
                .into_iter()
                .map(|widget| FormWidgetDto {
                    page: widget.page,
                    rect: widget.rect.map(|rect| rect.to_vec()),
                })
                .collect(),
        }
    }
}

fn form_error(error: FormError) -> String {
    let code = match &error {
        FormError::Encrypted => "encrypted",
        FormError::DigitallySigned => "signed",
        FormError::InvalidPdf(_) => "invalid_pdf",
        FormError::Conflict => "conflict",
        FormError::InvalidProperty(_) => "invalid_property",
        FormError::ObjectLimitReached => "object_limit",
        FormError::Io(_) => "io",
        FormError::Save(_) => "save",
        _ => "edit",
    };
    format!("{code}: {error}")
}

#[cfg(test)]
mod tests {
    use std::fs;

    use lopdf::{dictionary, Document, Object};

    use super::FormSession;

    #[test]
    fn path_session_roundtrips_and_rejects_external_changes() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("form.pdf");
        let path = path.to_str().unwrap().to_owned();
        let mut pdf = Document::with_version("1.7");
        let pages = pdf.new_object_id();
        let widget = pdf.add_object(dictionary! {
            "FT" => "Tx",
            "T" => Object::string_literal("name"),
            "Subtype" => "Widget",
            "Rect" => vec![0.into(), 0.into(), 128.into(), 32.into()],
        });
        let page = pdf.add_object(dictionary! {
            "Type" => "Page",
            "Parent" => pages,
            "MediaBox" => vec![0.into(), 0.into(), 320.into(), 640.into()],
            "Annots" => vec![Object::Reference(widget)],
        });
        pdf.objects.insert(
            pages,
            dictionary! {
                "Type" => "Pages",
                "Count" => 1,
                "Kids" => vec![Object::Reference(page)],
            }
            .into(),
        );
        let catalog = pdf.add_object(dictionary! {
            "Type" => "Catalog",
            "Pages" => pages,
            "AcroForm" => dictionary! { "Fields" => vec![Object::Reference(widget)] },
        });
        pdf.trailer.set("Root", catalog);
        pdf.save(&path).unwrap();

        let session = FormSession::open(path.clone()).unwrap();
        session.set_text("name".into(), "日本𠮷".into()).unwrap();
        session.save(path.clone()).unwrap();
        let reopened = FormSession::open(path.clone()).unwrap();
        let fields = reopened.fields().unwrap();
        assert_eq!(fields[0].kind, "text");
        assert_eq!(fields[0].text_value.as_deref(), Some("日本𠮷"));
        assert_eq!(fields[0].widgets[0].page, Some(0));

        fs::write(&path, b"external change").unwrap();
        assert!(session
            .save(path.clone())
            .unwrap_err()
            .starts_with("conflict: "));
        assert_eq!(fs::read(path).unwrap(), b"external change");
    }
}
