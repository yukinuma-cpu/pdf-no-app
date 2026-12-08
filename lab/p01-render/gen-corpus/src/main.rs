use lopdf::{
    Document, EncryptionState, EncryptionVersion, Object, Permissions, Stream, dictionary,
};
use std::{
    error::Error,
    fs,
    path::{Path, PathBuf},
};

fn document(size: i64, count: i64, content: impl Fn(i64) -> String) -> Document {
    let mut doc = Document::with_version("1.5");
    let pages = doc.new_object_id();
    let font = doc.add_object(dictionary! {
        "Type" => "Font", "Subtype" => "Type1", "BaseFont" => "Helvetica"
    });
    let graphics = dictionary! {
        "Type" => "ExtGState", "ca" => 0.55_f32, "BM" => "Multiply"
    };
    let resources = doc.add_object(dictionary! {
        "Font" => dictionary! { "F1" => font },
        "ExtGState" => dictionary! { "Blend" => graphics }
    });
    let kids: Vec<_> = (1..=count)
        .map(|number| {
            let stream = doc.add_object(Stream::new(dictionary! {}, content(number).into_bytes()));
            Object::Reference(doc.add_object(dictionary! {
                "Type" => "Page", "Parent" => pages, "Contents" => stream
            }))
        })
        .collect();
    doc.objects.insert(
        pages,
        dictionary! {
            "Type" => "Pages", "Count" => count, "Kids" => kids, "Resources" => resources,
            "MediaBox" => vec![0.into(), 0.into(), size.into(), size.into()]
        }
        .into(),
    );
    let root = doc.add_object(dictionary! { "Type" => "Catalog", "Pages" => pages });
    doc.trailer.set("Root", root);
    doc
}

fn latin(page: i64) -> String {
    format!(
        "BT /F1 24 Tf 30 310 Td (Synthetic Latin page {page}) Tj 0 -32 Td (ABCDEFGHIJKLMNOPQRSTUVWXYZ) Tj 0 -32 Td (0123456789) Tj ET"
    )
}

fn japanese(out: &Path, font_path: &Path) -> Result<(), Box<dyn Error>> {
    use krilla::{
        geom::Point,
        page::PageSettings,
        text::{Font, TextDirection},
    };

    let font = Font::new(fs::read(font_path)?.into(), 0).ok_or("invalid Japanese font")?;
    let mut pdf = krilla::Document::new();
    let mut page =
        pdf.start_page_with(PageSettings::from_wh(420.0, 420.0).ok_or("invalid page size")?);
    let mut surface = page.surface();
    surface.draw_text(
        Point::from_xy(35.0, 90.0),
        font,
        23.0,
        "日本語の描画テスト　漢字・かな・カナ",
        false,
        TextDirection::Auto,
    );
    surface.finish();
    page.finish();
    fs::write(
        out.join("japanese.pdf"),
        pdf.finish().map_err(|error| format!("{error:?}"))?,
    )?;
    Ok(())
}

fn main() -> Result<(), Box<dyn Error>> {
    let mut args = std::env::args_os().skip(1);
    let out = args
        .next()
        .map(PathBuf::from)
        .ok_or("usage: gencorpus OUTPUT_DIR [JAPANESE_FONT]")?;
    let font = args.next().map(PathBuf::from);
    if args.next().is_some() {
        return Err("usage: gencorpus OUTPUT_DIR [JAPANESE_FONT]".into());
    }
    fs::create_dir_all(&out)?;
    document(420, 1, latin).save(out.join("latin.pdf"))?;
    document(420, 1, |_| {
        "q 1 0.2 0 rg 50 50 220 220 re f /Blend gs 0 0.3 1 rg 130 130 220 220 re f 0 0 0 RG 6 w 30 350 m 350 30 l S Q".into()
    }).save(out.join("blend.pdf"))?;
    document(2000, 1, |_| {
        "0.1 0.45 0.7 rg 0 0 2000 2000 re f 1 1 1 rg 100 100 1800 1800 re f 0 0 0 RG 12 w 100 100 m 1900 1900 l S".into()
    }).save(out.join("large-2000pt.pdf"))?;
    document(420, 200, latin).save(out.join("pages-200.pdf"))?;
    let data = fs::read(out.join("latin.pdf"))?;
    fs::write(out.join("truncated.pdf"), &data[..data.len() / 8])?;

    let mut encrypted = document(420, 1, latin);
    let id = Object::string_literal("P01 synthetic ID");
    encrypted.trailer.set("ID", vec![id.clone(), id]);
    let encryption = EncryptionState::try_from(EncryptionVersion::V2 {
        document: &encrypted,
        owner_password: "p01-owner",
        user_password: "p01-test",
        key_length: 128,
        permissions: Permissions::all(),
    })?;
    encrypted.encrypt(&encryption)?;
    encrypted.save(out.join("encrypted.pdf"))?;
    if let Some(font) = font {
        japanese(&out, &font)?;
    } else {
        eprintln!("Japanese fixture skipped (no font path supplied)");
    }
    Ok(())
}
