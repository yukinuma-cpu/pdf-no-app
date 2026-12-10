use std::path::Path;
use std::sync::Mutex;

use annotations::{
    Annotation, AnnotationDocument, AnnotationError, AnnotationKind, Point, QuadPoints, Rect,
    RgbColor, TextIcon,
};
use flutter_rust_bridge::frb;

use super::editor_api::workspace_for_path;

/// Thread-safe handle to an open PDF annotation session exposed to Dart via FRB.
#[frb(opaque)]
pub struct AnnotationSession {
    doc: Mutex<AnnotationDocument>,
}

impl AnnotationSession {
    /// Open a PDF file via the safe working-copy path in the app workspace.
    pub fn open(path: String) -> Result<Self, String> {
        let target = Path::new(&path);
        let workspace = workspace_for_path(target);
        let doc = AnnotationDocument::open_in(target, &workspace).map_err(annotation_error)?;
        Ok(Self {
            doc: Mutex::new(doc),
        })
    }

    /// Return the number of pages in the opened PDF.
    pub fn page_count(&self) -> Result<u32, String> {
        self.with_doc(|doc| {
            u32::try_from(doc.page_count())
                .map_err(|e| AnnotationError::InvalidPdf(format!("page count overflow: {e}")))
        })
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

    /// Update an existing annotation on its page (matched by `id`).
    pub fn update(&self, annotation: AnnotationDto) -> Result<(), String> {
        let core_ann = Annotation::try_from(annotation).map_err(annotation_error)?;
        self.with_doc(|doc| doc.update_on_page(core_ann.page, &core_ann))
    }

    /// Delete an annotation on a zero-based page by its `/NM` identifier.
    pub fn delete(&self, page: u32, id: String) -> Result<(), String> {
        self.with_doc(|doc| doc.delete_on_page(page as usize, &id))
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

/// Flat annotation DTO for FRB transfer.
#[derive(Debug, Clone, PartialEq)]
pub struct AnnotationDto {
    pub id: String,
    pub page: u32,
    pub rect: RectDto,
    pub color: Option<ColorDto>,
    pub opacity: f32,
    pub author: Option<String>,
    pub contents: Option<String>,
    pub kind: AnnotationKindDto,
}

/// Subtype-specific annotation properties for FRB transfer.
#[derive(Debug, Clone, PartialEq)]
pub enum AnnotationKindDto {
    Highlight {
        quad_points: Vec<QuadDto>,
    },
    Underline {
        quad_points: Vec<QuadDto>,
    },
    StrikeOut {
        quad_points: Vec<QuadDto>,
    },
    Ink {
        strokes: Vec<Vec<PointDto>>,
        border_width: f32,
    },
    FreeText {
        text: String,
        font_size: f32,
        text_color: ColorDto,
        border_color: Option<ColorDto>,
        border_width: f32,
    },
    Text {
        icon: String,
    },
    /// Read-only representation for subtypes not editable via this API.
    Unsupported {
        subtype: String,
    },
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

impl From<AnnotationKind> for AnnotationKindDto {
    fn from(value: AnnotationKind) -> Self {
        match value {
            AnnotationKind::Highlight { quad_points } => Self::Highlight {
                quad_points: quad_points.into_iter().map(QuadDto::from).collect(),
            },
            AnnotationKind::Underline { quad_points } => Self::Underline {
                quad_points: quad_points.into_iter().map(QuadDto::from).collect(),
            },
            AnnotationKind::StrikeOut { quad_points } => Self::StrikeOut {
                quad_points: quad_points.into_iter().map(QuadDto::from).collect(),
            },
            AnnotationKind::Ink {
                strokes,
                border_width,
            } => Self::Ink {
                strokes: strokes
                    .into_iter()
                    .map(|stroke| stroke.into_iter().map(PointDto::from).collect())
                    .collect(),
                border_width,
            },
            AnnotationKind::FreeText {
                text,
                font_size,
                text_color,
                border_color,
                border_width,
            } => Self::FreeText {
                text,
                font_size,
                text_color: ColorDto::from(text_color),
                border_color: border_color.map(ColorDto::from),
                border_width,
            },
            AnnotationKind::Text { icon, .. } => Self::Text {
                icon: icon.as_pdf_name().to_owned(),
            },
            other @ (AnnotationKind::Square { .. }
            | AnnotationKind::Circle { .. }
            | AnnotationKind::Line { .. }
            | AnnotationKind::Unsupported { .. }) => Self::Unsupported {
                subtype: other.subtype_name().to_owned(),
            },
        }
    }
}

impl TryFrom<AnnotationKindDto> for AnnotationKind {
    type Error = AnnotationError;

    fn try_from(value: AnnotationKindDto) -> Result<Self, Self::Error> {
        match value {
            AnnotationKindDto::Highlight { quad_points } => Ok(Self::Highlight {
                quad_points: convert_quads(quad_points)?,
            }),
            AnnotationKindDto::Underline { quad_points } => Ok(Self::Underline {
                quad_points: convert_quads(quad_points)?,
            }),
            AnnotationKindDto::StrikeOut { quad_points } => Ok(Self::StrikeOut {
                quad_points: convert_quads(quad_points)?,
            }),
            AnnotationKindDto::Ink {
                strokes,
                border_width,
            } => Ok(Self::Ink {
                strokes: strokes
                    .into_iter()
                    .map(|stroke| stroke.into_iter().map(Point::from).collect())
                    .collect(),
                border_width,
            }),
            AnnotationKindDto::FreeText {
                text,
                font_size,
                text_color,
                border_color,
                border_width,
            } => Ok(Self::FreeText {
                text,
                font_size,
                text_color: RgbColor::from(text_color),
                border_color: border_color.map(RgbColor::from),
                border_width,
            }),
            AnnotationKindDto::Text { icon } => Ok(Self::Text {
                icon: TextIcon::from_pdf_name(&icon),
                open: false,
            }),
            AnnotationKindDto::Unsupported { subtype } => {
                Err(AnnotationError::UnsupportedKind(subtype))
            }
        }
    }
}

impl From<Annotation> for AnnotationDto {
    fn from(value: Annotation) -> Self {
        Self {
            id: value.id,
            page: u32::try_from(value.page).unwrap_or(u32::MAX),
            rect: RectDto::from(value.rect),
            color: value.color.map(ColorDto::from),
            opacity: value.opacity,
            author: value.author,
            contents: value.contents,
            kind: AnnotationKindDto::from(value.kind),
        }
    }
}

impl TryFrom<AnnotationDto> for Annotation {
    type Error = AnnotationError;

    fn try_from(value: AnnotationDto) -> Result<Self, Self::Error> {
        Ok(Self {
            id: value.id,
            page: value.page as usize,
            rect: Rect::from(value.rect),
            color: value.color.map(RgbColor::from),
            opacity: value.opacity,
            author: value.author,
            modified: None,
            contents: value.contents,
            kind: AnnotationKind::try_from(value.kind)?,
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
            kind: AnnotationKindDto::Highlight {
                quad_points: vec![quad],
            },
        }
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
        assert_eq!(got.kind, initial.kind);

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
            id: String::new(),
            page: 0,
            rect: RectDto {
                x1: 10.0,
                y1: 10.0,
                x2: 50.0,
                y2: 50.0,
            },
            color: None,
            opacity: 1.0,
            author: None,
            contents: None,
            kind: AnnotationKindDto::Unsupported {
                subtype: "Stamp".to_owned(),
            },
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
