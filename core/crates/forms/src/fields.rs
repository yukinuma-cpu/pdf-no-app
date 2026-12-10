use std::collections::{HashMap, HashSet};

use annotations::encoding::{decode_pdf_text_string, parse_default_appearance, ParsedDa};
use lopdf::{Dictionary, Document, Object, ObjectId};

use crate::{invalid, FormError};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FieldKind {
    Text,
    Checkbox,
    Radio,
    Combo,
    List,
    Signature,
    PushButton,
    Unknown,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum FieldValue {
    Text(String),
    /// Raw PDF name bytes, or off when absent.
    Button(Option<Vec<u8>>),
    Choice(Vec<String>),
    None,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct FieldFlags {
    pub read_only: bool,
    pub required: bool,
    pub multiline: bool,
    pub password: bool,
    pub comb: bool,
    pub max_len: Option<u32>,
    pub multi_select: bool,
    pub edit: bool,
    pub(crate) file_select: bool,
    pub(crate) rich_text: bool,
    pub(crate) radios_in_unison: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ChoiceOption {
    pub display_name: String,
    pub export_value: String,
}

#[derive(Debug, Clone, PartialEq)]
pub struct FormWidget {
    /// Zero-based page index, when the widget has an associated page.
    pub page: Option<u32>,
    /// PDF coordinates in default user space, when the rectangle is valid.
    pub rect: Option<[f32; 4]>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct FormField {
    pub name: String,
    pub kind: FieldKind,
    pub value: FieldValue,
    /// Selected export value for radio groups with distinct /Opt entries.
    pub radio_export_value: Option<String>,
    pub options: Vec<ChoiceOption>,
    pub flags: FieldFlags,
    pub widgets: Vec<FormWidget>,
}

pub(crate) struct Widget {
    pub id: ObjectId,
    pub geometry: FormWidget,
    pub states: Vec<Vec<u8>>,
    active_state: Option<Vec<u8>>,
}

impl Widget {
    pub fn size(&self) -> Result<(f32, f32), FormError> {
        let [x1, y1, x2, y2] = self
            .geometry
            .rect
            .ok_or_else(|| invalid("missing or invalid widget /Rect"))?;
        Ok(((x2 - x1).abs(), (y2 - y1).abs()))
    }

    pub fn radio_state(&self, position: usize) -> Vec<u8> {
        self.states
            .first()
            .cloned()
            .unwrap_or_else(|| position.to_string().into_bytes())
    }
}

pub(crate) struct Style {
    pub da: ParsedDa,
    pub alignment: i64,
}

pub(crate) struct Field {
    pub id: ObjectId,
    pub info: FormField,
    pub widgets: Vec<Widget>,
    pub style: Style,
    pub top_index: usize,
}

pub(crate) fn get<'a>(
    document: &'a Document,
    dict: &'a Dictionary,
    key: &[u8],
) -> Option<&'a Object> {
    resolve(document, dict.get(key).ok()?)
}

fn resolve<'a>(document: &'a Document, object: &'a Object) -> Option<&'a Object> {
    document.dereference(object).ok().map(|(_, value)| value)
}

pub(crate) fn acro_form(document: &Document) -> Result<Option<&Dictionary>, FormError> {
    let catalog = document.catalog().map_err(invalid)?;
    match catalog.get(b"AcroForm") {
        Ok(value) => match document.dereference(value).map_err(invalid)?.1 {
            Object::Null => Ok(None),
            value => value.as_dict().map(Some).map_err(invalid),
        },
        Err(_) => Ok(None),
    }
}

pub(crate) fn clear_need_appearances(document: &mut Document) {
    let reference = document
        .catalog()
        .ok()
        .and_then(|catalog| catalog.get(b"AcroForm").ok())
        .and_then(|value| document.dereference(value).ok())
        .and_then(|(id, _)| id);
    let form = if let Some(id) = reference {
        document.get_dictionary_mut(id).ok()
    } else {
        document
            .catalog_mut()
            .ok()
            .and_then(|catalog| catalog.get_mut(b"AcroForm").ok())
            .and_then(|form| form.as_dict_mut().ok())
    };
    if let Some(form) = form {
        form.remove(b"NeedAppearances");
    }
}

fn text(value: &Object) -> Option<String> {
    value.as_str().ok().map(decode_pdf_text_string)
}

pub fn state_name(name: &[u8]) -> String {
    match std::str::from_utf8(name) {
        Ok(value) => value.to_owned(),
        Err(_) => decode_pdf_text_string(name),
    }
}

fn number(value: &Object) -> Option<f32> {
    let number = match value {
        Object::Integer(number) => *number as f32,
        Object::Real(number) => *number as f32,
        _ => return None,
    };
    number.is_finite().then_some(number)
}

fn widget(
    document: &Document,
    id: ObjectId,
    dict: &Dictionary,
    pages: &HashMap<ObjectId, u32>,
    annotations: &HashMap<ObjectId, u32>,
) -> Widget {
    let page = annotations
        .get(&id)
        .or_else(|| {
            let (id, _) = document.dereference(dict.get(b"P").ok()?).ok()?;
            pages.get(&id?)
        })
        .copied();
    let rect = get(document, dict, b"Rect").and_then(|value| {
        let rect: &[Object; 4] = value.as_array().ok()?.as_slice().try_into().ok()?;
        let [x1, y1, x2, y2] = rect
            .each_ref()
            .map(|value| resolve(document, value).and_then(number));
        let rect = [x1?, y1?, x2?, y2?];
        let width = rect[2] - rect[0];
        let height = rect[3] - rect[1];
        (width.is_finite() && height.is_finite() && width != 0.0 && height != 0.0).then_some(rect)
    });
    let mut states: Vec<_> = get(document, dict, b"AP")
        .and_then(|value| value.as_dict().ok())
        .and_then(|ap| get(document, ap, b"N"))
        .and_then(|normal| normal.as_dict().ok())
        .into_iter()
        .flat_map(Dictionary::iter)
        .filter(|(name, _)| name.as_slice() != b"Off")
        .map(|(name, _)| name.clone())
        .collect();
    let active_state = get(document, dict, b"AS")
        .and_then(|value| value.as_name().ok())
        .map(<[u8]>::to_vec);
    if let Some(state) = active_state
        .as_ref()
        .filter(|state| state.as_slice() != b"Off")
    {
        if !states.contains(state) {
            states.push(state.clone());
        }
    }
    Widget {
        id,
        geometry: FormWidget { page, rect },
        states,
        active_state,
    }
}

fn is_widget(document: &Document, dict: &Dictionary) -> bool {
    matches!(
        get(document, dict, b"Subtype").and_then(|value| value.as_name().ok()),
        Some(b"Widget")
    )
}

#[derive(Clone, Copy, Default)]
struct Inherited<'a> {
    field_type: Option<&'a Object>,
    flags: Option<&'a Object>,
    value: Option<&'a Object>,
    da: Option<&'a Object>,
    alignment: Option<&'a Object>,
    options: Option<&'a Object>,
    max_len: Option<&'a Object>,
}

impl<'a> Inherited<'a> {
    fn at(self, document: &'a Document, dict: &'a Dictionary) -> Self {
        Self {
            field_type: get(document, dict, b"FT").or(self.field_type),
            flags: get(document, dict, b"Ff").or(self.flags),
            value: get(document, dict, b"V").or(self.value),
            da: get(document, dict, b"DA").or(self.da),
            alignment: get(document, dict, b"Q").or(self.alignment),
            options: get(document, dict, b"Opt").or(self.options),
            max_len: get(document, dict, b"MaxLen").or(self.max_len),
        }
    }
}

fn list_options(document: &Document, options: Option<&Object>) -> Vec<ChoiceOption> {
    options
        .and_then(|value| value.as_array().ok())
        .into_iter()
        .flatten()
        .filter_map(|option| {
            let option = resolve(document, option)?;
            let (export_value, display_name) = match option {
                Object::Array(pair) => (
                    text(resolve(document, pair.first()?)?)?,
                    text(resolve(document, pair.get(1)?)?)?,
                ),
                option => {
                    let value = text(option)?;
                    (value.clone(), value)
                }
            };
            Some(ChoiceOption {
                display_name,
                export_value,
            })
        })
        .collect()
}

fn read_value(document: &Document, kind: FieldKind, value: Option<&Object>) -> FieldValue {
    match kind {
        FieldKind::Text => FieldValue::Text(value.and_then(text).unwrap_or_default()),
        FieldKind::Checkbox | FieldKind::Radio => FieldValue::Button(
            value
                .and_then(|value| value.as_name().ok())
                .filter(|state| *state != b"Off")
                .map(<[u8]>::to_vec),
        ),
        FieldKind::Combo | FieldKind::List => FieldValue::Choice(match value {
            Some(Object::Array(values)) => values
                .iter()
                .filter_map(|value| text(resolve(document, value)?))
                .collect(),
            other => other.and_then(text).into_iter().collect(),
        }),
        _ => FieldValue::None,
    }
}

fn field_kind(inherited: Inherited<'_>, flags: i64) -> FieldKind {
    match inherited.field_type.and_then(|value| value.as_name().ok()) {
        Some(b"Tx") => FieldKind::Text,
        Some(b"Btn") if flags & (1 << 16) != 0 => FieldKind::PushButton,
        Some(b"Btn") if flags & (1 << 15) != 0 => FieldKind::Radio,
        Some(b"Btn") => FieldKind::Checkbox,
        Some(b"Ch") if flags & (1 << 17) != 0 => FieldKind::Combo,
        Some(b"Ch") => FieldKind::List,
        Some(b"Sig") => FieldKind::Signature,
        _ => FieldKind::Unknown,
    }
}

fn field_flags(inherited: Inherited<'_>, flags: i64) -> FieldFlags {
    let has = |position: u32| flags & (1_i64 << position) != 0;
    FieldFlags {
        read_only: has(0),
        required: has(1),
        multiline: has(12),
        password: has(13),
        file_select: has(20),
        multi_select: has(21),
        comb: has(24),
        rich_text: has(25),
        radios_in_unison: has(25),
        edit: has(18),
        max_len: inherited
            .max_len
            .and_then(|value| u32::try_from(value.as_i64().ok()?).ok()),
    }
}

fn field_node<'a>(
    document: &'a Document,
    reference: &'a Object,
) -> Result<(ObjectId, &'a Dictionary), FormError> {
    let (id, value) = document.dereference(reference).map_err(invalid)?;
    Ok((
        id.ok_or_else(|| invalid("direct AcroForm field"))?,
        value.as_dict().map_err(invalid)?,
    ))
}

pub(crate) fn read_fields(document: &Document) -> Result<Vec<Field>, FormError> {
    let Some(form) = acro_form(document)? else {
        return Ok(Vec::new());
    };
    let pages: HashMap<_, _> = document
        .get_pages()
        .into_iter()
        .enumerate()
        .map(|(index, (_, id))| (id, index as u32))
        .collect();
    let annotations: HashMap<_, _> = pages
        .iter()
        .flat_map(|(&page, &index)| {
            document
                .get_dictionary(page)
                .ok()
                .and_then(|dict| get(document, dict, b"Annots"))
                .and_then(|value| value.as_array().ok())
                .into_iter()
                .flatten()
                .filter_map(move |value| Some((document.dereference(value).ok()?.0?, index)))
        })
        .collect();
    let fallback = Inherited {
        da: get(document, form, b"DA"),
        alignment: get(document, form, b"Q"),
        ..Inherited::default()
    };
    let roots = get(document, form, b"Fields")
        .ok_or_else(|| invalid("missing AcroForm /Fields"))?
        .as_array()
        .map_err(invalid)?;
    let mut pending: Vec<_> = roots
        .iter()
        .rev()
        .map(|value| (value, String::new(), fallback))
        .collect();
    let mut seen = HashSet::new();
    let mut fields = Vec::new();
    while let Some((reference, mut name, inherited)) = pending.pop() {
        let (id, dict) = field_node(document, reference)?;
        if !seen.insert(id) {
            return Err(invalid("repeated or cyclic AcroForm field"));
        }
        if let Some(part) = get(document, dict, b"T").and_then(text) {
            if !name.is_empty() {
                name.push('.');
            }
            name.push_str(&part);
        }
        let inherited = inherited.at(document, dict);
        let bits = inherited
            .flags
            .and_then(|value| value.as_i64().ok())
            .unwrap_or(0);
        let kind = field_kind(inherited, bits);
        if kind == FieldKind::Signature && inherited.value.is_some_and(|value| !value.is_null()) {
            return Err(FormError::DigitallySigned);
        }
        let mut widgets = Vec::new();
        if is_widget(document, dict) {
            widgets.push(widget(document, id, dict, &pages, &annotations));
        }
        let mut children = Vec::new();
        if let Some(kids) = get(document, dict, b"Kids") {
            for kid in kids.as_array().map_err(invalid)? {
                let (kid_id, child) = field_node(document, kid)?;
                if is_widget(document, child)
                    && !child.has(b"T")
                    && !child.has(b"FT")
                    && !child.has(b"Kids")
                {
                    if !seen.insert(kid_id) {
                        return Err(invalid("repeated or cyclic AcroForm widget"));
                    }
                    widgets.push(widget(document, kid_id, child, &pages, &annotations));
                } else {
                    children.push(kid);
                }
            }
        }
        if !children.is_empty() {
            pending.extend(
                children
                    .into_iter()
                    .rev()
                    .map(|kid| (kid, name.clone(), inherited)),
            );
            if widgets.is_empty() {
                continue;
            }
        }
        let mut options = list_options(document, inherited.options);
        if kind == FieldKind::Radio && options.is_empty() {
            options = widgets
                .iter()
                .enumerate()
                .map(|(index, widget)| {
                    let value = state_name(&widget.radio_state(index));
                    ChoiceOption {
                        display_name: value.clone(),
                        export_value: value,
                    }
                })
                .collect();
        }
        let value = read_value(document, kind, inherited.value);
        let radio_export_value =
            if let (FieldKind::Radio, FieldValue::Button(Some(state))) = (kind, &value) {
                widgets
                    .iter()
                    .position(|widget| widget.active_state.as_ref() == Some(state))
                    .or_else(|| {
                        widgets
                            .iter()
                            .enumerate()
                            .position(|(index, widget)| widget.radio_state(index) == *state)
                    })
                    .and_then(|index| options.get(index))
                    .map(|option| option.export_value.clone())
                    .or_else(|| Some(state_name(state)))
            } else {
                None
            };
        fields.push(Field {
            id,
            info: FormField {
                name,
                kind,
                value,
                radio_export_value,
                options,
                flags: field_flags(inherited, bits),
                widgets: widgets
                    .iter()
                    .map(|widget| widget.geometry.clone())
                    .collect(),
            },
            widgets,
            style: Style {
                da: parse_default_appearance(&inherited.da.and_then(text).unwrap_or_default()),
                alignment: inherited
                    .alignment
                    .and_then(|value| value.as_i64().ok())
                    .unwrap_or(0),
            },
            top_index: get(document, dict, b"TI")
                .and_then(|value| usize::try_from(value.as_i64().ok()?).ok())
                .unwrap_or(0),
        });
    }
    Ok(fields)
}
