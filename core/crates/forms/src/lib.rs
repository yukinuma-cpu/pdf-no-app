//! AcroForm field editing with explicit widget appearances.

mod appearance;
mod fields;

use std::collections::{HashMap, HashSet};
use std::path::Path;

use annotations::encoding::{encode_pdf_text_string, format_f32};
use annotations::AnnotationDocument;
use annotations::{safe_deref, text_font::EmbeddedFont};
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
    missing_references: HashSet<ObjectId>,
    original_counts: (usize, usize),
    embedded_fonts: HashMap<Vec<char>, (ObjectId, EmbeddedFont)>,
    generated: HashSet<ObjectId>,
    font_resources: HashMap<ObjectId, String>,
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
            .is_some_and(|flags| flags & 3 != 0)
        {
            return Err(FormError::DigitallySigned);
        }
        let has_xfa = form
            .and_then(|form| fields::get(document, form, b"XFA"))
            .is_some_and(|value| !value.is_null());
        let fields = read_fields(document)?;
        let missing_references = missing_references(document);
        let (font_resources, generated) = previous_appearances(document, &fields);
        let original_counts = (fields.len(), inner.page_count());
        Ok(Self {
            inner,
            fields,
            has_xfa,
            missing_references,
            original_counts,
            embedded_fonts: HashMap::new(),
            generated,
            font_resources,
        })
    }

    pub fn fields(&self) -> Vec<FormField> {
        self.fields.iter().map(|field| field.info.clone()).collect()
    }

    pub fn set_text(&mut self, name: &str, value: &str) -> Result<(), FormError> {
        let index = self.editable(name, FieldKind::Text)?;
        let field = &self.fields[index];
        let normalized = fields::normalize_lines(value);
        if field
            .info
            .flags
            .max_len
            .is_some_and(|max| normalized.chars().count() > max as usize)
        {
            return Err(property(format!("field '{name}' exceeds MaxLen")));
        }
        let flags = field.info.flags;
        let normalized = if flags.multiline {
            normalized
        } else {
            normalized.replace('\n', " ")
        };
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
            normalized.clone()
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
        let stored = normalized.replace('\n', "\r");
        self.write_text_appearances(index, &display, layout, |dict| {
            dict.set("V", encode_pdf_text_string(&stored));
            dict.remove(b"RV");
        })?;
        self.fields[index].info.value = FieldValue::Text(normalized);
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
                .filter(|state| {
                    field
                        .widgets
                        .iter()
                        .any(|widget| widget.states.contains(state))
                })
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
        if field.radio_has_options {
            let position = field
                .info
                .options
                .iter()
                .position(|option| option.export_value == export_value)
                .ok_or_else(|| property(format!("unknown radio option '{export_value}'")))?;
            return self.select_radio_widget(index, position);
        }
        let selection = field
            .widgets
            .iter()
            .enumerate()
            .find_map(|(position, widget)| {
                widget
                    .states
                    .iter()
                    .find(|state| state_name(state) == export_value)
                    .map(|state| (position, state.clone()))
                    .or_else(|| {
                        let fallback = widget.radio_state(position);
                        (widget.states.is_empty() && state_name(&fallback) == export_value)
                            .then_some((position, fallback))
                    })
            });
        let (position, state) =
            selection.ok_or_else(|| property(format!("unknown radio option '{export_value}'")))?;
        self.write_button(index, Some(state), Some(position))
    }

    /// Select a radio widget by its zero-based /Kids order.
    pub fn set_radio_by_index(&mut self, name: &str, position: usize) -> Result<(), FormError> {
        let index = self.editable(name, FieldKind::Radio)?;
        self.select_radio_widget(index, position)
    }

    fn select_radio_widget(&mut self, index: usize, position: usize) -> Result<(), FormError> {
        let field = &self.fields[index];
        let widget = field
            .widgets
            .get(position)
            .ok_or_else(|| property("invalid radio index"))?;
        let state = if field.radio_has_options {
            field
                .info
                .options
                .get(position)
                .ok_or_else(|| property("missing radio option"))?;
            position.to_string().into_bytes()
        } else {
            widget.radio_state(position)
        };
        self.write_button(index, Some(state), Some(position))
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
            let matches = |&row: &usize| {
                field.info.options[row].export_value == *value && !selected.contains(&row)
            };
            if let Some(row) = field
                .info
                .selected_indices
                .iter()
                .copied()
                .chain(0..field.info.options.len())
                .find(matches)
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
        let custom = rows.is_empty().then(|| values.first().cloned()).flatten();
        self.write_choice(index, rows, custom)
    }

    /// Select specific /Opt rows, including rows sharing an export value.
    pub fn set_choice_by_indices(
        &mut self,
        name: &str,
        indices: &[usize],
    ) -> Result<(), FormError> {
        let index = self.editable(name, FieldKind::Combo)?;
        let field = &self.fields[index].info;
        if indices.len() > 1 && !field.flags.multi_select {
            return Err(property("choice field accepts only one value"));
        }
        let mut rows = indices.to_vec();
        rows.sort_unstable();
        if rows.windows(2).any(|pair| pair[0] == pair[1])
            || rows.last().is_some_and(|&row| row >= field.options.len())
        {
            return Err(property("invalid or duplicate choice index"));
        }
        self.write_choice(index, rows, None)
    }

    fn write_choice(
        &mut self,
        index: usize,
        rows: Vec<usize>,
        custom: Option<String>,
    ) -> Result<(), FormError> {
        let field = &self.fields[index];
        let combo = field.info.kind == FieldKind::Combo;
        let flags = field.info.flags;
        let options = &field.info.options;
        let values: Vec<_> = rows
            .iter()
            .map(|&row| options[row].export_value.clone())
            .chain(custom)
            .collect();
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
        let write_indices = !rows.is_empty()
            && (!combo
                || options
                    .iter()
                    .filter(|option| option.export_value == values[0])
                    .count()
                    > 1);
        let top = self.write_text_appearances(index, &display, layout, |dict| {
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
            if write_indices {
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
        self.fields[index].info.selected_indices = rows;
        self.fields[index].top_index = top.unwrap_or(0);
        Ok(())
    }

    pub fn save(&mut self) -> Result<Vec<u8>, FormError> {
        self.ensure_editable_document()?;
        // The writer may allocate a cross-reference stream at max_id + 1.
        reserve_ids(self.inner.document_mut(), &self.missing_references, 1)?;
        let bytes = self.inner.save_to_bytes()?;
        let reloaded = AnnotationDocument::from_bytes(&bytes)?;
        let (fields, pages) = self.original_counts;
        if read_fields(reloaded.document())?.len() != fields {
            return Err(invalid("field count changed while saving"));
        }
        if reloaded.page_count() != pages {
            return Err(invalid("page count changed while saving"));
        }
        if let Some(id) = missing_references(reloaded.document())
            .difference(&self.missing_references)
            .next()
        {
            return Err(invalid(format!(
                "new unresolved reference: {} {} R",
                id.0, id.1
            )));
        }
        Ok(bytes)
    }

    pub fn save_to_path(&mut self, path: &Path) -> Result<(), FormError> {
        let bytes = self.save()?;
        self.inner.save_verified_bytes(path, &bytes)
    }

    fn ensure_editable_document(&self) -> Result<(), FormError> {
        if self.has_xfa {
            return Err(property("XFA forms cannot be edited"));
        }
        Ok(())
    }

    fn editable(&self, name: &str, kind: FieldKind) -> Result<usize, FormError> {
        self.ensure_editable_document()?;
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
    ) -> Result<Option<usize>, FormError> {
        let field = &self.fields[index];
        let mut glyphs: Vec<_> = display.chars().filter(|&ch| ch != '\n').collect();
        glyphs.sort_unstable();
        glyphs.dedup();
        // Stable glyph ordering keeps the generated content's CIDs identical
        // whenever the existing subset is reused.
        let cached_font = self.embedded_fonts.get(&glyphs);
        let prepared = if cached_font.is_none() {
            let font_text: String = glyphs.iter().collect();
            Some(EmbeddedFont::prepare(FONT, &font_text)?)
        } else {
            None
        };
        let font = cached_font
            .map(|(_, font)| font)
            .or(prepared.as_ref())
            .ok_or_else(|| invalid("missing appearance font"))?;
        let previous_name = self.font_resources.get(&field.id);
        let document = self.inner.document_mut();
        let original_max_id = document.max_id;
        let mut font_update = None;
        let mut top_index = None;
        // A new embedded font uses five objects, plus one stream per widget.
        let new_objects = field.widgets.len() + if cached_font.is_none() { 5 } else { 0 };
        Self::edit(
            document,
            field.id,
            &self.missing_references,
            new_objects,
            |document, field_dict| {
                let font_id = match cached_font {
                    Some((id, _)) => *id,
                    None => font.embed(document)?,
                };
                let resources = FormResources::new(document, field.id, previous_name, font_id)?;
                let mut updates = Vec::new();
                let mut frames = Vec::new();
                for widget in &field.widgets {
                    let dict = dictionary(document, widget.id)?;
                    let frame = appearance::Frame::new(document, &dict, field_dict, widget.size()?);
                    frames.push((widget, dict, frame));
                }
                let layout = match layout {
                    appearance::Layout::List { selected, top } => {
                        let visible = frames
                            .iter()
                            .map(|(widget, _, frame)| frame.visible_rows(&widget.style, font))
                            .min()
                            .unwrap_or(1);
                        let mut top = top.min(field.info.options.len().saturating_sub(visible));
                        if let Some(&first) = selected.first() {
                            let last = selected.last().copied().unwrap_or(first);
                            top = top.clamp(
                                last.saturating_add(1).saturating_sub(visible).min(first),
                                first,
                            );
                        }
                        top_index = Some(top);
                        appearance::Layout::List { selected, top }
                    }
                    layout => layout,
                };
                let field_da = font_da(&resources.name, &field.style);
                for (widget, mut dict, frame) in frames {
                    let stream = appearance::text(
                        &frame,
                        font,
                        (&resources.name, font_id),
                        &widget.style,
                        display,
                        layout,
                    );
                    let normal = add_stream(document, stream)?;
                    set_normal(document, &mut dict, normal.into());
                    dict.set("DA", font_da(&resources.name, &widget.style));
                    updates.push((widget.id, dict));
                }
                let field_dict = field_update(&mut updates, field.id, field_dict);
                field_dict.set("DA", field_da);
                set_value(field_dict);
                if let Some(top) = top_index {
                    field_dict.set("TI", top as i64);
                }
                let name = resources.name.clone();
                resources.commit(document, &mut updates);
                font_update = Some((font_id, name));
                Ok(updates)
            },
        )?;
        if let Some((font_id, name)) = font_update {
            if let Some(font) = prepared {
                self.embedded_fonts.insert(glyphs, (font_id, font));
            }
            self.font_resources.insert(field.id, name);
        }
        self.generated.extend(
            document
                .objects
                .keys()
                .copied()
                .filter(|id| id.0 > original_max_id),
        );
        prune_generated(document, &mut self.generated);
        self.embedded_fonts
            .retain(|_, (id, _)| document.objects.contains_key(id));
        Ok(top_index)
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
            self.inner.document_mut(),
            field.id,
            &self.missing_references,
            field.widgets.len().saturating_mul(2),
            |document, field_dict| {
                let mut updates = Vec::new();
                for (position, widget) in field.widgets.iter().enumerate() {
                    let mut dict = dictionary(document, widget.id)?;
                    let fallback = if radio {
                        position.to_string().into_bytes()
                    } else {
                        on.unwrap_or(b"Yes").to_vec()
                    };
                    let target = on.and_then(|state| {
                        if !radio {
                            return (widget.states.is_empty()
                                || widget.states.iter().any(|key| key == state))
                            .then_some(state);
                        }
                        let selected = radio_index == Some(position);
                        if field.radio_has_options {
                            let same_export = radio_index
                                .and_then(|i| field.info.options.get(i))
                                .zip(field.info.options.get(position))
                                .is_some_and(|(first, second)| {
                                    first.export_value == second.export_value
                                });
                            (selected || field.info.flags.radios_in_unison && same_export).then(
                                || {
                                    widget
                                        .states
                                        .iter()
                                        .find(|key| **key == fallback)
                                        .or_else(|| widget.states.first())
                                        .map_or(fallback.as_slice(), Vec::as_slice)
                                },
                            )
                        } else {
                            (selected
                                || field.info.flags.radios_in_unison
                                    && widget.states.iter().any(|key| key == state))
                            .then_some(state)
                        }
                    });
                    let mut normal = fields::get(document, &dict, b"AP")
                        .and_then(|value| value.as_dict().ok())
                        .and_then(|ap| fields::get(document, ap, b"N"))
                        .and_then(|value| value.as_dict().ok())
                        .cloned()
                        .unwrap_or_default();
                    for key in [
                        b"Off".as_slice(),
                        target
                            .or_else(|| widget.states.first().map(Vec::as_slice))
                            .unwrap_or(&fallback),
                    ] {
                        if !matches!(fields::get(document, &normal, key), Some(Object::Stream(_))) {
                            let frame =
                                appearance::Frame::new(document, &dict, field_dict, widget.size()?);
                            let visual = appearance::button(&frame, key != b"Off", radio);
                            normal.set(key.to_vec(), add_stream(document, visual)?);
                        }
                    }
                    set_normal(document, &mut dict, Object::Dictionary(normal));
                    dict.set("AS", Object::Name(target.unwrap_or(b"Off").to_vec()));
                    updates.push((widget.id, dict));
                }
                field_update(&mut updates, field.id, field_dict)
                    .set("V", Object::Name(on.unwrap_or(b"Off").to_vec()));
                Ok(updates)
            },
        )?;
        // Read generated states too, so repeated edits behave like reopen.
        self.fields = read_fields(self.inner.document())?;
        Ok(())
    }

    fn edit(
        document: &mut Document,
        id: ObjectId,
        missing: &HashSet<ObjectId>,
        new_objects: usize,
        generate: impl FnOnce(
            &mut Document,
            &Dictionary,
        ) -> Result<Vec<(ObjectId, Dictionary)>, FormError>,
    ) -> Result<(), FormError> {
        let field = dictionary(document, id)?;
        let max_id = document.max_id;
        reserve_ids(document, missing, new_objects)?;
        let updates = match generate(document, &field) {
            Ok(updates) => updates,
            Err(error) => {
                document
                    .objects
                    .retain(|object_id, _| object_id.0 <= max_id);
                document.max_id = max_id;
                return Err(error);
            }
        };
        for (id, dict) in updates {
            document.objects.insert(id, dict.into());
        }
        // Preserve the original /NeedAppearances. Only the edited widgets get
        // new appearances, so other widgets may still need viewer regeneration.
        Ok(())
    }
}

fn field_update<'a>(
    updates: &'a mut Vec<(ObjectId, Dictionary)>,
    id: ObjectId,
    original: &Dictionary,
) -> &'a mut Dictionary {
    if let Some(index) = updates.iter().position(|(object_id, _)| *object_id == id) {
        return &mut updates[index].1;
    }
    let index = updates.len();
    updates.push((id, original.clone()));
    &mut updates[index].1
}

fn dictionary(document: &Document, id: ObjectId) -> Result<Dictionary, FormError> {
    document
        .objects
        .get(&id)
        .and_then(|object| object.as_dict().ok())
        .cloned()
        .ok_or_else(|| invalid("missing object dictionary"))
}

fn set_normal(document: &Document, dict: &mut Dictionary, normal: Object) {
    let mut appearance = fields::get(document, dict, b"AP")
        .and_then(|value| value.as_dict().ok())
        .cloned()
        .unwrap_or_default();
    appearance.set("N", normal);
    appearance.remove(b"D");
    appearance.remove(b"R");
    dict.set("AP", appearance);
}

fn add_stream(document: &mut Document, stream: Stream) -> Result<ObjectId, FormError> {
    document
        .max_id
        .checked_add(1)
        .ok_or(FormError::ObjectLimitReached)?;
    Ok(document.add_object(stream))
}

fn references<'a>(values: impl IntoIterator<Item = &'a Object>) -> HashSet<ObjectId> {
    let mut pending: Vec<_> = values.into_iter().collect();
    let mut found = HashSet::new();
    while let Some(value) = pending.pop() {
        match value {
            Object::Reference(id) => {
                found.insert(*id);
            }
            Object::Array(values) => pending.extend(values),
            Object::Dictionary(dict) | Object::Stream(Stream { dict, .. }) => {
                pending.extend(dict.iter().map(|(_, value)| value));
            }
            _ => {}
        }
    }
    found
}

/// Keep formerly undefined references null, even when their object numbers
/// would otherwise be assigned to new appearance or cross-reference objects.
fn reserve_ids(
    document: &mut Document,
    missing: &HashSet<ObjectId>,
    count: usize,
) -> Result<(), FormError> {
    let count = u32::try_from(count).map_err(|_| FormError::ObjectLimitReached)?;
    if count == 0 {
        return Ok(());
    }
    let mut start = document.max_id;
    loop {
        let end = start
            .checked_add(count)
            .ok_or(FormError::ObjectLimitReached)?;
        let collision = (start + 1..=end).find(|&id| missing.contains(&(id, 0)));
        match collision {
            Some(id) => start = id,
            None => break,
        }
    }
    document.max_id = start;
    Ok(())
}

fn missing_references(document: &Document) -> HashSet<ObjectId> {
    references(
        document
            .objects
            .values()
            .chain(document.trailer.iter().map(|(_, value)| value)),
    )
    .into_iter()
    .filter(|id| !document.objects.contains_key(id))
    .collect()
}

fn prune_generated(document: &mut Document, generated: &mut HashSet<ObjectId>) {
    let mut pending: Vec<_> = references(
        document
            .objects
            .iter()
            .filter(|(id, _)| !generated.contains(id))
            .map(|(_, value)| value)
            .chain(document.trailer.iter().map(|(_, value)| value)),
    )
    .into_iter()
    .collect();
    let mut reachable = HashSet::new();
    while let Some(id) = pending.pop() {
        if generated.contains(&id) && reachable.insert(id) {
            pending.extend(references(document.objects.get(&id)));
        }
    }
    document
        .objects
        .retain(|id, _| !generated.contains(id) || reachable.contains(id));
    *generated = reachable;
}

fn font_da(name: &str, style: &fields::Style) -> Object {
    let size = format_f32(style.da.font_size.unwrap_or(0.0));
    Object::string_literal(format!(
        "/{name} {size} Tf {}",
        appearance::text_color(style)
    ))
}

struct FormResources {
    name: String,
    form: Dictionary,
    form_id: Option<ObjectId>,
    catalog_id: ObjectId,
}

impl FormResources {
    fn new(
        document: &Document,
        field: ObjectId,
        previous_name: Option<&String>,
        font: ObjectId,
    ) -> Result<Self, FormError> {
        let (catalog_id, catalog) = document
            .trailer
            .get(b"Root")
            .ok()
            .and_then(|root| safe_deref(document, root))
            .and_then(|(id, object)| Some((id?, object.as_dict().ok()?)))
            .ok_or_else(|| invalid("missing catalog"))?;
        let (form_id, form) = catalog
            .get(b"AcroForm")
            .ok()
            .and_then(|form| safe_deref(document, form))
            .and_then(|(id, object)| Some((id, object.as_dict().ok()?)))
            .ok_or_else(|| invalid("missing AcroForm dictionary"))?;
        let mut form = form.clone();
        let mut dr = resource_dictionary(document, &form, b"DR");
        let mut fonts = resource_dictionary(document, &dr, b"Font");
        let name = previous_name.cloned().unwrap_or_else(|| {
            let mut name = resource_prefix(field);
            while fonts.has(name.as_bytes()) {
                name.push('x');
            }
            name
        });
        fonts.set(name.as_bytes(), font);
        dr.set("Font", fonts);
        form.set("DR", dr);
        Ok(Self {
            name,
            form,
            form_id,
            catalog_id,
        })
    }

    fn commit(self, document: &Document, updates: &mut Vec<(ObjectId, Dictionary)>) {
        if let Some(id) = self.form_id {
            updates.push((id, self.form));
        } else if let Ok(mut catalog) = dictionary(document, self.catalog_id) {
            catalog.set("AcroForm", self.form);
            updates.push((self.catalog_id, catalog));
        }
    }
}

fn resource_prefix(field: ObjectId) -> String {
    format!("PdfNoAppFormFont{}_{}", field.0, field.1)
}

/// Recover ownership of our field-specific resources after reopening. A local
/// DA and a matching normal appearance must both use the DR font.
fn previous_appearances(
    document: &Document,
    fields: &[Field],
) -> (HashMap<ObjectId, String>, HashSet<ObjectId>) {
    let mut names = HashMap::new();
    let mut candidates = HashSet::new();
    let Ok(Some(form)) = fields::acro_form(document) else {
        return (names, candidates);
    };
    let dr = resource_dictionary(document, form, b"DR");
    let fonts = resource_dictionary(document, &dr, b"Font");
    for field in fields {
        let Some(name) = field.style.da.font_name.as_ref() else {
            continue;
        };
        let Some(suffix) = name.strip_prefix(&resource_prefix(field.id)) else {
            continue;
        };
        if !suffix.bytes().all(|byte| byte == b'x') {
            continue;
        }
        let Ok(font) = fonts.get(name.as_bytes()).and_then(Object::as_reference) else {
            continue;
        };
        for widget in &field.widgets {
            let Ok(dict) = dictionary(document, widget.id) else {
                continue;
            };
            let ap = resource_dictionary(document, &dict, b"AP");
            let Some((Some(id), Object::Stream(stream))) = ap
                .get(b"N")
                .ok()
                .and_then(|value| safe_deref(document, value))
            else {
                continue;
            };
            let resources = resource_dictionary(document, &stream.dict, b"Resources");
            let ap_fonts = resource_dictionary(document, &resources, b"Font");
            if ap_fonts
                .get(name.as_bytes())
                .and_then(Object::as_reference)
                .ok()
                == Some(font)
            {
                names.insert(field.id, name.clone());
                candidates.insert(id);
            }
        }
    }
    let mut pending: Vec<_> = candidates.iter().copied().collect();
    while let Some(id) = pending.pop() {
        for reference in references(document.objects.get(&id)) {
            if document.objects.contains_key(&reference) && candidates.insert(reference) {
                pending.push(reference);
            }
        }
    }
    (names, candidates)
}

fn resource_dictionary(document: &Document, dict: &Dictionary, key: &[u8]) -> Dictionary {
    fields::get(document, dict, key)
        .and_then(|value| value.as_dict().ok())
        .cloned()
        .unwrap_or_default()
}

fn invalid(error: impl std::fmt::Display) -> FormError {
    FormError::InvalidPdf(error.to_string())
}

fn property(message: impl Into<String>) -> FormError {
    FormError::InvalidProperty(message.into())
}
