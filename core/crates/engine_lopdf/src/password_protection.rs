use std::hint::black_box;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::Arc;

use lopdf::encryption::crypt_filters::{Aes256CryptFilter, CryptFilter};
use lopdf::{Document, EncryptionState, EncryptionVersion, LoadOptions, Object, Permissions};
use pdfapp_core::editor::EditError;

use crate::{load, validation};

mod r6;

#[derive(Clone, Copy)]
pub struct PdfPermissions {
    pub print: bool,
    pub copy: bool,
    pub modify: bool,
    pub annotate: bool,
    pub fill_forms: bool,
    pub extract_accessibility: bool,
    pub assemble: bool,
    pub print_high: bool,
}

impl From<PdfPermissions> for Permissions {
    fn from(value: PdfPermissions) -> Self {
        let mut flags = Self::empty();
        flags.set(Self::PRINTABLE, value.print);
        flags.set(Self::COPYABLE, value.copy);
        flags.set(Self::MODIFIABLE, value.modify);
        flags.set(Self::ANNOTABLE, value.annotate);
        flags.set(Self::FILLABLE, value.fill_forms);
        // PDF 2.0 requires bit 10 to remain set for backward compatibility.
        flags.set(Self::COPYABLE_FOR_ACCESSIBILITY, true);
        flags.set(Self::ASSEMBLABLE, value.assemble);
        flags.set(Self::PRINTABLE_IN_HIGH_QUALITY, value.print_high);
        flags
    }
}

struct Secret(Vec<u8>);

impl Secret {
    fn wipe(&mut self) {
        self.0.fill(0);
        black_box(&mut self.0[..]);
    }

    fn text(&self) -> Result<&str, EditError> {
        std::str::from_utf8(&self.0).map_err(|_| failure("invalid password encoding"))
    }

    fn pdf_bytes(&self) -> &[u8] {
        &self.0[..self.0.len().min(127)]
    }

    fn prepared(&self) -> Result<Self, EditError> {
        // ISO 32000-2 Algorithm 2.A: SASLprep (RFC 4013) maps spaces and
        // mapped-to-nothing characters, applies NFKC, checks prohibited and
        // unassigned code points and bidi rules, then encodes as UTF-8.
        let text = stringprep::saslprep(self.text()?)
            .map_err(|_| failure("password contains unsupported characters"))?;
        Ok(Self(text.into_owned().into_bytes()))
    }

    fn random(length: usize) -> Result<Self, EditError> {
        let mut secret = Self(vec![0; length]);
        random(&mut secret.0)?;
        Ok(secret)
    }
}

impl Drop for Secret {
    fn drop(&mut self) {
        self.wipe();
    }
}

fn random(bytes: &mut [u8]) -> Result<(), EditError> {
    getrandom::fill(bytes).map_err(|_| failure("OS random number generator failed"))
}

fn failure(message: &str) -> EditError {
    EditError::InvalidPdf(message.to_owned())
}

/// Encrypts a complete PDF and verifies the resulting bytes before returning them.
/// Passwords are owned so their input buffers can be cleared on every return path.
pub fn encrypt_pdf(
    input: &[u8],
    user_password: String,
    owner_password: Option<String>,
    permissions: PdfPermissions,
) -> Result<Vec<u8>, EditError> {
    let user = Secret(user_password.into_bytes());
    let owner = owner_password.map(|password| Secret(password.into_bytes()));
    let original = load(input)?;
    if validation::digitally_signed(&original) {
        return Err(EditError::DigitallySigned);
    }
    let count = validation::validate(&original)?;
    // A per-stream crypt filter can override /StmF and leave a stream clear.
    // A plain input has no security handler to define such filters.
    for stream in original
        .objects
        .values()
        .filter_map(|object| object.as_stream().ok())
    {
        if let Ok(filter) = stream.dict.get_deref(b"Filter", &original) {
            let crypt = |value| {
                matches!(
                    original
                        .dereference(value)
                        .and_then(|(_, item)| item.as_name()),
                    Ok(b"Crypt")
                )
            };
            if crypt(filter)
                || filter
                    .as_array()
                    .is_ok_and(|filters| filters.iter().any(crypt))
            {
                return Err(failure("unexpected Crypt stream filter in unencrypted PDF"));
            }
        }
    }
    let prepared_user = user.prepared()?;
    if prepared_user.0.is_empty() {
        return Err(failure("a nonempty opening password is required"));
    }
    let prepared_owner = match owner.as_ref().filter(|secret| !secret.0.is_empty()) {
        Some(secret) => secret.prepared()?,
        None => {
            let entropy = Secret::random(32)?;
            let digits = b"0123456789abcdef";
            Secret(
                entropy
                    .0
                    .iter()
                    .flat_map(|byte| {
                        [
                            digits[usize::from(byte >> 4)],
                            digits[usize::from(byte & 15)],
                        ]
                    })
                    .collect(),
            )
        }
    };
    drop(owner);
    if prepared_owner.0.is_empty() {
        return Err(failure("owner password becomes empty after preparation"));
    }
    let file_key = Secret::random(32)?;
    let mut document = original.clone();
    document.version = "2.0".to_owned();
    document
        .catalog_mut()
        .map_err(|_| failure("missing PDF catalog"))?
        .remove(b"Version");
    if !document.trailer.has(b"ID") {
        let mut id = vec![0; 16];
        random(&mut id)?;
        document.trailer.set(
            "ID",
            vec![
                Object::string_literal(id.clone()),
                Object::string_literal(id),
            ],
        );
    }
    let filter_name = b"StdCF".to_vec();
    let crypt_filter: Arc<dyn CryptFilter> = Arc::new(Aes256CryptFilter);

    // lopdf owns the writer, crypt filters and ordinary R6 credential generation.
    // Its 0.48 writer hashes all bytes supplied, despite truncating on read.
    // When truncation is necessary, replace the four credential entries using
    // the exact byte prefixes, including a partial UTF-8 character at byte 127.
    let replace_credentials = prepared_user.0.len() > 127 || prepared_owner.0.len() > 127;
    let writer_user = if replace_credentials {
        "placeholder"
    } else {
        prepared_user.text()?
    };
    let writer_owner = if replace_credentials {
        "placeholder"
    } else {
        prepared_owner.text()?
    };
    let flags = Permissions::from(permissions);
    // lopdf 0.48 panics if the OS refuses its salt/IV requests.
    catch_unwind(AssertUnwindSafe(|| {
        let state = EncryptionState::try_from(EncryptionVersion::V5 {
            encrypt_metadata: true,
            crypt_filters: [(filter_name.clone(), crypt_filter)].into(),
            file_encryption_key: &file_key.0,
            stream_filter: filter_name.clone(),
            string_filter: filter_name,
            owner_password: writer_owner,
            user_password: writer_user,
            permissions: flags,
        })
        .map_err(|_| failure("could not initialize AES-256 protection"))?;
        document
            .encrypt(&state)
            .map_err(|_| failure("could not encrypt PDF objects"))
    }))
    .map_err(|_| failure("PDF encryption failed"))??;

    if replace_credentials {
        let credentials = r6::credentials(
            prepared_user.pdf_bytes(),
            prepared_owner.pdf_bytes(),
            &file_key,
        )?;
        let id = document
            .trailer
            .get(b"Encrypt")
            .and_then(Object::as_reference)
            .map_err(|_| failure("missing encryption dictionary"))?;
        let dictionary = document
            .get_object_mut(id)
            .and_then(Object::as_dict_mut)
            .map_err(|_| failure("missing encryption dictionary"))?;
        for (name, value) in credentials {
            dictionary.set(name, Object::string_literal(value));
        }
    }

    let mut output = Vec::new();
    document
        .save_to(&mut output)
        .map_err(|_| failure("could not write encrypted PDF"))?;
    drop(document);
    let read = |password: &Secret| {
        Document::load_mem_with_options(
            &output,
            LoadOptions {
                strict: true,
                password: Some(password.text()?.to_owned()),
                ..LoadOptions::default()
            },
        )
        .map_err(|_| failure("encrypted PDF could not be reopened"))
    };
    let mut reopened = read(&user)?;
    // lopdf retains the xref stream with its original /Encrypt reference
    // after dropping the encryption dictionary from the decrypted document.
    reopened
        .objects
        .retain(|_, object| !matches!(object.type_name(), Ok(b"XRef")));
    if !reopened.was_encrypted() || validation::validate(&reopened)? != count {
        return Err(failure("encrypted PDF page count changed"));
    }
    for ((_, before), (_, after)) in original.get_pages().into_iter().zip(reopened.get_pages()) {
        fn content(document: &Document, page: lopdf::ObjectId) -> lopdf::Result<Vec<&[u8]>> {
            document
                .get_page_contents(page)
                .into_iter()
                .map(|id| {
                    document
                        .get_object(id)
                        .and_then(Object::as_stream)
                        .map(|stream| stream.content.as_slice())
                })
                .collect()
        }
        // Compare each content stream without expanding compressed content.
        if content(&original, before).map_err(|_| failure("invalid page content"))?
            != content(&reopened, after).map_err(|_| failure("invalid encrypted page content"))?
        {
            return Err(failure("encrypted PDF page content changed"));
        }
    }
    // Empty authentication is also tried by lopdf before the supplied password.
    // This must fail because the opening password is required.
    if Document::load_mem_with_options(&output, LoadOptions::with_password("")).is_ok() {
        return Err(failure("encrypted PDF accepted an empty password"));
    }
    Ok(output)
}

#[cfg(test)]
mod tests;
