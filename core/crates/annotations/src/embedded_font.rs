use std::collections::{BTreeMap, HashMap};
use std::fmt::Write as _;

use lopdf::{dictionary, Dictionary, Document, Object, ObjectId, Stream};
use subsetter::GlyphRemapper;
use ttf_parser::{Face, GlyphId, Tag};

use crate::appearance::add_object;
use crate::encoding::encode_utf16be_hex_string;
use crate::model::AnnotationError;

pub(crate) const RESOURCE_NAME: &str = "EmbeddedText";

#[derive(Clone, Copy)]
struct Glyph {
    cid: u16,
    width: f32,
    displayed: char,
}

pub(crate) struct EmbeddedFont {
    cff: Vec<u8>,
    glyphs: HashMap<char, Glyph>,
    unicode: BTreeMap<u16, char>,
    widths: BTreeMap<u16, f32>,
    metrics: Dictionary,
    pub(crate) ascent: f32,
    pub(crate) leading: f32,
}

fn invalid_font(reason: impl std::fmt::Display) -> AnnotationError {
    AnnotationError::InvalidProperty(format!("FreeText font: {reason}"))
}

impl EmbeddedFont {
    pub(crate) fn prepare(bytes: &[u8], text: &str) -> Result<Self, AnnotationError> {
        let face = Face::parse(bytes, 0).map_err(invalid_font)?;
        if face.tables().cff.is_none() {
            return Err(invalid_font("expected a CFF OpenType font"));
        }
        let mut mapped = BTreeMap::new();
        let mut remapper = GlyphRemapper::new();
        // Map every char except '\n': a lone '\r' mid-line still reaches
        // encode_line (wrap_lines only trims a trailing one) and must not panic.
        for ch in text.chars().filter(|ch| *ch != '\n') {
            if let std::collections::btree_map::Entry::Vacant(entry) = mapped.entry(ch) {
                let (displayed, gid) =
                    match face.glyph_index(ch) {
                        Some(gid) if gid.0 != 0 => (ch, gid),
                        _ => {
                            let gid = face.glyph_index('？').filter(|gid| gid.0 != 0).ok_or_else(
                                || invalid_font(format!("no glyph for U+{:04X} or ？", ch as u32)),
                            )?;
                            ('？', gid)
                        }
                    };
                remapper.remap(gid.0);
                entry.insert((displayed, gid));
            }
        }

        let subset = subsetter::subset(bytes, 0, &remapper).map_err(invalid_font)?;
        let subset_face = Face::parse(&subset, 0).map_err(invalid_font)?;
        let cff = subset_face
            .tables()
            .cff
            .ok_or_else(|| invalid_font("missing subset CFF table"))?;
        let cff_bytes = subset_face
            .raw_face()
            .table(Tag::from_bytes(b"CFF "))
            .ok_or_else(|| invalid_font("missing subset CFF data"))?;

        let em_scale = 1000.0 / f32::from(face.units_per_em());
        let mut glyphs = HashMap::new();
        let mut unicode = BTreeMap::new();
        let mut widths = BTreeMap::new();
        for (ch, (displayed, gid)) in mapped {
            // The CFF charset is authoritative for CID → subset GID (ISO 32000-1
            // §9.7.4). CIDToGIDMap applies to CIDFontType2 only.
            let subset_gid = remapper
                .get(gid.0)
                .ok_or_else(|| invalid_font("missing remapped glyph"))?;
            let cid = cff
                .glyph_cid(GlyphId(subset_gid))
                .ok_or_else(|| invalid_font("missing subset CID"))?;
            let width = f32::from(
                face.glyph_hor_advance(gid)
                    .ok_or_else(|| invalid_font("missing glyph advance"))?,
            ) * em_scale;
            glyphs.insert(
                ch,
                Glyph {
                    cid,
                    width,
                    displayed,
                },
            );
            unicode.entry(cid).or_insert(displayed);
            widths.insert(cid, width);
        }

        let bbox = face.global_bounding_box();
        let metric = |value| Object::Real(f64::from(f32::from(value) * em_scale));
        let ascent = f32::from(face.ascender()) * em_scale / 1000.0;
        let leading = f32::from(face.height()) * em_scale / 1000.0;
        let metrics = dictionary! {
            "Type" => "FontDescriptor",
            "Flags" => 4,
            "FontBBox" => vec![metric(bbox.x_min), metric(bbox.y_min), metric(bbox.x_max), metric(bbox.y_max)],
            "ItalicAngle" => face.italic_angle(),
            "Ascent" => metric(face.ascender()),
            "Descent" => metric(face.descender()),
            "CapHeight" => metric(face.capital_height().unwrap_or(face.ascender())),
            "StemV" => 80,
        };
        Ok(Self {
            cff: cff_bytes.to_vec(),
            glyphs,
            unicode,
            widths,
            metrics,
            ascent,
            leading,
        })
    }

    pub(crate) fn advance(&self, ch: char, font_size: f32) -> f32 {
        self.glyphs[&ch].width * font_size / 1000.0
    }

    pub(crate) fn encode_line(&self, line: &str, out: &mut String) {
        // Unicode cmap aliases may share a single CID. ActualText preserves the
        // displayed Unicode in that case, since ToUnicode has one entry per CID.
        let needs_actual_text = line.chars().any(|ch| {
            let glyph = self.glyphs[&ch];
            self.unicode[&glyph.cid] != glyph.displayed
        });
        if needs_actual_text {
            let displayed: String = std::iter::once('\u{feff}')
                .chain(line.chars().map(|ch| self.glyphs[&ch].displayed))
                .collect();
            let _ = writeln!(
                out,
                "/Span << /ActualText {} >> BDC",
                encode_utf16be_hex_string(&displayed)
            );
        }
        out.push('<');
        for ch in line.chars() {
            let _ = write!(out, "{:04X}", self.glyphs[&ch].cid);
        }
        out.push_str("> Tj\n");
        if needs_actual_text {
            out.push_str("EMC\n");
        }
    }

    pub(crate) fn embed(&self, document: &mut Document) -> Result<ObjectId, AnnotationError> {
        let font_name = subset_name(document)?;
        // subsetter emits CID-keyed CFF and drops the OpenType cmap. Embed the
        // standalone CFF as CIDFontType0C (ISO 32000-1 §9.9), with the PDF's
        // Identity-H CMap supplying character code → CID.
        let mut font_file = Stream::new(
            dictionary! { "Subtype" => "CIDFontType0C" },
            self.cff.clone(),
        );
        let _ = font_file.compress();
        let font_file_id = add_object(document, font_file.into())?;

        let mut descriptor = self.metrics.clone();
        descriptor.set("FontName", font_name.as_str());
        descriptor.set("FontFile3", font_file_id);
        let descriptor_id = add_object(document, descriptor.into())?;
        let widths: Vec<Object> = self
            .widths
            .iter()
            .flat_map(|(&cid, &width)| {
                [Object::from(cid), Object::Array(vec![Object::from(width)])]
            })
            .collect();
        let descendant_id = add_object(
            document,
            dictionary! {
                "Type" => "Font",
                "Subtype" => "CIDFontType0",
                "BaseFont" => font_name.as_str(),
                "CIDSystemInfo" => dictionary! {
                    "Registry" => Object::string_literal("Adobe"),
                    "Ordering" => Object::string_literal("Identity"),
                    "Supplement" => 0,
                },
                "W" => widths,
                "FontDescriptor" => descriptor_id,
            }
            .into(),
        )?;
        let unicode_id = add_object(
            document,
            Stream::new(Dictionary::new(), self.to_unicode().into_bytes()).into(),
        )?;
        add_object(
            document,
            dictionary! {
                "Type" => "Font",
                "Subtype" => "Type0",
                "BaseFont" => font_name.as_str(),
                "Encoding" => "Identity-H",
                "DescendantFonts" => vec![Object::Reference(descendant_id)],
                "ToUnicode" => unicode_id,
            }
            .into(),
        )
    }

    fn to_unicode(&self) -> String {
        let mut cmap = String::from(concat!(
            "/CIDInit /ProcSet findresource begin\n12 dict begin\nbegincmap\n",
            "/CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def\n",
            "/CMapName /FreeText-UCS def\n/CMapType 2 def\n",
            "1 begincodespacerange\n<0000> <FFFF>\nendcodespacerange\n",
        ));
        let entries: Vec<_> = self.unicode.iter().collect();
        for chunk in entries.chunks(100) {
            let _ = writeln!(cmap, "{} beginbfchar", chunk.len());
            for (&cid, &ch) in chunk.iter().copied() {
                let _ = write!(cmap, "<{cid:04X}> <");
                for unit in ch.encode_utf16(&mut [0; 2]) {
                    let _ = write!(cmap, "{unit:04X}");
                }
                cmap.push_str(">\n");
            }
            cmap.push_str("endbfchar\n");
        }
        cmap.push_str("endcmap\nCMapName currentdict /CMap defineresource pop\nend\nend\n");
        cmap
    }
}

fn subset_name(document: &Document) -> Result<String, AnnotationError> {
    const TAG_COUNT: u32 = 26_u32.pow(6);
    let used: std::collections::HashSet<_> = document
        .objects
        .values()
        .filter_map(|object| object.as_dict().ok())
        .filter_map(|dict| dict.get(b"FontName").ok()?.as_name().ok())
        .collect();
    for offset in 0..TAG_COUNT {
        let mut index = (document.max_id % TAG_COUNT + offset) % TAG_COUNT;
        let mut tag = ['A'; 6];
        for letter in tag.iter_mut().rev() {
            *letter = char::from(b'A' + (index % 26) as u8);
            index /= 26;
        }
        let name = format!("{}+NotoSansJP-Regular", tag.into_iter().collect::<String>());
        if !used.contains(name.as_bytes()) {
            return Ok(name);
        }
    }
    Err(AnnotationError::ObjectLimitReached)
}
