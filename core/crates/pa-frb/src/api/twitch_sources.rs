// SPDX-License-Identifier: MPL-2.0
//! Where a Twitch VOD or recording plays from and where it resumes, for
//! Dart (TWI-015): [`CoreLibrary::twitch_sources`] over
//! `Catalog::twitch_sources` (a file on this device → a file in the home
//! network, own server first → the own server from outside → online while
//! Twitch keeps the VOD) and [`CoreLibrary::twitch_resume`] over
//! `Catalog::twitch_resume` (the newest position of the key and of the
//! keys linked to it, a recording and its VOD). Whether a network source
//! is reachable is the app's to say: it passes the sources it can reach
//! now; the others are left out.

use std::collections::HashMap;

use pa_catalog as c;

use crate::api::library::{CoreLibrary, CoreProgress, LibraryError, twitch_vod_key};

type Result<T> = std::result::Result<T, LibraryError>;

/// How the app reaches a network source now (`c::Reach`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoreTwitchReach {
    /// In the home network.
    Lan,
    /// From outside: iroh or a relay (the own server only).
    Remote,
}

/// A network source the app can reach now.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreSourceReach {
    /// `sources.id`.
    pub source_id: i64,
    pub reach: CoreTwitchReach,
}

/// Where a source plays from (`c::Route`), best first.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoreTwitchRoute {
    Device,
    Lan,
    Remote,
    Online,
}

/// One place a VOD or recording can be played from.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreTwitchSource {
    pub route: CoreTwitchRoute,
    /// The key the player reports its position under (`twitch:vod:<id>`
    /// or `twitch:rec:<stream_id>`): a linked recording offered for a VOD
    /// has the other key.
    pub play_key: String,
    /// Position in this source = position in the asked key + `offset_ms`.
    pub offset_ms: i64,
    /// `sources.id`; `None` online.
    pub source_id: Option<i64>,
    /// Path relative to the source root; `None` online.
    pub rel_path: Option<String>,
    /// Absolute path of a file on this device.
    pub local_path: Option<String>,
    /// The source is the user's own Kinolune server.
    pub on_server: bool,
}

impl From<c::TwitchSource> for CoreTwitchSource {
    fn from(s: c::TwitchSource) -> Self {
        Self {
            route: match s.route {
                c::Route::Device => CoreTwitchRoute::Device,
                c::Route::Lan => CoreTwitchRoute::Lan,
                c::Route::Remote => CoreTwitchRoute::Remote,
                c::Route::Online => CoreTwitchRoute::Online,
            },
            play_key: s.play_key.to_string(),
            offset_ms: s.offset_ms,
            source_id: s.source_id,
            rel_path: s.rel_path,
            local_path: s.local_path,
            on_server: s.on_server,
        }
    }
}

fn key_of(item_id: &str) -> Result<pa_model::MediaKey> {
    twitch_vod_key(item_id)
        .ok_or_else(|| LibraryError::new("invalid", "not a Twitch VOD or recording key"))
}

impl CoreLibrary {
    /// Where the VOD or recording `item_id` (`twitch:vod:<id>`,
    /// `twitch:rec:<stream_id>`) can be played from, best first. `reach`
    /// lists the network sources the app can reach now; files of the
    /// others are left out. `now_ms` decides whether Twitch still has the
    /// VOD.
    pub fn twitch_sources(
        &self,
        item_id: String,
        reach: Vec<CoreSourceReach>,
        now_ms: i64,
    ) -> Result<Vec<CoreTwitchSource>> {
        let key = key_of(&item_id)?;
        let reach: HashMap<i64, CoreTwitchReach> =
            reach.into_iter().map(|r| (r.source_id, r.reach)).collect();
        let reach_of = |id: i64, _kind: &str| match reach.get(&id) {
            Some(CoreTwitchReach::Lan) => c::Reach::Lan,
            Some(CoreTwitchReach::Remote) => c::Reach::Remote,
            None => c::Reach::Unreachable,
        };
        Ok(self
            .catalog()
            .twitch_sources(&key, &reach_of, now_ms)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    /// Where `item_id` resumes on the active profile, in its own timeline:
    /// the newest position stored under it or under a linked key (a
    /// recording and its VOD). `None`: nothing stored, watched, or the
    /// moment is before the key starts. `item_id` of the result is the
    /// asked key; `duration_ms` is 0 when the position came from the
    /// other timeline.
    pub fn twitch_resume(&self, item_id: String) -> Result<Option<CoreProgress>> {
        let key = key_of(&item_id)?;
        Ok(self.catalog().twitch_resume(&key)?.map(|r| CoreProgress {
            item_id,
            position_ms: i64::try_from(r.position_ms).unwrap_or(i64::MAX),
            duration_ms: r
                .duration_ms
                .and_then(|d| i64::try_from(d).ok())
                .unwrap_or(0),
            updated_at_ms: r.updated_at_ms,
            watched: false,
        }))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_other_keys() {
        assert!(key_of("movie:1").is_err());
        assert!(key_of("twitch:live:somebody").is_err());
        assert!(key_of("twitch:vod:123").is_ok());
        assert!(key_of("twitch:rec:456").is_ok());
    }
}
