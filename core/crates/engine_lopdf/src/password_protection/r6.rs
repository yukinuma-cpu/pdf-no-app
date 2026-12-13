use aes::cipher::{BlockModeEncrypt, KeyIvInit};
use aes::{Aes128, Aes256};
use sha2::{Digest, Sha256, Sha384, Sha512};

use super::{failure, random, Secret};
use pdfapp_core::editor::EditError;

// ISO 32000-2 Algorithm 2.B. AES-128 here is internal to the mandatory
// R6 hash, never a document encryption mode.
fn hash(password: &[u8], salt: &[u8], user_entry: &[u8]) -> Result<Secret, EditError> {
    let mut initial = Sha256::new();
    initial.update(password);
    initial.update(salt);
    initial.update(user_entry);
    let mut key = Secret(initial.finalize().to_vec());
    let mut buffer = Secret(Vec::with_capacity(
        64 * (password.len() + 64 + user_entry.len()),
    ));
    for round in 1..=287 {
        for _ in 0..64 {
            buffer.0.extend_from_slice(password);
            buffer.0.extend_from_slice(&key.0);
            buffer.0.extend_from_slice(user_entry);
        }
        let mut cipher = cbc::Encryptor::<Aes128>::new_from_slices(&key.0[..16], &key.0[16..32])
            .map_err(|_| failure("invalid R6 hash key"))?;
        for block in buffer.0.as_chunks_mut::<16>().0 {
            cipher.encrypt_block(block.into());
        }
        let selector = buffer.0[..16]
            .iter()
            .map(|&byte| usize::from(byte))
            .sum::<usize>()
            % 3;
        let next = match selector {
            0 => Sha256::digest(&buffer.0).to_vec(),
            1 => Sha384::digest(&buffer.0).to_vec(),
            _ => Sha512::digest(&buffer.0).to_vec(),
        };
        key = Secret(next);
        let last = usize::from(buffer.0[buffer.0.len() - 1]);
        buffer.wipe();
        buffer.0.clear();
        if round >= 64 && last <= round - 32 {
            return Ok(Secret(key.0[..32].to_vec()));
        }
    }
    Err(failure("R6 hash did not converge"))
}

fn credential(
    password: &[u8],
    user_entry: &[u8],
    file_key: &Secret,
) -> Result<(Vec<u8>, Vec<u8>), EditError> {
    let mut salts = [0; 16];
    random(&mut salts)?;
    let mut entry = hash(password, &salts[..8], user_entry)?.0.clone();
    entry.extend_from_slice(&salts);
    let wrapping_key = hash(password, &salts[8..], user_entry)?;
    let mut wrapped_key = Secret(file_key.0.clone());
    let mut cipher = cbc::Encryptor::<Aes256>::new_from_slices(&wrapping_key.0, &[0; 16])
        .map_err(|_| failure("invalid R6 wrapping key"))?;
    for block in wrapped_key.0.as_chunks_mut::<16>().0 {
        cipher.encrypt_block(block.into());
    }
    Ok((entry, wrapped_key.0.clone()))
}

pub(super) fn credentials(
    user: &[u8],
    owner: &[u8],
    file_key: &Secret,
) -> Result<[(&'static str, Vec<u8>); 4], EditError> {
    let (u, ue) = credential(user, &[], file_key)?;
    let (o, oe) = credential(owner, &u, file_key)?;
    Ok([("U", u), ("UE", ue), ("O", o), ("OE", oe)])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn derives_user_and_owner_hashes() -> Result<(), Box<dyn std::error::Error>> {
        // Independently calculated with Node's OpenSSL-backed crypto primitives.
        let user_entry: [u8; 48] = std::array::from_fn(|index| index as u8);
        let salt = [0x01, 0x23, 0x45, 0x67, 0x89, 0xab, 0xcd, 0xef];
        for (entry, expected) in [
            (
                &[][..],
                "93e307261c9cb60752ec5929b782433b993070b6f1dcc6deb0c4ad02fcf975ab",
            ),
            (
                &user_entry[..],
                "131ad07b2af14fb4c8a382b02e3b4e3a9e787ea2b5758e0badcc67ad5ebe871e",
            ),
        ] {
            let actual = hash(b"R6 known-answer fixture", &salt, entry)?;
            let mut hex = String::new();
            for byte in &actual.0 {
                use std::fmt::Write;
                write!(hex, "{byte:02x}")?;
            }
            assert_eq!(hex, expected);
        }
        Ok(())
    }
}
