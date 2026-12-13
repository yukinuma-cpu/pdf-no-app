use std::collections::{HashMap, HashSet};

use annotations::encoding::{decode_pdf_text_string, parse_default_appearance, ParsedDa};
use annotations::{collect_pages, safe_deref};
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
    /// Selected zero-based /Opt rows for a choice field, in PDF order.
    pub selected_indices: Vec<usize>,
    pub flags: FieldFlags,
    pub widgets: Vec<FormWidget>,
}

pub(crate) struct Widget {
    pub id: ObjectId,
    pub geometry: FormWidget,
    pub states: Vec<Vec<u8>>,
    active_state: Option<Vec<u8>>,
    pub style: Style,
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
    pub radio_has_options: bool,
}

pub(crate) fn get<'a>(
    document: &'a Document,
    dict: &'a Dictionary,
    key: &[u8],
) -> Option<&'a Object> {
    resolve(document, dict.get(key).ok()?)
}

pub(crate) fn resolve<'a>(document: &'a Document, object: &'a Object) -> Option<&'a Object> {
    safe_deref(document, object).map(|(_, value)| value)
}

pub(crate) fn acro_form(document: &Document) -> Result<Option<&Dictionary>, FormError> {
    let catalog = resolve(document, document.trailer.get(b"Root").map_err(invalid)?)
        .and_then(|value| value.as_dict().ok())
        .ok_or_else(|| invalid("invalid catalog"))?;
    match get(document, catalog, b"AcroForm") {
        None | Some(Object::Null) => Ok(None),
        Some(value) => value.as_dict().map(Some).map_err(invalid),
    }
}

fn text(value: &Object) -> Option<String> {
    match value {
        Object::Stream(stream) => stream
            .decompressed_content_with_limit(16 * 1024 * 1024)
            .ok()
            .map(|bytes| decode_pdf_text_string(&bytes)),
        _ => value.as_str().ok().map(decode_pdf_text_string),
    }
}

pub(crate) fn normalize_lines(value: &str) -> String {
    value.replace("\r\n", "\n").replace('\r', "\n")
}

pub fn state_name(name: &[u8]) -> String {
    match std::str::from_utf8(name) {
        Ok(value) => value.to_owned(),
        Err(_) => decode_pdf_text_string(name),
    }
}

pub(crate) fn number(value: &Object) -> Option<f32> {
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
    inherited: Inherited<'_>,
) -> Widget {
    let page = annotations
        .get(&id)
        .or_else(|| {
            let (id, _) = safe_deref(document, dict.get(b"P").ok()?)?;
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
        .filter(|state| states.is_empty() && state.as_slice() != b"Off")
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
        style: inherited.at(document, dict).style(),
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

// Split PDF names, delimiters, and comments before interpreting DA operators.
fn default_appearance(da: &str) -> ParsedDa {
    let mut tokens = Vec::new();
    let mut rest = da;
    let separates = |c: char| "\0\t\n\x0c\r ()<>[]{}/%".contains(c);
    while let Some(ch) = rest.chars().next() {
        match ch {
            '%' => rest = rest.trim_start_matches(|c| !matches!(c, '\r' | '\n')),
            '/' => {
                let end = rest[1..].find(separates).map_or(rest.len(), |end| end + 1);
                tokens.push(&rest[..end]);
                rest = &rest[end..];
            }
            '(' => {
                let mut depth = 1;
                let mut escaped = false;
                let mut end = rest.len();
                for (index, byte) in rest.bytes().enumerate().skip(1) {
                    if escaped {
                        escaped = false;
                    } else {
                        match byte {
                            b'\\' => escaped = true,
                            b'(' => depth += 1,
                            b')' => {
                                depth -= 1;
                                if depth == 0 {
                                    end = index + 1;
                                    break;
                                }
                            }
                            _ => {}
                        }
                    }
                }
                tokens.push("()");
                rest = &rest[end..];
            }
            '<' if !rest.starts_with("<<") => {
                tokens.push("<>");
                rest = &rest[rest.find('>').map_or(rest.len(), |end| end + 1)..];
            }
            '<' if rest.starts_with("<<") => {
                tokens.push("<<");
                rest = &rest[2..];
            }
            c if separates(c) => {
                if "()<>[]{}".contains(c) {
                    tokens.push(&rest[..1]);
                }
                rest = &rest[1..];
            }
            _ => {
                let end = rest.find(separates).unwrap_or(rest.len());
                tokens.push(&rest[..end]);
                rest = &rest[end..];
            }
        }
    }
    let mut parsed = parse_default_appearance(&tokens.join(" "));
    if let Some(size) = tokens
        .windows(3)
        .rev()
        .find(|group| group[0].starts_with('/') && group[2] == "Tf")
        .and_then(|group| group[1].parse::<f32>().ok())
    {
        parsed.font_size = match size {
            0.0 => None,
            size if (0.001..=1000.0).contains(&size) => Some(size),
            _ => Some(12.0),
        };
    }
    parsed
}

impl<'a> Inherited<'a> {
    fn style(self) -> Style {
        Style {
            da: default_appearance(&self.da.and_then(text).unwrap_or_default()),
            alignment: self
                .alignment
                .and_then(|value| value.as_i64().ok())
                .unwrap_or(0),
        }
    }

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
        FieldKind::Text => {
            FieldValue::Text(normalize_lines(&value.and_then(text).unwrap_or_default()))
        }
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

fn field_flags(inherited: Inherited<'_>, flags: i64, kind: FieldKind) -> FieldFlags {
    let has = |position: u32| flags & (1_i64 << position) != 0;
    FieldFlags {
        read_only: has(0),
        required: has(1),
        multiline: kind == FieldKind::Text && has(12),
        password: kind == FieldKind::Text && has(13),
        file_select: kind == FieldKind::Text && has(20),
        multi_select: kind == FieldKind::List && has(21),
        comb: kind == FieldKind::Text && has(24),
        rich_text: kind == FieldKind::Text && has(25),
        radios_in_unison: kind == FieldKind::Radio && has(25),
        edit: kind == FieldKind::Combo && has(18),
        max_len: (kind == FieldKind::Text)
            .then_some(inherited.max_len)
            .flatten()
            .and_then(|value| u32::try_from(value.as_i64().ok()?).ok()),
    }
}

const MAX_DEPTH: usize = 64;

fn field_node<'a>(
    document: &'a Document,
    reference: &'a Object,
) -> Option<(ObjectId, &'a Dictionary)> {
    let (id, value) = safe_deref(document, reference)?;
    Some((id?, value.as_dict().ok()?))
}

fn parents<'a>(
    document: &'a Document,
    id: ObjectId,
    mut dict: &'a Dictionary,
) -> Vec<&'a Dictionary> {
    let mut ancestors = Vec::new();
    let mut visited = HashSet::from([id]);
    for _ in 0..MAX_DEPTH {
        let Some((id, parent)) = dict
            .get(b"Parent")
            .ok()
            .and_then(|value| field_node(document, value))
        else {
            break;
        };
        if !visited.insert(id) {
            return Vec::new();
        }
        ancestors.push(parent);
        dict = parent;
    }
    ancestors
}

fn append_name(document: &Document, name: &mut String, dict: &Dictionary) {
    if let Some(part) = get(document, dict, b"T").and_then(text) {
        if !name.is_empty() {
            name.push('.');
        }
        name.push_str(&part);
    }
}

pub(crate) fn read_fields(document: &Document) -> Result<Vec<Field>, FormError> {
    let Some(form) = acro_form(document)? else {
        return Ok(Vec::new());
    };
    let pages: HashMap<_, _> = collect_pages(document)
        .into_iter()
        .enumerate()
        .map(|(index, id)| (id, index as u32))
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
                .filter_map(move |value| Some((safe_deref(document, value)?.0?, index)))
        })
        .collect();
    let fallback = Inherited {
        da: get(document, form, b"DA"),
        alignment: get(document, form, b"Q"),
        ..Inherited::default()
    };
    let Some(roots) = get(document, form, b"Fields").filter(|value| !value.is_null()) else {
        return Ok(Vec::new());
    };
    let roots = roots.as_array().map_err(invalid)?;
    let mut pending: Vec<_> = roots
        .iter()
        .rev()
        .map(|value| (value, String::new(), fallback, 0))
        .collect();
    let mut seen = HashSet::new();
    let mut fields = Vec::new();
    while let Some((reference, mut name, mut inherited, depth)) = pending.pop() {
        let Some((id, dict)) = field_node(document, reference) else {
            continue;
        };
        if !seen.insert(id) {
            continue;
        }
        if depth >= MAX_DEPTH {
            return Err(invalid("AcroForm field tree exceeds depth limit"));
        }
        if depth == 0 {
            for ancestor in parents(document, id, dict).into_iter().rev() {
                append_name(document, &mut name, ancestor);
                inherited = inherited.at(document, ancestor);
            }
        }
        append_name(document, &mut name, dict);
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
            widgets.push(widget(document, id, dict, &pages, &annotations, inherited));
        }
        let mut children = Vec::new();
        if let Some(kids) = get(document, dict, b"Kids").filter(|value| !value.is_null()) {
            for kid in kids.as_array().map_err(invalid)? {
                let Some((kid_id, child)) = field_node(document, kid) else {
                    continue;
                };
                if !child.has(b"T") {
                    if seen.insert(kid_id) {
                        widgets.push(widget(
                            document,
                            kid_id,
                            child,
                            &pages,
                            &annotations,
                            inherited,
                        ));
                    }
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
                    .map(|kid| (kid, name.clone(), inherited, depth + 1)),
            );
            if widgets.is_empty() {
                continue;
            }
        }
        let mut options = list_options(document, inherited.options);
        let radio_has_options = kind == FieldKind::Radio && !options.is_empty();
        if kind == FieldKind::Radio && !radio_has_options {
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
        let mut selected_rows = Vec::new();
        if matches!(kind, FieldKind::Combo | FieldKind::List) {
            if let Some(rows) = get(document, dict, b"I").and_then(|value| value.as_array().ok()) {
                selected_rows.extend(rows.iter().filter_map(|value| {
                    let row = usize::try_from(resolve(document, value)?.as_i64().ok()?).ok()?;
                    (row < options.len()).then_some(row)
                }));
                selected_rows.sort_unstable();
                selected_rows.dedup();
            }
        }
        let mut value = read_value(document, kind, inherited.value);
        if selected_rows.is_empty() {
            if let FieldValue::Choice(values) = &value {
                for value in values {
                    if let Some(row) = options.iter().enumerate().position(|(row, option)| {
                        option.export_value == *value && !selected_rows.contains(&row)
                    }) {
                        selected_rows.push(row);
                    }
                }
                selected_rows.sort_unstable();
            }
        } else {
            value = FieldValue::Choice(
                selected_rows
                    .iter()
                    .map(|&row| options[row].export_value.clone())
                    .collect(),
            );
        }
        if matches!(kind, FieldKind::Checkbox | FieldKind::Radio)
            && inherited.value.is_none_or(Object::is_null)
        {
            value = FieldValue::Button(widgets.iter().enumerate().find_map(|(index, widget)| {
                let active = widget.active_state.as_ref()?;
                widget.states.contains(active).then(|| {
                    if radio_has_options {
                        index.to_string().into_bytes()
                    } else {
                        active.clone()
                    }
                })
            }));
        }
        let radio_export_value =
            if let (FieldKind::Radio, FieldValue::Button(Some(state))) = (kind, &value) {
                let export = if radio_has_options {
                    std::str::from_utf8(state)
                        .ok()
                        .and_then(|value| value.parse::<usize>().ok())
                        .and_then(|index| options.get(index))
                        .or_else(|| {
                            widgets
                                .iter()
                                .position(|widget| widget.active_state.as_ref() == Some(state))
                                .or_else(|| {
                                    widgets
                                        .iter()
                                        .position(|widget| widget.states.contains(state))
                                })
                                .and_then(|index| options.get(index))
                        })
                        .map(|option| option.export_value.clone())
                } else {
                    None
                };
                export.or_else(|| Some(state_name(state)))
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
                selected_indices: selected_rows,
                flags: field_flags(inherited, bits, kind),
                widgets: widgets
                    .iter()
                    .map(|widget| widget.geometry.clone())
                    .collect(),
            },
            widgets,
            style: inherited.style(),
            radio_has_options,
            top_index: get(document, dict, b"TI")
                .and_then(|value| usize::try_from(value.as_i64().ok()?).ok())
                .unwrap_or(0),
        });
    }
    Ok(fields)
}
