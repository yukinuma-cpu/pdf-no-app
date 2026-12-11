use std::{error::Error, fs, path::PathBuf};

use engine_lopdf::password_protection::{encrypt_pdf, PdfPermissions};

#[path = "../tests/fixtures/password.rs"]
mod fixture;

fn main() -> Result<(), Box<dyn Error>> {
    let path = PathBuf::from(std::env::args_os().nth(1).ok_or("expected output path")?);
    let output = encrypt_pdf(
        &fixture::sample(false)?,
        "compat-open".into(),
        None,
        PdfPermissions {
            print: true,
            copy: false,
            modify: false,
            annotate: false,
            fill_forms: false,
            extract_accessibility: true,
            assemble: false,
            print_high: false,
        },
    )?;
    fs::write(path, output)?;
    Ok(())
}
