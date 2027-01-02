// SPDX-License-Identifier: MPL-2.0
//! Keys and sealing. Every sealed thing says what it is (`aad`), so one
//! cannot be put in the place of another.

use std::io::{Read as _, Write as _};
use std::path::Path;

use chacha20poly1305::aead::{Aead as _, KeyInit as _, Payload};
use chacha20poly1305::{XChaCha20Poly1305, XNonce};
use ed25519_dalek::{Signature, Signer as _, SigningKey, VerifyingKey};
use hkdf::Hkdf;
use sha2::Sha256;
use zeroize::Zeroizing;

use crate::{Challenge, Error, Purpose, Result};

/// The X25519 key of the vault.
pub type PublicKey = [u8; 32];
pub(crate) type Key = Zeroizing<[u8; 32]>;

pub(crate) const NONCE: usize = 24;
const TAG: usize = 16;
/// What sealing adds.
pub(crate) const EXTRA: usize = NONCE + TAG;

pub(crate) fn random<const N: usize>() -> Result<[u8; N]> {
    let mut b = [0u8; N];
    getrandom::fill(&mut b).map_err(|_| Error::Invalid("system random source"))?;
    Ok(b)
}

fn derive(secret: &[u8], salt: &[u8], what: &str) -> Key {
    let mut out = Zeroizing::new([0u8; 32]);
    Hkdf::<Sha256>::new(Some(salt), secret)
        .expand(what.as_bytes(), out.as_mut())
        .expect("32 bytes fit HKDF-SHA256");
    out
}

/// The same for the same text, and says nothing without the key.
pub(crate) fn blind(key: &Key, text: &str) -> String {
    derive(key.as_ref(), text.as_bytes(), "mark")
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect()
}

/// Random nonce, then the ciphertext.
pub(crate) fn lock(key: &Key, aad: &[u8], msg: &[u8]) -> Result<Vec<u8>> {
    let nonce = random::<NONCE>()?;
    let sealed = XChaCha20Poly1305::new(&(**key).into())
        .encrypt(&XNonce::from(nonce), Payload { msg, aad })
        .map_err(|_| Error::Invalid("too long"))?;
    Ok([&nonce[..], &sealed].concat())
}

pub(crate) fn unlock(key: &Key, aad: &[u8], sealed: &[u8]) -> Result<Zeroizing<Vec<u8>>> {
    let (nonce, msg) = sealed.split_first_chunk::<NONCE>().ok_or(Error::Damaged)?;
    XChaCha20Poly1305::new(&(**key).into())
        .decrypt(&XNonce::from(*nonce), Payload { msg, aad })
        .map(Zeroizing::new)
        .map_err(|_| Error::Damaged)
}

pub(crate) fn unlock_key(key: &Key, aad: &[u8], sealed: &[u8]) -> Result<Key> {
    let plain = unlock(key, aad, sealed)?;
    let bytes: [u8; 32] = plain.as_slice().try_into().map_err(|_| Error::Damaged)?;
    Ok(Zeroizing::new(bytes))
}

/// Everything that comes from the key file.
pub(crate) struct Keys {
    /// Wraps the keys of the people.
    pub wrap: Key,
    seal: x25519_dalek::StaticSecret,
    mark: Key,
}

impl Keys {
    pub fn load(file: &Path, may_make: bool) -> Result<Self> {
        let mut master = Zeroizing::new([0u8; 32]);
        match std::fs::File::open(file) {
            Ok(mut f) => f
                .read_exact(master.as_mut())
                .map_err(|_| Error::KeyNeeded)?,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
                if !may_make {
                    return Err(Error::KeyNeeded);
                }
                *master = random()?;
                let mut f = private_file(file)?;
                f.write_all(master.as_ref())?;
                f.sync_all()?;
            }
            Err(e) => return Err(e.into()),
        }
        let of = |what| derive(master.as_ref(), b"pa-vault/1", what);
        Ok(Self {
            wrap: of("wrap"),
            seal: x25519_dalek::StaticSecret::from(*of("seal")),
            mark: of("mark"),
        })
    }

    /// Says which key the data belongs to and nothing about it.
    pub fn mark(&self) -> Vec<u8> {
        self.mark.to_vec()
    }

    pub fn public(&self) -> PublicKey {
        x25519_dalek::PublicKey::from(&self.seal).to_bytes()
    }

    pub fn open(
        &self,
        sealed: &Sealed,
        purpose: Purpose,
        person: &str,
    ) -> Result<Zeroizing<String>> {
        let theirs = x25519_dalek::PublicKey::from(sealed.from);
        let shared = self.seal.diffie_hellman(&theirs);
        if !shared.was_contributory() {
            return Err(Error::Refused);
        }
        let key = derive(
            shared.as_bytes(),
            &[&sealed.from[..], &self.public()].concat(),
            "secret",
        );
        let plain = unlock(
            &key,
            &message(purpose, &sealed.challenge, person, ""),
            &sealed.body,
        )
        .map_err(|_| Error::Refused)?;
        std::str::from_utf8(&plain)
            .map(|s| Zeroizing::new(s.to_owned()))
            .map_err(|_| Error::Refused)
    }
}

/// A PIN, a password or a recovery code on its way to the vault. The server
/// in between cannot read it, nor use it again.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Sealed {
    pub challenge: Challenge,
    pub from: PublicKey,
    pub body: Vec<u8>,
}

/// Seals `secret` for the vault: what a device does.
///
/// # Errors
///
/// No random numbers, or a key that is none.
pub fn seal(
    vault: &PublicKey,
    purpose: Purpose,
    challenge: Challenge,
    person: &str,
    secret: &str,
) -> Result<Sealed> {
    let mine = x25519_dalek::StaticSecret::from(random::<32>()?);
    let from = x25519_dalek::PublicKey::from(&mine).to_bytes();
    let shared = mine.diffie_hellman(&x25519_dalek::PublicKey::from(*vault));
    if !shared.was_contributory() {
        return Err(Error::Invalid("key of the vault"));
    }
    let key = derive(
        shared.as_bytes(),
        &[&from[..], &vault[..]].concat(),
        "secret",
    );
    let body = lock(
        &key,
        &message(purpose, &challenge, person, ""),
        secret.as_bytes(),
    )?;
    Ok(Sealed {
        challenge,
        from,
        body,
    })
}

/// What is signed and what a seal is bound to; lengths keep the parts apart.
fn message(purpose: Purpose, challenge: &Challenge, person: &str, about: &str) -> Vec<u8> {
    let mut m = b"pa-vault/1\0".to_vec();
    m.push(purpose as u8);
    m.extend_from_slice(challenge);
    for part in [person, about] {
        m.extend_from_slice(&(part.len() as u64).to_le_bytes());
        m.extend_from_slice(part.as_bytes());
    }
    m
}

/// The signature of a device: what it does once the face or the finger let
/// it use its key. `about` is the name of the television that asks, as it was
/// shown to the person; empty for the device itself.
#[must_use]
pub fn proof(
    device: &SigningKey,
    purpose: Purpose,
    challenge: &Challenge,
    person: &str,
    about: &str,
) -> [u8; 64] {
    device
        .sign(&message(purpose, challenge, person, about))
        .to_bytes()
}

pub(crate) fn proven(
    key: &[u8],
    purpose: Purpose,
    challenge: &Challenge,
    person: &str,
    about: &str,
    signature: &[u8; 64],
) -> bool {
    <&[u8; 32]>::try_from(key)
        .ok()
        .and_then(|k| VerifyingKey::from_bytes(k).ok())
        .is_some_and(|k| {
            k.verify_strict(
                &message(purpose, challenge, person, about),
                &Signature::from_bytes(signature),
            )
            .is_ok()
        })
}

/// A new file nobody else reads; an existing one is never opened.
pub(crate) fn private_file(path: &Path) -> Result<std::fs::File> {
    let mut o = std::fs::OpenOptions::new();
    o.write(true).read(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt as _;
        o.mode(0o600);
    }
    Ok(o.open(path)?)
}
