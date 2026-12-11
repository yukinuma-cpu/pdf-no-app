use std::collections::{HashMap, HashSet};

use lopdf::{content::Content, DecompressError, Dictionary, Document, Object, ObjectId, Stream};

use crate::{verify::collect_page_ids_in_order, ImageSkipReason};

pub(crate) fn get<'a>(doc: &'a Document, dict: &'a Dictionary, key: &[u8]) -> Option<&'a Object> {
    doc.dereference(dict.get(key).ok()?)
        .ok()
        .map(|(_, value)| value)
}

#[derive(Default)]
pub(crate) struct Placements {
    pub(crate) sizes: HashMap<ObjectId, Vec<(f64, f64)>>,
    pub(crate) protected: HashSet<ObjectId>,
    pub(crate) unknown: HashSet<ObjectId>,
    pub(crate) inline_count: usize,
}

type Matrix = [f64; 6];
const IDENTITY: Matrix = [1., 0., 0., 1., 0., 0.];

impl Placements {
    pub(crate) fn collect(
        doc: &Document,
        remaining: &mut usize,
        cap: usize,
    ) -> Result<Self, ImageSkipReason> {
        let mut state = Scan {
            doc,
            remaining,
            cap,
            result: Self::default(),
            forms: HashSet::new(),
            seen_inline: HashSet::new(),
            operations_left: 2_000_000,
        };
        for id in
            collect_page_ids_in_order(doc, false).map_err(|_| ImageSkipReason::UnknownPlacement)?
        {
            let page = doc
                .get_dictionary(id)
                .map_err(|_| ImageSkipReason::UnknownPlacement)?;
            let resources = state.page_resources(page)?;
            let unit = match get(doc, page, b"UserUnit") {
                Some(value) => number(value)
                    .filter(|&n| n > 0.)
                    .ok_or(ImageSkipReason::UnknownPlacement)?,
                None => 1.,
            };
            let limit = cap.min(*state.remaining);
            let mut content = Vec::new();
            let key = page.get(b"Contents").ok();
            if let Some(contents) = get(doc, page, b"Contents") {
                match contents {
                    Object::Null => {}
                    Object::Stream(stream) => content = state.decode(stream, limit)?,
                    Object::Array(items) => {
                        for item in items {
                            let stream = doc
                                .dereference(item)
                                .ok()
                                .and_then(|(_, o)| o.as_stream().ok())
                                .ok_or(ImageSkipReason::UnknownPlacement)?;
                            let bytes =
                                state.decode(stream, limit.saturating_sub(content.len()))?;
                            content.extend(bytes);
                            *state.remaining = state
                                .remaining
                                .checked_sub(1)
                                .ok_or(ImageSkipReason::LimitExceeded)?;
                            content.push(b'\n');
                        }
                    }
                    _ => return Err(ImageSkipReason::UnknownPlacement),
                }
            }
            let inline_key = key.and_then(|o| match o {
                Object::Reference(id) => Some(vec![*id]),
                Object::Array(items) => items.iter().map(|o| o.as_reference().ok()).collect(),
                _ => None,
            });
            let count_inline = inline_key.is_none_or(|key| state.seen_inline.insert(key));
            state.walk(
                &content,
                resources,
                [unit, 0., 0., unit, 0., 0.],
                count_inline,
            )?;
        }
        state.protect_other_uses();
        Ok(state.result)
    }
}

struct Scan<'a, 'b> {
    doc: &'a Document,
    remaining: &'b mut usize,
    cap: usize,
    result: Placements,
    forms: HashSet<ObjectId>,
    seen_inline: HashSet<Vec<ObjectId>>,
    operations_left: usize,
}

impl<'a> Scan<'a, '_> {
    fn page_resources(
        &self,
        mut page: &'a Dictionary,
    ) -> Result<Option<&'a Dictionary>, ImageSkipReason> {
        for _ in 0..128 {
            if page.has(b"Resources") {
                return get(self.doc, page, b"Resources")
                    .and_then(|o| o.as_dict().ok())
                    .map(Some)
                    .ok_or(ImageSkipReason::UnknownPlacement);
            }
            match get(self.doc, page, b"Parent").and_then(|o| o.as_dict().ok()) {
                Some(parent) => page = parent,
                None => return Ok(None),
            }
        }
        Err(ImageSkipReason::UnknownPlacement)
    }

    fn decode(&mut self, stream: &Stream, limit: usize) -> Result<Vec<u8>, ImageSkipReason> {
        if stream.dict.has(b"F") || (stream.dict.has(b"Filter") && stream.filters().is_err()) {
            return Err(ImageSkipReason::UnknownPlacement);
        }
        let bytes = stream
            .get_plain_content_with_limit(limit.min(*self.remaining))
            .map_err(|err| match err {
                lopdf::Error::Decompress(DecompressError::MemoryLimitExceeded { .. }) => {
                    ImageSkipReason::LimitExceeded
                }
                _ => ImageSkipReason::UnknownPlacement,
            })?;
        *self.remaining = self
            .remaining
            .checked_sub(bytes.len())
            .ok_or(ImageSkipReason::LimitExceeded)?;
        Ok(bytes)
    }

    fn walk(
        &mut self,
        content: &[u8],
        resources: Option<&'a Dictionary>,
        mut ctm: Matrix,
        count_inline: bool,
    ) -> Result<(), ImageSkipReason> {
        use ImageSkipReason::{LimitExceeded, UnknownPlacement};
        let operations = Content::decode(content)
            .map_err(|_| UnknownPlacement)?
            .operations;
        self.operations_left = self
            .operations_left
            .checked_sub(operations.len())
            .ok_or(LimitExceeded)?;
        let xobjects = resources
            .and_then(|d| get(self.doc, d, b"XObject"))
            .and_then(|o| o.as_dict().ok());
        let mut stack = Vec::new();
        for operation in operations {
            match operation.operator.as_str() {
                "q" => stack.push(ctm),
                "Q" => ctm = stack.pop().ok_or(UnknownPlacement)?,
                "cm" => ctm = multiply(matrix(&operation.operands).ok_or(UnknownPlacement)?, ctm),
                "BI" if count_inline => self.result.inline_count += 1,
                "Do" => {
                    let name = operation
                        .operands
                        .first()
                        .and_then(|o| o.as_name().ok())
                        .ok_or(UnknownPlacement)?;
                    let object = xobjects
                        .and_then(|d| d.get(name).ok())
                        .ok_or(UnknownPlacement)?;
                    let (id, value) = self.doc.dereference(object).map_err(|_| UnknownPlacement)?;
                    let stream = value.as_stream().map_err(|_| UnknownPlacement)?;
                    let id = id.ok_or(UnknownPlacement)?;
                    match get(self.doc, &stream.dict, b"Subtype").and_then(|o| o.as_name().ok()) {
                        Some(b"Image") => {
                            let (w, h) = (ctm[0].hypot(ctm[1]), ctm[2].hypot(ctm[3]));
                            if w.is_finite() && h.is_finite() && w > 0. && h > 0. {
                                self.result.sizes.entry(id).or_default().push((w, h));
                            } else if !w.is_finite() || !h.is_finite() {
                                return Err(UnknownPlacement);
                            }
                        }
                        Some(b"Form") => self.form(id, stream, resources, ctm)?,
                        _ => {}
                    }
                }
                _ => {}
            }
        }
        Ok(())
    }

    fn form(
        &mut self,
        id: ObjectId,
        stream: &'a Stream,
        inherited: Option<&'a Dictionary>,
        ctm: Matrix,
    ) -> Result<(), ImageSkipReason> {
        use ImageSkipReason::UnknownPlacement;
        if self.forms.len() >= 32 || !self.forms.insert(id) {
            return Err(UnknownPlacement);
        }
        let resources = if stream.dict.has(b"Resources") {
            Some(
                get(self.doc, &stream.dict, b"Resources")
                    .and_then(|o| o.as_dict().ok())
                    .ok_or(UnknownPlacement)?,
            )
        } else {
            inherited
        };
        let transform = match get(self.doc, &stream.dict, b"Matrix") {
            Some(value) => {
                matrix(value.as_array().map_err(|_| UnknownPlacement)?).ok_or(UnknownPlacement)?
            }
            None => IDENTITY,
        };
        let content = self.decode(stream, self.cap)?;
        let count_inline = self.seen_inline.insert(vec![id]);
        self.walk(&content, resources, multiply(transform, ctm), count_inline)?;
        self.forms.remove(&id);
        Ok(())
    }

    // Masks may also be listed as ordinary XObjects. Keep their sample grids intact.
    // Appearances, patterns, Type 3 glyphs and soft-mask groups have independent
    // placement rules. Protect images reachable through those resource graphs.
    fn protect_other_uses(&mut self) {
        let mut roots = Vec::new();
        let mut pending: Vec<_> = self.doc.objects.values().collect();
        while let Some(object) = pending.pop() {
            let dict = match object {
                Object::Dictionary(dict) => dict,
                Object::Stream(stream) => &stream.dict,
                Object::Array(items) => {
                    pending.extend(items);
                    continue;
                }
                _ => continue,
            };
            let subtype = get(self.doc, dict, b"Subtype").and_then(|o| o.as_name().ok());
            if subtype == Some(b"Image") {
                for key in [b"Mask".as_slice(), b"SMask"] {
                    if let Some(id) = dict
                        .get(key)
                        .ok()
                        .and_then(|o| self.doc.dereference(o).ok())
                        .and_then(|(id, _)| id)
                    {
                        self.result.protected.insert(id);
                    }
                }
            } else if let Ok(mask) = dict.get(b"SMask") {
                roots.push(mask);
            }
            if let Ok(appearance) = dict.get(b"AP") {
                roots.push(appearance);
            }
            if dict.has(b"PatternType") || subtype == Some(b"Type3") {
                roots.extend(dict.get(b"Resources"));
            }
            pending.extend(dict.iter().map(|(_, o)| o));
        }
        let mut seen = HashSet::new();
        while let Some(object) = roots.pop() {
            match object {
                Object::Reference(id) if seen.insert(*id) => {
                    if let Some(target) = self.doc.objects.get(id) {
                        if target.as_stream().ok().is_some_and(|s| {
                            get(self.doc, &s.dict, b"Subtype").and_then(|o| o.as_name().ok())
                                == Some(b"Image")
                        }) {
                            self.result.unknown.insert(*id);
                        } else {
                            roots.push(target);
                        }
                    }
                }
                Object::Array(items) => roots.extend(items),
                Object::Dictionary(dict) => roots.extend(dict.iter().map(|(_, o)| o)),
                Object::Stream(stream) => roots.extend(stream.dict.get(b"Resources")),
                _ => {}
            }
        }
    }
}

fn number(value: &Object) -> Option<f64> {
    match value {
        Object::Integer(value) => Some(*value as f64),
        Object::Real(value) if value.is_finite() => Some(*value),
        _ => None,
    }
}

fn matrix(values: &[Object]) -> Option<Matrix> {
    let values: &[Object; 6] = values.try_into().ok()?;
    let [a, b, c, d, e, f] = values.each_ref().map(number);
    Some([a?, b?, c?, d?, e?, f?])
}

fn multiply([a, b, c, d, e, f]: Matrix, [g, h, i, j, k, l]: Matrix) -> Matrix {
    [
        a * g + b * i,
        a * h + b * j,
        c * g + d * i,
        c * h + d * j,
        e * g + f * i + k,
        e * h + f * j + l,
    ]
}
