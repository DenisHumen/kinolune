// SPDX-License-Identifier: MPL-2.0
//! A device of the family as a remote for another (UI-050): the `remote`
//! message, sans-IO.
//!
//! A device that plays a title tells the family what its player does
//! ([`RemoteAction::State`]: title, position, playing or paused, volume) at
//! once when it changes and every [`RESEND_MS`]; [`RemoteAction::Ended`] when
//! the player closes. A phone shows a remote for it and sends
//! [`RemoteAction::Command`] frames to that one device: pause, seek, arrows,
//! back, volume.
//!
//! What is in a state or a command is opaque here: the app writes and reads
//! its JSON (`v: 1`, `docs/api/sync-protocol.md` §7.8), sealed with the
//! family key ([`crate::seal`]). The seal is bound to everything a relay
//! could change ([`context`]): the action, the sender, the addressee and the
//! stamp. So an old command cannot be sent again as a new one, and a command
//! older than [`COMMAND_TTL_MS`] is not executed: a button pressed while the
//! TV was away does nothing when it comes back.
//!
//! Like `pb.*` and `music`, the frames are ephemeral: relays fan them out
//! once per stamp and never store them. Only devices of the family can seal
//! a command; whether a device obeys is its own setting.
//!
//! ```
//! use pa_sync::hlc::Hlc;
//! use pa_sync::remote::{RemoteAction, RemoteFrame};
//! use pa_sync::seal::SealKey;
//!
//! let key = SealKey::new("fam1", 1, &[7; 32]);
//! let hlc = Hlc { wall_ms: 1, counter: 0, device: "phone".into() };
//! let body = r#"{"v":1,"do":"pause"}"#;
//! let frame = RemoteFrame::seal(&key, RemoteAction::Command, hlc, Some("tv"), body).unwrap();
//! frame.validate().unwrap();
//! assert_eq!(&*frame.open(&key).unwrap(), body);
//! ```

use serde::{Deserialize, Serialize};
use zeroize::Zeroizing;

use crate::Error;
use crate::hlc::{Hlc, is_valid_device_id};
use crate::seal::{self, SealError, SealKey};

/// Largest state or command (the app's JSON), in bytes.
pub const MAX_BODY_LEN: usize = 4 * 1024;

/// A playing device resends its state this often.
pub const RESEND_MS: u64 = 5_000;

/// A state older than this is over (three resends missed).
pub const STATE_TTL_MS: u64 = 3 * RESEND_MS;

/// A command older than this is not executed.
pub const COMMAND_TTL_MS: u64 = 10_000;

/// What a `remote` frame says.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum RemoteAction {
    /// What the sender's player does now.
    State,
    /// The sender's player closed.
    Ended,
    /// Do this ([`RemoteFrame::to`] is the device that does it).
    Command,
    /// An action of a newer version; ignored.
    #[serde(other)]
    Other,
}

impl RemoteAction {
    fn tag(self) -> &'static str {
        match self {
            Self::State => "state",
            Self::Ended => "ended",
            Self::Command => "command",
            Self::Other => "other",
        }
    }
}

/// `remote`: one frame of a remote control.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RemoteFrame {
    pub action: RemoteAction,
    /// When it was sent; `hlc.device` is the sender.
    pub hlc: Hlc,
    /// The one device it is for; absent: every device of the family (not
    /// allowed for a command).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub to: Option<String>,
    /// The app's JSON, sealed for [`context`].
    pub sealed: String,
}

impl RemoteFrame {
    /// A frame with `body` sealed; longer than [`MAX_BODY_LEN`] fails.
    pub fn seal(
        key: &SealKey,
        action: RemoteAction,
        hlc: Hlc,
        to: Option<&str>,
        body: &str,
    ) -> Result<Self, SealError> {
        let sealed = seal::seal_up_to(
            key,
            &context(action, &hlc, to),
            body.as_bytes(),
            MAX_BODY_LEN,
        )?;
        Ok(Self {
            action,
            hlc,
            to: to.map(str::to_owned),
            sealed,
        })
    }

    /// The JSON inside.
    pub fn open(&self, key: &SealKey) -> Result<Zeroizing<String>, SealError> {
        let context = context(self.action, &self.hlc, self.to.as_deref());
        let bytes = seal::open_up_to(key, &context, &self.sealed, MAX_BODY_LEN)?;
        let text = std::str::from_utf8(&bytes).map_err(|_| SealError::Malformed)?;
        Ok(Zeroizing::new(text.to_owned()))
    }

    /// Checks the ids, that a command names its device and that the body is
    /// sealed and not too long.
    pub fn validate(&self) -> Result<(), Error> {
        if !is_valid_device_id(&self.hlc.device)
            || self.to.as_deref().is_some_and(|to| !is_valid_device_id(to))
        {
            return Err(Error::Invalid("device id"));
        }
        if self.action == RemoteAction::Command && self.to.is_none() {
            return Err(Error::Invalid("remote command for nobody"));
        }
        if !seal::is_sealed_up_to(&self.sealed, MAX_BODY_LEN) {
            return Err(Error::Invalid("remote body"));
        }
        Ok(())
    }

    /// Whether `device` should read it: for every device or for it, and
    /// not its own frame.
    pub fn is_for(&self, device: &str) -> bool {
        self.hlc.device != device && self.to.as_deref().is_none_or(|to| to == device)
    }

    /// Whether it still counts at `now_ms` (the cluster time). A stamp of
    /// the future is a clock that runs ahead: taken as now.
    pub fn is_fresh(&self, now_ms: u64) -> bool {
        let ttl = match self.action {
            RemoteAction::Command => COMMAND_TTL_MS,
            _ => STATE_TTL_MS,
        };
        now_ms.saturating_sub(self.hlc.wall_ms) < ttl
    }
}

/// What the body is sealed for: every field a relay could change.
pub fn context(action: RemoteAction, hlc: &Hlc, to: Option<&str>) -> String {
    format!(
        "remote:{}:{}:{}.{}:{}",
        action.tag(),
        hlc.device,
        hlc.wall_ms,
        hlc.counter,
        to.unwrap_or("*"),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    fn hlc(device: &str, wall_ms: u64) -> Hlc {
        Hlc {
            wall_ms,
            counter: 0,
            device: device.into(),
        }
    }

    fn key() -> SealKey {
        SealKey::new("fam1", 1, &[7; 32])
    }

    fn command(to: &str) -> RemoteFrame {
        RemoteFrame::seal(
            &key(),
            RemoteAction::Command,
            hlc("phone", 10_000),
            Some(to),
            r#"{"v":1,"do":"pause"}"#,
        )
        .unwrap()
    }

    #[test]
    fn nothing_a_relay_changes_opens() {
        let f = command("tv");
        f.validate().unwrap();
        assert_eq!(&*f.open(&key()).unwrap(), r#"{"v":1,"do":"pause"}"#);
        for changed in [
            RemoteFrame {
                hlc: hlc("phone", 99_000),
                ..f.clone()
            },
            RemoteFrame {
                hlc: hlc("laptop", 10_000),
                ..f.clone()
            },
            RemoteFrame {
                to: Some("other-tv".into()),
                ..f.clone()
            },
            RemoteFrame {
                action: RemoteAction::State,
                ..f.clone()
            },
        ] {
            assert!(changed.open(&key()).is_err(), "{changed:?}");
        }
        assert!(f.open(&SealKey::new("fam1", 2, &[8; 32])).is_err());
    }

    #[test]
    fn old_commands_do_not_count() {
        let f = command("tv");
        assert!(f.is_fresh(10_000 + COMMAND_TTL_MS - 1));
        assert!(!f.is_fresh(10_000 + COMMAND_TTL_MS));
        assert!(f.is_fresh(9_000), "the phone's clock runs ahead");
    }

    #[test]
    fn a_command_names_its_device() {
        let mut f = command("tv");
        assert!(f.is_for("tv"));
        assert!(!f.is_for("laptop"));
        assert!(!f.is_for("phone"));
        f.to = None;
        assert!(f.validate().is_err());
        assert!(command("bad id!").validate().is_err());
        let mut plain = command("tv");
        plain.sealed = r#"{"do":"pause"}"#.into();
        assert!(plain.validate().is_err());
        let long = "x".repeat(MAX_BODY_LEN + 1);
        assert!(RemoteFrame::seal(&key(), RemoteAction::State, hlc("tv", 1), None, &long).is_err());
    }

    #[test]
    fn newer_actions_are_kept_as_other() {
        let mut json = serde_json::to_value(command("tv")).unwrap();
        json["action"] = "cast".into();
        let back: RemoteFrame = serde_json::from_value(json).unwrap();
        assert_eq!(back.action, RemoteAction::Other);
    }
}
