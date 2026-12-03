// SPDX-License-Identifier: MPL-2.0
//! Where a Twitch VOD or recording plays from, and where it resumes
//! (TWI-015, 06 §5.2).
//!
//! **Keys.** A VOD is `twitch:vod:<video_id>` online and as a downloaded
//! file alike, so its position follows it between the two. Our own live
//! recording is `twitch:rec:<stream_id>`; once Twitch publishes the VOD of
//! that broadcast, the recording is linked to it with an offset
//! (`twitch_assets.offset_rec_to_vod_ms`: VOD position = recording
//! position + offset, [`pa_library::twitch::link_recording`]) and the
//! position carries over in both directions. Live has no position: "now
//! watching channel X" is `twitch:live:<login>` in the playback session
//! (TWI-038).
//!
//! **Sources** ([`Catalog::twitch_sources`]), best first:
//!
//! 1. a file on this device (a local folder);
//! 2. a file on the user's server, or another share, in the home network;
//! 3. a file on the user's server reached from outside (iroh, a relay);
//! 4. online on Twitch, while the VOD is still there.
//!
//! The files are the saved Twitch files of the archive (`twitch_assets`)
//! and the files of library sources whose name carries the id the way the
//! archive names them (`… [v<video_id>].mkv`, `… [s<stream_id>].mkv`) —
//! that is how a VOD downloaded on the server shows up on a TV that has the
//! server as a source. Whether a network source is reachable, and how, is
//! for the caller to say ([`Reach`]): the app knows it from discovery and
//! the connection it holds.
//!
//! **Resume** ([`Catalog::twitch_resume`]): the newest position among the
//! key and the keys linked to it, in the key's own timeline;
//! [`TwitchSource::position_ms`] turns it into the position in the chosen
//! file. [`Catalog::save_twitch_progress`] stores a linked recording's
//! position under its VOD too, so a device that has only the VOD (online)
//! continues where the recording stopped.

use std::collections::HashSet;

use pa_library::rusqlite::{Connection, params};
use pa_library::twitch as lib;
use pa_model::{MediaKey, VideoAvailability};

use crate::items::{local_path, relative};
use crate::progress::profile;
use crate::{Catalog, Error};

/// `sources.kind` of the user's own Kinolune server (pa-sources).
const SERVER_KIND: &str = "kinolune";
/// `sources.kind` of archive folders (pa-twitch-archive), always local.
const ARCHIVE_KIND: &str = "twitch_archive";

/// How a network source can be reached right now. The app decides it from
/// discovery (mDNS, the address answered) and the route it holds.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Reach {
    /// In the home network.
    Lan,
    /// From outside: iroh or a relay.
    Remote,
    /// Not reachable; its files are not offered.
    Unreachable,
}

/// Where a source plays from, best first.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Route {
    /// A file on this device.
    Device,
    /// A file in the home network (own server first).
    Lan,
    /// A file on the own server from outside (iroh).
    Remote,
    /// Twitch itself.
    Online,
}

/// One place a VOD or recording can be played from.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TwitchSource {
    pub route: Route,
    /// What is played: the key the player reports its position under. A
    /// linked recording offered for a VOD (or the other way round) has the
    /// other key.
    pub play_key: MediaKey,
    /// Position in this source = position in the asked key + `offset_ms`.
    pub offset_ms: i64,
    /// `files.source_id` / `files.id`; `None` for [`Route::Online`].
    pub source_id: Option<i64>,
    pub file_id: Option<i64>,
    /// Path relative to the source root.
    pub rel_path: Option<String>,
    /// Absolute path for a file on this device.
    pub local_path: Option<String>,
    /// The source is the user's own Kinolune server.
    pub on_server: bool,
}

impl TwitchSource {
    /// Position in this source of `position_ms` in the asked key; `None`
    /// when the moment is not in it (a recording that started later).
    pub fn position_ms(&self, position_ms: u64) -> Option<u64> {
        u64::try_from(
            i64::try_from(position_ms)
                .ok()?
                .checked_add(self.offset_ms)?,
        )
        .ok()
    }
}

/// Where a title resumes, in the timeline of the asked key.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TwitchResume {
    pub position_ms: u64,
    pub duration_ms: Option<u64>,
    pub updated_at_ms: i64,
    /// The key the position was stored under (the asked one or a linked
    /// one).
    pub from: MediaKey,
}

/// Id in a file name as the archive writes it: `[v123]` (VOD) or `[s123]`
/// (recording), the last one in the name.
fn id_in_name(path: &str, open: &str) -> Option<String> {
    let name = path.rsplit(['/', '\\']).next().unwrap_or(path);
    let at = name.rfind(open)?;
    let rest = &name[at + open.len()..];
    let id = &rest[..rest.find(']')?];
    (!id.is_empty() && !id.starts_with('0') && id.bytes().all(|b| b.is_ascii_digit()))
        .then(|| id.to_owned())
}

/// A file found for a key, before it is routed.
struct Found {
    file_id: i64,
    source_id: i64,
    path: String,
    source_kind: String,
    uri: String,
    play_key: MediaKey,
    offset_ms: i64,
    /// A saved Twitch file (preferred to a name match within a route).
    asset: bool,
}

/// Recordings of a broadcast linked to a VOD: `(video_id, offset)`.
fn link_of_recording(conn: &Connection, stream_id: &str) -> Result<Option<(String, i64)>, Error> {
    let mut stmt = conn.prepare_cached(
        "SELECT video_id, offset_rec_to_vod_ms FROM twitch_assets
         WHERE kind = 'recording' AND stream_id = ?1
           AND video_id IS NOT NULL AND offset_rec_to_vod_ms IS NOT NULL
         ORDER BY id LIMIT 1",
    )?;
    let mut rows = stmt.query_map([stream_id], |r| Ok((r.get(0)?, r.get(1)?)))?;
    Ok(rows.next().transpose()?)
}

/// Recordings linked to a VOD: `(stream_id, offset)`.
fn links_of_vod(conn: &Connection, video_id: &str) -> Result<Vec<(String, i64)>, Error> {
    let mut stmt = conn.prepare_cached(
        "SELECT DISTINCT stream_id, offset_rec_to_vod_ms FROM twitch_assets
         WHERE kind = 'recording' AND video_id = ?1
           AND stream_id IS NOT NULL AND offset_rec_to_vod_ms IS NOT NULL
         ORDER BY stream_id",
    )?;
    let rows = stmt.query_map([video_id], |r| Ok((r.get(0)?, r.get(1)?)))?;
    Ok(rows.collect::<Result<_, _>>()?)
}

const FILE_COLUMNS: &str = "f.id, f.source_id, f.path, s.kind, s.uri";

/// Present files of `key` itself: saved Twitch files and library files
/// named with its id.
fn files_of(
    conn: &Connection,
    key: &MediaKey,
    offset_ms: i64,
    out: &mut Vec<Found>,
) -> Result<(), Error> {
    let (kind, id, open) = match key {
        MediaKey::TwitchVod { video_id } => ("vod", video_id, "[v"),
        MediaKey::TwitchRecording { stream_id } => ("recording", stream_id, "[s"),
        _ => return Ok(()),
    };
    let column = if kind == "vod" {
        "video_id"
    } else {
        "stream_id"
    };
    let mut push =
        |r: &pa_library::rusqlite::Row<'_>, asset: bool| -> pa_library::rusqlite::Result<()> {
            out.push(Found {
                file_id: r.get(0)?,
                source_id: r.get(1)?,
                path: r.get(2)?,
                source_kind: r.get(3)?,
                uri: r.get(4)?,
                play_key: key.clone(),
                offset_ms,
                asset,
            });
            Ok(())
        };
    let mut stmt = conn.prepare_cached(&format!(
        "SELECT {FILE_COLUMNS} FROM twitch_assets a
         JOIN files f ON f.id = a.file_id AND f.missing_since_ms IS NULL
         JOIN sources s ON s.id = f.source_id AND s.enabled = 1
         WHERE a.kind = ?1 AND a.{column} = ?2
         ORDER BY f.id"
    ))?;
    let mut rows = stmt.query(params![kind, id])?;
    while let Some(r) = rows.next()? {
        push(r, true)?;
    }
    // Library files (a VOD the server downloaded, seen through the server
    // source): the name carries the id. `instr` keeps `[` literal.
    let needle = format!("{open}{id}]");
    let mut stmt = conn.prepare_cached(&format!(
        "SELECT {FILE_COLUMNS} FROM files f
         JOIN sources s ON s.id = f.source_id AND s.enabled = 1
         WHERE s.kind <> '{ARCHIVE_KIND}' AND f.missing_since_ms IS NULL
           AND instr(f.path, ?1) > 0
           AND f.id NOT IN (SELECT file_id FROM twitch_assets)
         ORDER BY f.id"
    ))?;
    let mut rows = stmt.query([&needle])?;
    while let Some(r) = rows.next()? {
        let path: String = r.get(2)?;
        if id_in_name(&path, open).as_deref() == Some(id.as_str()) {
            push(r, false)?;
        }
    }
    Ok(())
}

/// Whether Twitch still has the VOD: not marked deleted and, for a past
/// broadcast with a known channel, not past its deletion date. An unknown
/// VOD (opened by a link) is offered.
fn online(conn: &Connection, video_id: &str, now_ms: i64) -> Result<bool, Error> {
    let Some(v) = lib::video(conn, video_id)? else {
        return Ok(true);
    };
    if v.availability == VideoAvailability::Deleted {
        return Ok(false);
    }
    let Some(s) = lib::streamer(conn, &v.user_id)? else {
        return Ok(true);
    };
    Ok(
        lib::vod_expires_at_ms(v.video_type, s.broadcaster_type, v.published_at_ms)
            .is_none_or(|at| now_ms < at),
    )
}

fn vod_key(video_id: &str) -> MediaKey {
    MediaKey::TwitchVod {
        video_id: video_id.to_owned(),
    }
}

fn rec_key(stream_id: &str) -> MediaKey {
    MediaKey::TwitchRecording {
        stream_id: stream_id.to_owned(),
    }
}

/// The keys whose position counts for `key`: `(key, offset)` with
/// position in `key` = position in that key + offset.
fn linked_keys(conn: &Connection, key: &MediaKey) -> Result<Vec<(MediaKey, i64)>, Error> {
    let mut keys = vec![(key.clone(), 0)];
    match key {
        MediaKey::TwitchVod { video_id } => {
            for (stream_id, offset) in links_of_vod(conn, video_id)? {
                keys.push((rec_key(&stream_id), offset));
            }
        }
        MediaKey::TwitchRecording { stream_id } => {
            if let Some((video_id, offset)) = link_of_recording(conn, stream_id)? {
                keys.push((vod_key(&video_id), -offset));
            }
        }
        _ => {}
    }
    Ok(keys)
}

fn check_key(key: &MediaKey) -> Result<(), Error> {
    if matches!(
        key,
        MediaKey::TwitchVod { .. } | MediaKey::TwitchRecording { .. }
    ) && key.is_valid()
    {
        Ok(())
    } else {
        Err(Error::Invalid(format!("twitch key {key}")))
    }
}

impl Catalog {
    /// Where the VOD or recording `key` can be played from, best first
    /// (see the module docs): files on this device, files in the home
    /// network (own server first), files on the own server from outside,
    /// then Twitch while it still has the VOD. `reach` tells for a network
    /// source (`sources.id`, `sources.kind`) whether and how it can be
    /// reached; its files are left out when [`Reach::Unreachable`].
    ///
    /// # Errors
    ///
    /// [`Error::Invalid`] for a key that is not a Twitch VOD or recording.
    pub fn twitch_sources(
        &self,
        key: &MediaKey,
        reach: &dyn Fn(i64, &str) -> Reach,
        now_ms: i64,
    ) -> Result<Vec<TwitchSource>, Error> {
        check_key(key)?;
        let conn = self.lock();
        let mut found = Vec::new();
        // The same moment in the other key: position there = position in
        // `key` - offset of `linked_keys` (which maps the other way).
        let linked = linked_keys(&conn, key)?;
        for (k, offset) in &linked {
            files_of(&conn, k, -offset, &mut found)?;
        }
        let mut seen = HashSet::new();
        let mut out: Vec<(Route, bool, bool, bool, TwitchSource)> = Vec::new();
        for f in found {
            if !seen.insert(f.file_id) {
                continue;
            }
            let rel = relative(&f.path);
            let local = local_path(&f.uri, &rel);
            let on_server = f.source_kind == SERVER_KIND;
            let route = if local.is_some() {
                Route::Device
            } else {
                match reach(f.source_id, &f.source_kind) {
                    Reach::Lan => Route::Lan,
                    // Only the own server is reached from outside (iroh);
                    // a share elsewhere is the user's to mount.
                    Reach::Remote if on_server => Route::Remote,
                    Reach::Remote | Reach::Unreachable => continue,
                }
            };
            let same_key = f.play_key == *key;
            out.push((
                route,
                !on_server,
                !same_key,
                !f.asset,
                TwitchSource {
                    route,
                    play_key: f.play_key,
                    offset_ms: f.offset_ms,
                    source_id: Some(f.source_id),
                    file_id: Some(f.file_id),
                    rel_path: Some(rel),
                    local_path: local,
                    on_server,
                },
            ));
        }
        // Online: the VOD itself, or the VOD a recording is linked to.
        for (k, offset) in &linked {
            if let MediaKey::TwitchVod { video_id } = k
                && online(&conn, video_id, now_ms)?
            {
                out.push((
                    Route::Online,
                    true,
                    k != key,
                    true,
                    TwitchSource {
                        route: Route::Online,
                        play_key: k.clone(),
                        offset_ms: -offset,
                        source_id: None,
                        file_id: None,
                        rel_path: None,
                        local_path: None,
                        on_server: false,
                    },
                ));
            }
        }
        // Stable: ties keep the file id order of the queries.
        out.sort_by_key(|(route, not_server, other_key, not_asset, _)| {
            (*route, *not_server, *other_key, *not_asset)
        });
        Ok(out.into_iter().map(|(.., s)| s).collect())
    }

    /// Where `key` resumes on the active profile: the newest position
    /// stored under it or under a linked key (a recording and its VOD),
    /// in `key`'s timeline. `None` when nothing is stored, the newest
    /// report marked it watched, or the moment is before `key` starts.
    ///
    /// # Errors
    ///
    /// [`Error::Invalid`] for a key that is not a Twitch VOD or recording.
    pub fn twitch_resume(&self, key: &MediaKey) -> Result<Option<TwitchResume>, Error> {
        check_key(key)?;
        let conn = self.lock();
        let profile_id = profile(&conn)?;
        let mut best: Option<(pa_model::PlaybackItem, i64)> = None;
        for (k, offset) in linked_keys(&conn, key)? {
            if let Some(p) = pa_library::progress::get(&conn, profile_id, &k)?
                && best
                    .as_ref()
                    .is_none_or(|(b, _)| p.updated_at_ms > b.updated_at_ms)
            {
                best = Some((p, offset));
            }
        }
        let Some((p, offset)) = best else {
            return Ok(None);
        };
        if p.watched {
            return Ok(None);
        }
        let shift = |v: u64| u64::try_from(i64::try_from(v).ok()?.checked_add(offset)?).ok();
        let Some(position_ms) = shift(p.position_ms) else {
            return Ok(None);
        };
        Ok(Some(TwitchResume {
            position_ms,
            duration_ms: if offset == 0 { p.duration_ms } else { None },
            updated_at_ms: p.updated_at_ms,
            from: p.media_key,
        }))
    }

    /// Stores a position report of a Twitch VOD or recording (as
    /// [`Catalog::save_key_progress`]) and, for a recording linked to its
    /// VOD, the same moment under the VOD: devices without the recording
    /// (a phone watching online) continue there. The VOD's duration is
    /// taken from the cache when known.
    ///
    /// # Errors
    ///
    /// [`Error::Invalid`] for a key that is not a Twitch VOD or recording.
    pub fn save_twitch_progress(
        &self,
        key: &MediaKey,
        position_ms: i64,
        duration_ms: i64,
        updated_at_ms: i64,
        watched: bool,
    ) -> Result<(), Error> {
        check_key(key)?;
        self.save_key_progress(key, position_ms, duration_ms, updated_at_ms, watched)?;
        let MediaKey::TwitchRecording { stream_id } = key else {
            return Ok(());
        };
        let (link, vod_duration) = {
            let conn = self.lock();
            match link_of_recording(&conn, stream_id)? {
                Some((video_id, offset)) => {
                    let d = lib::video(&conn, &video_id)?.map(|v| v.duration_ms);
                    (Some((video_id, offset)), d)
                }
                None => (None, None),
            }
        };
        let Some((video_id, offset)) = link else {
            return Ok(());
        };
        let position = position_ms.saturating_add(offset).max(0);
        let duration = vod_duration
            .and_then(|d| i64::try_from(d).ok())
            .unwrap_or_else(|| duration_ms.saturating_add(offset).max(0));
        self.save_key_progress(
            &vod_key(&video_id),
            position,
            duration,
            updated_at_ms,
            watched,
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ids_in_names() {
        assert_eq!(
            id_in_name("Twitch/streamer [1]/2026/Title [v2001].mkv", "[v").as_deref(),
            Some("2001")
        );
        assert_eq!(id_in_name("a [s41000].mp4", "[s").as_deref(), Some("41000"));
        assert_eq!(id_in_name("[v2001]/other.mkv", "[v"), None);
        assert_eq!(id_in_name("x [v0123].mkv", "[v"), None);
        assert_eq!(id_in_name("x [vabc].mkv", "[v"), None);
        assert_eq!(id_in_name("x [v12.mkv", "[v"), None);
    }

    #[test]
    fn positions_in_a_source() {
        let s = TwitchSource {
            route: Route::Online,
            play_key: vod_key("1"),
            offset_ms: -4_000,
            source_id: None,
            file_id: None,
            rel_path: None,
            local_path: None,
            on_server: false,
        };
        assert_eq!(s.position_ms(10_000), Some(6_000));
        assert_eq!(s.position_ms(1_000), None);
    }
}
