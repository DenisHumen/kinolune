// SPDX-License-Identifier: MPL-2.0
//! When a home video was shot (BUG-313). The file's own time is the time of
//! the last copy once the footage went to a NAS or through an upload, so it
//! comes last. Before it, in this order:
//!
//! 1. `com.apple.quicktime.creationdate`: the shot with its time zone; an
//!    export keeps it;
//! 2. the date in the file name (`VID_20240817_191512`,
//!    `2024-08-17 19.15.12`, `IMG-20240817-WA0003`): the clock of the
//!    camera, `PXL_…` in UTC;
//! 3. `creation_time` of the container, which an editor writes anew.

use pa_library::rusqlite::{Connection, OptionalExtension};

use crate::Error;
use crate::airing::parse_rfc3339_ms;

/// Cameras without a set clock write 1904, 1970 or 1980.
const FIRST_YEAR: u32 = 1990;
const LAST_YEAR: u32 = 2099;

/// Digits of `b[at..at + n]` as a number.
fn num(b: &[u8], at: usize, n: usize) -> Option<u32> {
    let s = b.get(at..at + n)?;
    s.iter()
        .all(u8::is_ascii_digit)
        .then(|| s.iter().fold(0, |a, c| a * 10 + u32::from(c - b'0')))
}

fn date(y: u32, m: u32, d: u32) -> Option<(u32, u32, u32)> {
    let days = match m {
        4 | 6 | 9 | 11 => 30,
        2 if y.is_multiple_of(4) && (!y.is_multiple_of(100) || y.is_multiple_of(400)) => 29,
        2 => 28,
        1..=12 => 31,
        _ => return None,
    };
    ((FIRST_YEAR..=LAST_YEAR).contains(&y) && (1..=days).contains(&d)).then_some((y, m, d))
}

fn clock(h: Option<u32>, m: Option<u32>, s: Option<u32>) -> Option<(u32, u32, u32)> {
    match (h?, m?, s?) {
        (h, m, s) if h < 24 && m < 60 && s < 60 => Some((h, m, s)),
        _ => None,
    }
}

/// `183000`, `18-30-00`, `18.30.00` at `at`.
fn clock_at(b: &[u8], at: usize) -> Option<(u32, u32, u32)> {
    if let Some(c) = clock(num(b, at, 2), num(b, at + 2, 2), num(b, at + 4, 2)) {
        return Some(c);
    }
    let sep = |i: usize| b.get(i).is_some_and(|c| b".-:_".contains(c));
    if sep(at + 2) && sep(at + 5) {
        return clock(num(b, at, 2), num(b, at + 3, 2), num(b, at + 6, 2));
    }
    None
}

/// The first date in a file name as `YYYY-MM-DD HH:MM:SS`; noon when the
/// name has no time.
fn name_stamp(name: &str) -> Option<String> {
    let b = name.as_bytes();
    let sep = |i: usize| b.get(i).is_some_and(|c| b"-._".contains(c));
    for i in 0..b.len() {
        if !b[i].is_ascii_digit() || (i > 0 && b[i - 1].is_ascii_digit()) {
            continue;
        }
        let run = b[i..].iter().take_while(|c| c.is_ascii_digit()).count();
        // The date and where it ends; the time may follow it at once.
        let (day, end) = match run {
            // `20240817`, `20240817191512`, with milliseconds.
            8 | 14 | 17 => (
                num(b, i, 4)
                    .zip(num(b, i + 4, 2))
                    .zip(num(b, i + 6, 2))
                    .and_then(|((y, m), d)| date(y, m, d)),
                i + 8,
            ),
            // `2024-08-17`, and `2024_0817` of dash cams.
            4 if sep(i + 4) => {
                let y = num(b, i, 4)?;
                if sep(i + 7) && b[i + 4] == b[i + 7] {
                    (
                        num(b, i + 5, 2)
                            .zip(num(b, i + 8, 2))
                            .and_then(|(m, d)| date(y, m, d)),
                        i + 10,
                    )
                } else {
                    (
                        num(b, i + 5, 2)
                            .zip(num(b, i + 7, 2))
                            .and_then(|(m, d)| date(y, m, d)),
                        i + 9,
                    )
                }
            }
            _ => continue,
        };
        let Some((y, m, d)) = day else { continue };
        if run == 4 && b.get(end).is_some_and(u8::is_ascii_digit) {
            continue;
        }
        let time = if run > 8 {
            clock_at(b, end)
        } else if b[end..].starts_with(b" at ") {
            clock_at(b, end + 4)
        } else if b.get(end).is_some_and(|c| b"_- .tT".contains(c)) {
            clock_at(b, end + 1)
        } else {
            None
        };
        let (h, min, s) = time.unwrap_or((12, 0, 0));
        return Some(format!("{y:04}-{m:02}-{d:02} {h:02}:{min:02}:{s:02}"));
    }
    None
}

/// A tag's RFC 3339 time (QuickTime writes the zone as `+0300`).
fn tag_ms(tags: &[(String, String)], key: &str) -> Option<i64> {
    let v = tags.iter().find(|(k, _)| k == key)?.1.trim();
    let y = num(v.as_bytes(), 0, 4)?;
    if !(FIRST_YEAR..=LAST_YEAR).contains(&y) {
        return None;
    }
    let n = v.len();
    let colon = v.is_ascii()
        && n > 5
        && matches!(v.as_bytes()[n - 5], b'+' | b'-')
        && num(v.as_bytes(), n - 4, 4).is_some();
    if colon {
        parse_rfc3339_ms(&format!("{}:{}", &v[..n - 2], &v[n - 2..]))
    } else {
        parse_rfc3339_ms(v)
    }
}

/// When the video `name` (without its extension) with the container `tags`
/// was shot, Unix ms; `None` when nothing but the file's time says it.
pub(crate) fn shot_at_ms(
    conn: &Connection,
    name: &str,
    tags: &[(String, String)],
) -> Result<Option<i64>, Error> {
    if let Some(ms) = tag_ms(tags, "com.apple.quicktime.creationdate") {
        return Ok(Some(ms));
    }
    if let Some(stamp) = name_stamp(name) {
        // SQLite knows the time zone of the device; nothing else here does.
        let utc = name
            .get(..4)
            .is_some_and(|p| p.eq_ignore_ascii_case("pxl_"));
        let sql = if utc {
            "SELECT CAST(strftime('%s', ?1) AS INTEGER)"
        } else {
            "SELECT CAST(strftime('%s', ?1, 'utc') AS INTEGER)"
        };
        let secs: Option<i64> = conn
            .prepare_cached(sql)?
            .query_row([&stamp], |r| r.get(0))
            .optional()?
            .flatten();
        if let Some(s) = secs {
            return Ok(Some(s * 1000));
        }
    }
    Ok(tag_ms(tags, "creation_time"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dates_in_names() {
        for (name, want) in [
            ("VID_20240817_191512", "2024-08-17 19:15:12"),
            ("PXL_20240817_191512123", "2024-08-17 19:15:12"),
            ("20240817191512", "2024-08-17 19:15:12"),
            ("20240817_191512(1)", "2024-08-17 19:15:12"),
            ("2024-08-17 19.15.12", "2024-08-17 19:15:12"),
            ("signal-2024-08-17-19-15-12", "2024-08-17 19:15:12"),
            (
                "Screen Recording 2024-08-17 at 19.15.12",
                "2024-08-17 19:15:12",
            ),
            ("2024_0817_191512_001", "2024-08-17 19:15:12"),
            ("VID-20240817-WA0003", "2024-08-17 12:00:00"),
            ("Birthday 2024-08-17", "2024-08-17 12:00:00"),
            ("Аня 2024.08.17", "2024-08-17 12:00:00"),
            // No such time: the day still counts.
            ("VID_20240817_991512", "2024-08-17 12:00:00"),
        ] {
            assert_eq!(name_stamp(name).as_deref(), Some(want), "{name}");
        }
        for name in [
            "IMG_1234",
            "GX010123",
            "20241317_101010",
            "20230229",
            "RPReplay_Final1718210000",
            "Movie 2024",
            "2024-08",
            "2024-08-171",
            "12345678",
            "",
        ] {
            assert_eq!(name_stamp(name), None, "{name}");
        }
    }

    #[test]
    fn the_shot_comes_from_the_best_source() {
        let conn = Connection::open_in_memory().unwrap();
        let tag = |k: &str, v: &str| (k.to_owned(), v.to_owned());
        let apple = tag(
            "com.apple.quicktime.creationdate",
            "2024-08-17T19:15:12+0300",
        );
        let made = tag("creation_time", "2024-08-20T10:00:00.000000Z");
        let at = |name: &str, tags: &[(String, String)]| shot_at_ms(&conn, name, tags).unwrap();
        assert_eq!(
            at("IMG_1", &[made.clone(), apple.clone()]),
            Some(1_723_911_312_000)
        );
        // A Pixel names its files in UTC, whatever the zone of the device.
        assert_eq!(
            at("PXL_20240817_161512123", std::slice::from_ref(&made)),
            Some(1_723_911_312_000)
        );
        // Any other name is the clock of the camera: within a day of UTC.
        let local = at("VID_20240817_161512", std::slice::from_ref(&made)).unwrap();
        assert!((local - 1_723_911_312_000).abs() <= 14 * 3_600_000);
        assert_eq!(at("IMG_1", &[made]), Some(1_724_148_000_000));
        // A camera without a set clock says nothing.
        assert_eq!(
            at(
                "IMG_1",
                &[tag("creation_time", "1970-01-01T00:00:00.000000Z")]
            ),
            None
        );
        assert_eq!(at("IMG_1", &[]), None);
    }
}
