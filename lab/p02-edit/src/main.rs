use std::fs;
use std::io;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};
use std::time::{Duration, Instant};

use hayro::hayro_interpret::InterpreterSettings;
use hayro::{PixmapSettings, RenderCache, RenderSettings, render};
use hayro_syntax::Pdf;
use lopdf::{Document, Object, Stream, dictionary};
use p02_edit::{LopdfEditor, OxideEditor, PageEditor, Result, inherited, open_lopdf};

const MEDIA: [f32; 4] = [0., 0., 240., 180.];
const CROP: [f32; 4] = [5., 5., 230., 170.];
const NEW_CROP: [f32; 4] = [10., 10., 200., 150.];
const BLANK: [f32; 4] = [0., 0., 160., 100.];
const USER: &str = "p02-fixture-user";
const OWNER: &str = "p02-fixture-owner";

fn fixture(count: usize, nested: bool, prefix: &str) -> Result<Vec<u8>> {
    let mut doc = Document::with_version("1.7");
    let root = doc.new_object_id();
    let branch = if nested { doc.new_object_id() } else { root };
    let font = doc.add_object(dictionary! {
        "Type" => "Font", "Subtype" => "Type1", "BaseFont" => "Helvetica",
    });
    let image = doc.add_object(Stream::new(
        dictionary! {
            "Type" => "XObject", "Subtype" => "Image", "Width" => 1, "Height" => 1,
            "ColorSpace" => "DeviceRGB", "BitsPerComponent" => 8,
        },
        vec![210, 30, 20],
    ));
    let mut kids = Vec::new();
    for page in 0..count {
        let content = doc.add_object(Stream::new(
            dictionary! {},
            format!(
                "BT /F1 14 Tf 30 100 Td ({prefix}{page}) Tj ET\nq 30 0 0 30 30 30 cm /Im1 Do Q\n"
            )
            .into_bytes(),
        ));
        let mut page_dict =
            dictionary! { "Type" => "Page", "Parent" => branch, "Contents" => content };
        if !nested {
            page_dict.set("MediaBox", MEDIA.map(Object::from).to_vec());
            page_dict.set("CropBox", CROP.map(Object::from).to_vec());
            page_dict.set(
                "Resources",
                dictionary! {
                    "Font" => dictionary! {"F1" => font}, "XObject" => dictionary! {"Im1" => image},
                },
            );
        }
        kids.push(doc.add_object(page_dict));
    }
    let mut branch_dict = dictionary! {
        "Type" => "Pages", "Count" => i64::try_from(count)?,
        "Kids" => kids.iter().copied().map(Object::Reference).collect::<Vec<_>>(),
    };
    if nested {
        branch_dict.set("Parent", root);
        branch_dict.set("MediaBox", MEDIA.map(Object::from).to_vec());
        branch_dict.set("CropBox", CROP.map(Object::from).to_vec());
        branch_dict.set("Rotate", 90);
        let resources = doc.add_object(dictionary! {
            "Font" => dictionary! {"F1" => font}, "XObject" => dictionary! {"Im1" => image},
        });
        branch_dict.set("Resources", resources);
        doc.set_object(root, dictionary! {
            "Type" => "Pages", "Count" => i64::try_from(count)?, "Kids" => vec![Object::Reference(branch)],
        });
    }
    doc.set_object(branch, branch_dict);
    let outlines = doc.new_object_id();
    let first = kids.first().copied().ok_or("empty fixture")?;
    let item = doc.add_object(dictionary! {
        "Title" => Object::string_literal("Fixture start"), "Parent" => outlines,
        "Dest" => vec![Object::Reference(first), Object::Name(b"Fit".to_vec())],
    });
    doc.set_object(
        outlines,
        dictionary! {
            "Type" => "Outlines", "First" => item, "Last" => item, "Count" => 1,
        },
    );
    let catalog = doc
        .add_object(dictionary! { "Type" => "Catalog", "Pages" => root, "Outlines" => outlines });
    doc.trailer.set("Root", catalog);
    let mut bytes = Vec::new();
    doc.save_to(&mut bytes)?;
    Ok(bytes)
}

#[derive(Clone)]
struct Expected {
    text: Option<String>,
    media: [f32; 4],
    crop: [f32; 4],
    rotation: i64,
}

fn expected(count: usize, nested: bool, prefix: &str) -> Vec<Expected> {
    (0..count)
        .map(|page| Expected {
            text: Some(format!("{prefix}{page}")),
            media: MEDIA,
            crop: CROP,
            rotation: if nested { 90 } else { 0 },
        })
        .collect()
}

fn verify(bytes: &[u8], pages: &[Expected], password: Option<&str>) -> Result<()> {
    let parsed = open_lopdf(bytes, password);
    let pdf = Pdf::new_with_password(bytes.to_vec(), password.unwrap_or_default())
        .map_err(|error| format!("hayro-syntax: {error:?}"))?;
    let raster = render(
        pdf.pages().first().ok_or("hayro-syntax found no pages")?,
        &RenderCache::new(),
        &InterpreterSettings::default(),
        &RenderSettings::default(),
        &PixmapSettings::default(),
    );
    if raster.width() == 0 || raster.height() == 0 {
        return Err("hayro produced an empty raster".into());
    }
    let doc = parsed.map_err(|error| format!("lopdf: {error}"))?;
    let ids: Vec<_> = doc.page_iter().collect();
    if ids.len() != pages.len() || pdf.pages().len() != pages.len() {
        return Err(format!(
            "page count expected {}, lopdf {}, hayro {}",
            pages.len(),
            ids.len(),
            pdf.pages().len()
        )
        .into());
    }
    let has_image_pixels = raster
        .data_as_u8_slice()
        .chunks_exact(4)
        .any(|rgba| rgba[0] > 150 && rgba[1] < 70 && rgba[2] < 70 && rgba[3] == 255);
    if has_image_pixels != pages[0].text.is_some() {
        return Err("hayro first-page image pixels differ from expectation".into());
    }
    for (index, (&id, page)) in ids.iter().zip(pages).enumerate() {
        let rotation = inherited(&doc, id, b"Rotate")?
            .map(Object::as_i64)
            .transpose()?
            .unwrap_or_default()
            .rem_euclid(360);
        let media = inherited(&doc, id, b"MediaBox")?.ok_or("missing MediaBox")?;
        let crop = inherited(&doc, id, b"CropBox")?.unwrap_or(media);
        for (key, actual, expected) in [
            ("MediaBox", media, page.media),
            ("CropBox", crop, page.crop),
        ] {
            let values = actual
                .as_array()?
                .iter()
                .map(Object::as_float)
                .collect::<lopdf::Result<Vec<_>>>()?;
            if values != expected {
                return Err(format!(
                    "page {} {key}: expected {expected:?}, got {values:?}",
                    index + 1
                )
                .into());
            }
        }
        if rotation != page.rotation {
            return Err(format!(
                "page {} Rotate: expected {}, got {rotation}",
                index + 1,
                page.rotation
            )
            .into());
        }
        if let Some(label) = &page.text {
            let content =
                lopdf::content::Content::decode(&doc.get_page_content_with_limit(id, 64 * 1024)?)?;
            let text = content
                .operations
                .iter()
                .filter(|op| op.operator == "Tj")
                .filter_map(|op| op.operands.first())
                .map(Object::as_str)
                .collect::<lopdf::Result<Vec<_>>>()?
                .concat();
            let text = String::from_utf8(text)?;
            if text.trim() != label {
                return Err(
                    format!("page {} content: expected {label}, got {text:?}", index + 1).into(),
                );
            }
            let resources = inherited(&doc, id, b"Resources")?
                .ok_or("missing Resources")?
                .as_dict()?;
            let xobjects = doc.dereference(resources.get(b"XObject")?)?.1.as_dict()?;
            let image = doc.dereference(xobjects.get(b"Im1")?)?.1.as_stream()?;
            if image.dict.get(b"Subtype")?.as_name()? != b"Image" {
                return Err("Im1 does not reference an image".into());
            }
        }
    }
    Ok(())
}

#[derive(Clone, Copy, Debug)]
enum Op {
    Save,
    Delete,
    Rotate,
    Reorder,
    Extract,
    Split,
    Blank,
    Crop,
    Merge,
    Incremental,
    Encrypt,
    OpenEncrypted,
}

fn measure<T>(elapsed: &mut Duration, operation: impl FnOnce() -> T) -> T {
    let start = Instant::now();
    let result = operation();
    *elapsed += start.elapsed();
    result
}

fn exercise<E: PageEditor>(op: Op, input: &[u8], other: &[u8], count: usize) {
    let mut pages = if matches!(op, Op::Extract | Op::Split) {
        expected(count, true, "B")
    } else {
        expected(count, false, "A")
    };
    let mut save_time = Duration::ZERO;
    let mut op_time = Duration::ZERO;
    let start = Instant::now();
    let loaded = catch_unwind(AssertUnwindSafe(|| {
        E::load(input, matches!(op, Op::OpenEncrypted).then_some(USER))
    }))
    .unwrap_or_else(|_| Err("adapter panicked during load".into()));
    let load_time = start.elapsed();
    let result = catch_unwind(AssertUnwindSafe(|| {
        let mut editor = loaded?;
        if editor.page_count() != count {
            return Err("adapter load returned wrong page count".into());
        }
        let mut outputs = Vec::new();
        let mut password = None;
        let indices: Vec<_> = (0..count).collect();
        let mut append_only = false;
        match op {
            Op::Save | Op::OpenEncrypted | Op::Encrypt => {}
            Op::Delete => {
                measure(&mut op_time, || editor.delete_pages(&[1, 2]))?;
                pages.drain(1..3);
            }
            Op::Rotate | Op::Incremental => {
                measure(&mut op_time, || editor.rotate(0, 90))?;
                pages[0].rotation = 90;
                append_only = matches!(op, Op::Incremental);
            }
            Op::Reorder => {
                let mut order = indices.clone();
                order.swap(0, count - 1);
                measure(&mut op_time, || editor.reorder(&order))?;
                pages.swap(0, count - 1);
            }
            Op::Extract => {
                outputs.push((
                    measure(&mut op_time, || editor.extract(&[count - 1, 0]))?,
                    vec![pages[count - 1].clone(), pages[0].clone()],
                ));
            }
            Op::Split => {
                let (left, right) = indices.split_at(count / 2);
                outputs.push((
                    measure(&mut op_time, || editor.extract(left))?,
                    pages[..left.len()].to_vec(),
                ));
                outputs.push((
                    measure(&mut op_time, || editor.extract(right))?,
                    pages[left.len()..].to_vec(),
                ));
            }
            Op::Blank => {
                measure(&mut op_time, || editor.insert_blank(0, BLANK[2], BLANK[3]))?;
                pages.insert(
                    0,
                    Expected {
                        text: None,
                        media: BLANK,
                        crop: BLANK,
                        rotation: 0,
                    },
                );
            }
            Op::Crop => {
                measure(&mut op_time, || editor.set_crop_box(0, NEW_CROP))?;
                pages[0].crop = NEW_CROP;
            }
            Op::Merge => {
                measure(&mut op_time, || editor.merge_from(other))?;
                pages.extend(expected(count, true, "B"));
            }
        }
        if outputs.is_empty() {
            let start = Instant::now();
            let saved = match op {
                Op::Incremental => editor.save_incremental().and_then(require_output),
                Op::Encrypt => {
                    password = Some(USER);
                    editor
                        .save_encrypted_aes256(USER, OWNER)
                        .and_then(require_output)
                }
                _ => editor.save(),
            };
            save_time = start.elapsed();
            let bytes = saved?;
            outputs.push((bytes, pages));
        }
        let mut failures = Vec::new();
        for (bytes, expected) in outputs {
            if let Err(error) = verify(&bytes, &expected, password) {
                failures.push(format!("output verification: {error}"));
            }
            if password.is_some()
                && let Err(error) = verify_aes256(&bytes)
            {
                failures.push(error.to_string());
            }
            if append_only && (bytes.len() <= input.len() || !bytes.starts_with(input)) {
                return Err(unsupported(
                    "byte-based save did not append to the original input",
                ));
            }
        }
        if !failures.is_empty() {
            return Err(failures.join("; ").into());
        }
        Ok(())
    }))
    .unwrap_or_else(|_| Err("adapter or verifier panicked".into()));
    let status = match &result {
        Ok(()) => "pass",
        Err(error)
            if error
                .downcast_ref::<io::Error>()
                .is_some_and(|error| error.kind() == io::ErrorKind::Unsupported) =>
        {
            "unsupported"
        }
        Err(_) => "fail",
    };
    println!(
        "{op:?}|{status}|{:.3}|{:.3}|{:.3}|{}",
        load_time.as_secs_f64() * 1000.,
        op_time.as_secs_f64() * 1000.,
        save_time.as_secs_f64() * 1000.,
        result.err().map_or_else(String::new, |e| e.to_string())
    );
}

fn verify_aes256(bytes: &[u8]) -> Result<()> {
    let raw = Document::load_mem(bytes)?;
    let encryption = raw.get_encrypted()?;
    if encryption.get(b"V")?.as_i64()? != 5 || encryption.get(b"Length")?.as_i64()? != 256 {
        return Err("output is not AES-256".into());
    }
    if open_lopdf(bytes, Some("incorrect")).is_ok() {
        return Err("incorrect password was accepted".into());
    }
    open_lopdf(bytes, Some(OWNER)).map_err(|error| format!("owner password: {error}"))?;
    Ok(())
}

fn unsupported(message: &str) -> Box<dyn std::error::Error> {
    io::Error::new(io::ErrorKind::Unsupported, message).into()
}

fn require_output(output: Option<Vec<u8>>) -> Result<Vec<u8>> {
    output.ok_or_else(|| unsupported("adapter reported unavailable"))
}

fn round_trip<E: PageEditor>(path: &Path) -> Result<()> {
    let input = fs::read(path)?;
    let mut editor = E::load(&input, None)?;
    let count = editor.page_count();
    if count == 0 {
        return Err("adapter found no pages".into());
    }
    let output = editor.save()?;
    let lopdf_count = open_lopdf(&output, None)?.page_iter().count();
    let hayro_count = Pdf::new(output)
        .map_err(|error| format!("hayro-syntax: {error:?}"))?
        .pages()
        .len();
    if lopdf_count != count || hayro_count != count {
        return Err(format!(
            "page count expected {count}, lopdf {lopdf_count}, hayro {hayro_count}"
        )
        .into());
    }
    Ok(())
}

fn collect(root: &Path, files: &mut Vec<PathBuf>) -> io::Result<()> {
    for entry in fs::read_dir(root)? {
        let entry = entry?;
        let kind = entry.file_type()?;
        let path = entry.path();
        if kind.is_dir() && entry.file_name() != ".git" {
            collect(&path, files)?;
        } else if kind.is_file()
            && path
                .extension()
                .is_some_and(|ext| ext.eq_ignore_ascii_case("pdf"))
        {
            files.push(path);
        }
    }
    Ok(())
}

fn corpus(root: &Path, library: &str) -> Result<()> {
    let mut files = Vec::new();
    collect(root, &mut files)?;
    files.sort();
    let exe = std::env::current_exe()?;
    let mut totals = [0; 5];
    for path in files {
        let start = Instant::now();
        let mut child = Command::new(&exe)
            .arg("--worker")
            .arg(library)
            .arg(&path)
            .spawn()?;
        let outcome = loop {
            if let Some(status) = child.try_wait()? {
                break match status.code() {
                    Some(0) => 0,
                    Some(1) => 1,
                    Some(2) => 2,
                    _ => 4,
                };
            }
            if start.elapsed() >= Duration::from_secs(15) {
                if let Err(error) = child.kill()
                    && child.try_wait()?.is_none()
                {
                    return Err(error.into());
                }
                child.wait()?;
                eprintln!("{library} timeout {}", path.display());
                break 3;
            }
            std::thread::sleep(Duration::from_millis(5));
        };
        if outcome == 4 {
            eprintln!("{library} worker crashed {}", path.display());
        }
        totals[outcome] += 1;
    }
    let [success, failure, panic, timeout, crash] = totals;
    println!(
        "corpus|{library}|{}|{success}|{failure}|{panic}|{timeout}|{crash}",
        root.display()
    );
    Ok(())
}

fn run() -> Result<()> {
    for count in [10, 1000] {
        let flat = fixture(count, false, "A")?;
        let nested = fixture(count, true, "B")?;
        for library in ["lopdf", "pdf_oxide"] {
            println!("generated|{library}|{count}|operation/status/load ms/op ms/save ms");
            for op in [
                Op::Save,
                Op::Delete,
                Op::Rotate,
                Op::Reorder,
                Op::Extract,
                Op::Split,
                Op::Blank,
                Op::Crop,
                Op::Merge,
                Op::Incremental,
                Op::Encrypt,
            ] {
                let input = if matches!(op, Op::Extract | Op::Split) {
                    &nested
                } else {
                    &flat
                };
                if library == "lopdf" {
                    exercise::<LopdfEditor>(op, input, &nested, count);
                } else {
                    exercise::<OxideEditor>(op, input, &nested, count);
                }
            }
            let encrypted = require_output(
                LopdfEditor::load(&flat, None)?.save_encrypted_aes256(USER, OWNER)?,
            )?;
            if library == "lopdf" {
                exercise::<LopdfEditor>(Op::OpenEncrypted, &encrypted, &nested, count);
            } else {
                exercise::<OxideEditor>(Op::OpenEncrypted, &encrypted, &nested, count);
            }
        }
    }
    let workspace = Path::new(env!("CARGO_MANIFEST_DIR"));
    let oss = workspace.join("../../../pdf-no-app-oss");
    for path in ["lopdf", "hayro/tests"] {
        for library in ["lopdf", "pdf_oxide"] {
            corpus(&oss.join(path), library)?;
        }
    }
    Ok(())
}

fn main() -> ExitCode {
    let mut args = std::env::args_os().skip(1);
    if args.next().as_deref() == Some("--worker".as_ref()) {
        let Some(library) = args.next() else {
            return ExitCode::from(3);
        };
        let Some(path) = args.next() else {
            return ExitCode::from(3);
        };
        let path = Path::new(&path);
        match catch_unwind(AssertUnwindSafe(|| {
            if library == "lopdf" {
                round_trip::<LopdfEditor>(path)
            } else {
                round_trip::<OxideEditor>(path)
            }
        })) {
            Ok(Ok(())) => ExitCode::SUCCESS,
            Ok(Err(error)) => {
                eprintln!(
                    "{} failure {}: {error}",
                    library.to_string_lossy(),
                    path.display()
                );
                ExitCode::FAILURE
            }
            Err(_) => {
                eprintln!("{} panic {}", library.to_string_lossy(), path.display());
                ExitCode::from(2)
            }
        }
    } else {
        match run() {
            Ok(()) => ExitCode::SUCCESS,
            Err(error) => {
                eprintln!("{error}");
                ExitCode::FAILURE
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn nested_extract_keeps_inheritance_and_order() -> Result<()> {
        let input = fixture(10, true, "B")?;
        let editor = LopdfEditor::load(&input, None)?;
        let pages = expected(10, true, "B");
        verify(
            &editor.extract(&[9, 0])?,
            &[pages[9].clone(), pages[0].clone()],
            None,
        )?;
        assert_eq!(editor.page_count(), 10);
        Ok(())
    }

    #[test]
    fn merge_preserves_destination_outline_and_source_inheritance() -> Result<()> {
        let mut editor = LopdfEditor::load(&fixture(10, false, "A")?, None)?;
        editor.merge_from(&fixture(10, true, "B")?)?;
        let bytes = editor.save()?;
        let mut pages = expected(10, false, "A");
        pages.extend(expected(10, true, "B"));
        verify(&bytes, &pages, None)?;

        let doc = open_lopdf(&bytes, None)?;
        let outline = doc.get_dictionary(doc.catalog()?.get(b"Outlines")?.as_reference()?)?;
        let first = doc.get_dictionary(outline.get(b"First")?.as_reference()?)?;
        let destination = first
            .get(b"Dest")?
            .as_array()?
            .first()
            .ok_or("empty destination")?;
        assert_eq!(Some(destination.as_reference()?), doc.page_iter().next());
        Ok(())
    }

    #[test]
    fn aes256_passwords_reopen_original_pages() -> Result<()> {
        let mut editor = LopdfEditor::load(&fixture(10, false, "A")?, None)?;
        let encrypted = require_output(editor.save_encrypted_aes256(USER, OWNER)?)?;
        assert!(LopdfEditor::load(&encrypted, Some("incorrect")).is_err());
        for password in [USER, OWNER] {
            verify(&encrypted, &expected(10, false, "A"), Some(password))?;
            assert_eq!(
                LopdfEditor::load(&encrypted, Some(password))?.page_count(),
                10
            );
        }
        Ok(())
    }

    #[test]
    fn invalid_edits_leave_document_usable() -> Result<()> {
        let input = fixture(10, false, "A")?;
        let mut editor = LopdfEditor::load(&input, None)?;
        assert!(editor.delete_pages(&[0, 99]).is_err());
        assert!(editor.reorder(&[0; 10]).is_err());
        assert!(editor.insert_blank(11, 100., 100.).is_err());
        assert!(editor.set_crop_box(0, [0., 0., f32::NAN, 1.]).is_err());
        verify(&editor.save()?, &expected(10, false, "A"), None)?;
        Ok(())
    }
}
