// SPDX-License-Identifier: MPL-2.0
//! AniDB clients (META-011): the UDP API with the user's own account and
//! the HTTP API, both under AniDB's rules (research 03 §3.2, §4.3,
//! ADR-NNNN-anidb-account).
//!
//! - [`udp`]: `FILE` by ed2k + size → anime, episode and release group.
//!   Needs the user's AniDB account ([`AnidbAccount`]), runs only on the
//!   user's media server or desktop, never through our backend: AniDB
//!   counts limits per client and account, so one central client asking
//!   for everyone would be banned. A queue sends at most one packet every
//!   four seconds; a ban (`555`) or an outage (`6xx`) pauses the client
//!   for everyone until it is over.
//! - [`http`]: anime metadata (`request=anime`) with hard caching (a week,
//!   never the same anime twice a day) and the title dump
//!   ([`titles`]) downloaded at most once a day.
//!
//! [`ClientId`] is the client name and version AniDB registered for us;
//! AniDB refuses unregistered clients. The credentials of the user are
//! never logged, never part of cache keys and never leave the device
//! except in the `AUTH` packet to AniDB.

pub mod http;
pub mod titles;
pub mod udp;

#[cfg(feature = "anidb-emulator")]
pub mod emulator;

use std::fmt;

/// Provider id in cache rows and `external_ids`.
pub const PROVIDER: &str = "anidb";

/// A client registered at AniDB (<https://anidb.net/software/add>): the
/// UDP API takes `client` + `clientver`, the HTTP API `client` +
/// `clientver` + `protover=1`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ClientId {
    /// Lower-case client name, as registered.
    pub name: String,
    /// Client version, as registered (an integer).
    pub version: u32,
}

/// Client name of Kinolune at AniDB. **Placeholder** until the owner
/// registers the client (the registration needs an AniDB account of the
/// project): AniDB answers `503`/`504` or an HTTP `<error>` to an
/// unregistered name, and the clients stop asking.
pub const CLIENT_NAME: &str = "kinolune";

/// Client version registered with [`CLIENT_NAME`].
pub const CLIENT_VERSION: u32 = 1;

impl Default for ClientId {
    fn default() -> Self {
        Self {
            name: CLIENT_NAME.to_owned(),
            version: CLIENT_VERSION,
        }
    }
}

/// The user's AniDB account (Settings → Metadata). Kept in the platform's
/// secure storage by the app; here only in memory. `Debug` never shows the
/// password.
#[derive(Clone, PartialEq, Eq)]
pub struct AnidbAccount {
    /// AniDB user name.
    pub username: String,
    password: String,
}

impl AnidbAccount {
    /// An account; `None` when either part is empty after trimming the
    /// name (passwords are taken as typed).
    pub fn new(username: &str, password: &str) -> Option<Self> {
        let username = username.trim();
        (!username.is_empty() && !password.is_empty()).then(|| Self {
            username: username.to_owned(),
            password: password.to_owned(),
        })
    }

    /// The password, for the `AUTH` packet only.
    pub(crate) fn password(&self) -> &str {
        &self.password
    }
}

impl fmt::Debug for AnidbAccount {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("AnidbAccount")
            .field("username", &self.username)
            .field("password", &"<redacted>")
            .finish()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn debug_hides_the_password() {
        let a = AnidbAccount::new(" user ", "s3cr&t").unwrap();
        let shown = format!("{a:?}");
        assert!(shown.contains("user"));
        assert!(!shown.contains("s3cr&t"));
        assert_eq!(a.username, "user");
    }

    #[test]
    fn empty_parts_are_no_account() {
        assert!(AnidbAccount::new("", "x").is_none());
        assert!(AnidbAccount::new("u", "").is_none());
    }
}
