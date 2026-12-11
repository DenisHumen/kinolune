// SPDX-License-Identifier: MPL-2.0
//! A Twitch stream watched on another device (TWI-038): the `tw` message,
//! sans-IO.
//!
//! The device that plays a live Twitch stream (a TV, a computer) sends
//! [`TwitchWatchAction::Watching`] to the family at start and again every
//! [`RESEND_MS`] while it plays: the app's state JSON (channel login and id,
//! title, the stream's latency) sealed with the family key for the context
//! `tw:<sender device>`. A phone with the app open shows «На “ТВ” идёт
//! <канал> — Открыть чат» and connects to the chat by itself: no token ever
//! travels, the TV forwards nothing. [`TwitchWatchAction::Ended`] closes it;
//! a `Watching` older than [`TTL_MS`] counts as ended (the TV went quiet).
//! [`TwitchWatchAction::Link`] carries a link the TV user picked «Открыть
//! на телефоне» for (TWI-037), to one device or to all;
//! [`TwitchWatchAction::Sent`] tells the TV that the phone posted a chat
//! message, so the «Отправлено» bubble shows there too (TWI-039).
//!
//! Like `pb.*`, `input` and `music`, the frames are ephemeral: relays fan
//! them out once per stamp and never store them; a phone that connects
//! later learns the stream from the next resend. The state itself is
//! opaque here (`v: 1`, see `docs/api/sync-protocol.md`).

use serde::{Deserialize, Serialize};
use zeroize::Zeroizing;

use crate::Error;
use crate::hlc::{Hlc, is_valid_device_id};
use crate::seal::{self, SealError, SealKey};

/// Largest state payload (the app's JSON), in bytes.
pub const MAX_STATE_LEN: usize = 4 * 1024;

/// A watching device resends its state this often.
pub const RESEND_MS: u64 = 10_000;

/// A `Watching` state older than this is over (three resends missed).
pub const TTL_MS: u64 = 3 * RESEND_MS;

/// What a `tw` frame says.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TwitchWatchAction {
    /// This device plays the stream in the state now.
    Watching,
    /// This device stopped playing a live stream.
    Ended,
    /// A link to open on the phone (the state holds it).
    Link,
    /// The phone posted a chat message to the stream this device plays:
    /// show the «Отправлено» bubble here too (TWI-039).
    Sent,
    /// An action of a newer version; ignored.
    #[serde(other)]
    Other,
}

/// `tw`: one frame of a watched Twitch stream.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TwitchWatchFrame {
    pub action: TwitchWatchAction,
    /// When it was sent; `hlc.device` is the sender.
    pub hlc: Hlc,
    /// The one device it is for; absent: every device of the family.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub to: Option<String>,
    /// The app's state, sealed for `tw:<hlc.device>` ([`seal_state`]).
    pub sealed: String,
}

impl TwitchWatchFrame {
    /// Checks the ids and that the state is sealed and not too long.
    pub fn validate(&self) -> Result<(), Error> {
        if !is_valid_device_id(&self.hlc.device) {
            return Err(Error::Invalid("device id"));
        }
        if let Some(to) = &self.to
            && !is_valid_device_id(to)
        {
            return Err(Error::Invalid("device id"));
        }
        if !seal::is_sealed_up_to(&self.sealed, MAX_STATE_LEN) {
            return Err(Error::Invalid("twitch watch state"));
        }
        Ok(())
    }

    /// Whether `device` should read it: for every device or for it, and
    /// not its own frame.
    pub fn is_for(&self, device: &str) -> bool {
        self.hlc.device != device && self.to.as_deref().is_none_or(|to| to == device)
    }
}

/// The seal context of the states of `device`.
pub fn context(device: &str) -> String {
    format!("tw:{device}")
}

/// Seals the state JSON `device` sends; longer than [`MAX_STATE_LEN`] fails.
pub fn seal_state(key: &SealKey, device: &str, state: &str) -> Result<String, SealError> {
    seal::seal_up_to(key, &context(device), state.as_bytes(), MAX_STATE_LEN)
}

/// The state JSON of `frame`.
pub fn open_state(key: &SealKey, frame: &TwitchWatchFrame) -> Result<Zeroizing<String>, SealError> {
    let bytes = seal::open_up_to(
        key,
        &context(&frame.hlc.device),
        &frame.sealed,
        MAX_STATE_LEN,
    )?;
    let text = std::str::from_utf8(&bytes).map_err(|_| SealError::Malformed)?;
    Ok(Zeroizing::new(text.to_owned()))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn hlc(device: &str) -> Hlc {
        Hlc {
            wall_ms: 10_000,
            counter: 0,
            device: device.into(),
        }
    }

    fn key() -> SealKey {
        SealKey::new("fam1", 1, &[7; 32])
    }

    fn frame(device: &str, to: Option<&str>) -> TwitchWatchFrame {
        TwitchWatchFrame {
            action: TwitchWatchAction::Watching,
            hlc: hlc(device),
            to: to.map(str::to_owned),
            sealed: seal_state(&key(), device, r#"{"v":1,"login":"cozy"}"#).unwrap(),
        }
    }

    #[test]
    fn the_state_opens_with_the_family_key_only() {
        let f = frame("tv", None);
        f.validate().unwrap();
        assert_eq!(
            &*open_state(&key(), &f).unwrap(),
            r#"{"v":1,"login":"cozy"}"#
        );
        let other = SealKey::new("fam1", 2, &[8; 32]);
        assert!(open_state(&other, &f).is_err());
        // Sealed for the sender: a relay cannot pass it off as another's.
        let moved = TwitchWatchFrame {
            hlc: hlc("laptop"),
            ..f
        };
        assert!(open_state(&key(), &moved).is_err());
    }

    #[test]
    fn addressing() {
        assert!(frame("tv", None).is_for("phone"));
        assert!(!frame("tv", None).is_for("tv"));
        assert!(frame("tv", Some("phone")).is_for("phone"));
        assert!(!frame("tv", Some("phone")).is_for("laptop"));
    }

    #[test]
    fn bad_frames_are_refused() {
        let mut f = frame("tv", None);
        f.sealed = "plain text".into();
        assert!(f.validate().is_err());
        assert!(frame("bad id!", None).validate().is_err());
        assert!(frame("tv", Some("bad id!")).validate().is_err());
        let long = "x".repeat(MAX_STATE_LEN + 1);
        assert!(seal_state(&key(), "tv", &long).is_err());
    }

    #[test]
    fn newer_actions_are_kept_as_other() {
        let f = frame("tv", None);
        let mut json = serde_json::to_value(&f).unwrap();
        json["action"] = "replay".into();
        let back: TwitchWatchFrame = serde_json::from_value(json).unwrap();
        assert_eq!(back.action, TwitchWatchAction::Other);
    }
}
