// SPDX-License-Identifier: MPL-2.0
//! The E2E container of secrets that travel in sync ops (SYNC-010).
//!
//! A password of a synced source never goes into an op in clear text. When
//! the user allows it, the op carries it sealed with ChaCha20-Poly1305
//! (RFC 8439). Only members of the device family
//! can open it: the key comes from the family key of the pairing
//! (`pa-pairing`, ADR-0026), which hubs, the outbox and journals never hold.
//!
//! - Key: HKDF-SHA256 over the 256-bit family key, salt
//!   `kinolune/sync/seal/v1`, info = family id, epoch of the family key and
//!   a *context* (e.g. `source:<sync id>`). A container moved into another
//!   op (another source) or another family does not open.
//! - Container: `sb1.<epoch>.<base64url(salt ‖ box)>`, a 24-byte random salt
//!   per seal. The key of one box is HKDF-SHA256 over the key above with that
//!   salt, info `kinolune/sync/seal/box/v2`, so no two boxes share a key and
//!   the nonce of the cipher is zero. The epoch says which family key sealed it; after a key
//!   rotation (a revoked device) old containers no longer open and the
//!   sender seals again with the new key.
//! - Before BUG-482 the box was NaCl's `crypto_secretbox` (XSalsa20-Poly1305,
//!   which no standards body has adopted). The container looks the same, so
//!   servers and older devices pass it on; an older device cannot open it and
//!   does what it does with another epoch. Old boxes are still opened, except
//!   on iOS and tvOS: what Apple asks about encryption is answered by what is
//!   in the binary.
//!
//! ```
//! use pa_sync::seal::{self, SealKey};
//!
//! let key = SealKey::new("fam1", 1, &[7; 32]);
//! let sealed = seal::seal(&key, "source:abc", b"hunter2").unwrap();
//! assert!(seal::is_sealed(&sealed));
//! assert!(!sealed.contains("hunter2"));
//! assert_eq!(&*seal::open(&key, "source:abc", &sealed).unwrap(), b"hunter2");
//! assert!(seal::open(&key, "source:other", &sealed).is_err());
//! ```

use std::fmt;

use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use chacha20poly1305::aead::{Aead, KeyInit};
use chacha20poly1305::{ChaCha20Poly1305, Nonce};
use hkdf::Hkdf;
use sha2::Sha256;
use zeroize::Zeroizing;

/// Changes when secrets have to be sealed again in a newer form: a sender
/// that remembers another number sends them once more.
pub const FORM: u32 = 2;
/// Prefix of a sealed container.
pub const PREFIX: &str = "sb1.";
/// Largest secret that can be sealed, in bytes.
pub const MAX_SECRET_LEN: usize = 4096;
/// Longest container accepted by [`open`] and [`is_sealed`].
pub const MAX_SEALED_LEN: usize = 6 * 1024;
/// Largest payload of [`seal_large`]: the setup bundle of a new device
/// (UI-046), sources with their passwords and settings.
pub const MAX_LARGE_LEN: usize = 160 * 1024;
/// Longest container accepted by [`open_large`].
pub const MAX_LARGE_SEALED_LEN: usize = MAX_LARGE_LEN * 4 / 3 + 128;

const SALT_LEN: usize = 24;
const TAG_LEN: usize = 16;
const SALT: &[u8] = b"kinolune/sync/seal/v1";
const BOX_INFO: &[u8] = b"kinolune/sync/seal/box/v2";

/// Why a container cannot be made or opened. Never carries the secret.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum SealError {
    /// Not a container of this format.
    #[error("not a sealed secret")]
    Malformed,
    /// Sealed with another epoch of the family key.
    #[error("sealed with family key epoch {found}, this device has {have}")]
    Epoch { found: u32, have: u32 },
    /// Wrong key, wrong context or tampered with.
    #[error("sealed secret does not open")]
    Open,
    /// The secret is longer than [`MAX_SECRET_LEN`].
    #[error("secret too long")]
    TooLong,
    /// The system random source failed.
    #[error("random: {0}")]
    Random(String),
}

/// The family's sealing key: family id, epoch and the 256-bit family key
/// (`pa_pairing::FamilyKey`). `Debug` does not print the key.
#[derive(Clone)]
pub struct SealKey {
    family: String,
    epoch: u32,
    ikm: Zeroizing<[u8; 32]>,
}

impl fmt::Debug for SealKey {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("SealKey")
            .field("family", &self.family)
            .field("epoch", &self.epoch)
            .finish_non_exhaustive()
    }
}

impl PartialEq for SealKey {
    fn eq(&self, other: &Self) -> bool {
        self.family == other.family && self.epoch == other.epoch && *self.ikm == *other.ikm
    }
}

impl SealKey {
    /// The key of family `family` at `epoch` with the family key `key`.
    pub fn new(family: impl Into<String>, epoch: u32, key: &[u8; 32]) -> Self {
        Self {
            family: family.into(),
            epoch,
            ikm: Zeroizing::new(*key),
        }
    }

    /// Epoch of the family key.
    pub fn epoch(&self) -> u32 {
        self.epoch
    }

    /// Family id.
    pub fn family(&self) -> &str {
        &self.family
    }

    /// The 256-bit key of one `context` alone, for code outside the core that
    /// may open nothing else (SUB-048: the notification extension of iOS).
    /// The family key cannot be found from it.
    pub fn context_key(&self, context: &str) -> Zeroizing<[u8; 32]> {
        let mut info = Vec::with_capacity(self.family.len() + context.len() + 8);
        info.extend_from_slice(self.family.as_bytes());
        info.push(0x1f);
        info.extend_from_slice(&self.epoch.to_be_bytes());
        info.push(0x1f);
        info.extend_from_slice(context.as_bytes());
        let mut okm = Zeroizing::new([0u8; 32]);
        Hkdf::<Sha256>::new(Some(SALT), self.ikm.as_ref())
            .expand(&info, okm.as_mut())
            .expect("32 bytes is a valid HKDF-SHA256 length");
        okm
    }
}

/// The cipher of the one box with `salt`. Its key is used once, so the nonce
/// ([`Nonce::default`]) is zero.
fn cipher(context_key: &[u8; 32], salt: &[u8]) -> ChaCha20Poly1305 {
    let mut okm = Zeroizing::new([0u8; 32]);
    Hkdf::<Sha256>::new(Some(salt), context_key)
        .expand(BOX_INFO, okm.as_mut())
        .expect("32 bytes is a valid HKDF-SHA256 length");
    ChaCha20Poly1305::new_from_slice(okm.as_ref()).expect("32-byte key")
}

/// A box of the versions before BUG-482.
#[cfg(not(any(target_os = "ios", target_os = "tvos")))]
fn open_old(context_key: &[u8; 32], nonce: &[u8], boxed: &[u8]) -> Option<Vec<u8>> {
    use crypto_secretbox::aead::{Aead, KeyInit};
    crypto_secretbox::XSalsa20Poly1305::new_from_slice(context_key)
        .ok()?
        .decrypt(crypto_secretbox::Nonce::from_slice(nonce), boxed)
        .ok()
}

#[cfg(any(target_os = "ios", target_os = "tvos"))]
fn open_old(_: &[u8; 32], _: &[u8], _: &[u8]) -> Option<Vec<u8>> {
    None
}

/// Seals `secret` for `context` (e.g. `source:<sync id>`).
pub fn seal(key: &SealKey, context: &str, secret: &[u8]) -> Result<String, SealError> {
    seal_limited(key, context, secret, MAX_SECRET_LEN)
}

/// Seals a larger payload (up to [`MAX_LARGE_LEN`]) the same way, for
/// `context`: the setup bundle of a new device (UI-046).
pub fn seal_large(key: &SealKey, context: &str, payload: &[u8]) -> Result<String, SealError> {
    seal_limited(key, context, payload, MAX_LARGE_LEN)
}

fn seal_limited(
    key: &SealKey,
    context: &str,
    secret: &[u8],
    limit: usize,
) -> Result<String, SealError> {
    if secret.len() > limit {
        return Err(SealError::TooLong);
    }
    let mut salt = [0u8; SALT_LEN];
    getrandom::fill(&mut salt).map_err(|e| SealError::Random(e.to_string()))?;
    let boxed = cipher(&key.context_key(context), &salt)
        .encrypt(&Nonce::default(), secret)
        .map_err(|_| SealError::Open)?;
    let mut raw = Vec::with_capacity(SALT_LEN + boxed.len());
    raw.extend_from_slice(&salt);
    raw.extend_from_slice(&boxed);
    Ok(format!(
        "{PREFIX}{}.{}",
        key.epoch,
        URL_SAFE_NO_PAD.encode(raw)
    ))
}

/// Epoch and raw bytes (salt ‖ box) of a container.
fn parse(sealed: &str) -> Result<(u32, Vec<u8>), SealError> {
    parse_limited(sealed, MAX_SEALED_LEN)
}

fn parse_limited(sealed: &str, max: usize) -> Result<(u32, Vec<u8>), SealError> {
    if sealed.len() > max {
        return Err(SealError::Malformed);
    }
    let rest = sealed.strip_prefix(PREFIX).ok_or(SealError::Malformed)?;
    let (epoch, data) = rest.split_once('.').ok_or(SealError::Malformed)?;
    if epoch.is_empty() || !epoch.bytes().all(|b| b.is_ascii_digit()) {
        return Err(SealError::Malformed);
    }
    let epoch: u32 = epoch.parse().map_err(|_| SealError::Malformed)?;
    let raw = URL_SAFE_NO_PAD
        .decode(data)
        .map_err(|_| SealError::Malformed)?;
    if raw.len() < SALT_LEN + TAG_LEN {
        return Err(SealError::Malformed);
    }
    Ok((epoch, raw))
}

/// Whether `text` has the form of a container (it is not opened).
pub fn is_sealed(text: &str) -> bool {
    parse(text).is_ok()
}

/// Epoch of the family key that sealed a container.
pub fn epoch_of(sealed: &str) -> Option<u32> {
    parse(sealed).ok().map(|(e, _)| e)
}

/// Opens a container sealed for `context` with `key`.
pub fn open(key: &SealKey, context: &str, sealed: &str) -> Result<Zeroizing<Vec<u8>>, SealError> {
    open_raw(key, context, parse(sealed)?)
}

/// Opens a container of [`seal_large`].
pub fn open_large(
    key: &SealKey,
    context: &str,
    sealed: &str,
) -> Result<Zeroizing<Vec<u8>>, SealError> {
    open_raw(key, context, parse_limited(sealed, MAX_LARGE_SEALED_LEN)?)
}

fn open_raw(
    key: &SealKey,
    context: &str,
    (epoch, raw): (u32, Vec<u8>),
) -> Result<Zeroizing<Vec<u8>>, SealError> {
    if epoch != key.epoch {
        return Err(SealError::Epoch {
            found: epoch,
            have: key.epoch,
        });
    }
    let (salt, boxed) = raw.split_at(SALT_LEN);
    let context_key = key.context_key(context);
    cipher(&context_key, salt)
        .decrypt(&Nonce::default(), boxed)
        .ok()
        .or_else(|| open_old(&context_key, salt, boxed))
        .map(Zeroizing::new)
        .ok_or(SealError::Open)
}

/// Longest container of [`seal_up_to`] for a payload of at most `max`
/// bytes: base64url of salt, tag and payload, plus the prefix and epoch.
pub fn sealed_len_for(max: usize) -> usize {
    (SALT_LEN + TAG_LEN + max).div_ceil(3) * 4 + PREFIX.len() + 11
}

/// [`seal`] with another size limit, e.g. a music queue handed to another
/// device (MUS-015). Open it with [`open_up_to`] and the same limit.
pub fn seal_up_to(
    key: &SealKey,
    context: &str,
    secret: &[u8],
    max: usize,
) -> Result<String, SealError> {
    seal_limited(key, context, secret, max)
}

/// Whether `text` has the form of a container of [`seal_up_to`] with the
/// limit `max` (it is not opened).
pub fn is_sealed_up_to(text: &str, max: usize) -> bool {
    parse_limited(text, sealed_len_for(max)).is_ok()
}

/// Opens a container of [`seal_up_to`] with the limit `max`.
pub fn open_up_to(
    key: &SealKey,
    context: &str,
    sealed: &str,
    max: usize,
) -> Result<Zeroizing<Vec<u8>>, SealError> {
    open_raw(key, context, parse_limited(sealed, sealed_len_for(max))?)
}

#[cfg(test)]
mod tests {
    use super::*;

    const IOS_KEY: &str = "7c30bb934fff89e2c097f3a7b3824ac7777ba4bd29bf98357c53382fc9a69f4d";
    const IOS_SEALED: &str = "sb1.3.cpYTPWnjs1qsyItf81tHHhR-Gl8lenEjQ65Ni7VRx1FhSnBd4U821EATyrj3ChOZS6UXH09ojtrdDFvUUCh0GZi1EWI11VAdcRCYiUdtB8MkrU5ZnxIitRQt2lO9yHl3fz9zPiUcniHQuoggIrEj_zVabF_wx1HpOT4MXSXKRLHBbJ_wLCiFgjEE9dpXDi6r1utn4-qk4pZv0DuW1e9WBQduuE5Vtbi9NyL7ZJsawzRoeDnA9v7S4cdYUYgV285NiPTTgQ";
    const OLD_SEALED: &str = "sb1.3._nd0Gmf8P1s4HBmptEfuNUyOeUDC1B_9HoaUZhjHHsTnnp1qom6UY3nDvDK7eWNidSZgR4AxHXCk52ZDQSbwookU309G8kJzVaOSpyMbwK8YDpdkrjt6-20_49Ql9Hf3gxZIp-ekK-gdNTZREQJNwaC_jurIcHMAZjxBmQbCIHTq7HMVhRK9R4WR4v0M1_pEtPqecmAQO1E8c6pLXFO7TBULdEf-ks5mDfDmfXoRI064i0azB2YgrVjlzRDC0gvCs13vTQ";

    #[test]
    fn round_trip_and_binding() {
        let key = SealKey::new("fam", 3, &[9; 32]);
        let a = seal(&key, "source:a", b"pw").unwrap();
        let b = seal(&key, "source:a", b"pw").unwrap();
        assert_ne!(a, b, "a fresh salt per seal");
        assert_eq!(epoch_of(&a), Some(3));
        assert_eq!(&*open(&key, "source:a", &a).unwrap(), b"pw");
        assert_eq!(open(&key, "source:b", &a), Err(SealError::Open));
        let other_family = SealKey::new("fam2", 3, &[9; 32]);
        assert_eq!(open(&other_family, "source:a", &a), Err(SealError::Open));
        let other_key = SealKey::new("fam", 3, &[8; 32]);
        assert_eq!(open(&other_key, "source:a", &a), Err(SealError::Open));
        let next = SealKey::new("fam", 4, &[9; 32]);
        assert_eq!(
            open(&next, "source:a", &a),
            Err(SealError::Epoch { found: 3, have: 4 })
        );
    }

    /// A box of an older version still opens (BUG-482).
    #[test]
    fn a_container_of_an_older_version_opens() {
        let key = SealKey::new("fam", 3, &[9; 32]);
        assert!(
            open(&key, "push", OLD_SEALED)
                .unwrap()
                .starts_with(b"{\"v\":1")
        );
        assert_eq!(open(&key, "other", OLD_SEALED), Err(SealError::Open));
    }

    /// SUB-048: the same key and container are in `PushTextTests.swift`, whose
    /// decoder is written in Swift. A change of the format breaks both.
    #[test]
    fn the_container_of_the_ios_extension_opens() {
        let key = SealKey::new("fam", 3, &[9; 32]);
        let hex = |b: &[u8]| b.iter().map(|x| format!("{x:02x}")).collect::<String>();
        assert_eq!(hex(key.context_key("push").as_ref()), IOS_KEY);
        assert_eq!(
            std::str::from_utf8(&open(&key, "push", IOS_SEALED).unwrap()).unwrap(),
            r#"{"v":1,"kind":"download","title":"Завантаження готове","body":"Big Buck Bunny: a title long enough for more than one block of the cipher"}"#
        );
    }

    #[test]
    fn tampering_and_garbage_are_refused() {
        let key = SealKey::new("fam", 1, &[1; 32]);
        let sealed = seal(&key, "c", b"secret").unwrap();
        let mut raw = parse(&sealed).unwrap().1;
        let last = raw.len() - 1;
        raw[last] ^= 1;
        let tampered = format!("{PREFIX}1.{}", URL_SAFE_NO_PAD.encode(raw));
        assert_eq!(open(&key, "c", &tampered), Err(SealError::Open));
        for bad in ["", "sb1.", "sb1.x.AAAA", "sb1.1.AAAA", "plain", "sb1.1.!!"] {
            assert!(!is_sealed(bad), "{bad}");
        }
        assert_eq!(
            seal(&key, "c", &[0; MAX_SECRET_LEN + 1]),
            Err(SealError::TooLong)
        );
        assert!(!format!("{key:?}").contains("ikm"));
    }

    #[test]
    fn large_payloads_seal_within_their_own_limit() {
        let key = SealKey::new("fam", 1, &[3; 32]);
        let big = vec![b'x'; MAX_SECRET_LEN * 8];
        assert_eq!(seal(&key, "c", &big), Err(SealError::TooLong));
        let sealed = seal_large(&key, "setup:k1", &big).unwrap();
        assert!(sealed.len() <= MAX_LARGE_SEALED_LEN);
        assert_eq!(open(&key, "setup:k1", &sealed), Err(SealError::Malformed));
        assert_eq!(&*open_large(&key, "setup:k1", &sealed).unwrap(), &big[..]);
        assert_eq!(open_large(&key, "setup:k2", &sealed), Err(SealError::Open));
        let max = seal_large(&key, "c", &vec![0; MAX_LARGE_LEN]).unwrap();
        assert!(max.len() <= MAX_LARGE_SEALED_LEN, "{}", max.len());
        assert_eq!(
            seal_large(&key, "c", &vec![0; MAX_LARGE_LEN + 1]),
            Err(SealError::TooLong)
        );
    }

    #[test]
    fn empty_secret_seals() {
        let key = SealKey::new("fam", 1, &[2; 32]);
        let sealed = seal(&key, "c", b"").unwrap();
        assert!(open(&key, "c", &sealed).unwrap().is_empty());
    }
}
