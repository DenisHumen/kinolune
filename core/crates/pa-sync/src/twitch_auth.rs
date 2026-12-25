// SPDX-License-Identifier: MPL-2.0
//! Twitch sign-in on all of the family's devices (TWI-045, ADR-0205).
//!
//! One token pair per profile, in the last-writer-wins register
//! `twitch_auth/<profile>`:
//!
//! - `twitch_auth.set {profile, user_id, login, secret}`: the account and
//!   its pair, `secret` sealed with the family key ([`crate::seal`],
//!   context `twitch-auth:<profile>:<user_id>`). The device that signed in
//!   or refreshed the pair publishes it; the others take it.
//! - `twitch_auth.clear {profile, user_id}`: "sign out on all devices",
//!   the tombstone; every device deletes its copy.
//! - `twitch_auth.device {profile, device, active}`: whether a device takes
//!   the shared sign-in. "Sign out on this device" (or on a device chosen
//!   in Devices) writes `false`; only a sign-in on that device writes `true`
//!   again.
//!
//! Tokens are never in an op, the outbox, a journal or a log in clear text:
//! the validator refuses a `secret` that is not a container and ids that do
//! not have the form of Twitch ids, and `Debug` of [`SharedAccount`] does
//! not print the container. Shared folders (SYNC-007) never get the `set`
//! op at all ([`crate::folder::for_folder`]); the cloud journal, sealed as a
//! whole with the family key, does ([`crate::folder::for_sealed`]).
//!
//! What a device does after a sync round is [`plan`]: take the pair, delete
//! its copy, rotate it after a device was revoked (BUG-045), or nothing. The
//! token handling itself (refresh, the race of the single-use refresh token) is `pa_twitch::TwitchAuth` with its
//! `TokenSync` hook.
//!
//! ```
//! use pa_sync::seal::SealKey;
//! use pa_sync::twitch_auth::{self, Action};
//!
//! let conn = pa_library::open_in_memory().unwrap();
//! let key = SealKey::new("fam", 1, &[7; 32]);
//! let mut phone = pa_sync::Replica::new("phone").unwrap();
//! let mut tv = pa_sync::Replica::new("tv").unwrap();
//! let body = twitch_auth::set_op(&key, "default", "141981764", "twitchdev", br#"{"a":1}"#)
//!     .unwrap();
//! let op = phone.record(&conn, body, 1_764_000_000_000).unwrap();
//! assert!(!serde_json::to_string(&op).unwrap().contains(r#"{"a":1}"#));
//! tv.receive(&op, 1_764_000_000_100).unwrap();
//! match twitch_auth::plan(tv.state(), &key, "default", "tv", false).unwrap() {
//!     Action::Adopt { login, tokens, .. } => {
//!         assert_eq!(login, "twitchdev");
//!         assert_eq!(&*tokens, br#"{"a":1}"#);
//!     }
//!     other => panic!("{other:?}"),
//! }
//! ```

use std::fmt;

use zeroize::Zeroizing;

use crate::Error;
use crate::op::OpBody;
use crate::seal::{self, SealError, SealKey};
use crate::state::{Stamp, SyncState};

/// Longest Twitch user id accepted (they are decimal numbers).
pub const MAX_USER_ID_LEN: usize = 32;
/// Longest Twitch login (Twitch allows 4–25; older accounts may be shorter).
pub const MAX_LOGIN_LEN: usize = 25;

/// The shared account in the register: who is signed in and the sealed
/// pair. `Debug` prints the account, never the container.
#[derive(Clone, PartialEq, Eq)]
pub struct SharedAccount {
    pub user_id: String,
    pub login: String,
    /// The sealed token pair (`sb1.…`).
    pub sealed: String,
}

impl fmt::Debug for SharedAccount {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("SharedAccount")
            .field("user_id", &self.user_id)
            .field("login", &self.login)
            .finish_non_exhaustive()
    }
}

/// A Twitch user id: 1–32 ASCII digits.
pub fn check_user_id(user_id: &str) -> Result<(), Error> {
    if (1..=MAX_USER_ID_LEN).contains(&user_id.len()) && user_id.bytes().all(|b| b.is_ascii_digit())
    {
        Ok(())
    } else {
        Err(Error::Invalid("twitch user id"))
    }
}

/// A Twitch login: 1–25 of `[a-z0-9_]` (Twitch logins are lower case).
/// Tokens (30 characters) do not fit, so none can hide here.
pub fn check_login(login: &str) -> Result<(), Error> {
    let ok = (1..=MAX_LOGIN_LEN).contains(&login.len())
        && login
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_');
    if ok {
        Ok(())
    } else {
        Err(Error::Invalid("twitch login"))
    }
}

/// [`check_user_id`] and [`check_login`].
pub fn check_account(user_id: &str, login: &str) -> Result<(), Error> {
    check_user_id(user_id)?;
    check_login(login)
}

/// Context of the seal key of a profile's pair: a container moved into
/// another profile or account does not open.
pub fn context(profile: &str, user_id: &str) -> String {
    format!("twitch-auth:{profile}:{user_id}")
}

/// Seals a token pair (the opaque payload of `pa_twitch::SharedTokens`).
pub fn seal_tokens(
    key: &SealKey,
    profile: &str,
    user_id: &str,
    payload: &[u8],
) -> Result<String, SealError> {
    seal::seal(key, &context(profile, user_id), payload)
}

/// Opens the pair of a shared account of `profile`.
pub fn open_tokens(
    key: &SealKey,
    profile: &str,
    account: &SharedAccount,
) -> Result<Zeroizing<Vec<u8>>, SealError> {
    seal::open(key, &context(profile, &account.user_id), &account.sealed)
}

/// `twitch_auth.set` with the pair sealed for `profile` and `user_id`.
/// Fails on an invalid account before anything is sealed.
pub fn set_op(
    key: &SealKey,
    profile: &str,
    user_id: &str,
    login: &str,
    payload: &[u8],
) -> Result<OpBody, Error> {
    check_account(user_id, login)?;
    let secret = seal_tokens(key, profile, user_id, payload).map_err(|_| Error::Invalid("seal"))?;
    Ok(OpBody::TwitchAuthSet {
        profile: profile.to_owned(),
        user_id: user_id.to_owned(),
        login: login.to_owned(),
        secret,
    })
}

/// `twitch_auth.clear`: "sign out on all devices".
pub fn clear_op(profile: &str, user_id: &str) -> OpBody {
    OpBody::TwitchAuthClear {
        profile: profile.to_owned(),
        user_id: user_id.to_owned(),
    }
}

/// `twitch_auth.device`: whether `device` takes the shared sign-in.
pub fn device_op(profile: &str, device: &str, active: bool) -> OpBody {
    OpBody::TwitchAuthDevice {
        profile: profile.to_owned(),
        device: device.to_owned(),
        active,
    }
}

/// How a device came to have no family any more
/// (`lan::service::SyncLibrary::leave`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Left {
    /// This device is out: the user left the family here, or another device
    /// removed it. The family goes on without it, so what it only shared
    /// with the family is no longer its own.
    Removed,
    /// The user removed the last other device: this one keeps everything,
    /// and what the removed one knew has to change (BUG-045).
    Alone,
}

/// What a device does with its own copy after a sync round.
pub enum Action {
    /// Nothing to do: no shared sign-in, or nothing for this device.
    Nothing,
    /// Take this pair (sign in, or a fresher pair after a refresh
    /// elsewhere). `tokens` is the opened payload; `stamp` the register's.
    Adopt {
        user_id: String,
        login: String,
        tokens: Zeroizing<Vec<u8>>,
        stamp: Stamp,
    },
    /// Delete the local copy without revoking it: signed out on all
    /// devices (`everywhere`, already revoked) or on this one from here or
    /// from another device.
    Forget { everywhere: bool },
    /// The pair is sealed with another epoch of the family key: a device
    /// was revoked meanwhile and has opened this pair before (BUG-045). A
    /// device that has a pair rotates it first (`pa_twitch::TwitchAuth::
    /// rotate`: the refresh spends the token the revoked device knows) and
    /// publishes the new pair sealed with the new key ([`set_op`]); the
    /// others wait for that and take it. `epoch` is this device's key
    /// epoch, so a device rotates once per epoch even when its publish did
    /// not go out (it then only seals its pair again). The register is in
    /// memory only: after a restart it may be empty, so the app also keeps
    /// the key its own pair was last shared under.
    Rotate { epoch: u32 },
}

impl fmt::Debug for Action {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Nothing => f.write_str("Nothing"),
            Self::Adopt {
                user_id,
                login,
                stamp,
                ..
            } => f
                .debug_struct("Adopt")
                .field("user_id", user_id)
                .field("login", login)
                .field("stamp", stamp)
                .finish_non_exhaustive(),
            Self::Forget { everywhere } => f
                .debug_struct("Forget")
                .field("everywhere", everywhere)
                .finish(),
            Self::Rotate { epoch } => f.debug_struct("Rotate").field("epoch", epoch).finish(),
        }
    }
}

/// Whether `device` takes the shared sign-in of `profile` (absent: yes).
pub fn device_allows(state: &SyncState, profile: &str, device: &str) -> bool {
    state
        .twitch_auth_devices
        .get(&(profile.to_owned(), device.to_owned()))
        .is_none_or(|r| r.value)
}

/// The live shared account of `profile`, if signed in.
pub fn shared_account<'a>(state: &'a SyncState, profile: &str) -> Option<&'a SharedAccount> {
    state.twitch_auth.get(profile)?.value.as_ref()
}

/// What `device` does with its copy (`has_local`: it has tokens now).
/// A container that does not open with this family key for another reason
/// than its epoch is an error (tampered with, or another family).
pub fn plan(
    state: &SyncState,
    key: &SealKey,
    profile: &str,
    device: &str,
    has_local: bool,
) -> Result<Action, SealError> {
    if !device_allows(state, profile, device) {
        return Ok(if has_local {
            Action::Forget { everywhere: false }
        } else {
            Action::Nothing
        });
    }
    let Some(reg) = state.twitch_auth.get(profile) else {
        return Ok(Action::Nothing);
    };
    let Some(account) = &reg.value else {
        return Ok(if has_local {
            Action::Forget { everywhere: true }
        } else {
            Action::Nothing
        });
    };
    match open_tokens(key, profile, account) {
        Ok(tokens) => Ok(Action::Adopt {
            user_id: account.user_id.clone(),
            login: account.login.clone(),
            tokens,
            stamp: reg.stamp.clone(),
        }),
        Err(SealError::Epoch { .. }) => Ok(Action::Rotate { epoch: key.epoch() }),
        Err(e) => Err(e),
    }
}

/// One device in the Devices list (TWI-045).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DeviceSignIn {
    pub device: String,
    /// Signed in with the shared account now.
    pub active: bool,
}

/// The devices that said whether they take the shared sign-in of
/// `profile`, with whether it is active on them: the account is live and
/// the device's flag is `true`.
pub fn devices(state: &SyncState, profile: &str) -> Vec<DeviceSignIn> {
    let live = shared_account(state, profile).is_some();
    state
        .twitch_auth_devices
        .iter()
        .filter(|((p, _), _)| p == profile)
        .map(|((_, device), reg)| DeviceSignIn {
            device: device.clone(),
            active: live && reg.value,
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::Replica;

    const T0: i64 = 1_764_000_000_000;

    fn key() -> SealKey {
        SealKey::new("fam", 1, &[5; 32])
    }

    #[test]
    fn validator_refuses_tokens_in_clear() {
        let ok = set_op(&key(), "default", "141981764", "twitchdev", b"pair").unwrap();
        assert!(ok.validate().is_ok());
        let clear = OpBody::TwitchAuthSet {
            profile: "default".into(),
            user_id: "141981764".into(),
            login: "twitchdev".into(),
            secret: "2gbdx6oar67tqtcmt49t3wpcgycthx".into(),
        };
        assert!(clear.validate().is_err(), "a token must be sealed");
        for (user, login) in [
            ("2gbdx6oar67tqtcmt49t3wpcgycthx", "twitchdev"),
            ("141981764", "2gbdx6oar67tqtcmt49t3wpcgycthx"),
            ("", "a"),
            ("12", "Upper"),
            ("12", ""),
        ] {
            assert!(check_account(user, login).is_err(), "{user} {login}");
        }
        assert!(clear_op("default", "nope").validate().is_err());
        assert!(device_op("default", "", false).validate().is_err());
        assert!(device_op("default", "tv", false).validate().is_ok());
    }

    #[test]
    fn set_and_clear_share_one_register() {
        let set = set_op(&key(), "default", "1", "a", b"x").unwrap();
        assert_eq!(set.register(), clear_op("default", "1").register());
        assert_ne!(
            device_op("default", "tv", true).register(),
            device_op("default", "phone", true).register()
        );
    }

    #[test]
    fn plan_follows_the_register_and_the_device_flag() {
        let conn = pa_library::open_in_memory().unwrap();
        let mut a = Replica::new("phone").unwrap();
        let k = key();
        assert!(matches!(
            plan(a.state(), &k, "default", "tv", true).unwrap(),
            Action::Nothing
        ));
        a.record(&conn, set_op(&k, "default", "1", "a", b"pair").unwrap(), T0)
            .unwrap();
        a.record(&conn, device_op("default", "phone", true), T0)
            .unwrap();
        assert!(matches!(
            plan(a.state(), &k, "default", "tv", false).unwrap(),
            Action::Adopt { .. }
        ));
        a.record(&conn, device_op("default", "tv", false), T0 + 1)
            .unwrap();
        assert!(matches!(
            plan(a.state(), &k, "default", "tv", true).unwrap(),
            Action::Forget { everywhere: false }
        ));
        assert_eq!(
            devices(a.state(), "default"),
            vec![
                DeviceSignIn {
                    device: "phone".into(),
                    active: true
                },
                DeviceSignIn {
                    device: "tv".into(),
                    active: false
                },
            ]
        );
        a.record(&conn, clear_op("default", "1"), T0 + 2).unwrap();
        assert!(matches!(
            plan(a.state(), &k, "default", "phone", true).unwrap(),
            Action::Forget { everywhere: true }
        ));
        assert!(devices(a.state(), "default").iter().all(|d| !d.active));
        let next = SealKey::new("fam", 2, &[5; 32]);
        a.record(
            &conn,
            set_op(&k, "default", "1", "a", b"p2").unwrap(),
            T0 + 3,
        )
        .unwrap();
        assert!(matches!(
            plan(a.state(), &next, "default", "phone", true).unwrap(),
            Action::Rotate { epoch: 2 }
        ));
        let other = SealKey::new("fam2", 1, &[5; 32]);
        assert!(plan(a.state(), &other, "default", "phone", true).is_err());
    }

    #[test]
    fn debug_never_prints_the_container() {
        let k = key();
        let sealed = seal_tokens(&k, "default", "1", b"pair").unwrap();
        let account = SharedAccount {
            user_id: "1".into(),
            login: "a".into(),
            sealed: sealed.clone(),
        };
        assert!(!format!("{account:?}").contains(&sealed));
        let action = Action::Adopt {
            user_id: "1".into(),
            login: "a".into(),
            tokens: Zeroizing::new(b"pair".to_vec()),
            stamp: (
                crate::Hlc {
                    wall_ms: 1,
                    counter: 0,
                    device: "a".into(),
                },
                crate::OpId::new_v7(),
            ),
        };
        assert!(!format!("{action:?}").contains("pair\""));
    }
}
