// SPDX-License-Identifier: MPL-2.0
//! A one-time channel between a new device and a family through a service
//! nobody trusts (SUB-043, ADR-0263 §3).
//!
//! The two sides swap one-time X25519 keys; each direction has a
//! ChaCha20-Poly1305 key of its own (HKDF-SHA256), and every box names its
//! step. The service in between sees the public halves and lengths. It could
//! put keys of its own in the middle: that is why the caller hashes both
//! public keys into what the user compares on the two screens before
//! anything of value goes through.

use chacha20poly1305::aead::{Aead, KeyInit, Payload};
use chacha20poly1305::{ChaCha20Poly1305, Nonce};
use hkdf::Hkdf;
use sha2::Sha256;
use x25519_dalek::{PublicKey, StaticSecret};
use zeroize::Zeroizing;

use crate::codec::{self, Transcript};
use crate::{Error, Result};

const NONCE_LEN: usize = 12;

/// A one-time key of one side. No `Debug`.
pub struct ChannelKey(StaticSecret);

impl ChannelKey {
    /// A random key.
    pub fn generate() -> Result<Self> {
        Ok(Self(StaticSecret::from(codec::random::<32>()?)))
    }

    /// The key all holders of `secret` make for `context`: the devices of a
    /// family answer a request as one.
    pub fn derive(secret: &[u8; 32], context: &[&[u8]]) -> Self {
        let mut info = Transcript::new("kinolune.join-away.key.v1");
        for part in context {
            info.put(part);
        }
        let mut key = Zeroizing::new([0u8; 32]);
        Hkdf::<Sha256>::new(None, secret)
            .expand(info.bytes(), key.as_mut())
            .expect("32 bytes is a valid HKDF length");
        Self(StaticSecret::from(*key))
    }

    /// The half to send.
    pub fn public(&self) -> [u8; 32] {
        PublicKey::from(&self.0).to_bytes()
    }

    /// The channel with the holder of `theirs`; `side` is this one, `id` the
    /// request both speak about. Fails on a low-order key.
    pub fn open(&self, side: Side, theirs: &[u8; 32], id: &[u8]) -> Result<Channel> {
        let shared = self.0.diffie_hellman(&PublicKey::from(*theirs));
        if !shared.was_contributory() {
            return Err(Error::Invalid("peer key"));
        }
        let ours = self.public();
        let (asker, answerer) = match side {
            Side::Asker => (&ours, theirs),
            Side::Answerer => (theirs, &ours),
        };
        let mut about = Transcript::new("kinolune.join-away.v1");
        about.put(id).put(asker).put(answerer);
        let hash = codec::sha256(about.bytes());
        let hk = Hkdf::<Sha256>::new(Some(&hash), shared.as_bytes());
        let key = |label: &[u8]| {
            let mut key = Zeroizing::new([0u8; 32]);
            hk.expand(label, key.as_mut())
                .expect("32 bytes is a valid HKDF length");
            key
        };
        Ok(Channel {
            side,
            hash,
            asker: key(b"asker"),
            answerer: key(b"answerer"),
        })
    }
}

/// Which side of the channel a device is.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Side {
    /// The new device.
    Asker,
    /// The family.
    Answerer,
}

/// See the module. No `Debug`: it holds keys.
pub struct Channel {
    side: Side,
    hash: [u8; 32],
    asker: Zeroizing<[u8; 32]>,
    answerer: Zeroizing<[u8; 32]>,
}

impl Channel {
    fn cipher(&self, from: Side) -> ChaCha20Poly1305 {
        let key = match from {
            Side::Asker => &self.asker,
            Side::Answerer => &self.answerer,
        };
        ChaCha20Poly1305::new_from_slice(key.as_ref()).expect("32-byte key")
    }

    fn about(&self, step: &str) -> Transcript {
        let mut t = Transcript::new("kinolune.join-away.box.v1");
        t.put(&self.hash).put_str(step);
        t
    }

    /// Seals `plain` of this side for `step`.
    pub fn seal(&self, step: &str, plain: &[u8]) -> Result<Vec<u8>> {
        let nonce = codec::random::<NONCE_LEN>()?;
        let sealed = self
            .cipher(self.side)
            .encrypt(
                &Nonce::from(nonce),
                Payload {
                    msg: plain,
                    aad: self.about(step).bytes(),
                },
            )
            .map_err(|_| Error::Invalid("encryption"))?;
        Ok([nonce.as_slice(), &sealed].concat())
    }

    /// Opens a box of the other side for `step`.
    pub fn unseal(&self, step: &str, sealed: &[u8]) -> Result<Zeroizing<Vec<u8>>> {
        let Some((nonce, sealed)) = sealed.split_first_chunk::<NONCE_LEN>() else {
            return Err(Error::Invalid("box"));
        };
        let from = match self.side {
            Side::Asker => Side::Answerer,
            Side::Answerer => Side::Asker,
        };
        self.cipher(from)
            .decrypt(
                &Nonce::from(*nonce),
                Payload {
                    msg: sealed,
                    aad: self.about(step).bytes(),
                },
            )
            .map(Zeroizing::new)
            .map_err(|_| Error::BadSignature("box"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn pair(id: &[u8]) -> (Channel, Channel) {
        let (a, b) = (
            ChannelKey::generate().unwrap(),
            ChannelKey::generate().unwrap(),
        );
        (
            a.open(Side::Asker, &b.public(), id).unwrap(),
            b.open(Side::Answerer, &a.public(), id).unwrap(),
        )
    }

    #[test]
    fn both_sides_read_each_other_and_nobody_else_does() {
        let (new, family) = pair(b"one");
        let sealed = new.seal("reveal", b"MacBook Air").unwrap();
        assert_eq!(*family.unseal("reveal", &sealed).unwrap(), b"MacBook Air");
        assert!(!sealed.windows(7).any(|w| w == b"MacBook"));
        // Another step, the own box sent back, another request, damage.
        assert!(family.unseal("pair", &sealed).is_err());
        assert!(new.unseal("reveal", &sealed).is_err());
        assert!(pair(b"one").1.unseal("reveal", &sealed).is_err());
        let mut bad = sealed.clone();
        *bad.last_mut().unwrap() ^= 1;
        assert!(family.unseal("reveal", &bad).is_err());
        assert!(family.unseal("reveal", b"short").is_err());
        let back = family.seal("no", b"").unwrap();
        assert!(new.unseal("no", &back).unwrap().is_empty());
    }

    #[test]
    fn a_family_answers_as_one() {
        let one = ChannelKey::derive(&[1; 32], &[b"c", b"k"]);
        assert_eq!(
            one.public(),
            ChannelKey::derive(&[1; 32], &[b"c", b"k"]).public()
        );
        for other in [
            ChannelKey::derive(&[2; 32], &[b"c", b"k"]),
            ChannelKey::derive(&[1; 32], &[b"ck"]),
            ChannelKey::derive(&[1; 32], &[b"d", b"k"]),
        ] {
            assert_ne!(one.public(), other.public());
        }
    }

    #[test]
    fn a_low_order_key_is_refused() {
        let key = ChannelKey::generate().unwrap();
        assert!(key.open(Side::Asker, &[0; 32], b"").is_err());
    }
}
