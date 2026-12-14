use std::collections::HashMap;
use std::path::Path;

use engine_lopdf::LopdfEditor;
use lopdf::{dictionary, Dictionary, Document, Object, ObjectId, Stream};
use pdfapp_core::editor::EditError;

use crate::geometry::{
    add_object, invalid, numbers, optional, page_geometry, push_matrix, push_pdf_num,
    read_box_from_object, read_matrix, resolve_inherited_raw, PageGeometry,
};

const ANNOT_FLAG_HIDDEN: i64 = 1 << 1;

// Leave room on mobile for the source document, decoder buffers and output objects.
const MAX_PAGE_CONTENT_BYTES: usize = 8 * 1024 * 1024;
const MAX_JOB_CONTENT_BYTES: usize = 64 * 1024 * 1024;

pub(crate) struct FlattenedAnnotation {
    pub(crate) xobj_id: ObjectId,
    pub(crate) matrix: [f64; 6],
}

pub(crate) struct PreparedSourcePage {
    pub(crate) form_id: ObjectId,
    pub(crate) geometry: PageGeometry,
    pub(crate) flattened_annots: Vec<FlattenedAnnotation>,
}

pub(crate) struct ImpositionBuilder {
    document: Document,
    root: ObjectId,
    pages: Vec<ObjectId>,
    ids: HashMap<ObjectId, ObjectId>,
    appearance_ids: HashMap<ObjectId, ObjectId>,
    pending: Vec<(ObjectId, ObjectId)>,
    remaining_content_bytes: usize,
    pub(crate) excluded_annotations: usize,
    pub(crate) flattened_annotations: usize,
}

impl ImpositionBuilder {
    pub(crate) fn new(source: &Document) -> Result<Self, EditError> {
        let version = effective_version(source)?;
        let mut document = Document::with_version(version);
        let root = add_object(&mut document, dictionary! { "Type" => "Pages" }.into())?;
        let catalog = add_object(
            &mut document,
            dictionary! { "Type" => "Catalog", "Pages" => root }.into(),
        )?;
        document.trailer.set("Root", catalog);
        Ok(Self {
            document,
            root,
            pages: Vec::new(),
            ids: HashMap::new(),
            appearance_ids: HashMap::new(),
            pending: Vec::new(),
            remaining_content_bytes: MAX_JOB_CONTENT_BYTES,
            excluded_annotations: 0,
            flattened_annotations: 0,
        })
    }

    pub(crate) fn prepare_source_page(
        &mut self,
        source: &Document,
        page_id: ObjectId,
    ) -> Result<PreparedSourcePage, EditError> {
        let page = source.get_dictionary(page_id).map_err(invalid)?;
        let geometry = page_geometry(source, page)?;

        let mut resources_obj = match resolve_inherited_raw(source, page, b"Resources")? {
            Some(raw) => {
                source
                    .dereference(raw)
                    .map_err(invalid)?
                    .1
                    .as_dict()
                    .map_err(invalid)?;
                raw.clone()
            }
            None => Object::Dictionary(Dictionary::new()),
        };
        remap_references(
            &mut self.document,
            &mut resources_obj,
            &mut self.ids,
            &mut self.pending,
        )?;

        let form_stream = self.build_page_form_stream(source, page, &geometry, resources_obj)?;
        let form_id = add_object(&mut self.document, Object::Stream(form_stream))?;

        let flattened_annots = self.collect_annotations(source, page)?;

        Ok(PreparedSourcePage {
            form_id,
            geometry,
            flattened_annots,
        })
    }

    pub(crate) fn add_sheet_page(
        &mut self,
        sheet_w: f64,
        sheet_h: f64,
        placements: &[SheetPlacement<'_>],
        border: bool,
    ) -> Result<(), EditError> {
        let mut xobjects = Dictionary::new();
        let mut ops = String::with_capacity(256);
        let mut annot_counter = 0usize;

        for (slot_index, placement) in placements.iter().enumerate() {
            let src = placement.page;
            let form_name = format!("P{slot_index}");
            xobjects.set(form_name.as_str(), Object::Reference(src.form_id));

            let scale = (placement.cell_w / src.geometry.disp_w_pt)
                .min(placement.cell_h / src.geometry.disp_h_pt);
            if !scale.is_finite() || scale <= 0.0 {
                return Err(EditError::InvalidSize);
            }
            let placed_w = src.geometry.disp_w_pt * scale;
            let placed_h = src.geometry.disp_h_pt * scale;
            let tx = placement.cell_x + (placement.cell_w - placed_w) * 0.5;
            let ty = placement.cell_y + (placement.cell_h - placed_h) * 0.5;
            if !placed_w.is_finite() || !placed_h.is_finite() || !tx.is_finite() || !ty.is_finite()
            {
                return Err(EditError::InvalidSize);
            }

            ops.push_str("q\n");
            push_matrix(&mut ops, [scale, 0.0, 0.0, scale, tx, ty])?;
            ops.push_str(" cm\n/");
            ops.push_str(&form_name);
            ops.push_str(" Do\n");

            if !src.flattened_annots.is_empty() {
                let [cl, cb, cr, ct] = src.geometry.crop_box;
                ops.push_str("q\n");
                push_matrix(&mut ops, src.geometry.pdf_to_disp_pt)?;
                ops.push_str(" cm\n");
                push_pdf_num(&mut ops, cl)?;
                ops.push(' ');
                push_pdf_num(&mut ops, cb)?;
                ops.push(' ');
                push_pdf_num(&mut ops, cr - cl)?;
                ops.push(' ');
                push_pdf_num(&mut ops, ct - cb)?;
                ops.push_str(" re W n\n");

                for annot in &src.flattened_annots {
                    let annot_name = format!("A{annot_counter}");
                    annot_counter += 1;
                    xobjects.set(annot_name.as_str(), Object::Reference(annot.xobj_id));
                    ops.push_str("q\n");
                    push_matrix(&mut ops, annot.matrix)?;
                    ops.push_str(" cm\n/");
                    ops.push_str(&annot_name);
                    ops.push_str(" Do\nQ\n");
                }
                ops.push_str("Q\n");
            }

            ops.push_str("Q\n");

            if border {
                ops.push_str("q\n0.5 w\n0 0 0 RG\n");
                push_pdf_num(&mut ops, tx)?;
                ops.push(' ');
                push_pdf_num(&mut ops, ty)?;
                ops.push(' ');
                push_pdf_num(&mut ops, placed_w)?;
                ops.push(' ');
                push_pdf_num(&mut ops, placed_h)?;
                ops.push_str(" re S\nQ\n");
            }
        }

        let mut resources = Dictionary::new();
        if !xobjects.is_empty() {
            resources.set("XObject", Object::Dictionary(xobjects));
        }

        let mut page = dictionary! {
            "Type" => "Page",
            "Parent" => self.root,
            "MediaBox" => numbers([0.0, 0.0, sheet_w, sheet_h])?,
            "Resources" => Object::Dictionary(resources),
        };

        if !ops.is_empty() {
            let mut stream = Stream::new(Dictionary::new(), ops.into_bytes());
            if stream.content.len() >= 512 {
                let _ = stream.compress();
            }
            let contents_id = add_object(&mut self.document, Object::Stream(stream))?;
            page.set("Contents", Object::Reference(contents_id));
        }

        let page_id = add_object(&mut self.document, Object::Dictionary(page))?;
        self.pages.push(page_id);
        Ok(())
    }

    pub(crate) fn finish(
        mut self,
        source: &Document,
        workspace: &Path,
    ) -> Result<LopdfEditor, EditError> {
        if self.pages.is_empty() {
            return Err(EditError::EmptyDocument);
        }

        while let Some((old, new)) = self.pending.pop() {
            let mut object = source
                .objects
                .get(&old)
                .ok_or_else(|| invalid(format!("missing object {old:?}")))?
                .clone();
            if matches!(object.type_name(), Ok(b"Page" | b"Pages" | b"Catalog")) {
                return Err(invalid(
                    "page resource refers to the source page tree or catalog",
                ));
            }
            remap_references(
                &mut self.document,
                &mut object,
                &mut self.ids,
                &mut self.pending,
            )?;
            self.document.objects.insert(new, object);
        }

        let root_dict = self
            .document
            .get_dictionary_mut(self.root)
            .map_err(invalid)?;
        root_dict.set("Count", self.pages.len() as i64);
        root_dict.set(
            "Kids",
            self.pages
                .iter()
                .copied()
                .map(Object::Reference)
                .collect::<Vec<_>>(),
        );

        LopdfEditor::from_document_in(self.document, workspace)
    }

    fn build_page_form_stream(
        &mut self,
        source: &Document,
        page: &Dictionary,
        geometry: &PageGeometry,
        resources_obj: Object,
    ) -> Result<Stream, EditError> {
        let mut dict = dictionary! {
            "Type" => "XObject",
            "Subtype" => "Form",
            "FormType" => 1,
            "BBox" => numbers(geometry.crop_box)?,
            "Matrix" => numbers(geometry.pdf_to_disp_pt)?,
            "Resources" => resources_obj,
        };

        if let Some(group) = optional(source, page, b"Group")? {
            group.as_dict().map_err(invalid)?;
            let mut group = page.get(b"Group").map_err(invalid)?.clone();
            remap_references(
                &mut self.document,
                &mut group,
                &mut self.ids,
                &mut self.pending,
            )?;
            dict.set("Group", group);
        }

        let streams = collect_content_streams(source, page)?;
        let limit = MAX_PAGE_CONTENT_BYTES.min(self.remaining_content_bytes);
        match streams.as_slice() {
            [] => Ok(Stream::new(dict, Vec::new())),
            [single] => {
                if single.content.len() > limit {
                    return Err(EditError::ImpositionContentLimit);
                }
                // Single stream: copy raw bytes and stream-decoding entries intact
                // so any supported or uncommon filter is preserved without re-encoding.
                if let Ok(filter) = single.dict.get(b"Filter") {
                    let mut filter = filter.clone();
                    remap_references(
                        &mut self.document,
                        &mut filter,
                        &mut self.ids,
                        &mut self.pending,
                    )?;
                    dict.set("Filter", filter);
                }
                if let Ok(decode_parms) = single.dict.get(b"DecodeParms") {
                    let mut decode_parms = decode_parms.clone();
                    remap_references(
                        &mut self.document,
                        &mut decode_parms,
                        &mut self.ids,
                        &mut self.pending,
                    )?;
                    dict.set("DecodeParms", decode_parms);
                }
                self.remaining_content_bytes -= single.content.len();
                Ok(Stream::new(dict, single.content.clone()))
            }
            multiple => {
                // Multi-stream /Contents array: decompress each part and join
                // with newlines into a single Form XObject stream.
                let combined = join_content_streams(multiple, limit)?;
                self.remaining_content_bytes -= combined.len();
                let mut form = Stream::new(dict, combined);
                if form.content.len() >= 512 {
                    let _ = form.compress();
                }
                Ok(form)
            }
        }
    }

    fn collect_annotations(
        &mut self,
        source: &Document,
        page: &Dictionary,
    ) -> Result<Vec<FlattenedAnnotation>, EditError> {
        let Some(annots_obj) = optional(source, page, b"Annots")? else {
            return Ok(Vec::new());
        };
        let annots = annots_obj.as_array().map_err(invalid)?;
        let mut flattened = Vec::new();

        for item in annots {
            let (_, obj) = source.dereference(item).map_err(invalid)?;
            if obj.is_null() {
                continue;
            }
            let annot = obj.as_dict().map_err(invalid)?;
            let subtype =
                optional(source, annot, b"Subtype")?.and_then(|value| value.as_name().ok());

            // Links, form widgets, and popup windows are never carried over.
            if matches!(subtype, Some(b"Link" | b"Widget" | b"Popup")) {
                self.excluded_annotations += 1;
                continue;
            }

            let flags = optional(source, annot, b"F")?
                .and_then(|value| value.as_i64().ok())
                .unwrap_or(0);
            if flags & ANNOT_FLAG_HIDDEN != 0 {
                self.excluded_annotations += 1;
                continue;
            }

            match self.try_flatten_annotation(source, annot)? {
                Some(entry) => {
                    flattened.push(entry);
                    self.flattened_annotations += 1;
                }
                None => {
                    self.excluded_annotations += 1;
                }
            }
        }

        Ok(flattened)
    }

    fn try_flatten_annotation(
        &mut self,
        source: &Document,
        annot: &Dictionary,
    ) -> Result<Option<FlattenedAnnotation>, EditError> {
        let Some(rect_obj) = optional(source, annot, b"Rect")? else {
            return Ok(None);
        };
        let Ok([rx1, ry1, rx2, ry2]) = read_box_from_object(source, rect_obj) else {
            return Ok(None);
        };
        if rx2 <= rx1 || ry2 <= ry1 {
            return Ok(None);
        }

        let Some((appearance_id, ap_stream)) = resolve_normal_appearance(source, annot)? else {
            return Ok(None);
        };
        if let Some(subtype) = optional(source, &ap_stream.dict, b"Subtype")? {
            if subtype.as_name().ok() != Some(b"Form") {
                return Ok(None);
            }
        }

        let Some(bbox_obj) = optional(source, &ap_stream.dict, b"BBox")? else {
            return Ok(None);
        };
        let Ok([bx1, by1, bx2, by2]) = read_box_from_object(source, bbox_obj) else {
            return Ok(None);
        };
        let ap_matrix = match read_matrix(source, &ap_stream.dict, b"Matrix") {
            Ok(Some(matrix)) => matrix,
            Ok(None) => [1.0, 0.0, 0.0, 1.0, 0.0, 0.0],
            Err(_) => return Ok(None),
        };

        let [tbx1, tby1, tbx2, tby2] = transformed_bbox([bx1, by1, bx2, by2], ap_matrix);
        let tb_w = tbx2 - tbx1;
        let tb_h = tby2 - tby1;
        if !tb_w.is_finite() || !tb_h.is_finite() || tb_w <= 0.0 || tb_h <= 0.0 {
            return Ok(None);
        }

        let sx = (rx2 - rx1) / tb_w;
        let sy = (ry2 - ry1) / tb_h;
        let tx = rx1 - tbx1 * sx;
        let ty = ry1 - tby1 * sy;
        let matrix = [sx, 0.0, 0.0, sy, tx, ty];
        if !matrix.iter().all(|v| v.is_finite()) || sx <= 0.0 || sy <= 0.0 {
            return Ok(None);
        }

        if let Some(xobj_id) = appearance_id.and_then(|id| self.appearance_ids.get(&id).copied()) {
            return Ok(Some(FlattenedAnnotation { xobj_id, matrix }));
        }

        let mut dict = ap_stream.dict.clone();
        for key in [
            b"P".as_slice(),
            b"Parent",
            b"StructParent",
            b"StructParents",
            b"Length",
        ] {
            dict.remove(key);
        }
        dict.set("Type", "XObject");
        dict.set("Subtype", "Form");
        dict.set("FormType", 1);
        match optional(source, &dict, b"Resources")? {
            Some(res) if res.as_dict().is_ok() => {}
            Some(_) => return Ok(None),
            None => {
                dict.set("Resources", Dictionary::new());
            }
        }

        let mut dict_obj = Object::Dictionary(dict);
        remap_references(
            &mut self.document,
            &mut dict_obj,
            &mut self.ids,
            &mut self.pending,
        )?;
        let dict = dict_obj.as_dict().map_err(invalid)?.clone();
        let xobj_id = add_object(
            &mut self.document,
            Object::Stream(Stream::new(dict, ap_stream.content.clone())),
        )?;
        if let Some(id) = appearance_id {
            self.appearance_ids.insert(id, xobj_id);
        }

        Ok(Some(FlattenedAnnotation { xobj_id, matrix }))
    }
}

pub(crate) struct SheetPlacement<'a> {
    pub(crate) page: &'a PreparedSourcePage,
    pub(crate) cell_x: f64,
    pub(crate) cell_y: f64,
    pub(crate) cell_w: f64,
    pub(crate) cell_h: f64,
}

fn join_content_streams(streams: &[&Stream], limit: usize) -> Result<Vec<u8>, EditError> {
    let mut combined = Vec::new();
    for (index, stream) in streams.iter().enumerate() {
        let separator = usize::from(index > 0);
        let remaining = (limit - combined.len())
            .checked_sub(separator)
            .ok_or(EditError::ImpositionContentLimit)?;
        let decoded;
        let content = if stream.dict.has(b"Filter") {
            decoded =
                stream
                    .decompressed_content_with_limit(remaining)
                    .map_err(|error| match error {
                        lopdf::Error::Decompress(lopdf::DecompressError::MemoryLimitExceeded {
                            ..
                        }) => EditError::ImpositionContentLimit,
                        _ => invalid(error),
                    })?;
            decoded.as_slice()
        } else {
            stream.content.as_slice()
        };
        if content.len() > remaining {
            return Err(EditError::ImpositionContentLimit);
        }
        if separator != 0 {
            combined.push(b'\n');
        }
        combined.extend_from_slice(content);
    }
    Ok(combined)
}

fn collect_content_streams<'a>(
    source: &'a Document,
    page: &'a Dictionary,
) -> Result<Vec<&'a Stream>, EditError> {
    let Some(contents) = optional(source, page, b"Contents")? else {
        return Ok(Vec::new());
    };
    match contents {
        Object::Stream(stream) => Ok(vec![stream]),
        Object::Array(items) => {
            let mut streams = Vec::with_capacity(items.len());
            for item in items {
                let (_, resolved) = source.dereference(item).map_err(invalid)?;
                if resolved.is_null() {
                    continue;
                }
                streams.push(resolved.as_stream().map_err(invalid)?);
            }
            Ok(streams)
        }
        _ => Err(invalid(
            "page Contents must be a stream or array of streams",
        )),
    }
}

fn resolve_normal_appearance<'a>(
    source: &'a Document,
    annot: &'a Dictionary,
) -> Result<Option<(Option<ObjectId>, &'a Stream)>, EditError> {
    let Some(ap_obj) = optional(source, annot, b"AP")? else {
        return Ok(None);
    };
    let Ok(ap_dict) = ap_obj.as_dict() else {
        return Ok(None);
    };
    let Ok(normal) = ap_dict.get(b"N") else {
        return Ok(None);
    };
    let (id, normal) = source.dereference(normal).map_err(invalid)?;
    match normal {
        Object::Stream(stream) => Ok(Some((id, stream))),
        Object::Dictionary(states) => {
            let Some(as_obj) = optional(source, annot, b"AS")? else {
                return Ok(None);
            };
            let Ok(state_name) = as_obj.as_name() else {
                return Ok(None);
            };
            let Ok(state_obj) = states.get(state_name) else {
                return Ok(None);
            };
            let (id, state_obj) = source.dereference(state_obj).map_err(invalid)?;
            Ok(state_obj.as_stream().ok().map(|stream| (id, stream)))
        }
        _ => Ok(None),
    }
}

fn transformed_bbox([x1, y1, x2, y2]: [f64; 4], [a, b, c, d, e, f]: [f64; 6]) -> [f64; 4] {
    let corners = [(x1, y1), (x2, y1), (x1, y2), (x2, y2)];
    let mut min_x = f64::INFINITY;
    let mut min_y = f64::INFINITY;
    let mut max_x = f64::NEG_INFINITY;
    let mut max_y = f64::NEG_INFINITY;
    for (x, y) in corners {
        let tx = a * x + c * y + e;
        let ty = b * x + d * y + f;
        min_x = min_x.min(tx);
        min_y = min_y.min(ty);
        max_x = max_x.max(tx);
        max_y = max_y.max(ty);
    }
    [min_x, min_y, max_x, max_y]
}

fn effective_version(source: &Document) -> Result<String, EditError> {
    let catalog_version = source
        .catalog()
        .map_err(invalid)?
        .get_deref(b"Version", source)
        .and_then(Object::as_name)
        .ok()
        .filter(|name| matches!(name, [b'1' | b'2', b'.', b'0'..=b'9']))
        .and_then(|name| std::str::from_utf8(name).ok())
        .unwrap_or(source.version.as_str());
    let max_version = catalog_version.max(source.version.as_str()).max("1.5");
    Ok(max_version.to_owned())
}

fn remap_references(
    document: &mut Document,
    object: &mut Object,
    ids: &mut HashMap<ObjectId, ObjectId>,
    pending: &mut Vec<(ObjectId, ObjectId)>,
) -> Result<(), EditError> {
    let mut stack = vec![object];
    while let Some(object) = stack.pop() {
        match object {
            Object::Reference(id) => {
                let new = match ids.entry(*id) {
                    std::collections::hash_map::Entry::Occupied(entry) => *entry.get(),
                    std::collections::hash_map::Entry::Vacant(entry) => {
                        let new = add_object(document, Object::Null)?;
                        pending.push((*id, new));
                        *entry.insert(new)
                    }
                };
                *id = new;
            }
            Object::Array(items) => stack.extend(items),
            Object::Dictionary(dict) => stack.extend(dict.iter_mut().map(|(_, value)| value)),
            Object::Stream(stream) => stack.extend(stream.dict.iter_mut().map(|(_, value)| value)),
            _ => {}
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn source_pages_share_one_content_budget() -> Result<(), EditError> {
        let mut source = Document::with_version("1.7");
        let root = source.add_object(dictionary! { "Type" => "Catalog" });
        source.trailer.set("Root", root);
        let stream = source.add_object(Stream::new(Dictionary::new(), b"q Q".to_vec()));
        let page = source.add_object(dictionary! {
            "Type" => "Page",
            "MediaBox" => vec![0, 0, 100, 100].into_iter().map(Object::from).collect::<Vec<_>>(),
            "Contents" => vec![Object::Reference(stream), Object::Reference(stream)],
        });
        let mut builder = ImpositionBuilder::new(&source)?;
        builder.remaining_content_bytes = 13;
        builder.prepare_source_page(&source, page)?;
        assert_eq!(builder.remaining_content_bytes, 6);
        assert!(matches!(
            builder.prepare_source_page(&source, page),
            Err(EditError::ImpositionContentLimit)
        ));
        Ok(())
    }

    #[test]
    fn joined_content_counts_decoded_and_raw_bytes_and_separator() -> Result<(), lopdf::Error> {
        let raw = Stream::new(Dictionary::new(), b"q".to_vec());
        let mut encoded = Stream::new(Dictionary::new(), vec![b' '; 512]);
        encoded.compress()?;
        assert!(encoded.dict.has(b"Filter"));
        let streams = [&raw, &encoded];
        assert!(matches!(join_content_streams(&streams, 514), Ok(bytes) if bytes.len() == 514));
        assert!(matches!(
            join_content_streams(&streams, 513),
            Err(EditError::ImpositionContentLimit)
        ));
        assert!(matches!(
            join_content_streams(&[&raw, &raw], 2),
            Err(EditError::ImpositionContentLimit)
        ));
        Ok(())
    }
}
