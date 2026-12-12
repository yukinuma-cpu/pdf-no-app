use std::collections::{BTreeMap, HashMap};
use std::fmt::Write as _;

use lopdf::{dictionary, Dictionary, Document, Object, ObjectId, Stream};
use skrifa::instance::{LocationRef, Size};
use skrifa::raw::{
    ps::cff::CffFontRef,
    tables::{
        cmap::{Cmap, CmapSubtable, PlatformId},
        os2::SelectionFlags,
    },
    TableProvider,
};
use skrifa::{FontRef, GlyphId, MetadataProvider, Tag};
use subsetter::GlyphRemapper;

use crate::appearance::add_object;
use crate::encoding::encode_utf16be_hex_string;
use crate::model::AnnotationError;

pub const RESOURCE_NAME: &str = "EmbeddedText";

#[derive(Clone, Copy)]
struct Glyph {
    cid: u16,
    width: f32,
    displayed: char,
}

pub struct EmbeddedFont {
    cff: Vec<u8>,
    glyphs: HashMap<char, Glyph>,
    unicode: BTreeMap<u16, char>,
    widths: BTreeMap<u16, f32>,
    metrics: Dictionary,
    pub ascent: f32,
    pub leading: f32,
}

fn invalid_font(reason: impl std::fmt::Display) -> AnnotationError {
    AnnotationError::InvalidProperty(format!("FreeText font: {reason}"))
}

impl EmbeddedFont {
    pub fn prepare(bytes: &[u8], text: &str) -> Result<Self, AnnotationError> {
        let face = FontRef::from_index(bytes, 0).map_err(invalid_font)?;
        let metrics = face.metrics(Size::unscaled(), LocationRef::default());
        let bbox = metrics
            .bounds
            .ok_or_else(|| invalid_font("missing head bounds"))?;
        if !(16..=16384).contains(&metrics.units_per_em) {
            return Err(invalid_font("invalid units per em"));
        }
        face.maxp().map_err(invalid_font)?;
        let (ascender, descender) = line_metrics(&face)?;
        let cmap = face.cmap().ok();
        let lookup = |ch| unicode_glyph(cmap.as_ref()?, ch);
        if face.cff().is_err() {
            return Err(invalid_font("expected a CFF OpenType font"));
        }
        let mut mapped = BTreeMap::new();
        let mut remapper = GlyphRemapper::new();
        // Map every char except '\n': a lone '\r' mid-line still reaches
        // encode_line (wrap_lines only trims a trailing one) and must not panic.
        for ch in text.chars().filter(|ch| *ch != '\n') {
            if let std::collections::btree_map::Entry::Vacant(entry) = mapped.entry(ch) {
                let (displayed, gid) = match lookup(ch) {
                    Some(gid) => (ch, gid),
                    _ => {
                        let gid = lookup('？').ok_or_else(|| {
                            invalid_font(format!("no glyph for U+{:04X} or ？", ch as u32))
                        })?;
                        ('？', gid)
                    }
                };
                let gid = u16::try_from(gid.to_u32())
                    .map_err(|_| invalid_font("glyph ID exceeds OpenType range"))?;
                remapper.remap(gid);
                entry.insert((displayed, gid));
            }
        }

        let subset = subsetter::subset(bytes, 0, &remapper).map_err(invalid_font)?;
        let subset_face = FontRef::new(&subset).map_err(invalid_font)?;
        let cff_bytes = subset_face
            .table_data(Tag::new(b"CFF "))
            .ok_or_else(|| invalid_font("missing subset CFF data"))?
            .as_bytes();
        let cff = CffFontRef::new_cff(cff_bytes, 0, None).map_err(invalid_font)?;
        if !cff.is_cid() {
            return Err(invalid_font("expected CID-keyed subset CFF"));
        }
        let charset = cff
            .charset()
            .ok_or_else(|| invalid_font("missing subset charset"))?;

        let em_scale = 1000.0 / f32::from(metrics.units_per_em);
        let hmtx = face.hmtx().ok();
        let mut glyphs = HashMap::new();
        let mut unicode = BTreeMap::new();
        let mut widths = BTreeMap::new();
        for (ch, (displayed, gid)) in mapped {
            // The CFF charset is authoritative for CID → subset GID (ISO 32000-1
            // §9.7.4). CIDToGIDMap applies to CIDFontType2 only.
            let subset_gid = remapper
                .get(gid)
                .ok_or_else(|| invalid_font("missing remapped glyph"))?;
            // CID-keyed CFF stores CIDs in the charset's SID fields.
            let cid = charset
                .string_id(GlyphId::from(subset_gid))
                .map_err(invalid_font)?
                .to_u16();
            let width = f32::from(
                hmtx.as_ref()
                    .and_then(|table| table.advance(GlyphId::from(gid)))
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

        let metric = |value: f32| Object::Real(f64::from(value * em_scale));
        let ascent = ascender * em_scale / 1000.0;
        let leading = (ascender - descender) * em_scale / 1000.0;
        let metrics = dictionary! {
            "Type" => "FontDescriptor",
            "Flags" => 4,
            "FontBBox" => vec![metric(bbox.x_min), metric(bbox.y_min), metric(bbox.x_max), metric(bbox.y_max)],
            "ItalicAngle" => metrics.italic_angle,
            "Ascent" => metric(ascender),
            "Descent" => metric(descender),
            "CapHeight" => metric(metrics.cap_height.unwrap_or(ascender)),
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

    /// Return the advance of a character present in the prepared text.
    pub fn advance(&self, ch: char, font_size: f32) -> f32 {
        self.glyphs[&ch].width * font_size / 1000.0
    }

    /// Append PDF text operators for a line made of prepared characters.
    pub fn encode_line(&self, line: &str, out: &mut String) {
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

    pub fn embed(&self, document: &mut Document) -> Result<ObjectId, AnnotationError> {
        self.embed_with_maps(document, "Identity-H".into(), &self.unicode)
    }

    fn embed_with_maps(
        &self,
        document: &mut Document,
        encoding: Object,
        unicode: &BTreeMap<u16, char>,
    ) -> Result<ObjectId, AnnotationError> {
        let font_name = subset_name(document)?;
        // subsetter emits CID-keyed CFF and drops the OpenType cmap. Embed the
        // standalone CFF as CIDFontType0C (ISO 32000-1 §9.9). The supplied
        // encoding CMap determines the character code to CID mapping.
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
            Stream::new(Dictionary::new(), Self::to_unicode(unicode).into_bytes()).into(),
        )?;
        add_object(
            document,
            dictionary! {
                "Type" => "Font",
                "Subtype" => "Type0",
                "BaseFont" => font_name.as_str(),
                "Encoding" => encoding,
                "DescendantFonts" => vec![Object::Reference(descendant_id)],
                "ToUnicode" => unicode_id,
            }
            .into(),
        )
    }

    fn to_unicode(unicode: &BTreeMap<u16, char>) -> String {
        let mut cmap = String::from(concat!(
            "/CIDInit /ProcSet findresource begin\n12 dict begin\nbegincmap\n",
            "/CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def\n",
            "/CMapName /FreeText-UCS def\n/CMapType 2 def\n",
            "1 begincodespacerange\n<0000> <FFFF>\nendcodespacerange\n",
        ));
        let entries: Vec<_> = unicode.iter().collect();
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

/// Maps the recognition text independently of glyph aliases and fallback
/// glyphs. The encoding CMap points to the existing subset's CIDs, while
/// ToUnicode maps each character code to its original Unicode scalar.
pub struct InvisibleTextFont {
    font: EmbeddedFont,
    codes: BTreeMap<char, u16>,
}

impl InvisibleTextFont {
    pub fn prepare(bytes: &[u8], text: &str) -> Result<Self, AnnotationError> {
        let font = EmbeddedFont::prepare(bytes, text)?;
        let codes = font
            .glyphs
            .keys()
            .copied()
            .collect::<std::collections::BTreeSet<_>>()
            .into_iter()
            .zip(1..)
            .map(|(ch, code)| {
                u16::try_from(code)
                    .map(|code| (ch, code))
                    .map_err(invalid_font)
            })
            .collect::<Result<_, _>>()?;
        Ok(Self { font, codes })
    }

    pub fn metrics(&self) -> &EmbeddedFont {
        &self.font
    }

    pub fn encode_line(&self, line: &str, out: &mut String) -> Result<(), AnnotationError> {
        out.push('<');
        for ch in line.chars() {
            let code = self
                .codes
                .get(&ch)
                .ok_or_else(|| invalid_font("missing OCR character code"))?;
            let _ = write!(out, "{code:04X}");
        }
        out.push_str("> Tj\n");
        Ok(())
    }

    pub fn embed(&self, document: &mut Document) -> Result<ObjectId, AnnotationError> {
        let mut cmap = String::from(concat!(
            "/CIDInit /ProcSet findresource begin\n12 dict begin\nbegincmap\n",
            "/CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> def\n",
            "/CMapName /PdfAppOCR-H def\n/CMapType 1 def\n/WMode 0 def\n",
            "1 begincodespacerange\n<0000> <FFFF>\nendcodespacerange\n",
        ));
        let entries: Vec<_> = self.codes.iter().collect();
        for chunk in entries.chunks(100) {
            let _ = writeln!(cmap, "{} begincidchar", chunk.len());
            for (ch, code) in chunk {
                let _ = writeln!(cmap, "<{code:04X}> {}", self.font.glyphs[ch].cid);
            }
            cmap.push_str("endcidchar\n");
        }
        cmap.push_str("endcmap\nCMapName currentdict /CMap defineresource pop\nend\nend\n");
        let encoding = add_object(
            document,
            Stream::new(
                dictionary! {
                    "Type" => "CMap",
                    "CMapName" => "PdfAppOCR-H",
                    "WMode" => 0,
                    "CIDSystemInfo" => dictionary! {
                        "Registry" => Object::string_literal("Adobe"),
                        "Ordering" => Object::string_literal("Identity"),
                        "Supplement" => 0,
                    },
                },
                cmap.into_bytes(),
            )
            .into(),
        )?;
        let unicode = self.codes.iter().map(|(&ch, &code)| (code, ch)).collect();
        self.font
            .embed_with_maps(document, encoding.into(), &unicode)
    }
}

// Search Unicode subtables in font order so a mapping in a later table can
// supply a glyph omitted by an earlier table.
fn unicode_glyph(cmap: &Cmap<'_>, ch: char) -> Option<GlyphId> {
    cmap.encoding_records().iter().find_map(|record| {
        let table = record.subtable(cmap.offset_data()).ok()?;
        let is_unicode = match (record.platform_id(), record.encoding_id()) {
            (PlatformId::Unicode, _) | (PlatformId::Windows, 1) => true,
            (PlatformId::Windows, 10) => {
                matches!(table, CmapSubtable::Format12(_) | CmapSubtable::Format13(_))
            }
            _ => false,
        };
        is_unicode
            .then(|| table.map_codepoint(ch))
            .flatten()
            .filter(|gid| *gid != GlyphId::NOTDEF)
    })
}

// Keep the existing per-axis OS/2 fallback for fonts with a zero hhea metric.
fn line_metrics(face: &FontRef<'_>) -> Result<(f32, f32), AnnotationError> {
    let hhea = face.hhea().map_err(invalid_font)?;
    let ascender = hhea.ascender().to_i16();
    let descender = hhea.descender().to_i16();
    let Ok(os2) = face.os2() else {
        return Ok((f32::from(ascender), f32::from(descender)));
    };
    let typo_ascender = os2.s_typo_ascender();
    let typo_descender = os2.s_typo_descender();
    if os2.version() >= 4
        && os2
            .fs_selection()
            .contains(SelectionFlags::USE_TYPO_METRICS)
    {
        return Ok((f32::from(typo_ascender), f32::from(typo_descender)));
    }
    let metric = |hhea: i16, typo: i16, win: f32| match (hhea, typo) {
        (0, 0) => win,
        (0, typo) => f32::from(typo),
        (hhea, _) => f32::from(hhea),
    };
    Ok((
        metric(ascender, typo_ascender, f32::from(os2.us_win_ascent())),
        metric(descender, typo_descender, -f32::from(os2.us_win_descent())),
    ))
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
