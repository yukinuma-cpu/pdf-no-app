//! Data model and error types for PDF annotations.

use pdfapp_core::editor::EditError;
use pdfapp_core::storage::SaveError;

/// Error type for annotation read, write, validation, and safe-save operations.
#[derive(Debug, thiserror::Error)]
pub enum AnnotationError {
    #[error("encrypted PDFs cannot be edited")]
    Encrypted,
    #[error("digitally signed PDFs cannot be edited or rewritten")]
    DigitallySigned,
    #[error("invalid PDF: {0}")]
    InvalidPdf(String),
    #[error("page index {index} is out of range for {page_count} pages")]
    PageOutOfRange { index: usize, page_count: usize },
    #[error("annotation with /NM '{0}' was not found")]
    NotFound(String),
    #[error("annotation with /NM '{0}' already exists")]
    DuplicateId(String),
    #[error("annotation /NM '{0}' is ambiguous across pages; specify the page index")]
    AmbiguousId(String),
    #[error("annotation /NM must not be empty")]
    EmptyId,
    #[error("save conflict: target file was modified externally since it was opened")]
    Conflict,
    #[error("annotation subtype '{0}' is not supported for creation or update")]
    UnsupportedKind(String),
    #[error("invalid annotation geometry: {0}")]
    InvalidGeometry(String),
    #[error("invalid annotation property: {0}")]
    InvalidProperty(String),
    #[error("PDF object number limit reached")]
    ObjectLimitReached,
    #[error("I/O error: {0}")]
    Io(#[from] std::io::Error),
    #[error(transparent)]
    Save(#[from] SaveError),
    #[error(transparent)]
    Edit(#[from] EditError),
}

/// 2D point in PDF default user space (points, bottom-left origin).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Point {
    pub x: f32,
    pub y: f32,
}

impl Point {
    pub const fn new(x: f32, y: f32) -> Self {
        Self { x, y }
    }

    pub fn is_finite(self) -> bool {
        self.x.is_finite() && self.y.is_finite()
    }
}

/// Visible page bounds in default user space and clockwise rotation in degrees.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct PageGeometry {
    pub crop_box: Rect,
    pub rotation: u32,
}

/// Axis-aligned rectangle in PDF default user space (`[x1, y1, x2, y2]`).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Rect {
    pub x1: f32,
    pub y1: f32,
    pub x2: f32,
    pub y2: f32,
}

impl Rect {
    pub const fn new(x1: f32, y1: f32, x2: f32, y2: f32) -> Self {
        Self { x1, y1, x2, y2 }
    }

    pub fn is_finite(self) -> bool {
        self.x1.is_finite() && self.y1.is_finite() && self.x2.is_finite() && self.y2.is_finite()
    }

    /// Return a normalized rectangle where `x1 <= x2` and `y1 <= y2`.
    pub fn normalized(self) -> Self {
        Self {
            x1: self.x1.min(self.x2),
            y1: self.y1.min(self.y2),
            x2: self.x1.max(self.x2),
            y2: self.y1.max(self.y2),
        }
    }

    pub fn width(self) -> f32 {
        (self.x2 - self.x1).abs()
    }

    pub fn height(self) -> f32 {
        (self.y2 - self.y1).abs()
    }

    /// Expand each side outward by `margin`.
    pub fn expanded(self, margin: f32) -> Self {
        let r = self.normalized();
        Self {
            x1: r.x1 - margin,
            y1: r.y1 - margin,
            x2: r.x2 + margin,
            y2: r.y2 + margin,
        }
    }

    /// Compute the union of two rectangles.
    pub fn union(self, other: Self) -> Self {
        let a = self.normalized();
        let b = other.normalized();
        Self {
            x1: a.x1.min(b.x1),
            y1: a.y1.min(b.y1),
            x2: a.x2.max(b.x2),
            y2: a.y2.max(b.y2),
        }
    }

    /// Compute the bounding rectangle of a non-empty slice of points.
    pub fn from_points(points: &[Point]) -> Option<Self> {
        let mut iter = points.iter();
        let first = *iter.next()?;
        let mut min_x = first.x;
        let mut min_y = first.y;
        let mut max_x = first.x;
        let mut max_y = first.y;
        for pt in iter {
            min_x = min_x.min(pt.x);
            min_y = min_y.min(pt.y);
            max_x = max_x.max(pt.x);
            max_y = max_y.max(pt.y);
        }
        Some(Self::new(min_x, min_y, max_x, max_y))
    }
}

/// Quadrilateral defined by 4 points for text-markup annotations (`/QuadPoints`).
///
/// [`QuadPoints::from_rect`] uses the Acrobat / PDFium / Chrome / Apple Preview / pdf.js
/// convention: `[top_left, top_right, bottom_left, bottom_right]`.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct QuadPoints {
    pub points: [Point; 4],
}

impl QuadPoints {
    pub const fn new(points: [Point; 4]) -> Self {
        Self { points }
    }

    /// Build a quadrilateral from an axis-aligned rectangle in the de-facto standard
    /// order `[top_left, top_right, bottom_left, bottom_right]`.
    pub fn from_rect(rect: Rect) -> Self {
        let r = rect.normalized();
        Self {
            points: [
                Point::new(r.x1, r.y2),
                Point::new(r.x2, r.y2),
                Point::new(r.x1, r.y1),
                Point::new(r.x2, r.y1),
            ],
        }
    }

    pub fn is_finite(self) -> bool {
        self.points.iter().all(|p| p.is_finite())
    }

    pub fn to_array(self) -> [f32; 8] {
        [
            self.points[0].x,
            self.points[0].y,
            self.points[1].x,
            self.points[1].y,
            self.points[2].x,
            self.points[2].y,
            self.points[3].x,
            self.points[3].y,
        ]
    }

    pub fn from_slice(values: &[f32]) -> Option<Self> {
        if values.len() != 8 {
            return None;
        }
        Some(Self {
            points: [
                Point::new(values[0], values[1]),
                Point::new(values[2], values[3]),
                Point::new(values[4], values[5]),
                Point::new(values[6], values[7]),
            ],
        })
    }

    /// Normalize either Z-order (`[TL, TR, BL, BR]`) or ISO 32000-1 CCW order
    /// (`[BL, BR, TR, TL]`) into canonical Z-order (`[TL, TR, BL, BR]`).
    pub fn normalized_z_order(self) -> Self {
        let [p0, p1, p2, p3] = self.points;
        let v01_x = f64::from(p1.x) - f64::from(p0.x);
        let v01_y = f64::from(p1.y) - f64::from(p0.y);
        let v23_x = f64::from(p3.x) - f64::from(p2.x);
        let v23_y = f64::from(p3.y) - f64::from(p2.y);
        let dot = v01_x * v23_x + v01_y * v23_y;
        if dot < 0.0 {
            Self::new([p3, p2, p0, p1])
        } else {
            self
        }
    }

    pub fn bounding_rect(self) -> Rect {
        let mut min_x = self.points[0].x;
        let mut min_y = self.points[0].y;
        let mut max_x = self.points[0].x;
        let mut max_y = self.points[0].y;
        for pt in &self.points[1..] {
            min_x = min_x.min(pt.x);
            min_y = min_y.min(pt.y);
            max_x = max_x.max(pt.x);
            max_y = max_y.max(pt.y);
        }
        Rect::new(min_x, min_y, max_x, max_y)
    }
}

/// RGB color in normalized `[0.0, 1.0]` channel range.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct RgbColor {
    pub r: f32,
    pub g: f32,
    pub b: f32,
}

impl RgbColor {
    pub const BLACK: Self = Self::new(0.0, 0.0, 0.0);
    pub const WHITE: Self = Self::new(1.0, 1.0, 1.0);
    pub const RED: Self = Self::new(0.9, 0.15, 0.15);
    pub const GREEN: Self = Self::new(0.15, 0.7, 0.25);
    pub const BLUE: Self = Self::new(0.15, 0.4, 0.9);
    pub const YELLOW: Self = Self::new(1.0, 0.92, 0.23);

    pub const fn new(r: f32, g: f32, b: f32) -> Self {
        Self { r, g, b }
    }

    pub fn is_valid(self) -> bool {
        self.r.is_finite()
            && self.g.is_finite()
            && self.b.is_finite()
            && (0.0..=1.0).contains(&self.r)
            && (0.0..=1.0).contains(&self.g)
            && (0.0..=1.0).contains(&self.b)
    }

    /// Format as uppercase CSS hex `#RRGGBB` (used in `/DS`).
    pub fn to_hex(self) -> String {
        let to_u8 = |v: f32| (v.clamp(0.0, 1.0) * 255.0).round() as u8;
        format!(
            "#{:02X}{:02X}{:02X}",
            to_u8(self.r),
            to_u8(self.g),
            to_u8(self.b)
        )
    }
}

/// Sticky-note (`/Subtype /Text`) icon name (`/Name`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum TextIcon {
    Note,
    Comment,
    Key,
    Help,
    NewParagraph,
    Paragraph,
    Insert,
    Other(String),
}

impl TextIcon {
    pub fn as_pdf_name(&self) -> &str {
        match self {
            Self::Note => "Note",
            Self::Comment => "Comment",
            Self::Key => "Key",
            Self::Help => "Help",
            Self::NewParagraph => "NewParagraph",
            Self::Paragraph => "Paragraph",
            Self::Insert => "Insert",
            Self::Other(name) => name.as_str(),
        }
    }

    pub fn from_pdf_name(name: &str) -> Self {
        match name {
            "Note" => Self::Note,
            "Comment" => Self::Comment,
            "Key" => Self::Key,
            "Help" => Self::Help,
            "NewParagraph" => Self::NewParagraph,
            "Paragraph" => Self::Paragraph,
            "Insert" => Self::Insert,
            other => Self::Other(other.to_owned()),
        }
    }
}

/// Line ending style (`/LE`) for `/Subtype /Line` annotations (ISO 32000-1 Table 176).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum LineEnding {
    None,
    OpenArrow,
    ClosedArrow,
    Square,
    Circle,
    Diamond,
    Butt,
    ROpenArrow,
    RClosedArrow,
    Slash,
    Other(String),
}

impl LineEnding {
    pub fn as_pdf_name(&self) -> &str {
        match self {
            Self::None => "None",
            Self::OpenArrow => "OpenArrow",
            Self::ClosedArrow => "ClosedArrow",
            Self::Square => "Square",
            Self::Circle => "Circle",
            Self::Diamond => "Diamond",
            Self::Butt => "Butt",
            Self::ROpenArrow => "ROpenArrow",
            Self::RClosedArrow => "RClosedArrow",
            Self::Slash => "Slash",
            Self::Other(name) => name.as_str(),
        }
    }

    pub fn from_pdf_name(name: &str) -> Self {
        match name {
            "None" => Self::None,
            "OpenArrow" => Self::OpenArrow,
            "ClosedArrow" => Self::ClosedArrow,
            "Square" => Self::Square,
            "Circle" => Self::Circle,
            "Diamond" => Self::Diamond,
            "Butt" => Self::Butt,
            "ROpenArrow" => Self::ROpenArrow,
            "RClosedArrow" => Self::RClosedArrow,
            "Slash" => Self::Slash,
            other => Self::Other(other.to_owned()),
        }
    }
}

/// Built-in Japanese stamp labels.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum StampPreset {
    Confirmed,
    Approved,
    Done,
    Important,
    Draft,
}

impl StampPreset {
    pub const ALL: [Self; 5] = [
        Self::Confirmed,
        Self::Approved,
        Self::Done,
        Self::Important,
        Self::Draft,
    ];

    pub const fn label(self) -> &'static str {
        match self {
            Self::Confirmed => "確認済",
            Self::Approved => "承認",
            Self::Done => "済",
            Self::Important => "重要",
            Self::Draft => "下書き",
        }
    }

    /// The existing /Contents field carries the English caption for app-created stamps.
    /// Other contents are annotation notes and do not change the stamp appearance.
    pub(crate) fn appearance_label(self, contents: Option<&str>) -> &'static str {
        let english = match self {
            Self::Confirmed => "Confirmed",
            Self::Approved => "Approved",
            Self::Done => "Done",
            Self::Important => "Important",
            Self::Draft => "Draft",
        };
        if contents == Some(english) {
            english
        } else {
            self.label()
        }
    }

    /// Only presets with a matching standard PDF stamp name emit /Name.
    pub const fn pdf_name(self) -> Option<&'static str> {
        match self {
            Self::Approved => Some("Approved"),
            Self::Draft => Some("Draft"),
            _ => None,
        }
    }
}

/// Subtype-specific annotation properties.
#[derive(Debug, Clone, PartialEq)]
pub enum AnnotationKind {
    Highlight {
        quad_points: Vec<QuadPoints>,
    },
    Underline {
        quad_points: Vec<QuadPoints>,
        border_width: f32,
    },
    StrikeOut {
        quad_points: Vec<QuadPoints>,
        border_width: f32,
    },
    Ink {
        strokes: Vec<Vec<Point>>,
        border_width: f32,
    },
    Text {
        icon: TextIcon,
        open: bool,
    },
    FreeText {
        text: String,
        font_size: f32,
        text_color: RgbColor,
        border_color: Option<RgbColor>,
        border_width: f32,
    },
    Square {
        border_width: f32,
        interior_color: Option<RgbColor>,
    },
    Circle {
        border_width: f32,
        interior_color: Option<RgbColor>,
    },
    Line {
        start: Point,
        end: Point,
        line_endings: (LineEnding, LineEnding),
        border_width: f32,
        interior_color: Option<RgbColor>,
    },
    /// Built-in stamp drawn as framed text in its appearance stream.
    Stamp {
        preset: StampPreset,
    },
    /// Existing annotation with an unsupported `/Subtype` (preserved on read).
    Unsupported {
        subtype: String,
    },
}

impl AnnotationKind {
    pub fn subtype_name(&self) -> &str {
        match self {
            Self::Highlight { .. } => "Highlight",
            Self::Underline { .. } => "Underline",
            Self::StrikeOut { .. } => "StrikeOut",
            Self::Ink { .. } => "Ink",
            Self::Text { .. } => "Text",
            Self::FreeText { .. } => "FreeText",
            Self::Square { .. } => "Square",
            Self::Circle { .. } => "Circle",
            Self::Line { .. } => "Line",
            Self::Stamp { .. } => "Stamp",
            Self::Unsupported { subtype } => subtype.as_str(),
        }
    }
}

/// Complete representation of a PDF annotation.
#[derive(Debug, Clone, PartialEq)]
pub struct Annotation {
    /// Unique identifier (`/NM`). When calling `add`, leaving this empty generates a unique ID.
    pub id: String,
    /// Zero-based page index.
    pub page: usize,
    /// Annotation bounding box (`/Rect`) in PDF user space.
    pub rect: Rect,
    /// Primary RGB color (`/C`). For `FreeText`, this is the box background fill color.
    pub color: Option<RgbColor>,
    /// Opacity (`/CA` and ExtGState `/ca`/`/CA`), in `0.0..=1.0`.
    pub opacity: f32,
    /// Creator / author name (`/T`).
    pub author: Option<String>,
    /// Last modification date string (`/M`), e.g. `D:20261209120000Z`.
    pub modified: Option<String>,
    /// Comment or text contents (`/Contents`).
    pub contents: Option<String>,
    /// Subtype and subtype-specific attributes.
    pub kind: AnnotationKind,
}

const MAX_PRACTICAL_COORD: f32 = 1_000_000.0;

impl Annotation {
    /// Validate common and subtype-specific fields before writing to PDF.
    pub fn validate(&self) -> Result<(), AnnotationError> {
        validate_rect(self.rect)?;
        if let Some(color) = self.color {
            if !color.is_valid() {
                return Err(AnnotationError::InvalidProperty(
                    "color channels must be finite and within 0.0..=1.0".to_owned(),
                ));
            }
        }
        if !self.opacity.is_finite() || !(0.0..=1.0).contains(&self.opacity) {
            return Err(AnnotationError::InvalidProperty(
                "opacity must be finite and within 0.0..=1.0".to_owned(),
            ));
        }

        match &self.kind {
            AnnotationKind::Highlight { quad_points } => {
                validate_quad_points(quad_points)?;
            }
            AnnotationKind::Underline {
                quad_points,
                border_width,
            }
            | AnnotationKind::StrikeOut {
                quad_points,
                border_width,
            } => {
                validate_quad_points(quad_points)?;
                validate_border_width(*border_width)?;
            }
            AnnotationKind::Ink {
                strokes,
                border_width,
            } => {
                if strokes.is_empty() || strokes.iter().any(Vec::is_empty) {
                    return Err(AnnotationError::InvalidGeometry(
                        "Ink annotation requires at least one non-empty stroke".to_owned(),
                    ));
                }
                for pt in strokes.iter().flat_map(|stroke| stroke.iter()) {
                    validate_point(*pt, "Ink stroke")?;
                }
                validate_border_width(*border_width)?;
            }
            AnnotationKind::Text { .. } | AnnotationKind::Stamp { .. } => {}
            AnnotationKind::FreeText {
                font_size,
                text_color,
                border_color,
                border_width,
                ..
            } => {
                if !font_size.is_finite() || *font_size <= 0.0 || *font_size > MAX_PRACTICAL_COORD {
                    return Err(AnnotationError::InvalidProperty(
                        "FreeText font_size must be finite, positive, and within range".to_owned(),
                    ));
                }
                if !text_color.is_valid() {
                    return Err(AnnotationError::InvalidProperty(
                        "FreeText text_color channels must be finite and within 0.0..=1.0"
                            .to_owned(),
                    ));
                }
                if let Some(bc) = border_color {
                    if !bc.is_valid() {
                        return Err(AnnotationError::InvalidProperty(
                            "FreeText border_color channels must be finite and within 0.0..=1.0"
                                .to_owned(),
                        ));
                    }
                }
                validate_border_width(*border_width)?;
            }
            AnnotationKind::Square {
                border_width,
                interior_color,
            }
            | AnnotationKind::Circle {
                border_width,
                interior_color,
            } => {
                validate_border_width(*border_width)?;
                if let Some(ic) = interior_color {
                    if !ic.is_valid() {
                        return Err(AnnotationError::InvalidProperty(
                            "interior_color channels must be finite and within 0.0..=1.0"
                                .to_owned(),
                        ));
                    }
                }
            }
            AnnotationKind::Line {
                start,
                end,
                border_width,
                interior_color,
                ..
            } => {
                validate_point(*start, "Line endpoint")?;
                validate_point(*end, "Line endpoint")?;
                validate_border_width(*border_width)?;
                if let Some(ic) = interior_color {
                    if !ic.is_valid() {
                        return Err(AnnotationError::InvalidProperty(
                            "interior_color channels must be finite and within 0.0..=1.0"
                                .to_owned(),
                        ));
                    }
                }
            }
            AnnotationKind::Unsupported { subtype } => {
                return Err(AnnotationError::UnsupportedKind(subtype.clone()));
            }
        }
        Ok(())
    }

    /// Compute a bounding rectangle enclosing a line segment and its arrowheads.
    pub fn suggested_line_rect(
        start: Point,
        end: Point,
        border_width: f32,
        endings: &(LineEnding, LineEnding),
    ) -> Rect {
        let has_head =
            !matches!(endings.0, LineEnding::None) || !matches!(endings.1, LineEnding::None);
        let head_margin = if has_head {
            (border_width * 4.5).max(8.0)
        } else {
            border_width.max(1.0)
        };
        Rect::new(
            start.x.min(end.x) - head_margin,
            start.y.min(end.y) - head_margin,
            start.x.max(end.x) + head_margin,
            start.y.max(end.y) + head_margin,
        )
    }

    /// Compute a bounding rectangle enclosing all ink strokes with stroke-width padding.
    pub fn suggested_ink_rect(strokes: &[Vec<Point>], border_width: f32) -> Option<Rect> {
        let mut rect: Option<Rect> = None;
        for stroke in strokes {
            if let Some(r) = Rect::from_points(stroke) {
                rect = Some(match rect {
                    Some(acc) => acc.union(r),
                    None => r,
                });
            }
        }
        let margin = (border_width * 0.5).max(1.0);
        rect.map(|r| r.expanded(margin))
    }
}

fn validate_point(pt: Point, context: &str) -> Result<(), AnnotationError> {
    if !pt.is_finite() || pt.x.abs() > MAX_PRACTICAL_COORD || pt.y.abs() > MAX_PRACTICAL_COORD {
        return Err(AnnotationError::InvalidGeometry(format!(
            "{context} coordinates must be finite and within practical range"
        )));
    }
    Ok(())
}

fn validate_rect(rect: Rect) -> Result<(), AnnotationError> {
    if !rect.is_finite()
        || rect.x1.abs() > MAX_PRACTICAL_COORD
        || rect.y1.abs() > MAX_PRACTICAL_COORD
        || rect.x2.abs() > MAX_PRACTICAL_COORD
        || rect.y2.abs() > MAX_PRACTICAL_COORD
    {
        return Err(AnnotationError::InvalidGeometry(
            "rect coordinates must be finite and within practical range".to_owned(),
        ));
    }
    let normalized = rect.normalized();
    let w = normalized.width();
    let h = normalized.height();
    if !w.is_finite() || !h.is_finite() || w <= 0.0 || h <= 0.0 {
        return Err(AnnotationError::InvalidGeometry(
            "rect must not be degenerate (zero width or height)".to_owned(),
        ));
    }
    Ok(())
}

fn validate_quad_points(quad_points: &[QuadPoints]) -> Result<(), AnnotationError> {
    if quad_points.is_empty() {
        return Err(AnnotationError::InvalidGeometry(
            "text markup annotation requires at least one QuadPoints entry".to_owned(),
        ));
    }
    for quad in quad_points {
        for &pt in &quad.points {
            validate_point(pt, "QuadPoints")?;
        }
    }
    Ok(())
}

fn validate_border_width(width: f32) -> Result<(), AnnotationError> {
    if !width.is_finite() || !(0.0..=MAX_PRACTICAL_COORD).contains(&width) {
        return Err(AnnotationError::InvalidProperty(
            "border_width must be finite, non-negative, and within practical range".to_owned(),
        ));
    }
    Ok(())
}
