// SPDX-License-Identifier: MPL-2.0
//! Music of the library for the Apple TV app (TV-013).
//!
//! - [`CoreLibraryBrowser::music_library`]: tracks, albums, artists, mixes
//!   and the rows of the music Home in one read, grouped by
//!   `pa_catalog::music_index`.
//! - [`CoreLibraryBrowser::music_playlists`] and their tracks.
//! - [`CoreLibraryBrowser::music_streams`]: the files of tracks for the
//!   player (`AlphaAudioKit`), [`CoreLibraryBrowser::check_track`] before it
//!   opens them, [`CoreLibraryBrowser::record_track_play`] once it plays.
//! - [`CoreLibraryBrowser::track_lyrics`]: the best lyrics of the file, its
//!   `.lrc` and, if the user allows it, LRCLIB.
//! - [`CoreLibraryBrowser::artwork`]: the bytes of a cover kept next to the
//!   music. Its reference ([`MusicTrackInfo::artwork`]) is stable, unlike a
//!   URL of the stream proxy, so an app can cache the picture by it.

use std::collections::{HashMap, HashSet};
use std::io::Read;
use std::sync::OnceLock;
use std::time::Duration;

use pa_catalog as c;
use pa_catalog::music_index::{MusicAlbum, MusicIndex};
use pa_lyrics::lrc::{self, Lyrics};
use pa_lyrics::lrclib;
use pa_metadata::http::{HttpRequest, HttpTransport, UreqTransport};
use pa_vfs::{SourceReader, VfsPath};

use crate::{CoreLibraryBrowser, LibraryBrowseError, PlayCheck};

/// Scheme of the covers [`CoreLibraryBrowser::artwork`] reads.
const ARTWORK_SCHEME: &str = "pa-art://";
/// Larger files are not covers.
const ARTWORK_MAX_BYTES: u64 = 24 * 1024 * 1024;
/// Entries of a row of the music Home.
const ROW_LIMIT: usize = 20;

/// LRCLIB asks clients to name themselves; nothing about the user.
const LYRICS_USER_AGENT: &str = concat!(
    "Kinolune/",
    env!("CARGO_PKG_VERSION"),
    " (https://github.com/DenisHumen/kinolune)"
);

/// A music track.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct MusicTrackInfo {
    /// `t<n>`.
    pub id: String,
    pub title: String,
    pub artist: Option<String>,
    pub album: Option<String>,
    /// [`MusicAlbumInfo::key`].
    pub album_key: String,
    pub disc: i64,
    pub number: Option<i64>,
    pub duration_ms: Option<i64>,
    /// `FLAC 24/96`, `MP3 320`.
    pub format: Option<String>,
    /// The cover: an https URL, or a reference for
    /// [`CoreLibraryBrowser::artwork`].
    pub artwork: Option<String>,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct MusicAlbumInfo {
    pub key: String,
    /// `None`: no album tag.
    pub title: Option<String>,
    pub artist: Option<String>,
    pub year: Option<i64>,
    /// See [`MusicTrackInfo::artwork`].
    pub artwork: Option<String>,
    /// By disc and number.
    pub track_ids: Vec<String>,
    pub multi_disc: bool,
    pub duration_ms: i64,
    pub format: Option<String>,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct MusicArtistInfo {
    pub key: String,
    pub name: String,
    pub artwork: Option<String>,
    /// Newest first.
    pub album_keys: Vec<String>,
    /// Albums of others with a track of this artist.
    pub appears_on_keys: Vec<String>,
    /// Most played first.
    pub track_ids: Vec<String>,
}

/// A mix of the music Home.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct MusicMixInfo {
    pub key: String,
    /// `None`: the mix of the favorites.
    pub genre: Option<String>,
    pub artwork: Option<String>,
    pub track_ids: Vec<String>,
}

/// Everything the Music section shows, for the active profile.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct MusicLibrary {
    /// By artist, album, disc and number.
    pub tracks: Vec<MusicTrackInfo>,
    /// By title.
    pub albums: Vec<MusicAlbumInfo>,
    /// By name.
    pub artists: Vec<MusicArtistInfo>,
    pub mixes: Vec<MusicMixInfo>,
    /// Album keys, latest first.
    pub recently_played: Vec<String>,
    pub recently_added: Vec<String>,
    /// Track ids, most played first.
    pub frequently_played: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct MusicPlaylistInfo {
    pub id: i64,
    pub name: String,
    /// With tracks whose files are missing now.
    pub track_count: i64,
    /// The music server it mirrors, by source name.
    pub server: Option<String>,
}

/// The file of a track for the player. The URL carries the token of the
/// stream proxy: do not log it.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct MusicStream {
    pub track_id: String,
    pub uri: String,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct MusicLyricLine {
    pub time_ms: u32,
    /// Empty for an instrumental gap.
    pub text: String,
}

/// Lyrics of a track: synchronised lines by time, or plain text.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct MusicLyrics {
    /// Empty when the lyrics are not synchronised.
    pub lines: Vec<MusicLyricLine>,
    pub plain: Option<String>,
}

impl From<Lyrics> for MusicLyrics {
    fn from(l: Lyrics) -> Self {
        match l {
            Lyrics::Synced(lines) => Self {
                lines: lines
                    .into_iter()
                    .map(|l| MusicLyricLine {
                        time_ms: l.time_ms,
                        text: l.text,
                    })
                    .collect(),
                plain: None,
            },
            Lyrics::Plain(text) => Self {
                lines: Vec::new(),
                plain: Some(text),
            },
        }
    }
}

fn failed(e: impl std::fmt::Display) -> LibraryBrowseError {
    LibraryBrowseError::Failed {
        details: e.to_string(),
    }
}

fn invalid(details: String) -> LibraryBrowseError {
    LibraryBrowseError::Invalid { details }
}

fn track_ref(id: &str) -> Result<c::ItemRef, LibraryBrowseError> {
    match id.parse() {
        Ok(track @ c::ItemRef::Track(_)) => Ok(track),
        _ => Err(invalid(format!("track id {id:?}"))),
    }
}

/// The cover kept next to the files, else the one of the Cover Art Archive.
fn artwork_of(t: &c::MusicTrack) -> Option<String> {
    let local = t.item.local_poster.as_deref();
    local
        .map(|path| {
            let path = path.trim_start_matches('/');
            format!("{ARTWORK_SCHEME}{}/{path}", t.item.source_id)
        })
        .or_else(|| t.cover_url.clone())
}

/// Source and path of a reference made by [`artwork_of`].
fn parse_artwork(reference: &str) -> Option<(i64, VfsPath)> {
    let (source, path) = reference.strip_prefix(ARTWORK_SCHEME)?.split_once('/')?;
    Some((source.parse().ok()?, VfsPath::parse(path).ok()?))
}

fn album_artwork(index: &MusicIndex, album: &MusicAlbum) -> Option<String> {
    album
        .tracks
        .iter()
        .find_map(|&t| artwork_of(&index.tracks[t]))
}

fn view(index: &MusicIndex, favorites: &HashSet<c::ItemRef>) -> MusicLibrary {
    let id = |t: &usize| index.tracks[*t].item.id.to_string();
    let key = |a: &usize| index.albums[*a].key.clone();
    let covers: Vec<Option<String>> = index
        .albums
        .iter()
        .map(|a| album_artwork(index, a))
        .collect();
    let cover_of = |t: usize| covers[index.album_of[t]].clone();
    let tracks = index
        .tracks
        .iter()
        .enumerate()
        .map(|(i, t)| MusicTrackInfo {
            id: t.item.id.to_string(),
            title: t.item.title.clone(),
            artist: t.artist().map(str::to_owned),
            album: t.item.album.clone(),
            album_key: key(&index.album_of[i]),
            disc: t.disc_number.unwrap_or(1),
            number: t.item.track_number,
            duration_ms: t.item.duration_ms,
            format: t.format_label(),
            artwork: artwork_of(t).or_else(|| cover_of(i)),
        });
    let albums = index
        .albums
        .iter()
        .zip(&covers)
        .map(|(a, cover)| MusicAlbumInfo {
            key: a.key.clone(),
            title: a.title.clone(),
            artist: a.artist.clone(),
            year: a.year,
            artwork: cover.clone(),
            track_ids: a.tracks.iter().map(id).collect(),
            multi_disc: a.multi_disc,
            duration_ms: a.duration_ms,
            format: a.format.clone(),
        });
    let artists = index.artists.iter().map(|a| MusicArtistInfo {
        key: a.key.clone(),
        name: a.name.clone(),
        artwork: a
            .albums
            .iter()
            .chain(&a.appears_on)
            .find_map(|&i| covers[i].clone()),
        album_keys: a.albums.iter().map(key).collect(),
        appears_on_keys: a.appears_on.iter().map(key).collect(),
        track_ids: a.tracks.iter().map(id).collect(),
    });
    let mixes = index.mixes(favorites).into_iter().map(|m| MusicMixInfo {
        artwork: m.tracks.iter().find_map(|&t| cover_of(t)),
        track_ids: m.tracks.iter().map(id).collect(),
        key: m.key,
        genre: m.genre,
    });
    MusicLibrary {
        tracks: tracks.collect(),
        albums: albums.collect(),
        artists: artists.collect(),
        mixes: mixes.collect(),
        recently_played: index.recently_played(ROW_LIMIT).iter().map(key).collect(),
        recently_added: index.recently_added(ROW_LIMIT).iter().map(key).collect(),
        frequently_played: index.frequently_played(ROW_LIMIT).iter().map(id).collect(),
    }
}

fn lrclib_get(path: &str, query: &[(&str, String)]) -> Result<lrclib::Response, String> {
    static HTTP: OnceLock<UreqTransport> = OnceLock::new();
    let http = HTTP
        .get_or_init(|| UreqTransport::with_timeout(LYRICS_USER_AGENT, Duration::from_secs(15)));
    let request = HttpRequest {
        base: lrclib::API.to_owned(),
        path: path.to_owned(),
        query: query
            .iter()
            .map(|(k, v)| ((*k).to_owned(), v.clone()))
            .collect(),
        headers: vec![("accept".into(), "application/json".into())],
    };
    http.get(&request)
        .map(|r| (r.status, r.body))
        .map_err(|e| e.to_string())
}

impl CoreLibraryBrowser {
    fn track(&self, id: &str) -> Result<c::Item, LibraryBrowseError> {
        self.catalog
            .item(track_ref(id)?)?
            .ok_or_else(|| invalid(format!("no track {id}")))
    }
}

#[uniffi::export]
impl CoreLibraryBrowser {
    /// The music of the library, grouped. Audiobooks are left out.
    pub fn music_library(&self) -> Result<MusicLibrary, LibraryBrowseError> {
        let index = MusicIndex::new(self.catalog.music_tracks()?);
        let favorites = self.catalog.favorites(false)?;
        let liked = favorites.into_iter().map(|i| i.id).collect();
        Ok(view(&index, &liked))
    }

    /// Audio playlists, most recently changed first.
    pub fn music_playlists(&self) -> Result<Vec<MusicPlaylistInfo>, LibraryBrowseError> {
        let lists = self.catalog.music_playlists()?.into_iter();
        Ok(lists
            .map(|p| MusicPlaylistInfo {
                id: p.id,
                name: p.name,
                track_count: p.item_count,
                server: p.server,
            })
            .collect())
    }

    /// Ids of the present tracks of an audio playlist, in order.
    pub fn music_playlist_tracks(&self, id: i64) -> Result<Vec<String>, LibraryBrowseError> {
        let items = match self.catalog.music_playlist_items(id) {
            Err(c::Error::NotFound(details)) => return Err(invalid(details)),
            found => found?,
        };
        Ok(items.into_iter().map(|i| i.id.to_string()).collect())
    }

    /// The files of `track_ids` for the player, in order; tracks that are
    /// gone are left out.
    pub fn music_streams(
        &self,
        track_ids: Vec<String>,
    ) -> Result<Vec<MusicStream>, LibraryBrowseError> {
        let files: HashMap<String, c::Item> = self
            .catalog
            .tracks()?
            .into_iter()
            .map(|i| (i.id.to_string(), i))
            .collect();
        track_ids
            .into_iter()
            .filter_map(|id| files.get(&id).map(|item| (id, item)))
            .map(|(track_id, i)| {
                let uri = self.file_uri(i.source_id, &i.rel_path, i.local_path.as_deref())?;
                Ok(MusicStream { track_id, uri })
            })
            .collect()
    }

    /// Opens the file of a track once, like
    /// [`check_play`](Self::check_play). Blocks on the network.
    pub fn check_track(&self, track_id: String) -> PlayCheck {
        match self.track(&track_id) {
            Ok(i) => self.check_play(i.source_id, i.rel_path),
            Err(LibraryBrowseError::Invalid { details }) => PlayCheck::NotFound { details },
            Err(e) => PlayCheck::Failed {
                details: e.to_string(),
            },
        }
    }

    /// Counts a play of a track (it became the current one); the new count,
    /// 0 for a track without a stable key yet.
    pub fn record_track_play(&self, track_id: String) -> Result<i64, LibraryBrowseError> {
        Ok(self.catalog.record_track_play(track_ref(&track_id)?)?)
    }

    /// The best lyrics of a track: synchronised ones of the file, its
    /// `.lrc`, its lyrics tag or (with `online`) LRCLIB, else plain text.
    /// `None` when there are none; fails when that is not known (the source
    /// and LRCLIB do not answer), so the app may ask again. Blocks on the
    /// network.
    pub fn track_lyrics(
        &self,
        track_id: String,
        online: bool,
    ) -> Result<Option<MusicLyrics>, LibraryBrowseError> {
        let track = self.track(&track_id)?;
        let path = VfsPath::parse(&track.rel_path).map_err(failed)?;
        let file = self
            .opener
            .vfs(track.source_id)
            .and_then(|vfs| pa_lyrics::read_lyrics(vfs.as_ref(), &path))
            .map(lrc::best_lyrics)
            .map_err(failed);
        let plain = match file {
            Ok(Some(l)) if l.is_synced() => return Ok(Some(l.into())),
            found => found,
        };
        if !online {
            return Ok(plain?.map(Into::into));
        }
        let query = lrclib::TrackQuery {
            artist: track.artist.unwrap_or_default(),
            title: track.title,
            album: track.album,
            duration_ms: track.duration_ms.and_then(|d| u64::try_from(d).ok()),
        };
        let found = match (lrclib::find(&query, lrclib_get), plain) {
            (Ok(Some(l)), _) if l.is_synced() => Some(l),
            (_, Ok(Some(l))) => Some(l),
            (Ok(Some(l)), _) => Some(l),
            (Ok(None), file) => file?,
            (Err(e), _) => return Err(failed(e)),
        };
        Ok(found.map(Into::into))
    }

    /// The picture behind a `pa-art://` reference of the music views, read
    /// from its source. Blocks on the network.
    pub fn artwork(&self, reference: String) -> Result<Vec<u8>, LibraryBrowseError> {
        let (source, path) =
            parse_artwork(&reference).ok_or_else(|| invalid(format!("artwork {reference:?}")))?;
        let file = self.opener.open_file(source, &path).map_err(failed)?;
        let size = file.size();
        if size > ARTWORK_MAX_BYTES {
            return Err(invalid(format!("artwork of {size} bytes")));
        }
        let mut bytes = Vec::new();
        SourceReader::new(file)
            .read_to_end(&mut bytes)
            .map_err(failed)?;
        Ok(bytes)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn artwork_references_name_a_source_and_a_path() {
        let (source, path) = parse_artwork("pa-art://7/Music/Ann #1/cover.jpg").unwrap();
        assert_eq!(source, 7);
        assert_eq!(
            path.as_str().trim_start_matches('/'),
            "Music/Ann #1/cover.jpg"
        );
        assert!(parse_artwork("pa-art://x/cover.jpg").is_none());
        assert!(parse_artwork("pa-art://1/../../etc/passwd").is_none());
        assert!(parse_artwork("https://example.com/cover.jpg").is_none());
    }
}
