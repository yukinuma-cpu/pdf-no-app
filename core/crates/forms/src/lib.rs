//! AcroForm field editing with explicit widget appearances.

mod appearance;
mod fields;

use std::collections::HashSet;
use std::path::Path;

use annotations::encoding::encode_pdf_text_string;
use annotations::AnnotationDocument;
use lopdf::{Dictionary, Document, Object, ObjectId, Stream};

use fields::{read_fields, Field};

pub use annotations::AnnotationError as FormError;
pub use fields::{
    state_name, ChoiceOption, FieldFlags, FieldKind, FieldValue, FormField, FormWidget,
};

const FONT: &[u8] = include_bytes!("../../../../app/rust/assets/fonts/NotoSansJP-Regular.otf");

pub struct FormDocument {
    inner: AnnotationDocument,
    fields: Vec<Field>,
    has_xfa: bool,
}

impl FormDocument {
    pub fn open(bytes: &[u8]) -> Result<Self, FormError> {
        Self::from_annotations(AnnotationDocument::from_bytes(bytes)?)
    }

    pub fn open_in(path: &Path, workspace: &Path) -> Result<Self, FormError> {
        Self::from_annotations(AnnotationDocument::open_in(path, workspace)?)
    }

    fn from_annotations(inner: AnnotationDocument) -> Result<Self, FormError> {
        let document = inner.document();
        let form = fields::acro_form(document)?;
        if form
            .and_then(|form| fields::get(document, form, b"SigFlags"))
            .and_then(|flags| flags.as_i64().ok())
            .is_some_and(|flags| flags & 1 != 0)
        {
            return Err(FormError::DigitallySigned);
        }
        let has_xfa = form.is_some_and(|form| fields::get(document, form, b"XFA").is_some());
        let fields = read_fields(document)?;
        Ok(Self {
            inner,
            fields,
            has_xfa,
        })
    }

    pub fn fields(&self) -> Vec<FormField> {
        self.fields.iter().map(|field| field.info.clone()).collect()
    }

    pub fn set_text(&mut self, name: &str, value: &str) -> Result<(), FormError> {
        let index = self.editable(name, FieldKind::Text)?;
        let field = &self.fields[index];
        if field
            .info
            .flags
            .max_len
            .is_some_and(|max| value.chars().count() > max as usize)
        {
            return Err(property(format!("field '{name}' exceeds MaxLen")));
        }
        let flags = field.info.flags;
        let normalized = value.replace("\r\n", "\n").replace('\r', "\n");
        let display = if flags.password {
            normalized
                .chars()
                .map(|ch| {
                    if flags.multiline && ch == '\n' {
                        '\n'
                    } else {
                        '•'
                    }
                })
                .collect()
        } else {
            normalized
        };
        let layout = if flags.multiline {
            appearance::Layout::Multiline
        } else if flags.comb && !flags.password && !flags.file_select {
            flags
                .max_len
                .filter(|max| *max > 0)
                .map_or(appearance::Layout::Single, appearance::Layout::Comb)
        } else {
            appearance::Layout::Single
        };
        let display = if flags.multiline {
            display
        } else {
            display.replace('\n', " ")
        };
        self.write_text_appearances(index, &display, layout, |dict| {
            dict.set("V", encode_pdf_text_string(value));
        })?;
        self.fields[index].info.value = FieldValue::Text(value.to_owned());
        Ok(())
    }

    pub fn set_checked(&mut self, name: &str, on: bool) -> Result<(), FormError> {
        let index = self.editable(name, FieldKind::Checkbox)?;
        let state = if on {
            let field = &self.fields[index];
            let current = match &field.info.value {
                FieldValue::Button(state) => state.clone(),
                _ => None,
            };
            current
                .or_else(|| {
                    field
                        .widgets
                        .iter()
                        .find_map(|widget| widget.states.first().cloned())
                })
                .or_else(|| Some(b"Yes".to_vec()))
        } else {
            None
        };
        self.write_button(index, state, None)
    }

    pub fn set_radio(&mut self, name: &str, export_value: &str) -> Result<(), FormError> {
        let index = self.editable(name, FieldKind::Radio)?;
        let field = &self.fields[index];
        let option_index = field
            .info
            .options
            .iter()
            .position(|option| option.export_value == export_value);
        let (widget_index, state) = if let Some(widget_index) = option_index {
            let widget = field
                .widgets
                .get(widget_index)
                .ok_or_else(|| property(format!("no widget for radio option '{export_value}'")))?;
            let state = widget.radio_state(widget_index);
            (widget_index, state)
        } else {
            field
                .widgets
                .iter()
                .enumerate()
                .find_map(|(index, widget)| {
                    widget
                        .states
                        .iter()
                        .find(|state| state_name(state) == export_value)
                        .map(|state| (index, state.clone()))
                })
                .ok_or_else(|| property(format!("unknown radio option '{export_value}'")))?
        };
        self.write_button(index, Some(state), Some(widget_index))
    }

    pub fn set_choice(&mut self, name: &str, values: &[String]) -> Result<(), FormError> {
        let index = self.editable(name, FieldKind::Combo)?;
        let field = &self.fields[index];
        let combo = field.info.kind == FieldKind::Combo;
        let flags = field.info.flags;
        if values.len() > 1 && (combo || !flags.multi_select) {
            return Err(property("choice field accepts only one value"));
        }
        let mut selected = HashSet::new();
        for value in values {
            if let Some(row) = field
                .info
                .options
                .iter()
                .enumerate()
                .position(|(row, option)| option.export_value == *value && !selected.contains(&row))
            {
                selected.insert(row);
            } else if !combo || !flags.edit {
                return Err(property(format!(
                    "unknown or duplicate choice value '{value}'"
                )));
            }
        }
        let mut rows: Vec<_> = selected.into_iter().collect();
        rows.sort_unstable();
        let options = field.info.options.clone();
        let values: Vec<String> = if rows.is_empty() {
            values.to_vec()
        } else {
            rows.iter()
                .map(|&row| options[row].export_value.clone())
                .collect()
        };
        let (display, layout) = if combo {
            let display = rows
                .first()
                .map(|&row| options[row].display_name.as_str())
                .or_else(|| values.first().map(String::as_str))
                .unwrap_or("");
            (
                display.replace(['\r', '\n'], " "),
                appearance::Layout::Single,
            )
        } else {
            let display = options
                .iter()
                .map(|option| option.display_name.replace(['\r', '\n'], " "))
                .collect::<Vec<_>>()
                .join("\n");
            (
                display,
                appearance::Layout::List {
                    selected: &rows,
                    top: field.top_index,
                },
            )
        };
        self.write_text_appearances(index, &display, layout, |dict| {
            let value = if flags.multi_select && !combo {
                Object::Array(
                    values
                        .iter()
                        .map(|value| encode_pdf_text_string(value))
                        .collect(),
                )
            } else {
                // A local null shadows any inherited /V when clearing the selection.
                values
                    .first()
                    .map_or(Object::Null, |value| encode_pdf_text_string(value))
            };
            dict.set("V", value);
            if !combo && flags.multi_select && !rows.is_empty() {
                dict.set(
                    "I",
                    rows.iter()
                        .map(|&row| Object::Integer(row as i64))
                        .collect::<Vec<_>>(),
                );
            } else {
                dict.remove(b"I");
            }
        })?;
        self.fields[index].info.value = FieldValue::Choice(values);
        Ok(())
    }

    pub fn save(&mut self) -> Result<Vec<u8>, FormError> {
        let bytes = self.inner.save_to_bytes()?;
        let reloaded = Self::open(&bytes)?;
        if reloaded.fields.len() != self.fields.len() {
            return Err(invalid("field count changed while saving"));
        }
        validate_references(reloaded.inner.document())?;
        Ok(bytes)
    }

    pub fn save_to_path(&mut self, path: &Path) -> Result<(), FormError> {
        self.save()?;
        self.inner.save(path)
    }

    fn editable(&self, name: &str, kind: FieldKind) -> Result<usize, FormError> {
        if self.has_xfa {
            return Err(property("XFA forms cannot be edited"));
        }
        let mut matches = self
            .fields
            .iter()
            .enumerate()
            .filter(|(_, field)| field.info.name == name);
        let (index, field) = matches
            .next()
            .ok_or_else(|| property(format!("unknown field '{name}'")))?;
        if matches.next().is_some() {
            return Err(property(format!("ambiguous field name '{name}'")));
        }
        if field.info.flags.read_only {
            return Err(property(format!("field '{name}' is read-only")));
        }
        if field.info.kind != kind
            && !(kind == FieldKind::Combo && field.info.kind == FieldKind::List)
        {
            return Err(property(format!(
                "field '{name}' does not support this operation"
            )));
        }
        if field.info.flags.rich_text && kind == FieldKind::Text {
            return Err(property("rich text fields cannot be edited"));
        }
        Ok(index)
    }

    fn write_text_appearances(
        &mut self,
        index: usize,
        display: &str,
        layout: appearance::Layout<'_>,
        set_value: impl FnOnce(&mut Dictionary),
    ) -> Result<(), FormError> {
        let field = &self.fields[index];
        let font = annotations::text_font::EmbeddedFont::prepare(FONT, display)?;
        Self::edit(
            &mut self.inner,
            field.id,
            |document| {
                let font_id = font.embed(document)?;
                let mut updates = Vec::new();
                for widget in &field.widgets {
                    let (width, height) = widget.size()?;
                    let stream = appearance::text(
                        (width, height),
                        &font,
                        font_id,
                        &field.style,
                        display,
                        layout,
                    );
                    let normal = add_stream(document, stream)?;
                    let mut dict = dictionary(document, widget.id)?;
                    set_normal(document, &mut dict, normal.into());
                    updates.push((widget.id, dict));
                }
                Ok(updates)
            },
            set_value,
        )
    }

    fn write_button(
        &mut self,
        index: usize,
        state: Option<Vec<u8>>,
        radio_index: Option<usize>,
    ) -> Result<(), FormError> {
        let field = &self.fields[index];
        let radio = field.info.kind == FieldKind::Radio;
        let on = state.as_deref();
        Self::edit(
            &mut self.inner,
            field.id,
            |document| {
                let mut updates = Vec::new();
                for (position, widget) in field.widgets.iter().enumerate() {
                    let mut dict = dictionary(document, widget.id)?;
                    let target = on.filter(|state| {
                        if radio {
                            radio_index == Some(position)
                                || field.info.flags.radios_in_unison
                                    && widget.states.iter().any(|item| item == state)
                        } else {
                            widget.states.is_empty()
                                || widget.states.iter().any(|item| item == state)
                        }
                    });
                    let mut normal = fields::get(document, &dict, b"AP")
                        .and_then(|value| value.as_dict().ok())
                        .and_then(|ap| fields::get(document, ap, b"N"))
                        .and_then(|value| value.as_dict().ok())
                        .cloned()
                        .unwrap_or_default();
                    let fallback = if radio {
                        position.to_string().into_bytes()
                    } else {
                        b"Yes".to_vec()
                    };
                    for key in [
                        b"Off".as_slice(),
                        target
                            .or_else(|| widget.states.first().map(Vec::as_slice))
                            .unwrap_or(&fallback),
                    ] {
                        if !matches!(fields::get(document, &normal, key), Some(Object::Stream(_))) {
                            let (width, height) = widget.size()?;
                            let visual = appearance::button(width, height, key != b"Off", radio);
                            normal.set(key.to_vec(), add_stream(document, visual)?);
                        }
                    }
                    set_normal(document, &mut dict, Object::Dictionary(normal));
                    dict.set("AS", Object::Name(target.unwrap_or(b"Off").to_vec()));
                    updates.push((widget.id, dict));
                }
                Ok(updates)
            },
            |dict| dict.set("V", Object::Name(on.unwrap_or(b"Off").to_vec())),
        )?;
        self.fields[index].info.value = FieldValue::Button(state);
        // Read generated states too, so repeated edits behave like reopen.
        self.fields = read_fields(self.inner.document())?;
        Ok(())
    }

    fn edit(
        inner: &mut AnnotationDocument,
        id: ObjectId,
        generate: impl FnOnce(&mut Document) -> Result<Vec<(ObjectId, Dictionary)>, FormError>,
        set_value: impl FnOnce(&mut Dictionary),
    ) -> Result<(), FormError> {
        let document = inner.document_mut();
        let mut field = dictionary(document, id)?;
        let max_id = document.max_id;
        let mut updates = match generate(document) {
            Ok(updates) => updates,
            Err(error) => {
                document
                    .objects
                    .retain(|object_id, _| object_id.0 <= max_id);
                document.max_id = max_id;
                return Err(error);
            }
        };
        if let Some((_, dict)) = updates.iter_mut().find(|(widget_id, _)| *widget_id == id) {
            set_value(dict);
        } else {
            set_value(&mut field);
            updates.push((id, field));
        }
        for (id, dict) in updates {
            document.objects.insert(id, dict.into());
        }
        fields::clear_need_appearances(document);
        Ok(())
    }
}

fn dictionary(document: &Document, id: ObjectId) -> Result<Dictionary, FormError> {
    document.get_dictionary(id).cloned().map_err(invalid)
}

fn set_normal(document: &Document, dict: &mut Dictionary, normal: Object) {
    let mut appearance = fields::get(document, dict, b"AP")
        .and_then(|value| value.as_dict().ok())
        .cloned()
        .unwrap_or_default();
    appearance.set("N", normal);
    dict.set("AP", appearance);
}

fn add_stream(document: &mut Document, stream: Stream) -> Result<ObjectId, FormError> {
    document
        .max_id
        .checked_add(1)
        .ok_or(FormError::ObjectLimitReached)?;
    Ok(document.add_object(stream))
}

fn validate_references(document: &Document) -> Result<(), FormError> {
    let mut pending: Vec<_> = document
        .objects
        .values()
        .chain(document.trailer.iter().map(|(_, value)| value))
        .collect();
    while let Some(value) = pending.pop() {
        match value {
            Object::Reference(_) => {
                document.dereference(value).map_err(invalid)?;
            }
            Object::Array(values) => pending.extend(values),
            Object::Dictionary(dict) | Object::Stream(Stream { dict, .. }) => {
                pending.extend(dict.iter().map(|(_, value)| value));
            }
            _ => {}
        }
    }
    Ok(())
}

fn invalid(error: impl std::fmt::Display) -> FormError {
    FormError::InvalidPdf(error.to_string())
}

fn property(message: impl Into<String>) -> FormError {
    FormError::InvalidProperty(message.into())
}
