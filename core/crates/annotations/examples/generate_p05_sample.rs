//! Generate a P05 cross-viewer compatibility sample PDF containing all supported
//! annotation types with `/AP /N` appearance streams.
//!
//! Usage:
//!   cargo run --manifest-path core/Cargo.toml -p annotations --example generate_p05_sample -- [output.pdf]
//!
//! If no path is given, writes to `core/crates/annotations/tests/fixtures/p05_annotations_sample.pdf`.

use std::env;
use std::error::Error;
use std::fs;
use std::path::PathBuf;

use annotations::{
    Annotation, AnnotationDocument, AnnotationKind, LineEnding, Point, QuadPoints, Rect, RgbColor,
    TextIcon,
};
use lopdf::{dictionary, Dictionary, Document, Object, Stream};

fn build_base_pdf() -> Document {
    let mut doc = Document::with_version("1.7");
    let pages_id = doc.new_object_id();
    let font_id = doc.add_object(dictionary! {
        "Type" => "Font",
        "Subtype" => "Type1",
        "BaseFont" => "Helvetica",
        "Encoding" => "WinAnsiEncoding",
    });
    let resources_id = doc.add_object(dictionary! {
        "Font" => dictionary! { "F1" => font_id },
    });

    let content_ops = concat!(
        "BT /F1 18 Tf 50 780 Td (P05 Annotation Compatibility Sample) Tj ET\n",
        "BT /F1 12 Tf 50 740 Td (1. Highlight: Sample text under Multiply yellow highlight.) Tj ET\n",
        "BT /F1 12 Tf 50 705 Td (2. Underline: Sample text with green underline markup.) Tj ET\n",
        "BT /F1 12 Tf 50 670 Td (3. StrikeOut: Sample text with red strikeout markup.) Tj ET\n",
        "BT /F1 12 Tf 50 620 Td (4. Ink: Multi-stroke freehand drawing below) Tj ET\n",
        "BT /F1 12 Tf 50 510 Td (5. Text sticky note & 6. FreeText with Japanese CID font) Tj ET\n",
        "BT /F1 12 Tf 50 340 Td (7. Square, 8. Circle, 9. Line with arrowheads) Tj ET\n",
    );
    let content_id = doc.add_object(Stream::new(
        Dictionary::new(),
        content_ops.as_bytes().to_vec(),
    ));

    let page_id = doc.add_object(dictionary! {
        "Type" => "Page",
        "Parent" => pages_id,
        "MediaBox" => vec![0.into(), 0.into(), 595.into(), 842.into()],
        "Resources" => resources_id,
        "Contents" => content_id,
    });

    doc.objects.insert(
        pages_id,
        Object::Dictionary(dictionary! {
            "Type" => "Pages",
            "Kids" => vec![Object::Reference(page_id)],
            "Count" => 1,
        }),
    );
    let catalog_id = doc.add_object(dictionary! {
        "Type" => "Catalog",
        "Pages" => pages_id,
    });
    doc.trailer.set("Root", catalog_id);
    doc
}

fn main() -> Result<(), Box<dyn Error>> {
    let out_path = match env::args_os().nth(1) {
        Some(arg) => PathBuf::from(arg),
        None => PathBuf::from(env!("CARGO_MANIFEST_DIR"))
            .join("tests")
            .join("fixtures")
            .join("p05_annotations_sample.pdf"),
    };
    if let Some(parent) = out_path.parent() {
        fs::create_dir_all(parent)?;
    }

    let mut bytes = Vec::new();
    let mut base = build_base_pdf();
    base.save_to(&mut bytes)?;

    let mut doc = AnnotationDocument::from_bytes(&bytes)?;
    let modified = Some("D:20261209120000Z".to_owned());
    let author = Some("テスト作成者".to_owned());

    // 1. Highlight (Multiply blend)
    let hl_rect = Rect::new(130.0, 736.0, 390.0, 754.0);
    doc.add(&Annotation {
        id: "p05-highlight".to_owned(),
        page: 0,
        rect: hl_rect,
        color: Some(RgbColor::YELLOW),
        opacity: 0.6,
        author: author.clone(),
        modified: modified.clone(),
        contents: Some("蛍光ペンテスト".to_owned()),
        kind: AnnotationKind::Highlight {
            quad_points: vec![QuadPoints::from_rect(hl_rect)],
        },
    })?;

    // 2. Underline
    let ul_rect = Rect::new(130.0, 701.0, 390.0, 718.0);
    doc.add(&Annotation {
        id: "p05-underline".to_owned(),
        page: 0,
        rect: ul_rect,
        color: Some(RgbColor::GREEN),
        opacity: 1.0,
        author: author.clone(),
        modified: modified.clone(),
        contents: Some("下線テスト".to_owned()),
        kind: AnnotationKind::Underline {
            quad_points: vec![QuadPoints::from_rect(ul_rect)],
            border_width: 2.0,
        },
    })?;

    // 3. StrikeOut
    let so_rect = Rect::new(130.0, 666.0, 390.0, 683.0);
    doc.add(&Annotation {
        id: "p05-strikeout".to_owned(),
        page: 0,
        rect: so_rect,
        color: Some(RgbColor::RED),
        opacity: 0.9,
        author: author.clone(),
        modified: modified.clone(),
        contents: Some("取り消し線テスト".to_owned()),
        kind: AnnotationKind::StrikeOut {
            quad_points: vec![QuadPoints::from_rect(so_rect)],
            border_width: 2.0,
        },
    })?;

    // 4. Ink (multi-stroke)
    let strokes = vec![
        vec![
            Point::new(60.0, 560.0),
            Point::new(110.0, 595.0),
            Point::new(160.0, 555.0),
            Point::new(210.0, 595.0),
        ],
        vec![
            Point::new(240.0, 585.0),
            Point::new(290.0, 555.0),
            Point::new(340.0, 585.0),
        ],
    ];
    let ink_rect = Annotation::suggested_ink_rect(&strokes, 3.0)
        .unwrap_or(Rect::new(50.0, 545.0, 350.0, 605.0));
    doc.add(&Annotation {
        id: "p05-ink".to_owned(),
        page: 0,
        rect: ink_rect,
        color: Some(RgbColor::BLUE),
        opacity: 0.85,
        author: author.clone(),
        modified: modified.clone(),
        contents: Some("手書きインク".to_owned()),
        kind: AnnotationKind::Ink {
            strokes,
            border_width: 3.0,
        },
    })?;

    // 5. Text (sticky note)
    doc.add(&Annotation {
        id: "p05-text-note".to_owned(),
        page: 0,
        rect: Rect::new(60.0, 455.0, 88.0, 483.0),
        color: Some(RgbColor::YELLOW),
        opacity: 1.0,
        author: author.clone(),
        modified: modified.clone(),
        contents: Some("付箋コメント：日本語の表示確認".to_owned()),
        kind: AnnotationKind::Text {
            icon: TextIcon::Note,
            open: false,
        },
    })?;

    // 6. FreeText (Japanese with Adobe-Japan1 CID font + ASCII)
    let jp_text = "日本語FreeText注釈\n漢字・ひらがな・カタカナ・123".to_owned();
    doc.add(&Annotation {
        id: "p05-freetext-jp".to_owned(),
        page: 0,
        rect: Rect::new(110.0, 405.0, 360.0, 490.0),
        color: Some(RgbColor::new(1.0, 0.98, 0.88)),
        opacity: 0.95,
        author: author.clone(),
        modified: modified.clone(),
        contents: Some(jp_text.clone()),
        kind: AnnotationKind::FreeText {
            text: jp_text,
            font_size: 13.0,
            text_color: RgbColor::new(0.1, 0.1, 0.35),
            border_color: Some(RgbColor::new(0.3, 0.3, 0.7)),
            border_width: 1.2,
        },
    })?;

    let ascii_text = "ASCII FreeText box\nLine 2".to_owned();
    doc.add(&Annotation {
        id: "p05-freetext-ascii".to_owned(),
        page: 0,
        rect: Rect::new(380.0, 420.0, 540.0, 490.0),
        color: Some(RgbColor::new(0.93, 0.97, 1.0)),
        opacity: 1.0,
        author: author.clone(),
        modified: modified.clone(),
        contents: Some(ascii_text.clone()),
        kind: AnnotationKind::FreeText {
            text: ascii_text,
            font_size: 12.0,
            text_color: RgbColor::BLACK,
            border_color: Some(RgbColor::BLUE),
            border_width: 1.0,
        },
    })?;

    // 7. Square
    doc.add(&Annotation {
        id: "p05-square".to_owned(),
        page: 0,
        rect: Rect::new(60.0, 220.0, 190.0, 310.0),
        color: Some(RgbColor::RED),
        opacity: 0.75,
        author: author.clone(),
        modified: modified.clone(),
        contents: Some("矩形".to_owned()),
        kind: AnnotationKind::Square {
            border_width: 2.5,
            interior_color: Some(RgbColor::new(1.0, 0.85, 0.85)),
        },
    })?;

    // 8. Circle
    doc.add(&Annotation {
        id: "p05-circle".to_owned(),
        page: 0,
        rect: Rect::new(220.0, 220.0, 350.0, 310.0),
        color: Some(RgbColor::BLUE),
        opacity: 0.75,
        author: author.clone(),
        modified: modified.clone(),
        contents: Some("楕円".to_owned()),
        kind: AnnotationKind::Circle {
            border_width: 2.5,
            interior_color: Some(RgbColor::new(0.85, 0.92, 1.0)),
        },
    })?;

    // 9. Line (with arrows /LE)
    let line_start = Point::new(380.0, 230.0);
    let line_end = Point::new(530.0, 305.0);
    let endings = (LineEnding::Circle, LineEnding::ClosedArrow);
    doc.add(&Annotation {
        id: "p05-line-arrow".to_owned(),
        page: 0,
        rect: Annotation::suggested_line_rect(line_start, line_end, 2.5, &endings),
        color: Some(RgbColor::new(0.1, 0.5, 0.2)),
        opacity: 1.0,
        author,
        modified,
        contents: Some("矢印線".to_owned()),
        kind: AnnotationKind::Line {
            start: line_start,
            end: line_end,
            line_endings: endings,
            border_width: 2.5,
            interior_color: Some(RgbColor::GREEN),
        },
    })?;

    doc.save(&out_path)?;
    println!("Generated P05 sample PDF: {}", out_path.display());
    Ok(())
}
