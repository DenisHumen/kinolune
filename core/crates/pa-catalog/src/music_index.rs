// SPDX-License-Identifier: MPL-2.0
//! Music tracks grouped into the views of a music app (MUS-004, TV-013):
//! albums, artists, mixes and the rows of the music Home. The same rules as
//! `MusicIndex` of the Flutter app (`pa_library/lib/src/music_index.dart`),
//! for clients that take the groups from the core. Pure and deterministic:
//! the same tracks give the same rows and mixes.
//!
//! Groups refer to tracks and albums by their index in
//! [`MusicIndex::tracks`] and [`MusicIndex::albums`].

use std::cmp::Reverse;
use std::collections::{HashMap, HashSet};

use crate::{ItemRef, MusicTrack};

/// Genres with fewer tracks give no mix.
const MIX_MIN_TRACKS: usize = 3;
const MIX_GENRES: usize = 4;
const MIX_SIZE: usize = 50;

/// Tracks of one album, by disc and number.
#[derive(Debug, Clone, PartialEq)]
pub struct MusicAlbum {
    /// Stable while the album is in the library.
    pub key: String,
    /// `None`: no album tag.
    pub title: Option<String>,
    /// Album artist; `None` if unknown.
    pub artist: Option<String>,
    pub year: Option<i64>,
    pub tracks: Vec<usize>,
    /// More than one disc.
    pub multi_disc: bool,
    pub duration_ms: i64,
    /// The most common format of the tracks (`FLAC 24/96`).
    pub format: Option<String>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct MusicArtist {
    pub key: String,
    pub name: String,
    /// Albums of this album artist, newest first.
    pub albums: Vec<usize>,
    /// Other albums with a track of this artist, newest first.
    pub appears_on: Vec<usize>,
    /// Most played first, then in library order.
    pub tracks: Vec<usize>,
}

/// Tracks of one genre, or the favorites, in a stable shuffled order.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MusicMix {
    pub key: String,
    /// `None`: the favorites.
    pub genre: Option<String>,
    pub tracks: Vec<usize>,
}

/// The music views over a list of tracks. Audiobooks are left out.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct MusicIndex {
    /// In library order (artist, album, disc, number).
    pub tracks: Vec<MusicTrack>,
    /// By title.
    pub albums: Vec<MusicAlbum>,
    /// Album of each track.
    pub album_of: Vec<usize>,
    /// By name.
    pub artists: Vec<MusicArtist>,
}

/// Folded name for grouping: lower case, single spaces.
fn fold(s: &str) -> String {
    s.split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .to_lowercase()
}

/// Sort key of names: without case, then as written.
fn name_key(s: &str) -> (String, String) {
    (s.to_lowercase(), s.to_owned())
}

fn folder(path: &str) -> &str {
    path.rsplit_once('/').map_or(path, |(dir, _)| dir)
}

/// FNV-1a 32 over UTF-16 units, as in Dart.
fn stable_hash(s: &str) -> u32 {
    s.encode_utf16().fold(0x811c_9dc5, |h, c| {
        (h ^ u32::from(c)).wrapping_mul(0x0100_0193)
    })
}

fn khz(hz: i64) -> String {
    if hz % 1000 == 0 {
        return (hz / 1000).to_string();
    }
    #[allow(clippy::cast_precision_loss)]
    let k = hz as f64 / 1000.0;
    format!("{k:.1}")
}

impl MusicTrack {
    /// Main track artist.
    #[must_use]
    pub fn artist(&self) -> Option<&str> {
        self.artists
            .first()
            .or(self.item.artist.as_ref())
            .map(String::as_str)
    }

    /// Album artist for display and grouping.
    #[must_use]
    pub fn album_artist(&self) -> Option<String> {
        if self.album_artists.is_empty() {
            self.artist().map(str::to_owned)
        } else {
            Some(self.album_artists.join(", "))
        }
    }

    /// The short format badge: `FLAC 24/96`, `ALAC 16/44.1`, `DSD64`,
    /// `MP3 320`; `None` if unknown. Technical names, not translated.
    #[must_use]
    pub fn format_label(&self) -> Option<String> {
        let codec = self.codec.as_deref()?;
        if codec == "dsd" {
            let rate = self.sample_rate_hz.unwrap_or(0);
            return Some(if rate > 0 {
                format!("DSD{}", (rate + 22_050) / 44_100)
            } else {
                "DSD".into()
            });
        }
        let ext = self.item.rel_path.rsplit_once('.').map_or("", |(_, e)| e);
        let name = match codec {
            "pcm" if ext.eq_ignore_ascii_case("aif") || ext.eq_ignore_ascii_case("aiff") => {
                "AIFF".to_owned()
            }
            "pcm" => "WAV".to_owned(),
            "wavpack" => "WV".to_owned(),
            "vorbis" => "OGG".to_owned(),
            other => other.to_uppercase(),
        };
        let lossless = self.lossless.unwrap_or(matches!(
            codec,
            "flac" | "alac" | "pcm" | "ape" | "wavpack" | "tta"
        ));
        Some(match (lossless, self.bit_depth, self.sample_rate_hz) {
            (true, Some(bits), Some(hz)) => format!("{name} {bits}/{}", khz(hz)),
            (false, ..) => self
                .bitrate_kbps
                .map_or_else(|| name.clone(), |b| format!("{name} {b}")),
            _ => name,
        })
    }

    fn album_key(&self) -> String {
        match (self.album_id, &self.item.album) {
            (Some(id), _) => id.to_string(),
            (None, None) => format!("dir:{}", folder(&self.item.rel_path)),
            (None, Some(album)) => format!(
                "aa:{}|{}",
                fold(&self.album_artist().unwrap_or_default()),
                fold(album)
            ),
        }
    }
}

impl MusicIndex {
    #[must_use]
    pub fn new(tracks: Vec<MusicTrack>) -> Self {
        let tracks: Vec<MusicTrack> = tracks.into_iter().filter(|t| !t.audiobook).collect();
        let albums = albums_of(&tracks);
        let mut album_of = vec![0; tracks.len()];
        for (a, album) in albums.iter().enumerate() {
            for &t in &album.tracks {
                album_of[t] = a;
            }
        }
        let artists = artists_of(&tracks, &albums);
        Self {
            tracks,
            albums,
            album_of,
            artists,
        }
    }

    /// Albums played most recently first.
    #[must_use]
    pub fn recently_played(&self, limit: usize) -> Vec<usize> {
        let last = |a: &MusicAlbum| {
            a.tracks
                .iter()
                .filter_map(|&t| self.tracks[t].last_played_at_ms)
                .max()
        };
        self.latest(last, limit)
    }

    /// Albums added most recently first.
    #[must_use]
    pub fn recently_added(&self, limit: usize) -> Vec<usize> {
        let added = |a: &MusicAlbum| {
            a.tracks
                .iter()
                .filter_map(|&t| self.tracks[t].item.added_at_ms)
                .max()
        };
        self.latest(added, limit)
    }

    fn latest(&self, time: impl Fn(&MusicAlbum) -> Option<i64>, limit: usize) -> Vec<usize> {
        let mut found: Vec<(Reverse<i64>, &str, usize)> = self
            .albums
            .iter()
            .enumerate()
            .filter_map(|(i, a)| Some((Reverse(time(a)?), a.key.as_str(), i)))
            .collect();
        found.sort_unstable();
        found.into_iter().take(limit).map(|f| f.2).collect()
    }

    /// Most played tracks, by play count, then the last play.
    #[must_use]
    pub fn frequently_played(&self, limit: usize) -> Vec<usize> {
        let mut played: Vec<usize> = (0..self.tracks.len())
            .filter(|&t| self.tracks[t].play_count > 0)
            .collect();
        played.sort_by_key(|&t| most_played(&self.tracks[t]));
        played.truncate(limit);
        played
    }

    /// Mixes: the favorites, then one per genre with the most tracks.
    #[must_use]
    pub fn mixes(&self, favorites: &HashSet<ItemRef>) -> Vec<MusicMix> {
        let mut out = Vec::new();
        let liked: Vec<usize> = (0..self.tracks.len())
            .filter(|&t| favorites.contains(&self.tracks[t].item.id))
            .collect();
        if liked.len() >= MIX_MIN_TRACKS {
            out.push(self.mix("favorites".into(), None, liked));
        }
        let mut genres: HashMap<String, (String, Vec<usize>)> = HashMap::new();
        for (i, track) in self.tracks.iter().enumerate() {
            for genre in &track.genres {
                let key = fold(genre);
                if key.is_empty() {
                    continue;
                }
                let entry = genres
                    .entry(key)
                    .or_insert_with(|| (genre.trim().to_owned(), Vec::new()));
                // The same genre twice on a track counts once.
                if entry.1.last() != Some(&i) {
                    entry.1.push(i);
                }
            }
        }
        let mut top: Vec<(String, String, Vec<usize>)> = genres
            .into_iter()
            .filter(|(_, (_, tracks))| tracks.len() >= MIX_MIN_TRACKS)
            .map(|(key, (name, tracks))| (key, name, tracks))
            .collect();
        top.sort_by_cached_key(|(_, name, tracks)| (Reverse(tracks.len()), name_key(name)));
        out.extend(
            top.into_iter()
                .take(MIX_GENRES)
                .map(|(key, name, tracks)| self.mix(format!("genre:{key}"), Some(name), tracks)),
        );
        out
    }

    fn mix(&self, key: String, genre: Option<String>, mut tracks: Vec<usize>) -> MusicMix {
        tracks.sort_by_cached_key(|&t| {
            let id = self.tracks[t].item.id.to_string();
            (stable_hash(&format!("{key}\0{id}")), id)
        });
        tracks.truncate(MIX_SIZE);
        MusicMix { key, genre, tracks }
    }
}

fn most_played(t: &MusicTrack) -> (Reverse<i64>, Reverse<i64>) {
    (
        Reverse(t.play_count),
        Reverse(t.last_played_at_ms.unwrap_or(0)),
    )
}

fn albums_of(tracks: &[MusicTrack]) -> Vec<MusicAlbum> {
    let mut groups: HashMap<String, Vec<usize>> = HashMap::new();
    for (i, t) in tracks.iter().enumerate() {
        groups.entry(t.album_key()).or_default().push(i);
    }
    let mut albums: Vec<MusicAlbum> = groups
        .into_iter()
        .map(|(key, mut list)| {
            list.sort_by_cached_key(|&i| {
                let t = &tracks[i];
                (
                    t.disc_number.unwrap_or(1),
                    t.item.track_number.unwrap_or(1 << 20),
                    name_key(&t.item.title),
                )
            });
            let first = &tracks[list[0]];
            let disc = |i: &usize| tracks[*i].disc_number.unwrap_or(1);
            MusicAlbum {
                title: first.item.album.clone(),
                artist: first.album_artist(),
                year: first.album_year.or(first.item.year),
                multi_disc: list.iter().any(|i| disc(i) != disc(&list[0]))
                    || list.iter().any(|&i| tracks[i].disc_total.unwrap_or(1) > 1),
                duration_ms: list
                    .iter()
                    .filter_map(|&i| tracks[i].item.duration_ms)
                    .sum(),
                format: common_format(tracks, &list),
                tracks: list,
                key,
            }
        })
        .collect();
    // Albums without a title last.
    albums.sort_by_cached_key(|a| {
        (
            a.title.is_none(),
            name_key(a.title.as_deref().unwrap_or("")),
            a.key.clone(),
        )
    });
    albums
}

fn common_format(tracks: &[MusicTrack], list: &[usize]) -> Option<String> {
    let mut counts: Vec<(String, usize)> = Vec::new();
    for label in list.iter().filter_map(|&i| tracks[i].format_label()) {
        match counts.iter_mut().find(|(l, _)| *l == label) {
            Some((_, n)) => *n += 1,
            None => counts.push((label, 1)),
        }
    }
    // The first of the most common ones.
    let most = counts.iter().map(|(_, n)| *n).max()?;
    counts.into_iter().find(|(_, n)| *n == most).map(|(l, _)| l)
}

fn artists_of(tracks: &[MusicTrack], albums: &[MusicAlbum]) -> Vec<MusicArtist> {
    let mut artists: HashMap<String, MusicArtist> = HashMap::new();
    let mut artist = |name: &str, change: &mut dyn FnMut(&mut MusicArtist)| {
        let key = fold(name);
        if key.is_empty() {
            return;
        }
        change(artists.entry(key.clone()).or_insert_with(|| MusicArtist {
            key,
            name: name.trim().to_owned(),
            albums: Vec::new(),
            appears_on: Vec::new(),
            tracks: Vec::new(),
        }));
    };
    for (a, album) in albums.iter().enumerate() {
        // Album artists own the album; track artists appear on it.
        let first = &tracks[album.tracks[0]];
        let owners: Vec<&str> = if first.album_artists.is_empty() {
            first.artist().into_iter().collect()
        } else {
            first.album_artists.iter().map(String::as_str).collect()
        };
        let mut seen: HashSet<String> = HashSet::new();
        for owner in owners {
            if seen.insert(fold(owner)) {
                artist(owner, &mut |x| x.albums.push(a));
            }
        }
        for name in album.tracks.iter().flat_map(|&t| &tracks[t].artists) {
            if seen.insert(fold(name)) {
                artist(name, &mut |x| x.appears_on.push(a));
            }
        }
    }
    for (i, t) in tracks.iter().enumerate() {
        let mut seen: HashSet<String> = HashSet::new();
        let names = t.artists.iter().chain(&t.album_artists);
        for name in names.map(String::as_str).chain(t.artist()) {
            if seen.insert(fold(name)) {
                artist(name, &mut |x| x.tracks.push(i));
            }
        }
    }
    let newest = |list: &mut Vec<usize>| {
        list.sort_by_cached_key(|&a| {
            let album = &albums[a];
            (
                Reverse(album.year.unwrap_or(0)),
                name_key(album.title.as_deref().unwrap_or("")),
            )
        });
    };
    let mut out: Vec<MusicArtist> = artists.into_values().collect();
    for a in &mut out {
        newest(&mut a.albums);
        newest(&mut a.appears_on);
        a.tracks.sort_by_key(|&t| most_played(&tracks[t]));
    }
    out.sort_by_cached_key(|a| name_key(&a.name));
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ItemKind;

    fn track(n: i64, artist: &str, album: Option<&str>, number: i64) -> MusicTrack {
        MusicTrack {
            item: crate::Item {
                id: ItemRef::Track(n),
                kind: ItemKind::Track,
                title: format!("Song {n}"),
                original_title: None,
                year: None,
                overview: None,
                show_id: None,
                season: None,
                episode: None,
                artist: Some(artist.into()),
                album: album.map(Into::into),
                track_number: Some(number),
                source_id: 1,
                rel_path: format!("{artist}/{}/{n}.flac", album.unwrap_or("loose")),
                local_path: None,
                duration_ms: Some(60_000),
                match_confidence: None,
                tmdb_id: None,
                added_at_ms: Some(n),
                poster_url: None,
                backdrop_url: None,
                local_poster: None,
                version_count: 1,
                unplayable: None,
            },
            album_id: None,
            album_artists: Vec::new(),
            album_year: None,
            compilation: false,
            artists: vec![artist.into()],
            composers: Vec::new(),
            genres: Vec::new(),
            disc_number: None,
            disc_total: None,
            codec: Some("flac".into()),
            lossless: Some(true),
            sample_rate_hz: Some(44_100),
            bit_depth: Some(16),
            channels: Some(2),
            bitrate_kbps: None,
            local: true,
            play_count: 0,
            last_played_at_ms: None,
            cover_url: None,
            album_genres: Vec::new(),
            original_year: None,
            album_type: None,
            label: None,
            audiobook: false,
        }
    }

    fn ids(index: &MusicIndex, list: &[usize]) -> Vec<String> {
        list.iter()
            .map(|&t| index.tracks[t].item.id.to_string())
            .collect()
    }

    #[test]
    fn albums_keep_disc_and_track_order() {
        let mut second_disc = track(1, "Ann", Some("Blue Hour"), 1);
        second_disc.disc_number = Some(2);
        let mut book = track(9, "Ann", Some("A Book"), 1);
        book.audiobook = true;
        let index = MusicIndex::new(vec![
            second_disc,
            track(2, "Ann", Some("blue  hour"), 2),
            track(3, "Ann", Some("Blue Hour"), 1),
            track(4, "Ben", None, 1),
            book,
        ]);
        let titles: Vec<_> = index.albums.iter().map(|a| a.title.as_deref()).collect();
        assert_eq!(titles, [Some("Blue Hour"), None]);
        let blue = &index.albums[0];
        assert_eq!(ids(&index, &blue.tracks), ["t3", "t2", "t1"]);
        assert!(blue.multi_disc);
        assert_eq!(blue.duration_ms, 180_000);
        assert_eq!(blue.format.as_deref(), Some("FLAC 16/44.1"));
        assert_eq!(index.album_of, [0, 0, 0, 1]);
    }

    #[test]
    fn guests_appear_on_albums_of_others() {
        let mut duet = track(2, "Ann", Some("Blue Hour"), 2);
        duet.artists = vec!["Ann".into(), "Cleo".into()];
        duet.play_count = 4;
        let mut newer = track(3, "Ann", Some("Amber"), 1);
        newer.album_year = Some(2020);
        let index = MusicIndex::new(vec![track(1, "Ann", Some("Blue Hour"), 1), duet, newer]);
        let names: Vec<_> = index.artists.iter().map(|a| a.name.as_str()).collect();
        assert_eq!(names, ["Ann", "Cleo"]);
        let (ann, cleo) = (&index.artists[0], &index.artists[1]);
        // Newest first; the album without a year last.
        assert_eq!(ann.albums, [0, 1]);
        assert!(ann.appears_on.is_empty());
        assert_eq!(ids(&index, &ann.tracks), ["t2", "t1", "t3"]);
        assert!(cleo.albums.is_empty());
        assert_eq!(cleo.appears_on, [1]);
        assert_eq!(ids(&index, &cleo.tracks), ["t2"]);
    }

    #[test]
    fn home_rows_follow_plays_and_dates() {
        let mut tracks: Vec<_> = (1..=4)
            .map(|n| track(n, "Ann", Some(&format!("Album {n}")), 1))
            .collect();
        tracks[0].play_count = 1;
        tracks[0].last_played_at_ms = Some(900);
        tracks[2].play_count = 5;
        tracks[2].last_played_at_ms = Some(100);
        let index = MusicIndex::new(tracks);
        assert_eq!(index.recently_played(10), [0, 2]);
        assert_eq!(index.recently_added(3), [3, 2, 1]);
        assert_eq!(ids(&index, &index.frequently_played(10)), ["t3", "t1"]);
    }

    #[test]
    fn mixes_need_enough_tracks_and_are_stable() {
        let tracks: Vec<_> = (1..=5)
            .map(|n| {
                let mut t = track(n, "Ann", Some("Blue Hour"), n);
                t.genres = vec!["Ambient".into(), "ambient".into()];
                if n < 3 {
                    t.genres.push("Jazz".into());
                }
                t
            })
            .collect();
        let index = MusicIndex::new(tracks);
        let none = index.mixes(&HashSet::new());
        assert_eq!(none.len(), 1);
        assert_eq!(none[0].genre.as_deref(), Some("Ambient"));
        assert_eq!(none[0].tracks.len(), 5);
        let liked: HashSet<_> = (1..=3).map(ItemRef::Track).collect();
        let with = index.mixes(&liked);
        assert_eq!(with[0].key, "favorites");
        assert_eq!(with[0].genre, None);
        assert_eq!(with[1], none[0]);
    }

    #[test]
    fn format_labels() {
        let label = |codec: &str, lossless, hz, bits, kbps| {
            let mut t = track(1, "Ann", None, 1);
            t.codec = Some(codec.into());
            t.lossless = Some(lossless);
            t.sample_rate_hz = hz;
            t.bit_depth = bits;
            t.bitrate_kbps = kbps;
            t.format_label().unwrap()
        };
        assert_eq!(
            label("flac", true, Some(96_000), Some(24), None),
            "FLAC 24/96"
        );
        assert_eq!(
            label("mp3", false, Some(44_100), None, Some(320)),
            "MP3 320"
        );
        assert_eq!(label("dsd", true, Some(2_822_400), Some(1), None), "DSD64");
        assert_eq!(label("pcm", true, None, None, None), "WAV");
    }
}
