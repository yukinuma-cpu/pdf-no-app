use std::path::Path;
use std::sync::{Arc, Mutex, OnceLock};

use annotations::{
    Annotation, AnnotationDocument, AnnotationError, AnnotationKind, LineEnding, Point, QuadPoints,
    Rect, RgbColor, StampPreset, TextIcon,
};
use flutter_rust_bridge::frb;

use super::editor_api::workspace_path_for;

static TEXT_FONT: OnceLock<Arc<[u8]>> = OnceLock::new();

/// Thread-safe handle to an open PDF annotation session exposed to Dart via FRB.
#[frb(opaque)]
pub struct AnnotationSession {
    doc: Mutex<AnnotationDocument>,
    page_geometries: Vec<Result<PageGeometryDto, String>>,
}

impl AnnotationSession {
    /// Open a PDF file via the safe working-copy path in the app workspace.
    pub fn open(path: String) -> Result<Self, String> {
        Self::open_in(path, None)
    }

    pub fn open_in(path: String, workspace: Option<String>) -> Result<Self, String> {
        let target = Path::new(&path);
        let workspace = workspace_path_for(target, workspace);
        let mut doc = AnnotationDocument::open_in(target, &workspace).map_err(annotation_error)?;
        let font = TEXT_FONT.get_or_init(|| {
            Arc::from(include_bytes!("../../assets/fonts/NotoSansJP-Regular.otf").as_slice())
        });
        doc.set_text_font(Arc::clone(font));
        // Annotation edits leave the page tree unchanged. Read it once for
        // clients that request geometry for every page.
        let page_geometries = doc
            .page_geometries()
            .into_iter()
            .map(|geometry| {
                geometry
                    .map_err(annotation_error)
                    .map(|geometry| PageGeometryDto {
                        crop_box: geometry.crop_box.into(),
                        rotation: geometry.rotation,
                    })
            })
            .collect();
        Ok(Self {
            doc: Mutex::new(doc),
            page_geometries,
        })
    }

    /// Return the number of pages in the opened PDF.
    pub fn page_count(&self) -> Result<u32, String> {
        self.with_doc(|doc| {
            u32::try_from(doc.page_count())
                .map_err(|e| AnnotationError::InvalidPdf(format!("page count overflow: {e}")))
        })
    }

    /// Read the visible box and clockwise rotation of a zero-based page.
    pub fn page_geometry(&self, page: u32) -> Result<PageGeometryDto, String> {
        self.page_geometries
            .get(page as usize)
            .cloned()
            .ok_or_else(|| {
                annotation_error(AnnotationError::PageOutOfRange {
                    index: page as usize,
                    page_count: self.page_geometries.len(),
                })
            })?
    }

    /// List all annotations on a zero-based page.
    pub fn list_page(&self, page: u32) -> Result<Vec<AnnotationDto>, String> {
        self.with_doc(|doc| {
            let items = doc.list_page(page as usize)?;
            Ok(items.into_iter().map(AnnotationDto::from).collect())
        })
    }

    /// Add an annotation and return its assigned `/NM` identifier.
    pub fn add(&self, annotation: AnnotationDto) -> Result<String, String> {
        let core_ann = Annotation::try_from(annotation).map_err(annotation_error)?;
        self.with_doc(|doc| doc.add(&core_ann))
    }

    /// Add an annotation with Ink centerline simplification enabled.
    pub fn add_simplified_ink(&self, annotation: AnnotationDto) -> Result<String, String> {
        let core_ann = Annotation::try_from(annotation).map_err(annotation_error)?;
        self.with_doc(|doc| doc.add_with_ink_simplification(&core_ann, true))
    }

    /// Update an existing annotation on its page (matched by `id`).
    pub fn update(&self, annotation: AnnotationDto) -> Result<(), String> {
        let core_ann = Annotation::try_from(annotation).map_err(annotation_error)?;
        self.with_doc(|doc| doc.update_on_page(core_ann.page, &core_ann))
    }

    /// Delete an annotation on a zero-based page by its `/NM` identifier.
    pub fn delete(&self, page: u32, id: String) -> Result<(), String> {
        self.with_doc(|doc| doc.delete_on_page(page as usize, &id))
    }

    /// Undo the most recent edit.
    pub fn undo(&self) -> Result<bool, String> {
        self.with_doc(AnnotationDocument::undo)
    }

    /// Redo the most recently undone edit.
    pub fn redo(&self) -> Result<bool, String> {
        self.with_doc(AnnotationDocument::redo)
    }

    pub fn can_undo(&self) -> Result<bool, String> {
        self.with_doc(|doc| Ok(doc.can_undo()))
    }

    pub fn can_redo(&self) -> Result<bool, String> {
        self.with_doc(|doc| Ok(doc.can_redo()))
    }

    /// Atomically save the document to `path` with post-save validation.
    pub fn save(&self, path: String) -> Result<(), String> {
        self.with_doc(|doc| doc.save(Path::new(&path)))
    }

    fn with_doc<T>(
        &self,
        action: impl FnOnce(&mut AnnotationDocument) -> Result<T, AnnotationError>,
    ) -> Result<T, String> {
        let mut doc = self.doc.lock().map_err(|e| format!("lock_poisoned: {e}"))?;
        action(&mut doc).map_err(annotation_error)
    }
}

/// 2D point in PDF user space.
#[derive(Debug, Clone, PartialEq)]
pub struct PointDto {
    pub x: f32,
    pub y: f32,
}

/// Axis-aligned rectangle in PDF user space (`[x1, y1, x2, y2]`).
#[derive(Debug, Clone, PartialEq)]
pub struct RectDto {
    pub x1: f32,
    pub y1: f32,
    pub x2: f32,
    pub y2: f32,
}

/// Effective CropBox in PDF user space and clockwise rotation in degrees.
#[derive(Debug, Clone, PartialEq)]
pub struct PageGeometryDto {
    pub crop_box: RectDto,
    pub rotation: u32,
}

/// RGB color with channels in `0.0..=1.0`.
#[derive(Debug, Clone, PartialEq)]
pub struct ColorDto {
    pub r: f32,
    pub g: f32,
    pub b: f32,
}

/// Quadrilateral defined by 4 points for text-markup annotations.
#[derive(Debug, Clone, PartialEq)]
pub struct QuadDto {
    pub points: Vec<PointDto>,
}

/// Annotation subtype. A data-free enum so FRB can map it to a plain Dart enum.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AnnotationSubtype {
    Highlight,
    Underline,
    StrikeOut,
    Ink,
    FreeText,
    Text,
    /// Read-only: subtypes not editable via this API (see `unsupported_subtype`).
    Unsupported,
    Square,
    Circle,
    Line,
    Stamp,
}

/// Flat annotation DTO for FRB transfer. Fields not used by `subtype` are empty/default.
#[derive(Debug, Clone, PartialEq)]
pub struct AnnotationDto {
    pub id: String,
    pub page: u32,
    pub rect: RectDto,
    pub color: Option<ColorDto>,
    pub opacity: f32,
    pub author: Option<String>,
    pub contents: Option<String>,
    pub subtype: AnnotationSubtype,
    /// Highlight / Underline / StrikeOut.
    pub quad_points: Vec<QuadDto>,
    /// Ink.
    pub strokes: Vec<Vec<PointDto>>,
    /// Underline / StrikeOut / Ink / FreeText / Square / Circle / Line.
    pub border_width: f32,
    /// FreeText.
    pub text: Option<String>,
    pub font_size: f32,
    pub text_color: Option<ColorDto>,
    pub border_color: Option<ColorDto>,
    /// Text (sticky note) icon name, e.g. "Note".
    pub icon: Option<String>,
    /// PDF subtype name when `subtype` is `Unsupported`.
    pub unsupported_subtype: Option<String>,
    /// Square / Circle / Line fill color.
    pub interior_color: Option<ColorDto>,
    /// Line endpoints, in drawing order.
    pub line_start: Option<PointDto>,
    pub line_end: Option<PointDto>,
    /// PDF line ending names, e.g. "OpenArrow". Omitted entries default to "None".
    pub line_start_ending: Option<String>,
    pub line_end_ending: Option<String>,
    /// Built-in StampPreset label, e.g. "確認済".
    pub stamp_preset: Option<String>,
}

impl AnnotationDto {
    fn base(value: &Annotation, subtype: AnnotationSubtype) -> Self {
        Self {
            id: value.id.clone(),
            page: u32::try_from(value.page).unwrap_or(u32::MAX),
            rect: RectDto::from(value.rect),
            color: value.color.map(ColorDto::from),
            opacity: value.opacity,
            author: value.author.clone(),
            contents: value.contents.clone(),
            subtype,
            quad_points: Vec::new(),
            strokes: Vec::new(),
            border_width: 0.0,
            text: None,
            font_size: 0.0,
            text_color: None,
            border_color: None,
            icon: None,
            unsupported_subtype: None,
            interior_color: None,
            line_start: None,
            line_end: None,
            line_start_ending: None,
            line_end_ending: None,
            stamp_preset: None,
        }
    }
}

impl From<Point> for PointDto {
    fn from(value: Point) -> Self {
        Self {
            x: value.x,
            y: value.y,
        }
    }
}

impl From<PointDto> for Point {
    fn from(value: PointDto) -> Self {
        Self::new(value.x, value.y)
    }
}

impl From<Rect> for RectDto {
    fn from(value: Rect) -> Self {
        Self {
            x1: value.x1,
            y1: value.y1,
            x2: value.x2,
            y2: value.y2,
        }
    }
}

impl From<RectDto> for Rect {
    fn from(value: RectDto) -> Self {
        Self::new(value.x1, value.y1, value.x2, value.y2)
    }
}

impl From<RgbColor> for ColorDto {
    fn from(value: RgbColor) -> Self {
        Self {
            r: value.r,
            g: value.g,
            b: value.b,
        }
    }
}

impl From<ColorDto> for RgbColor {
    fn from(value: ColorDto) -> Self {
        Self::new(value.r, value.g, value.b)
    }
}

impl From<QuadPoints> for QuadDto {
    fn from(value: QuadPoints) -> Self {
        Self {
            points: value.points.into_iter().map(PointDto::from).collect(),
        }
    }
}

impl TryFrom<QuadDto> for QuadPoints {
    type Error = AnnotationError;

    fn try_from(value: QuadDto) -> Result<Self, Self::Error> {
        let pts: [PointDto; 4] = value.points.try_into().map_err(|vec: Vec<PointDto>| {
            AnnotationError::InvalidGeometry(format!(
                "QuadPoints requires exactly 4 points, got {}",
                vec.len()
            ))
        })?;
        Ok(Self::new(pts.map(Point::from)))
    }
}

impl From<Annotation> for AnnotationDto {
    fn from(value: Annotation) -> Self {
        let quads = |q: &[QuadPoints]| q.iter().copied().map(QuadDto::from).collect();
        match &value.kind {
            AnnotationKind::Highlight { quad_points } => Self {
                quad_points: quads(quad_points),
                ..Self::base(&value, AnnotationSubtype::Highlight)
            },
            AnnotationKind::Underline {
                quad_points,
                border_width,
            } => Self {
                quad_points: quads(quad_points),
                border_width: *border_width,
                ..Self::base(&value, AnnotationSubtype::Underline)
            },
            AnnotationKind::StrikeOut {
                quad_points,
                border_width,
            } => Self {
                quad_points: quads(quad_points),
                border_width: *border_width,
                ..Self::base(&value, AnnotationSubtype::StrikeOut)
            },
            AnnotationKind::Ink {
                strokes,
                border_width,
            } => Self {
                strokes: strokes
                    .iter()
                    .map(|stroke| stroke.iter().copied().map(PointDto::from).collect())
                    .collect(),
                border_width: *border_width,
                ..Self::base(&value, AnnotationSubtype::Ink)
            },
            AnnotationKind::FreeText {
                text,
                font_size,
                text_color,
                border_color,
                border_width,
            } => Self {
                text: Some(text.clone()),
                font_size: *font_size,
                text_color: Some(ColorDto::from(*text_color)),
                border_color: border_color.map(ColorDto::from),
                border_width: *border_width,
                ..Self::base(&value, AnnotationSubtype::FreeText)
            },
            AnnotationKind::Text { icon, .. } => Self {
                icon: Some(icon.as_pdf_name().to_owned()),
                ..Self::base(&value, AnnotationSubtype::Text)
            },
            AnnotationKind::Square {
                border_width,
                interior_color,
            }
            | AnnotationKind::Circle {
                border_width,
                interior_color,
            } => Self {
                border_width: *border_width,
                interior_color: interior_color.map(ColorDto::from),
                ..Self::base(
                    &value,
                    if matches!(&value.kind, AnnotationKind::Square { .. }) {
                        AnnotationSubtype::Square
                    } else {
                        AnnotationSubtype::Circle
                    },
                )
            },
            AnnotationKind::Line {
                start,
                end,
                line_endings,
                border_width,
                interior_color,
            } => Self {
                border_width: *border_width,
                interior_color: interior_color.map(ColorDto::from),
                line_start: Some((*start).into()),
                line_end: Some((*end).into()),
                line_start_ending: Some(line_endings.0.as_pdf_name().to_owned()),
                line_end_ending: Some(line_endings.1.as_pdf_name().to_owned()),
                ..Self::base(&value, AnnotationSubtype::Line)
            },
            AnnotationKind::Stamp { preset } => Self {
                stamp_preset: Some(preset.label().to_owned()),
                ..Self::base(&value, AnnotationSubtype::Stamp)
            },
            AnnotationKind::Unsupported { subtype } => Self {
                unsupported_subtype: Some(subtype.clone()),
                ..Self::base(&value, AnnotationSubtype::Unsupported)
            },
        }
    }
}

impl TryFrom<AnnotationDto> for Annotation {
    type Error = AnnotationError;

    fn try_from(value: AnnotationDto) -> Result<Self, Self::Error> {
        let kind = match value.subtype {
            AnnotationSubtype::Highlight => AnnotationKind::Highlight {
                quad_points: convert_quads(value.quad_points)?,
            },
            AnnotationSubtype::Underline => AnnotationKind::Underline {
                quad_points: convert_quads(value.quad_points)?,
                border_width: value.border_width,
            },
            AnnotationSubtype::StrikeOut => AnnotationKind::StrikeOut {
                quad_points: convert_quads(value.quad_points)?,
                border_width: value.border_width,
            },
            AnnotationSubtype::Ink => AnnotationKind::Ink {
                strokes: value
                    .strokes
                    .into_iter()
                    .map(|stroke| stroke.into_iter().map(Point::from).collect())
                    .collect(),
                border_width: value.border_width,
            },
            AnnotationSubtype::FreeText => AnnotationKind::FreeText {
                text: value.text.ok_or_else(|| {
                    AnnotationError::InvalidProperty("FreeText requires text".to_owned())
                })?,
                font_size: value.font_size,
                text_color: value
                    .text_color
                    .map_or(RgbColor::new(0.0, 0.0, 0.0), RgbColor::from),
                border_color: value.border_color.map(RgbColor::from),
                border_width: value.border_width,
            },
            AnnotationSubtype::Text => AnnotationKind::Text {
                icon: TextIcon::from_pdf_name(value.icon.as_deref().unwrap_or("Note")),
                open: false,
            },
            AnnotationSubtype::Square => AnnotationKind::Square {
                border_width: value.border_width,
                interior_color: value.interior_color.map(RgbColor::from),
            },
            AnnotationSubtype::Circle => AnnotationKind::Circle {
                border_width: value.border_width,
                interior_color: value.interior_color.map(RgbColor::from),
            },
            AnnotationSubtype::Line => AnnotationKind::Line {
                start: value
                    .line_start
                    .ok_or_else(|| {
                        AnnotationError::InvalidGeometry("Line requires a start point".to_owned())
                    })?
                    .into(),
                end: value
                    .line_end
                    .ok_or_else(|| {
                        AnnotationError::InvalidGeometry("Line requires an end point".to_owned())
                    })?
                    .into(),
                line_endings: (
                    LineEnding::from_pdf_name(value.line_start_ending.as_deref().unwrap_or("None")),
                    LineEnding::from_pdf_name(value.line_end_ending.as_deref().unwrap_or("None")),
                ),
                border_width: value.border_width,
                interior_color: value.interior_color.map(RgbColor::from),
            },
            AnnotationSubtype::Stamp => AnnotationKind::Stamp {
                preset: StampPreset::ALL
                    .into_iter()
                    .find(|preset| Some(preset.label()) == value.stamp_preset.as_deref())
                    .ok_or_else(|| {
                        AnnotationError::InvalidProperty(
                            "Stamp requires a built-in preset label".to_owned(),
                        )
                    })?,
            },
            AnnotationSubtype::Unsupported => {
                return Err(AnnotationError::UnsupportedKind(
                    value.unsupported_subtype.unwrap_or_default(),
                ));
            }
        };
        Ok(Self {
            id: value.id,
            page: value.page as usize,
            rect: Rect::from(value.rect),
            color: value.color.map(RgbColor::from),
            opacity: value.opacity,
            author: value.author,
            modified: None,
            contents: value.contents,
            kind,
        })
    }
}

fn convert_quads(quads: Vec<QuadDto>) -> Result<Vec<QuadPoints>, AnnotationError> {
    quads.into_iter().map(QuadPoints::try_from).collect()
}

fn annotation_error(error: AnnotationError) -> String {
    let code = match &error {
        AnnotationError::Encrypted => "encrypted",
        AnnotationError::DigitallySigned => "signed",
        AnnotationError::InvalidPdf(_) => "invalid_pdf",
        AnnotationError::PageOutOfRange { .. } => "page_out_of_range",
        AnnotationError::NotFound(_) => "not_found",
        AnnotationError::DuplicateId(_) => "duplicate_id",
        AnnotationError::AmbiguousId(_) => "ambiguous_id",
        AnnotationError::EmptyId => "empty_id",
        AnnotationError::Conflict => "conflict",
        AnnotationError::UnsupportedKind(_) => "unsupported",
        AnnotationError::InvalidGeometry(_) => "invalid_geometry",
        AnnotationError::InvalidProperty(_) => "invalid_property",
        AnnotationError::ObjectLimitReached => "object_limit",
        AnnotationError::Io(_) => "io",
        AnnotationError::Save(_) => "save",
        AnnotationError::Edit(_) => "edit",
    };
    format!("{code}: {error}")
}

#[cfg(test)]
mod tests {
    use super::*;
    use lopdf::{dictionary, Document, Object, Stream};
    use tempfile::tempdir;

    fn create_one_page_pdf(path: &Path) -> Result<(), Box<dyn std::error::Error>> {
        let mut doc = Document::with_version("1.4");
        let pages_id = doc.new_object_id();
        let content_id = doc.add_object(Stream::new(dictionary! {}, Vec::new()));
        let page_id = doc.add_object(dictionary! {
            "Type" => "Page",
            "Parent" => pages_id,
            "MediaBox" => vec![0.into(), 0.into(), 612.into(), 792.into()],
            "Contents" => content_id,
        });
        let pages = dictionary! {
            "Type" => "Pages",
            "Kids" => vec![page_id.into()],
            "Count" => 1,
        };
        doc.objects.insert(pages_id, Object::Dictionary(pages));
        let catalog_id = doc.add_object(dictionary! {
            "Type" => "Catalog",
            "Pages" => pages_id,
        });
        doc.trailer.set("Root", catalog_id);
        doc.save(path)?;
        Ok(())
    }

    fn sample_highlight(id: String, contents: Option<String>) -> AnnotationDto {
        let rect = Rect::new(72.0, 700.0, 220.0, 720.0);
        let quad = QuadDto::from(QuadPoints::from_rect(rect));
        AnnotationDto {
            id,
            page: 0,
            rect: RectDto::from(rect),
            color: Some(ColorDto {
                r: 1.0,
                g: 0.9,
                b: 0.2,
            }),
            opacity: 0.5,
            author: Some("tester".to_owned()),
            contents,
            quad_points: vec![quad],
            ..AnnotationDto::from(Annotation {
                id: String::new(),
                page: 0,
                rect,
                color: None,
                opacity: 1.0,
                author: None,
                modified: None,
                contents: None,
                kind: AnnotationKind::Highlight {
                    quad_points: Vec::new(),
                },
            })
        }
    }

    #[test]
    fn shapes_and_stamps_roundtrip_through_dto() -> Result<(), AnnotationError> {
        let cases = [
            (
                AnnotationSubtype::Square,
                AnnotationKind::Square {
                    border_width: 2.0,
                    interior_color: Some(RgbColor::GREEN),
                },
            ),
            (
                AnnotationSubtype::Circle,
                AnnotationKind::Circle {
                    border_width: 3.0,
                    interior_color: None,
                },
            ),
            (
                AnnotationSubtype::Line,
                AnnotationKind::Line {
                    start: Point::new(80.0, 710.0),
                    end: Point::new(20.0, 700.0),
                    line_endings: (LineEnding::OpenArrow, LineEnding::ClosedArrow),
                    border_width: 4.0,
                    interior_color: Some(RgbColor::BLUE),
                },
            ),
        ]
        .into_iter()
        .chain(
            StampPreset::ALL
                .into_iter()
                .map(|preset| (AnnotationSubtype::Stamp, AnnotationKind::Stamp { preset })),
        );
        for (subtype, kind) in cases {
            let mut annotation = Annotation::try_from(sample_highlight("sample".to_owned(), None))?;
            annotation.kind = kind;
            let dto = AnnotationDto::from(annotation.clone());
            assert_eq!(dto.subtype, subtype);
            assert_eq!(Annotation::try_from(dto)?, annotation);
        }
        Ok(())
    }

    #[test]
    fn annotation_session_undo_redo() -> Result<(), Box<dyn std::error::Error>> {
        let dir = tempdir()?;
        let pdf_path = dir.path().join("history.pdf");
        create_one_page_pdf(&pdf_path)?;
        let session =
            AnnotationSession::open(pdf_path.to_str().ok_or("non-UTF8 temp path")?.to_owned())?;
        assert!(!session.can_undo()?);
        assert!(!session.redo()?);

        let id = session.add(sample_highlight(String::new(), None))?;
        assert!(session.can_undo()?);
        assert!(session.undo()?);
        assert!(session.list_page(0)?.is_empty());
        assert!(session.can_redo()?);
        assert!(session.redo()?);
        assert_eq!(session.list_page(0)?[0].id, id);
        assert!(!session.can_redo()?);
        Ok(())
    }

    #[test]
    fn roundtrip_add_update_delete_and_reject_unsupported() -> Result<(), Box<dyn std::error::Error>>
    {
        let dir = tempdir()?;
        let pdf_path = dir.path().join("sample.pdf");
        create_one_page_pdf(&pdf_path)?;
        let path_str = pdf_path.to_str().ok_or("non-UTF8 temp path")?.to_owned();

        // open -> add(Highlight) -> save
        let session = AnnotationSession::open(path_str.clone())?;
        assert_eq!(session.page_count()?, 1);
        let geometry = session.page_geometry(0)?;
        assert_eq!(geometry.crop_box, Rect::new(0.0, 0.0, 612.0, 792.0).into());
        assert_eq!(geometry.rotation, 0);
        assert!(session.page_geometry(1).is_err());

        let initial = sample_highlight(String::new(), Some("first note".to_owned()));
        let assigned_id = session.add(initial.clone())?;
        assert!(!assigned_id.is_empty());
        session.save(path_str.clone())?;
        drop(session);

        // reopen -> list_page verifies persisted highlight
        let reopened = AnnotationSession::open(path_str.clone())?;
        let listed = reopened.list_page(0)?;
        assert_eq!(listed.len(), 1);
        let got = &listed[0];
        assert_eq!(got.id, assigned_id);
        assert_eq!(got.page, 0);
        assert_eq!(got.rect, initial.rect);
        assert_eq!(got.color, initial.color);
        assert!((got.opacity - initial.opacity).abs() < 1e-4);
        assert_eq!(got.author, initial.author);
        assert_eq!(got.contents, initial.contents);
        assert_eq!(got.subtype, AnnotationSubtype::Highlight);
        assert_eq!(got.quad_points, initial.quad_points);

        // update -> save -> reopen verifies updated content
        let mut updated = got.clone();
        updated.contents = Some("updated note".to_owned());
        updated.color = Some(ColorDto {
            r: 0.2,
            g: 0.8,
            b: 0.4,
        });
        reopened.update(updated.clone())?;
        reopened.save(path_str.clone())?;
        drop(reopened);

        let after_update = AnnotationSession::open(path_str.clone())?;
        let listed_after_update = after_update.list_page(0)?;
        assert_eq!(listed_after_update.len(), 1);
        assert_eq!(listed_after_update[0].contents, updated.contents);
        assert_eq!(listed_after_update[0].color, updated.color);

        // Unsupported add returns Err("unsupported: ...")
        let unsupported = AnnotationDto {
            subtype: AnnotationSubtype::Unsupported,
            unsupported_subtype: Some("Stamp".to_owned()),
            quad_points: Vec::new(),
            ..sample_highlight(String::new(), None)
        };
        let err = after_update
            .add(unsupported)
            .err()
            .ok_or("expected Unsupported add to fail")?;
        assert!(
            err.starts_with("unsupported:"),
            "unexpected error format: {err}"
        );

        // delete -> save -> reopen verifies empty list
        after_update.delete(0, assigned_id)?;
        after_update.save(path_str.clone())?;
        drop(after_update);

        let after_delete = AnnotationSession::open(path_str)?;
        assert!(after_delete.list_page(0)?.is_empty());

        Ok(())
    }
}
