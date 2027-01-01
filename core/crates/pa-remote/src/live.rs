// SPDX-License-Identifier: MPL-2.0
//! A film of the server at a lower bit rate, made while it plays (SRV-031):
//!
//! ```text
//! /.kinolune-live/<kbps>-<audio>/Films/Dune (2021)/Dune.mkv/index.m3u8
//! /.kinolune-live/<kbps>-<audio>/Films/Dune (2021)/Dune.mkv/init.mp4
//! /.kinolune-live/<kbps>-<audio>/Films/Dune (2021)/Dune.mkv/12.m4s
//! ```
//!
//! `<audio>` is the position among the audio streams, `d` the default one;
//! `<audio>-s<n>` also keeps the subtitles at position `n`, if they are text.
//! The names are those of the server's HLS transcode (SRV-008), so a player
//! reads the playlist through the loopback proxy like any file. One quality
//! of a film is made at a time: the next one ends it, so a weak server does
//! not work twice.
//!
//! `/.kinolune-live/copy-d/…` is the film as it is, repacked for the system
//! player of an Apple TV (PLAY-APL-002): it opens HLS, not Matroska. Only a
//! film that loses nothing that way is made: its streams are copied, and it
//! has one audio track and no subtitles inside.

use std::collections::{HashMap, VecDeque};
use std::io::Read as _;
use std::sync::{Arc, Mutex, PoisonError};
use std::time::{Duration, Instant};

use pa_vfs::{ErrorKind, VfsError, VfsPath};

use crate::client::Client;
use crate::fill::{Body, Filling};
use crate::line::Line;
use crate::model::{ClientProfile, Playback, PlaybackMethod};
use crate::{Error, vfs_error};

/// First folder of the paths (not a library name: the tree never lists it).
pub const LIVE_DIR: &str = ".kinolune-live";
/// First part of a path of the film as it is.
const COPY: &str = "copy";
/// A segment of four seconds at the highest bit rate is far below. One of a
/// copied film lasts from keyframe to keyframe; the client reads no more.
const MAX_PIECE: u64 = 128 << 20;

/// What a path below [`LIVE_DIR`] names.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct LivePath {
    /// `None`: the film as it is, for the system player.
    pub kbps: Option<u32>,
    pub audio: Option<u32>,
    pub subtitle: Option<u32>,
    /// The film in the tree.
    pub film: VfsPath,
    /// `index.m3u8`, `init.mp4` or `<n>.m4s`.
    pub piece: String,
}

fn is_piece(name: &str) -> bool {
    matches!(name, "index.m3u8" | "init.mp4")
        || name
            .strip_suffix(".m4s")
            .is_some_and(|n| !n.is_empty() && n.len() < 8 && n.bytes().all(|b| b.is_ascii_digit()))
}

/// `None`: not such a path. A broken one is not found.
pub(crate) fn parse(path: &VfsPath) -> pa_vfs::Result<Option<LivePath>> {
    let Some(rest) = path
        .as_str()
        .strip_prefix('/')
        .and_then(|p| p.strip_prefix(LIVE_DIR))
        .and_then(|p| p.strip_prefix('/'))
    else {
        return Ok(None);
    };
    let parsed = || {
        let (quality, rest) = rest.split_once('/')?;
        let (film, piece) = rest.rsplit_once('/')?;
        let (kbps, tracks) = quality.split_once('-')?;
        let (audio, subtitle) = match tracks.split_once("-s") {
            Some((audio, n)) => (audio, Some(n.parse().ok()?)),
            None => (tracks, None),
        };
        Some(LivePath {
            kbps: match kbps {
                COPY => None,
                n => Some(n.parse().ok().filter(|k| *k > 0)?),
            },
            audio: match audio {
                "d" => None,
                n => Some(n.parse().ok()?),
            },
            subtitle,
            film: VfsPath::parse(&format!("/{film}")).ok()?,
            piece: is_piece(piece).then(|| piece.to_owned())?,
        })
    };
    parsed()
        .map(Some)
        .ok_or_else(|| VfsError::new(ErrorKind::NotFound, format!("{path}: not found")))
}

/// The playlist of `film` at `kbps`, with the audio stream `audio` and the
/// text of the subtitle stream `subtitle`.
///
/// # Errors
///
/// `film` cannot be part of a path.
pub fn live_path(
    film: &VfsPath,
    kbps: u32,
    audio: Option<u32>,
    subtitle: Option<u32>,
) -> pa_vfs::Result<VfsPath> {
    let audio = audio.map_or_else(|| "d".to_owned(), |a| a.to_string());
    let subtitle = subtitle.map_or_else(String::new, |n| format!("-s{n}"));
    VfsPath::parse(&format!(
        "/{LIVE_DIR}/{kbps}-{audio}{subtitle}/{}/index.m3u8",
        film.as_str().trim_start_matches('/')
    ))
}

/// The playlist of `film` as it is, for the system player of Apple.
///
/// # Errors
///
/// `film` cannot be part of a path.
pub fn system_path(film: &VfsPath) -> pa_vfs::Result<VfsPath> {
    VfsPath::parse(&format!(
        "/{LIVE_DIR}/{COPY}-d/{}/index.m3u8",
        film.as_str().trim_start_matches('/')
    ))
}

/// Whether the system player gets everything the film has.
fn complete(playback: &Playback) -> bool {
    playback.method == PlaybackMethod::Remux
        && playback.audio_streams.is_some_and(|n| n <= 1)
        && playback.subtitle_streams == Some(0)
}

/// Bit rate (none: the film as it is), audio and subtitle stream.
type Quality = (Option<u32>, Option<u32>, Option<u32>);

/// The transcodes this device asked for, one of each film.
#[derive(Debug, Default)]
pub(crate) struct Live(Mutex<HashMap<i64, (Quality, Playback)>>);

impl Live {
    fn all(&self) -> std::sync::MutexGuard<'_, HashMap<i64, (Quality, Playback)>> {
        self.0.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// The running transcode of file `id` at `quality`, started if needed;
    /// `again`: a new one, the old one is gone at the server.
    fn session(
        &self,
        client: &Client,
        id: i64,
        quality: Quality,
        again: bool,
    ) -> Result<Playback, Error> {
        let old = {
            let mut all = self.all();
            match all.get(&id) {
                Some((q, p)) if *q == quality && !again => return Ok(p.clone()),
                _ => all.remove(&id),
            }
        };
        if let Some((_, old)) = old {
            // Best effort: it ends by itself a minute after the last request.
            let _ = client.close_playback(&old);
        }
        let profile = match quality.0 {
            Some(kbps) => ClientProfile {
                max_bitrate_kbps: Some(kbps),
                ..ClientProfile::libmpv()
            },
            None => ClientProfile::avplayer(),
        };
        let playback = client.playback(id, &profile, quality.1, quality.2, None)?;
        if playback.method == PlaybackMethod::DirectPlay {
            return Err(Error::NotFound(
                "the file needs no other quality, or the server makes none".into(),
            ));
        }
        if quality.0.is_none() && !complete(&playback) {
            // The next engine plays the file itself, with all it has.
            let _ = client.close_playback(&playback);
            return Err(Error::NotFound(
                "the film would lose sound or subtitles in the system player".into(),
            ));
        }
        let carried = playback.subtitle_stream.or(playback.drawn_subtitle_stream);
        if quality.2.is_some() && carried != quality.2 {
            // An older server: better the file than a film without the
            // lines the person reads.
            let _ = client.close_playback(&playback);
            return Err(Error::NotFound(
                "the server cannot keep these subtitles in another quality".into(),
            ));
        }
        self.all().insert(id, (quality, playback.clone()));
        Ok(playback)
    }

    /// The piece at `path` of file `id`, read while it arrives (BUG-722).
    pub(crate) fn open(
        &self,
        client: &Arc<Client>,
        id: i64,
        path: &LivePath,
        meter: &Arc<Meter>,
    ) -> pa_vfs::Result<Filling> {
        let quality = (path.kbps, path.audio, path.subtitle);
        let ask = |again: bool| {
            let p = self.session(client, id, quality, again)?;
            let base = p
                .url
                .strip_suffix("index.m3u8")
                .ok_or_else(|| Error::Decode("not a playlist".into()))?;
            let url = format!("{base}{}", path.piece);
            let (len, body) = client.open_stream_url(&url)?;
            Ok((url, len, body))
        };
        let asked = match ask(false) {
            // The server was restarted or dropped a film paused for long.
            Err(Error::NotFound(_) | Error::Unauthorized(_) | Error::Status(410, _))
                if self.all().contains_key(&id) =>
            {
                ask(true)
            }
            r => r,
        };
        let (url, len, body) = asked.map_err(|e| match e {
            // No free place to make it: try again later.
            Error::Status(503, m) => VfsError::new(ErrorKind::Unavailable, m),
            e => vfs_error(&e),
        })?;
        let io = |e: std::io::Error| VfsError::new(ErrorKind::Unavailable, e.to_string());
        let (len, body): (u64, Body) = match len {
            Some(n) if n > MAX_PIECE => {
                return Err(VfsError::new(ErrorKind::Other, "response is too large"));
            }
            Some(n) => (n, body),
            // A server that does not say how long it is.
            None => {
                let mut all = Vec::new();
                body.take(MAX_PIECE).read_to_end(&mut all).map_err(io)?;
                (all.len() as u64, Box::new(std::io::Cursor::new(all)))
            }
        };
        let client = Arc::clone(client);
        let rest = move |from: u64| {
            let (_, mut body) = client.open_stream_url(&url).map_err(|e| vfs_error(&e))?;
            std::io::copy(&mut body.by_ref().take(from), &mut std::io::sink()).map_err(io)?;
            Ok(body)
        };
        let piece = Filling::new(len, Box::new(rest), Some(body), Arc::clone(meter));
        // The system player of Apple asks again for a broken segment itself,
        // and those of a film as it is can be large.
        let joined = path.kbps.is_some() && path.piece.ends_with(".m4s");
        Ok(if joined { piece.whole() } else { piece })
    }
}

/// How long a read counts.
const WINDOW: Duration = Duration::from_secs(20);
/// Less than this says nothing about a connection.
const ENOUGH: u64 = 256 * 1024;

/// How fast the server has been sending: bytes over the time spent waiting
/// for them, so a player that reads slowly does not look like a slow link.
#[derive(Debug, Default)]
pub(crate) struct Meter {
    reads: Mutex<VecDeque<(Instant, u64, Duration)>>,
    /// Who reads first.
    pub(crate) line: Line,
}

impl Meter {
    /// `bytes` came in `took`, from `at` on.
    pub(crate) fn add(&self, at: Instant, bytes: u64, took: Duration) {
        let mut all = self.reads.lock().unwrap_or_else(PoisonError::into_inner);
        all.push_back((at, bytes, took));
        while all.len() > 200 {
            all.pop_front();
        }
    }

    /// kbit/s of the last [`WINDOW`]; `None` when little was read.
    pub(crate) fn kbps(&self) -> Option<u32> {
        let mut all = self.reads.lock().unwrap_or_else(PoisonError::into_inner);
        while all
            .front()
            .is_some_and(|(at, _, took)| at.elapsed() > WINDOW + *took)
        {
            all.pop_front();
        }
        let bytes: u64 = all.iter().map(|(_, b, _)| b).sum();
        let ms = all
            .iter()
            .map(|(_, _, t)| t.as_millis())
            .sum::<u128>()
            .max(1);
        if bytes < ENOUGH {
            return None;
        }
        u32::try_from(u128::from(bytes) * 8 / ms).ok()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn paths_say_the_quality_and_nothing_else_opens() {
        let film = VfsPath::parse("/Films/Dune (2021)/Dune.2021.mkv").unwrap();
        for audio in [None, Some(2)] {
            let path = live_path(&film, 4000, audio, None).unwrap();
            let got = parse(&path).unwrap().unwrap();
            assert_eq!((got.kbps, got.audio), (Some(4000), audio));
            assert_eq!((&got.film, got.piece.as_str()), (&film, "index.m3u8"));
        }
        let got = parse(&system_path(&film).unwrap()).unwrap().unwrap();
        assert_eq!((got.kbps, got.audio, &got.film), (None, None, &film));
        assert_eq!(parse(&film).unwrap(), None);
        for bad in [
            "4000-d/Films/a.mkv/../secret",
            "4000-d/Films/a.mkv/secrets.enc",
            "4000-d/Films/a.mkv/x.m4s",
            "4000-d/index.m3u8",
            "0-d/Films/a.mkv/index.m3u8",
            "fast/Films/a.mkv/index.m3u8",
        ] {
            let path = VfsPath::parse(&format!("/{LIVE_DIR}/{bad}"));
            assert!(path.is_err() || parse(&path.unwrap()).is_err(), "{bad}");
        }
        let segment = VfsPath::parse(&format!("/{LIVE_DIR}/900-1/F/a.mkv/12.m4s")).unwrap();
        assert_eq!(parse(&segment).unwrap().unwrap().piece, "12.m4s");
    }

    #[test]
    fn the_system_player_gets_only_a_complete_film() {
        let playback = |method: &str, audio: Option<u32>, subtitles: Option<u32>| {
            serde_json::from_value::<Playback>(serde_json::json!({
                "method": method, "url": "/x/index.m3u8", "expires_ms": 1,
                "content_type": "", "audio_streams": audio, "subtitle_streams": subtitles,
            }))
            .unwrap()
        };
        assert!(complete(&playback("remux", Some(1), Some(0))));
        for (method, audio, subtitles) in [
            // TrueHD would become E-AC-3.
            ("transcode", Some(1), Some(0)),
            ("remux", Some(2), Some(0)),
            ("remux", Some(1), Some(1)),
            // An older server does not say.
            ("remux", None, None),
        ] {
            assert!(!complete(&playback(method, audio, subtitles)), "{method}");
        }
    }

    #[test]
    fn the_meter_counts_waiting_not_pauses() {
        let m = Meter::default();
        assert_eq!(m.kbps(), None);
        let now = Instant::now();
        m.add(now, 1_000_000, Duration::from_secs(1));
        m.add(now, 1_000_000, Duration::from_secs(1));
        assert_eq!(m.kbps(), Some(8_000));
        // Long ago: of another network, perhaps.
        if let Some(old) = now.checked_sub(Duration::from_secs(60)) {
            let m = Meter::default();
            m.add(old, 9_000_000, Duration::from_secs(1));
            assert_eq!(m.kbps(), None);
        }
    }
}
