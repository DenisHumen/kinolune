// SPDX-License-Identifier: MPL-2.0
//! Profiles, the parent PIN and the library status for the Apple TV app
//! (TV-011, LIB-012, ADR-0229).
//!
//! The same [`CoreLibraryBrowser`] that reads the library also picks the
//! profile, because the active profile lives in its database connection and
//! filters every list it returns. The surface is small on purpose: the TV
//! lists profiles, enters one, checks a PIN and reads the status of the
//! library. Creating and editing profiles stays in the phone and desktop
//! apps (the household syncs them).
//!
//! The rules are the core's (ADR-0055 amendment, ADR-0059, BUG-082):
//! a kid profile is entered without its own PIN; leaving a supervised
//! profile needs the parent PIN, which hands out a parent token; every PIN
//! check shares one wrong-PIN backoff kept in the database.

use pa_catalog as c;

use crate::library::CoreLibraryBrowser;

/// A profile as the profile picker shows it (never its PIN hash).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct LibraryProfile {
    pub id: i64,
    /// '' = the default name, localized by the app.
    pub name: String,
    /// Avatar reference chosen by the app (a palette index, an asset name).
    pub avatar: Option<String>,
    pub is_kid: bool,
    /// Entering this profile asks its PIN (not for a kid profile).
    pub has_pin: bool,
    /// A kid profile or one with a filter: leaving it needs the parent PIN
    /// while one exists.
    pub supervised: bool,
    /// Its PIN is a parent PIN (not supervised, with a PIN).
    pub parent: bool,
    /// Rating limit as a minimum viewer age.
    pub max_age: Option<u8>,
    /// Posters and backdrops are not shown to this profile.
    pub hide_artwork: bool,
}

impl From<c::Profile> for LibraryProfile {
    fn from(p: c::Profile) -> Self {
        Self {
            supervised: p.is_supervised(),
            parent: p.is_parent(),
            id: p.id,
            name: p.name,
            avatar: p.avatar,
            is_kid: p.is_kid,
            has_pin: p.has_pin,
            max_age: p.max_age,
            hide_artwork: p.hide_artwork,
        }
    }
}

/// The answer to a PIN.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PinCheck {
    pub ok: bool,
    /// A parent token when the PIN was a parent PIN: pass it to
    /// [`CoreLibraryBrowser::switch_profile`]. Kept in memory only.
    pub parent_token: Option<String>,
    /// The PIN was not checked: too many wrong PINs, wait.
    pub locked: bool,
    /// Wrong PINs since the last right one.
    pub failures: u32,
    /// Until when no PIN is checked (Unix ms).
    pub locked_until_ms: Option<i64>,
}

impl From<c::PinVerdict> for PinCheck {
    fn from(v: c::PinVerdict) -> Self {
        Self {
            ok: v.ok,
            parent_token: v.token,
            locked: v.locked,
            failures: v.attempts.failures,
            locked_until_ms: v.attempts.locked_until_ms,
        }
    }
}

/// Why a profile could not be entered.
#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum ProfileError {
    /// Leaving the active (supervised) profile needs the parent PIN: check it
    /// with [`CoreLibraryBrowser::verify_parent_pin`] and pass the token.
    #[error("the parent PIN is needed")]
    ParentPinNeeded,
    /// The PIN of the profile is wrong or missing.
    #[error("wrong PIN")]
    WrongPin,
    /// Too many wrong PINs: nothing is checked until `until_ms`.
    #[error("too many wrong PINs")]
    Locked { until_ms: i64 },
    #[error("no such profile")]
    NotFound,
    #[error("profiles failed: {details}")]
    Failed { details: String },
}

impl From<c::Error> for ProfileError {
    fn from(e: c::Error) -> Self {
        match e {
            c::Error::NotFound(_) => Self::NotFound,
            other => Self::Failed {
                details: other.to_string(),
            },
        }
    }
}

/// A source of the library and its last scan, for the status screen.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct LibrarySourceStatus {
    pub id: i64,
    pub name: String,
    /// `local`, `smb`, …
    pub kind: String,
    /// Root URI without credentials.
    pub uri: String,
    pub last_scan_started_at_ms: Option<i64>,
    /// `None` while a scan runs or after one was cut short.
    pub last_scan_finished_at_ms: Option<i64>,
    /// The last connection or scan error (secrets masked).
    pub last_error: Option<String>,
    pub last_error_at_ms: Option<i64>,
}

impl From<c::SourceScan> for LibrarySourceStatus {
    fn from(s: c::SourceScan) -> Self {
        Self {
            id: s.source.id,
            name: s.source.name,
            kind: s.source.kind,
            uri: s.source.uri,
            last_scan_started_at_ms: s.started_at_ms,
            last_scan_finished_at_ms: s.finished_at_ms,
            last_error: s.last_error,
            last_error_at_ms: s.last_error_at_ms,
        }
    }
}

/// What the status screen («Состояние») shows about the library. Counts
/// are what the active profile sees.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct LibraryStatus {
    /// Path of the database file.
    pub database_path: String,
    pub movies: u32,
    pub shows: u32,
    pub sources: Vec<LibrarySourceStatus>,
}

fn count(n: usize) -> u32 {
    u32::try_from(n).unwrap_or(u32::MAX)
}

#[uniffi::export]
impl CoreLibraryBrowser {
    /// Every profile, in the household's order.
    pub fn profiles(&self) -> Result<Vec<LibraryProfile>, ProfileError> {
        Ok(self
            .catalog
            .profiles()?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    /// The active profile (the last one used, after a restart).
    pub fn active_profile(&self) -> Result<LibraryProfile, ProfileError> {
        Ok(self.catalog.active_profile()?.into())
    }

    /// `true` if some profile has a parent PIN: only then are supervised
    /// profiles locked in, and only then can App Lock be turned on.
    pub fn has_parent_pin(&self) -> Result<bool, ProfileError> {
        Ok(self.catalog.profiles()?.iter().any(c::Profile::is_parent))
    }

    /// Enters profile `id`. `pin` is its own PIN (not asked for a kid
    /// profile); `parent_token` comes from [`Self::verify_parent_pin`] when
    /// the active profile is supervised. Lists read after this follow the
    /// new profile's filters; the parent token ends.
    pub fn switch_profile(
        &self,
        id: i64,
        pin: Option<String>,
        parent_token: Option<String>,
    ) -> Result<LibraryProfile, ProfileError> {
        let profiles = self.catalog.profiles()?;
        let target = profiles
            .iter()
            .find(|p| p.id == id)
            .ok_or(ProfileError::NotFound)?;
        let active = self.catalog.active_profile()?;
        let leaves_guarded = target.id != active.id
            && !target.is_parent()
            && active.is_supervised()
            && profiles.iter().any(c::Profile::is_parent);
        // The guard first, as the core checks it first, so a wrong parent
        // token is not counted as a wrong PIN of the target.
        if leaves_guarded
            && self
                .catalog
                .authorize_parent(parent_token.as_deref())
                .is_err()
        {
            return Err(ProfileError::ParentPinNeeded);
        }
        if target.has_pin && !target.is_kid && pin.is_none() {
            // A missing PIN is not a try: it would count as a wrong one.
            return Err(ProfileError::WrongPin);
        }
        match self
            .catalog
            .switch_profile(id, pin.as_deref(), parent_token.as_deref())
        {
            Ok(p) => Ok(p.into()),
            Err(c::Error::Denied(_)) => {
                let a = self.catalog.pin_attempts()?;
                if let Some(until_ms) = a.locked_until_ms {
                    Err(ProfileError::Locked { until_ms })
                } else if target.has_pin && !target.is_kid {
                    Err(ProfileError::WrongPin)
                } else {
                    Err(ProfileError::ParentPinNeeded)
                }
            }
            Err(e) => Err(e.into()),
        }
    }

    /// Checks a parent PIN (the PIN of any profile that is not supervised).
    /// A right one returns a parent token.
    pub fn verify_parent_pin(&self, pin: String) -> Result<PinCheck, ProfileError> {
        Ok(self.catalog.verify_parent_pin(&pin)?.into())
    }

    /// Checks the PIN of profile `id`; with `or_parent` a parent PIN is
    /// right too (App Lock: the active profile's PIN or a parent's).
    pub fn verify_profile_pin(
        &self,
        id: i64,
        pin: String,
        or_parent: bool,
    ) -> Result<PinCheck, ProfileError> {
        Ok(self.catalog.verify_profile_pin(id, &pin, or_parent)?.into())
    }

    /// The wrong-PIN backoff now (a PIN pad shows the countdown).
    pub fn pin_attempts(&self) -> Result<PinCheck, ProfileError> {
        let a = self.catalog.pin_attempts()?;
        Ok(PinCheck {
            ok: false,
            parent_token: None,
            locked: a.locked(),
            failures: a.failures,
            locked_until_ms: a.locked_until_ms,
        })
    }

    /// `true` while `parent_token` is the current parent token, or while the
    /// active profile needs none (its time starts over). Settings of a
    /// supervised profile stay locked until this is `true`.
    pub fn parent_authorized(&self, parent_token: Option<String>) -> Result<bool, ProfileError> {
        match self.catalog.authorize_parent(parent_token.as_deref()) {
            Ok(()) => Ok(true),
            Err(c::Error::Denied(_)) => Ok(false),
            Err(e) => Err(e.into()),
        }
    }

    /// Ends the parent elevation (Settings locked again, the app left).
    pub fn end_parent_session(&self) {
        self.catalog.end_parent_session();
    }

    /// The status screen: database path, what the active profile sees and
    /// the last scan of each source. Only reads; reachability is the last
    /// scan's error, the TV does not probe the sources itself.
    pub fn status(&self) -> Result<LibraryStatus, ProfileError> {
        Ok(LibraryStatus {
            database_path: self.catalog.path().to_string_lossy().into_owned(),
            movies: count(self.catalog.movies()?.len()),
            shows: count(self.catalog.shows()?.len()),
            sources: self
                .catalog
                .source_scans()?
                .into_iter()
                .map(Into::into)
                .collect(),
        })
    }
}
