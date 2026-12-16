// SPDX-License-Identifier: MPL-2.0
//! LRC text and the choice of the best lyrics (MUS-006, TV-013), for
//! clients that take both from the core. The same rules as `parseLrc` and
//! `LyricsService` of the Flutter app.

use crate::{FileLyrics, SyncedLine};

/// The lyrics of a track: synchronised lines by time, or plain text.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Lyrics {
    Synced(Vec<SyncedLine>),
    Plain(String),
}

impl Lyrics {
    #[must_use]
    pub fn is_synced(&self) -> bool {
        matches!(self, Self::Synced(_))
    }
}

/// `[mm:ss]`, `[mm:ss.x]`, `[mm:ss.xx]`, `[mm:ss.xxx]` (also `:` before the
/// fraction) at the start of `s`: milliseconds and what follows.
fn time_tag(s: &str, open: char, close: char) -> Option<(u64, &str)> {
    let body = s.strip_prefix(open)?;
    let end = body.find(close)?;
    let (tag, rest) = (&body[..end], &body[end + close.len_utf8()..]);
    let (minutes, tail) = tag.split_once(':')?;
    let (seconds, fraction) = match tail.find(['.', ':']) {
        Some(at) => (&tail[..at], Some(&tail[at + 1..])),
        None => (tail, None),
    };
    let number = |v: &str, max: usize| -> Option<u64> {
        let digits = !v.is_empty() && v.len() <= max && v.bytes().all(|b| b.is_ascii_digit());
        digits.then(|| v.parse().ok()).flatten()
    };
    let mut ms = number(minutes, 4)? * 60_000 + number(seconds, 2)? * 1000;
    if let Some(f) = fraction {
        // .5 → 500 ms, .05 → 50 ms, .005 → 5 ms.
        let scale = [100, 10, 1].get(f.len().checked_sub(1)?)?;
        ms += number(f, 3)? * scale;
    }
    Some((ms, rest))
}

/// `[ar:Artist]`, `[offset:+250]`: the name and the value.
fn id_tag(line: &str) -> Option<(&str, &str)> {
    let (name, value) = line.strip_prefix('[')?.strip_suffix(']')?.split_once(':')?;
    let named = !name.is_empty() && name.chars().all(|c| c.is_ascii_alphabetic() || c == '#');
    (named && !value.contains(']')).then_some((name, value))
}

/// Without the word timing of enhanced LRC (`<00:12.34>`), single spaces.
fn words(mut rest: &str) -> String {
    let mut out = String::with_capacity(rest.len());
    while let Some(at) = rest.find('<') {
        out.push_str(&rest[..at]);
        rest = &rest[at..];
        if let Some((_, after)) = time_tag(rest, '<', '>') {
            rest = after;
        } else {
            out.push('<');
            rest = &rest[1..];
        }
    }
    out.push_str(rest);
    out.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn lines_of(text: &str) -> impl Iterator<Item = &str> {
    text.split(['\n', '\r'])
        .map(|l| l.trim().trim_start_matches('\u{feff}'))
        .filter(|l| !l.is_empty())
}

/// LRC text as lines by time: several time tags on a line give a line each,
/// `[offset:±ms]` shifts all (positive: earlier), ID tags and lines without
/// a time are skipped. Empty when the text has no time tags.
#[must_use]
pub fn parse_lrc(text: &str) -> Vec<SyncedLine> {
    let mut offset = 0i64;
    let mut found: Vec<(u64, String)> = Vec::new();
    for line in lines_of(text) {
        let mut times = Vec::new();
        let mut rest = line;
        while let Some((ms, after)) = time_tag(rest, '[', ']') {
            times.push(ms);
            rest = after.trim_start();
        }
        if times.is_empty() {
            if let Some((name, value)) = id_tag(line)
                && name.eq_ignore_ascii_case("offset")
                && let Ok(ms) = value.trim().trim_start_matches('+').parse()
            {
                offset = ms;
            }
            continue;
        }
        let text = words(rest);
        found.extend(times.into_iter().map(|t| (t, text.clone())));
    }
    // Stable: lines of one time keep their order in the file.
    found.sort_by_key(|(t, _)| *t);
    found
        .into_iter()
        .map(|(t, text)| {
            let t = i64::try_from(t).unwrap_or(i64::MAX).saturating_sub(offset);
            SyncedLine {
                time_ms: u32::try_from(t.max(0)).unwrap_or(u32::MAX),
                text,
            }
        })
        .collect()
}

/// Text that may be LRC: synced when it has time tags, else plain without
/// the ID tags; `None` for blank text.
#[must_use]
pub fn lyrics_from_text(text: &str) -> Option<Lyrics> {
    let lines = parse_lrc(text);
    if lines.iter().any(|l| !l.text.is_empty()) {
        return Some(Lyrics::Synced(lines));
    }
    let plain = text
        .lines()
        .filter(|l| {
            let l = l.trim();
            id_tag(l).is_none() && time_tag(l, '[', ']').is_none()
        })
        .collect::<Vec<_>>()
        .join("\n");
    let plain = plain.trim();
    (!plain.is_empty()).then(|| Lyrics::Plain(plain.to_owned()))
}

/// The best lyrics of a file: the synced tag, the `.lrc` next to it, LRC in
/// the plain tag, then plain text.
#[must_use]
pub fn best_lyrics(file: FileLyrics) -> Option<Lyrics> {
    if !file.synced.is_empty() {
        return Some(Lyrics::Synced(file.synced));
    }
    let lrc = file.lrc.as_deref().and_then(lyrics_from_text);
    let tag = file.plain.as_deref().and_then(lyrics_from_text);
    match (lrc, tag) {
        (Some(l), _) if l.is_synced() => Some(l),
        (_, Some(t)) if t.is_synced() => Some(t),
        (l, t) => l.or(t),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn line(time_ms: u32, text: &str) -> SyncedLine {
        SyncedLine {
            time_ms,
            text: text.into(),
        }
    }

    #[test]
    fn lrc_tags_offsets_and_word_timing() {
        let text = "\u{feff}[ar:Sample Artist]\r\n[offset:+500]\r\n[01:30.00][00:12.5]Chorus\r\n\
                    [00:05:25]<00:05.25>First <00:06.00>line\r\n[00:20]\r\nno time\r\n[00:00.10]Early";
        assert_eq!(
            parse_lrc(text),
            [
                line(0, "Early"),
                line(4_750, "First line"),
                line(12_000, "Chorus"),
                line(19_500, ""),
                line(89_500, "Chorus"),
            ]
        );
        assert!(parse_lrc("Just words\n[chorus]\na < b").is_empty());
        assert!(parse_lrc("[1:2:3:4]x [:] [99999:00]y").is_empty());
    }

    #[test]
    fn text_without_times_is_plain() {
        assert_eq!(
            lyrics_from_text("[ti:Song]\nOne\n\nTwo\n"),
            Some(Lyrics::Plain("One\n\nTwo".into()))
        );
        assert_eq!(lyrics_from_text(" \n[ar:X]\n"), None);
        // Only timed gaps: nothing to show.
        assert_eq!(lyrics_from_text("[00:01.00]\n[00:02.00]"), None);
    }

    #[test]
    fn synced_sources_win_over_plain_ones() {
        let file = |synced: Vec<SyncedLine>, plain: Option<&str>, lrc: Option<&str>| FileLyrics {
            synced,
            plain: plain.map(Into::into),
            lrc: lrc.map(Into::into),
        };
        let timed = |t| Some(Lyrics::Synced(vec![line(1000, t)]));
        let all = file(vec![line(1000, "tag")], Some("p"), Some("[00:01]lrc"));
        assert_eq!(best_lyrics(all), timed("tag"));
        let lrc = file(vec![], Some("[00:01]plain"), Some("[00:01]lrc"));
        assert_eq!(best_lyrics(lrc), timed("lrc"));
        let tag = file(vec![], Some("[00:01]plain"), Some("words"));
        assert_eq!(best_lyrics(tag), timed("plain"));
        let plain = file(vec![], Some("tag words"), None);
        assert_eq!(best_lyrics(plain), Some(Lyrics::Plain("tag words".into())));
        assert_eq!(best_lyrics(FileLyrics::default()), None);
    }
}
