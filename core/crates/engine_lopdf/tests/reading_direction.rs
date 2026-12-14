use std::error::Error;
use std::path::Path;

use engine_lopdf::pdf_reading_direction;
use lopdf::{dictionary, Document, EncryptionState, EncryptionVersion, Object, Permissions};

fn fixture(direction: Option<&str>) -> Document {
    let mut document = Document::with_version("1.7");
    let pages = document.add_object(dictionary! {
        "Type" => "Pages", "Kids" => Vec::<Object>::new(), "Count" => 0,
    });
    let mut catalog = dictionary! { "Type" => "Catalog", "Pages" => pages };
    if let Some(direction) = direction {
        let name = document.add_object(Object::Name(direction.as_bytes().to_vec()));
        let preferences = document.add_object(dictionary! { "Direction" => name });
        catalog.set("ViewerPreferences", preferences);
    }
    let root = document.add_object(catalog);
    document.trailer.set("Root", root);
    document
}

fn save_and_read(
    mut document: Document,
    path: &Path,
) -> Result<Option<&'static str>, Box<dyn Error>> {
    document.save(path)?;
    Ok(pdf_reading_direction(path))
}

#[test]
fn uses_only_the_explicit_right_to_left_preference() -> Result<(), Box<dyn Error>> {
    let directory = tempfile::tempdir()?;
    let path = directory.path().join("direction.pdf");
    for (direction, expected) in [
        (Some("R2L"), Some("r2l")),
        (Some("L2R"), None),
        (None, None),
        (Some("unknown"), None),
    ] {
        assert_eq!(save_and_read(fixture(direction), &path)?, expected);
    }
    Ok(())
}

#[test]
fn ignores_broken_and_encrypted_files() -> Result<(), Box<dyn Error>> {
    let directory = tempfile::tempdir()?;
    let path = directory.path().join("direction.pdf");
    std::fs::write(&path, b"%PDF-1.7\nbroken")?;
    assert_eq!(pdf_reading_direction(&path), None);
    for user_password in ["", "required"] {
        let mut document = fixture(Some("R2L"));
        document
            .trailer
            .set("ID", vec![Object::string_literal("fixture"); 2]);
        let state = EncryptionState::try_from(EncryptionVersion::V1 {
            document: &document,
            owner_password: "owner",
            user_password,
            permissions: Permissions::all(),
        })?;
        document.encrypt(&state)?;
        assert_eq!(save_and_read(document, &path)?, None);
    }
    Ok(())
}

#[test]
fn skips_reading_direction_for_large_files() -> Result<(), Box<dyn Error>> {
    let directory = tempfile::tempdir()?;
    let path = directory.path().join("large.pdf");
    let mut document = fixture(Some("R2L"));
    document.add_object(lopdf::Stream::new(
        lopdf::Dictionary::new(),
        vec![0; 8 * 1024 * 1024],
    ));
    assert_eq!(save_and_read(document, &path)?, None);
    Ok(())
}
