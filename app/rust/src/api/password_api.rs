use engine_lopdf::password_protection::{encrypt_pdf as encrypt, PdfPermissions};

use super::editor_api::edit_error;

#[allow(clippy::too_many_arguments)]
pub fn encrypt_pdf(
    input: Vec<u8>,
    user_password: String,
    owner_password: Option<String>,
    print: bool,
    copy: bool,
    modify: bool,
    annotate: bool,
    fill_forms: bool,
    extract_accessibility: bool,
    assemble: bool,
    print_high: bool,
) -> Result<Vec<u8>, String> {
    encrypt(
        &input,
        user_password,
        owner_password,
        PdfPermissions {
            print,
            copy,
            modify,
            annotate,
            fill_forms,
            extract_accessibility,
            assemble,
            print_high,
        },
    )
    .map_err(edit_error)
}
