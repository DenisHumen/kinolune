// SPDX-License-Identifier: MPL-2.0
//! Lyrics from LRCLIB (lrclib.net: free, no account or key) for tracks
//! whose files carry none (MUS-006, TV-013). The caller sends the requests
//! and asks only when the user allows it; what is sent is the artist, the
//! title, the album and the length of the track.

use serde_json::Value;

use crate::lrc::{Lyrics, lyrics_from_text};

/// The API root, without a trailing slash.
pub const API: &str = "https://lrclib.net/api";

/// Lengths LRCLIB treats as the same track, seconds.
const DURATION_SLACK: f64 = 2.0;

/// What to look for.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct TrackQuery {
    pub artist: String,
    pub title: String,
    pub album: Option<String>,
    pub duration_ms: Option<u64>,
}

impl TrackQuery {
    fn seconds(&self) -> Option<u64> {
        self.duration_ms
            .filter(|d| *d > 0)
            .map(|d| (d + 500) / 1000)
    }
}

/// Status and body of a `GET` of a path below [`API`] with a query.
pub type Response = (u16, String);

fn lyrics(v: &Value) -> Option<Lyrics> {
    let text = |key: &str| {
        v.get(key)
            .and_then(Value::as_str)
            .and_then(lyrics_from_text)
    };
    text("syncedLyrics").or_else(|| text("plainLyrics"))
}

/// Looks the track up: exactly when the album and the length are known,
/// else (or when that finds nothing) by artist and title with a close
/// length, synced first. `Ok(None)`: LRCLIB has none; `Err`: no answer.
pub fn find<E: From<String>>(
    query: &TrackQuery,
    mut get: impl FnMut(&str, &[(&str, String)]) -> Result<Response, E>,
) -> Result<Option<Lyrics>, E> {
    if query.artist.trim().is_empty() || query.title.trim().is_empty() {
        return Ok(None);
    }
    let mut ask = |path: &str, params: &[(&str, String)]| -> Result<Option<Value>, E> {
        match get(path, params)? {
            (404, _) => Ok(None),
            (200, body) => Ok(serde_json::from_str(&body).ok()),
            (status, _) => Err(format!("LRCLIB: {status}").into()),
        }
    };
    let seconds = query.seconds();
    let by_name = [
        ("artist_name", query.artist.clone()),
        ("track_name", query.title.clone()),
    ];
    let album = query
        .album
        .as_deref()
        .map(str::trim)
        .filter(|a| !a.is_empty());
    if let (Some(album), Some(seconds)) = (album, seconds) {
        let mut params = by_name.to_vec();
        params.push(("album_name", album.to_owned()));
        params.push(("duration", seconds.to_string()));
        if let Some(found) = ask("/get", &params)?.as_ref().and_then(lyrics) {
            return Ok(Some(found));
        }
    }
    let answer = ask("/search", &by_name)?;
    let mut plain = None;
    for hit in answer
        .as_ref()
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
    {
        #[allow(clippy::cast_precision_loss)]
        let far = match (seconds, hit.get("duration").and_then(Value::as_f64)) {
            (Some(want), Some(has)) => (has - want as f64).abs() > DURATION_SLACK,
            _ => false,
        };
        if far {
            continue;
        }
        match lyrics(hit) {
            Some(l) if l.is_synced() => return Ok(Some(l)),
            found => plain = plain.or(found),
        }
    }
    Ok(plain)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn query() -> TrackQuery {
        TrackQuery {
            artist: "Sample Artist".into(),
            title: "Sample Song".into(),
            album: Some("Sample Album".into()),
            duration_ms: Some(179_600),
        }
    }

    #[test]
    fn the_exact_track_first() {
        let mut asked = Vec::new();
        let found = find(&query(), |path, params| {
            let sent = params.iter().map(|(k, v)| format!("{k}={v}"));
            asked.push((path.to_owned(), sent.collect::<Vec<_>>()));
            Ok::<_, String>((
                200,
                r#"{"syncedLyrics":"[00:01.00]Hi","plainLyrics":"Hi"}"#.into(),
            ))
        });
        assert!(found.unwrap().unwrap().is_synced());
        assert_eq!(asked.len(), 1);
        assert_eq!(asked[0].0, "/get");
        assert_eq!(asked[0].1[3], "duration=180");
    }

    #[test]
    fn then_a_search_of_the_same_length() {
        let found = find(&query(), |path, _| {
            Ok::<_, String>(match path {
                "/get" => (404, String::new()),
                _ => (
                    200,
                    r#"[{"duration":240,"syncedLyrics":"[00:01]Live"},
                        {"duration":181,"plainLyrics":"Words"},
                        {"duration":179.0,"syncedLyrics":"[00:02]Right"}]"#
                        .into(),
                ),
            })
        });
        match found.unwrap().unwrap() {
            Lyrics::Synced(lines) => assert_eq!(lines[0].text, "Right"),
            Lyrics::Plain(p) => panic!("{p}"),
        }
    }

    #[test]
    fn nothing_is_not_an_error_but_a_refusal_is() {
        let none = find(&query(), |path, _| {
            Ok::<_, String>(if path == "/get" {
                (404, String::new())
            } else {
                (200, "[]".into())
            })
        });
        assert_eq!(none.unwrap(), None);
        assert!(find(&query(), |_, _| Ok::<_, String>((503, String::new()))).is_err());
        let unnamed = TrackQuery {
            artist: " ".into(),
            ..query()
        };
        assert_eq!(find(&unnamed, |_, _| Err("asked".to_owned())), Ok(None));
    }
}
