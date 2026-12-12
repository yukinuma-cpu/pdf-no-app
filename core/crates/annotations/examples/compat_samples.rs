use std::{env, error::Error, fs, path::PathBuf, sync::Arc};

use annotations::{
    Annotation, AnnotationDocument, AnnotationKind, LineEnding, Point, QuadPoints, Rect, RgbColor,
    StampPreset, TextIcon,
};
use lopdf::{dictionary, Dictionary, Document, Object, Stream};

const FONT: &[u8] = include_bytes!(concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/../../../app/rust/assets/fonts/NotoSansJP-Regular.otf"
));
const FREE_TEXT: &str = "日本語 ABC123 𠮷";

fn free_text(text: &str, font_size: f32) -> AnnotationKind {
    AnnotationKind::FreeText {
        text: text.to_owned(),
        font_size,
        text_color: RgbColor::BLACK,
        border_color: None,
        border_width: 0.0,
    }
}

fn base_page(x: i32, y: i32, rotation: i32) -> Result<AnnotationDocument, Box<dyn Error>> {
    let mut pdf = Document::with_version("1.7");
    let pages = pdf.new_object_id();
    let crop = vec![x.into(), y.into(), (x + 320).into(), (y + 240).into()];
    let page = pdf.add_object(dictionary! {
        "Type" => "Page",
        "Parent" => pages,
        "MediaBox" => vec![0.into(), 0.into(), (x + 320).into(), (y + 240).into()],
        "CropBox" => crop,
        "Rotate" => rotation,
    });
    pdf.objects.insert(
        pages,
        dictionary! { "Type" => "Pages", "Kids" => vec![Object::Reference(page)], "Count" => 1 }
            .into(),
    );
    let catalog = pdf.add_object(dictionary! { "Type" => "Catalog", "Pages" => pages });
    pdf.trailer.set("Root", catalog);

    // Reuse the core's font embedding for the Japanese page text. Promote a
    // temporary FreeText appearance to a page XObject and remove its annotation.
    let mut doc = AnnotationDocument::from_document(pdf);
    doc.set_text_font(Arc::from(FONT));
    doc.add(&Annotation {
        id: "page-text".to_owned(),
        page: 0,
        rect: Rect::new(
            x as f32 + 40.0,
            y as f32 + 90.0,
            x as f32 + 140.0,
            y as f32 + 122.0,
        ),
        color: None,
        opacity: 1.0,
        author: None,
        modified: None,
        contents: None,
        kind: free_text("日本語の本文", 14.0),
    })?;
    let pdf = doc.document_mut();
    let annots = pdf.get_dictionary(page)?.get(b"Annots")?.as_array()?;
    let appearance = pdf
        .get_dictionary(annots[0].as_reference()?)?
        .get(b"AP")?
        .as_dict()?
        .get(b"N")?
        .as_reference()?;
    let contents = pdf.add_object(Stream::new(
        Dictionary::new(),
        format!("q 1 0 0 1 {} {} cm /Body Do Q\n", x + 40, y + 90).into_bytes(),
    ));
    let page = pdf.get_dictionary_mut(page)?;
    page.set("Contents", contents);
    page.set(
        "Resources",
        dictionary! { "XObject" => dictionary! { "Body" => appearance } },
    );
    page.remove(b"Annots");
    Ok(doc)
}

fn main() -> Result<(), Box<dyn Error>> {
    let output = PathBuf::from(
        env::args_os()
            .nth(1)
            .ok_or("usage: compat_samples OUTPUT_DIR")?,
    );
    fs::create_dir_all(&output)?;
    let mut samples = Vec::new();

    for (geometry, x, y, rotation) in [
        ("normal", 0, 0, 0),
        ("crop", 100, 200, 0),
        ("rotate", 100, 200, 90),
    ] {
        let mut base = base_page(x, y, rotation)?;
        let blank = format!("{geometry}-baseline.pdf");
        let baseline = base.save_to_bytes()?;
        fs::write(output.join(&blank), &baseline)?;
        let point = |dx, dy| Point::new(x as f32 + dx, y as f32 + dy);
        let rect = |left, bottom, right, top| {
            let a = point(left, bottom);
            let b = point(right, top);
            Rect::new(a.x, a.y, b.x, b.y)
        };
        let markup = rect(40.0, 100.0, 128.0, 121.0);
        let quad = || vec![QuadPoints::from_rect(markup)];
        let line_box = rect(40.0, 90.0, 140.0, 130.0);
        let start = point(52.0, 99.0);
        let end = point(128.0, 120.0);
        let endings = (LineEnding::OpenArrow, LineEnding::ClosedArrow);
        let line_rect = Annotation::suggested_line_rect(start, end, 3.0, &endings);
        let mut cases = vec![
            (
                AnnotationKind::Highlight {
                    quad_points: quad(),
                },
                markup,
            ),
            (
                AnnotationKind::Underline {
                    quad_points: quad(),
                    border_width: 2.0,
                },
                markup,
            ),
            (
                AnnotationKind::StrikeOut {
                    quad_points: quad(),
                    border_width: 2.0,
                },
                markup,
            ),
            (
                AnnotationKind::Ink {
                    strokes: vec![vec![
                        point(46.0, 96.0),
                        point(88.0, 124.0),
                        point(134.0, 97.0),
                    ]],
                    border_width: 3.0,
                },
                line_box,
            ),
            (
                AnnotationKind::Text {
                    icon: TextIcon::Note,
                    open: false,
                },
                rect(160.0, 90.0, 184.0, 114.0),
            ),
            (free_text(FREE_TEXT, 18.0), rect(150.0, 90.0, 300.0, 125.0)),
            (
                AnnotationKind::Square {
                    border_width: 3.0,
                    interior_color: Some(RgbColor::BLUE),
                },
                line_box,
            ),
            (
                AnnotationKind::Circle {
                    border_width: 3.0,
                    interior_color: None,
                },
                line_box,
            ),
            (
                AnnotationKind::Line {
                    start,
                    end,
                    line_endings: endings,
                    border_width: 3.0,
                    interior_color: Some(RgbColor::RED),
                },
                line_rect,
            ),
        ];
        cases.extend(StampPreset::ALL.into_iter().map(|preset| {
            (
                AnnotationKind::Stamp { preset },
                rect(150.0, 90.0, 290.0, 135.0),
            )
        }));
        for (kind, rect) in cases {
            let subtype = kind.subtype_name().to_owned();
            let (name, appearance_text) = match &kind {
                AnnotationKind::FreeText { .. } => {
                    (format!("{geometry}-{subtype}"), Some(FREE_TEXT))
                }
                AnnotationKind::Stamp { preset } => (
                    format!("{geometry}-{subtype}-{preset:?}"),
                    Some(preset.label()),
                ),
                _ => (format!("{geometry}-{subtype}"), None),
            };
            let free = subtype == "FreeText";
            let contents = if free {
                FREE_TEXT
            } else {
                "日本語の注釈"
            };
            let annotation = Annotation {
                id: name.clone(),
                page: 0,
                rect,
                color: (!free).then_some(if subtype == "Stamp" {
                    RgbColor::RED
                } else {
                    RgbColor::YELLOW
                }),
                opacity: if matches!(subtype.as_str(), "Square" | "Circle" | "Line" | "Stamp") {
                    0.7
                } else {
                    1.0
                },
                author: None,
                modified: None,
                contents: Some(contents.to_owned()),
                kind,
            };
            let mut doc = AnnotationDocument::from_bytes(&baseline)?;
            doc.set_text_font(Arc::from(FONT));
            doc.add(&annotation)?;
            fs::write(output.join(format!("{name}.pdf")), doc.save_to_bytes()?)?;

            // The manifest uses fixed fixture strings with no JSON control characters.
            let display =
                appearance_text.map_or_else(|| "null".to_owned(), |text| format!("\"{text}\""));
            samples.push(format!(
                r#"  {{"sample":"{name}","pdf":"{name}.pdf","baseline":"{blank}","page":1,"crop_box":[{x},{y},{right},{top}],"rotation":{rotation},"rect":[{},{},{},{}],"subtype":"{subtype}","contents":"{contents}","appearance_text":{display}}}"#,
                rect.x1, rect.y1, rect.x2, rect.y2, right = x + 320, top = y + 240,
            ));
        }
    }
    fs::write(
        output.join("manifest.json"),
        format!("[\n{}\n]\n", samples.join(",\n")),
    )?;
    Ok(())
}
