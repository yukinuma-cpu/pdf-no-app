use super::*;

#[path = "../../tests/fixtures/password.rs"]
mod fixture;

fn restricted() -> PdfPermissions {
    PdfPermissions {
        print: true,
        copy: false,
        modify: false,
        annotate: false,
        fill_forms: true,
        extract_accessibility: false,
        assemble: false,
        print_high: false,
    }
}

#[test]
fn round_trip_with_user_owner_and_wrong_password() -> Result<(), Box<dyn std::error::Error>> {
    let source = fixture::sample(false)?;
    let encrypted = encrypt_pdf(
        &source,
        "ｐass\u{00ad}word".into(),
        Some("owner-secret".into()),
        restricted(),
    )?;
    let raw = Document::load_mem(&encrypted)?;
    let encryption = raw.get_encrypted()?;
    assert_eq!(encryption.get(b"V")?.as_i64()?, 5);
    assert_eq!(encryption.get(b"R")?.as_i64()?, 6);
    assert_eq!(encryption.get(b"P")?.as_i64()?, -3132);
    let original = Document::load_mem(&source)?;
    for password in ["password", "owner-secret"] {
        let reopened =
            Document::load_mem_with_options(&encrypted, LoadOptions::with_password(password))?;
        assert_eq!(reopened.version, "2.0");
        assert_eq!(reopened.get_pages().len(), 2);
        for (number, before) in original.get_pages() {
            assert_eq!(
                original.get_page_content(before),
                reopened.get_page_content(reopened.get_pages()[&number])
            );
        }
    }
    assert!(
        Document::load_mem_with_options(&encrypted, LoadOptions::with_password("incorrect"))
            .is_err()
    );
    assert!(matches!(
        encrypt_pdf(&encrypted, "password".into(), None, restricted()),
        Err(EditError::Encrypted)
    ));
    Ok(())
}

#[test]
fn truncates_even_inside_a_multibyte_character() -> Result<(), Box<dyn std::error::Error>> {
    let source = fixture::sample(false)?;
    let prefix = "x".repeat(126);
    let encrypted = encrypt_pdf(&source, format!("{prefix}é suffix"), None, restricted())?;
    for (password, succeeds) in [
        (format!("{prefix}é other"), true),
        (format!("{prefix}日"), false),
    ] {
        assert_eq!(
            Document::load_mem_with_options(&encrypted, LoadOptions::with_password(&password))
                .is_ok(),
            succeeds
        );
    }
    Ok(())
}

#[test]
fn rejects_signed_invalid_and_empty_normalized_password() -> Result<(), Box<dyn std::error::Error>>
{
    assert!(matches!(
        encrypt_pdf(
            &fixture::sample(true)?,
            "password".into(),
            None,
            restricted()
        ),
        Err(EditError::DigitallySigned)
    ));
    assert!(encrypt_pdf(b"invalid", "password".into(), None, restricted()).is_err());
    assert!(encrypt_pdf(
        &fixture::sample(false)?,
        "\u{00ad}".into(),
        None,
        restricted()
    )
    .is_err());
    Ok(())
}
