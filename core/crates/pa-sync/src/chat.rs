// SPDX-License-Identifier: MPL-2.0
//! TWI-053: the history of Twitch chat over the home network: the `chat`
//! message, sans-IO.
//!
//! Two devices compare what they have and send each other what is missing;
//! what the body says is the business of the library
//! (`pa_catalog::chat_history`). Here a body is packed, padded and sealed
//! with the family key for the context `lan-chat:<sender>`, so a hub or a
//! server that passes it on reads nothing.
//!
//! Like `music`, the frames are ephemeral: relays fan them out once per
//! stamp and never store them. A lost one is found by the next comparison.
//! Older builds do not know the type and drop it.

use serde::{Deserialize, Serialize};
use zeroize::Zeroizing;

use crate::Error;
use crate::hlc::{Hlc, is_valid_device_id};
use crate::pages::{pack, unpack};
use crate::seal::{self, SealError, SealKey};

/// Largest body, in bytes.
pub const MAX_BODY_LEN: usize = 120 * 1024;
/// Largest body, packed: a little more than one that does not pack at all.
const MAX_PACKED_LEN: usize = MAX_BODY_LEN + 4096;

/// `chat`: one frame about the history of chat.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ChatFrame {
    /// When it was sent; `hlc.device` is the sender.
    pub hlc: Hlc,
    /// The one device it is for; absent: every device of the family.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub to: Option<String>,
    /// The body ([`seal_body`]).
    pub sealed: String,
}

impl ChatFrame {
    /// Checks the ids and that the body is sealed and not too long.
    pub fn validate(&self) -> Result<(), Error> {
        if !is_valid_device_id(&self.hlc.device)
            || self.to.as_deref().is_some_and(|to| !is_valid_device_id(to))
        {
            return Err(Error::Invalid("device id"));
        }
        if !seal::is_sealed_up_to(&self.sealed, MAX_PACKED_LEN) {
            return Err(Error::Invalid("chat body"));
        }
        Ok(())
    }

    /// Whether `device` should read it: for every device or for it, and not
    /// its own frame.
    pub fn is_for(&self, device: &str) -> bool {
        self.hlc.device != device && self.to.as_deref().is_none_or(|to| to == device)
    }
}

fn context(device: &str) -> String {
    format!("lan-chat:{device}")
}

/// Seals a body `device` sends; longer than [`MAX_BODY_LEN`] fails.
pub fn seal_body(key: &SealKey, device: &str, body: &str) -> Result<String, SealError> {
    if body.len() > MAX_BODY_LEN {
        return Err(SealError::TooLong);
    }
    let packed = pack(body.as_bytes()).map_err(|_| SealError::TooLong)?;
    seal::seal_up_to(key, &context(device), &packed, MAX_PACKED_LEN)
}

/// The body of `frame`.
pub fn open_body(key: &SealKey, frame: &ChatFrame) -> Result<Zeroizing<String>, SealError> {
    let packed = seal::open_up_to(
        key,
        &context(&frame.hlc.device),
        &frame.sealed,
        MAX_PACKED_LEN,
    )?;
    let plain = unpack(&packed, MAX_BODY_LEN).ok_or(SealError::Malformed)?;
    let text = std::str::from_utf8(&plain).map_err(|_| SealError::Malformed)?;
    Ok(Zeroizing::new(text.to_owned()))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::proto::{Message, encode};

    fn key(epoch: u32) -> SealKey {
        SealKey::new("fam1", epoch, &[7; 32])
    }

    fn frame(device: &str, to: Option<&str>, body: &str) -> ChatFrame {
        ChatFrame {
            hlc: Hlc {
                wall_ms: 10_000,
                counter: 0,
                device: device.into(),
            },
            to: to.map(str::to_owned),
            sealed: seal_body(&key(1), device, body).unwrap(),
        }
    }

    #[test]
    fn a_body_opens_with_the_family_key_as_its_senders() {
        let f = frame("tv", None, "hello test");
        f.validate().unwrap();
        assert!(!f.sealed.contains("hello"));
        assert_eq!(&*open_body(&key(1), &f).unwrap(), "hello test");
        assert!(open_body(&key(2), &f).is_err());
        assert!(open_body(&SealKey::new("fam1", 1, &[8; 32]), &f).is_err());
        let moved = ChatFrame {
            hlc: Hlc {
                device: "pc".into(),
                ..f.hlc.clone()
            },
            ..f
        };
        assert!(open_body(&key(1), &moved).is_err());
    }

    #[test]
    fn addressing_and_bad_frames() {
        assert!(frame("tv", None, "x").is_for("phone"));
        assert!(!frame("tv", None, "x").is_for("tv"));
        assert!(!frame("tv", Some("phone"), "x").is_for("laptop"));
        assert!(frame("tv", Some("bad id!"), "x").validate().is_err());
        let mut f = frame("tv", None, "x");
        f.sealed = "plain".into();
        assert!(f.validate().is_err());
    }

    #[test]
    fn the_largest_body_fits_a_frame() {
        // Bytes that do not pack: base64 of random data is the worst text.
        let mut raw = vec![0u8; MAX_BODY_LEN];
        getrandom::fill(&mut raw).unwrap();
        let body: String = raw.iter().map(|b| char::from(33 + b % 90)).collect();
        let f = frame("tv", Some("phone"), &body);
        assert!(encode(&Message::Chat(f.clone())).is_ok());
        assert_eq!(&*open_body(&key(1), &f).unwrap(), body.as_str());
        assert!(seal_body(&key(1), "tv", &format!("{body}x")).is_err());
    }
}
