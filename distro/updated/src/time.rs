// SPDX-License-Identifier: MPL-2.0

//! Moments as text: RFC 3339 with the offset of this device, `Z` in UTC. The
//! files and the API have always had this form.

use std::ffi::OsStr;
use std::fs;
use std::io;
use std::path::Path;

use jiff::Timestamp;
use jiff::fmt::temporal::DateTimePrinter;
use jiff::tz::{Offset, TimeZone};

/// The zone of this device, as it is now. `TimeZone::system()` keeps its
/// answer for minutes: a zone chosen in the first steps of a new server would
/// reach the window of the updates late (BUG-891).
pub fn zone() -> TimeZone {
    zone_of(
        std::env::var_os("TZ").as_deref(),
        Path::new("/etc/localtime"),
    )
}

#[allow(clippy::disallowed_methods, reason = "what the link does not say")]
fn zone_of(tz: Option<&OsStr>, localtime: &Path) -> TimeZone {
    if tz.is_some_and(|tz| !tz.is_empty()) {
        return TimeZone::system();
    }
    let named = match fs::read_link(localtime) {
        Err(e) if e.kind() == io::ErrorKind::NotFound => return TimeZone::UTC, // localtime(5)
        link => link.ok(),
    };
    named
        .as_ref()
        .and_then(|link| link.to_str()?.split_once("zoneinfo/"))
        .and_then(|(_, name)| TimeZone::get(name).ok())
        .unwrap_or_else(TimeZone::system)
}

/// `digits` of the second; `None`: as many as there are.
pub fn text(t: Timestamp, digits: Option<u8>) -> String {
    in_offset(t, zone().to_offset(t), digits)
}

fn in_offset(t: Timestamp, offset: Offset, digits: Option<u8>) -> String {
    let printer = DateTimePrinter::new().precision(digits);
    if offset == Offset::UTC {
        printer.timestamp_to_string(&t)
    } else {
        printer.timestamp_with_offset_to_string(&t, offset)
    }
}

/// `#[serde(with = "time::local")]` for a moment written by this device.
pub mod local {
    use jiff::Timestamp;
    use serde::{Deserialize, Deserializer, Serializer};

    pub fn serialize<S: Serializer>(t: &Timestamp, s: S) -> Result<S::Ok, S::Error> {
        s.serialize_str(&super::text(*t, None))
    }

    pub fn deserialize<'de, D: Deserializer<'de>>(d: D) -> Result<Timestamp, D::Error> {
        Timestamp::deserialize(d)
    }
}

/// The same for a field that may be missing.
pub mod maybe_local {
    use jiff::Timestamp;
    use serde::{Deserialize, Deserializer, Serializer};

    pub fn serialize<S: Serializer>(t: &Option<Timestamp>, s: S) -> Result<S::Ok, S::Error> {
        match t {
            Some(t) => super::local::serialize(t, s),
            None => s.serialize_none(),
        }
    }

    pub fn deserialize<'de, D: Deserializer<'de>>(d: D) -> Result<Option<Timestamp>, D::Error> {
        Option::deserialize(d)
    }
}

#[cfg(test)]
mod tests {
    use std::os::unix::fs::symlink;

    use super::*;

    /// The zone is chosen while the agent runs: the window follows at once.
    #[test]
    fn the_zone_is_followed_at_once() {
        let dir = tempfile::tempdir().unwrap();
        let link = dir.path().join("localtime");
        let t: Timestamp = "2027-01-07T01:30:00Z".parse().unwrap();
        let hour = |tz: Option<&str>| {
            zone_of(tz.map(OsStr::new), &link)
                .to_datetime(t)
                .time()
                .hour()
        };
        assert_eq!(hour(None), 1, "no link: UTC");
        for (zone, want) in [("Europe/Kyiv", 3), ("Asia/Tokyo", 10), ("Etc/UTC", 1)] {
            let _ = fs::remove_file(&link);
            symlink(format!("../usr/share/zoneinfo/{zone}"), &link).unwrap();
            assert_eq!(hour(None), want, "{zone}");
            assert_eq!(hour(Some("")), want, "{zone}, an empty TZ");
        }
    }

    #[test]
    fn the_form_of_rfc_3339() {
        let t: Timestamp = "2026-11-25T03:00:00.120000009Z".parse().unwrap();
        let kyiv = Offset::from_seconds(2 * 3600).unwrap();
        assert_eq!(
            in_offset(t, Offset::UTC, None),
            "2026-11-25T03:00:00.120000009Z"
        );
        assert_eq!(
            in_offset(t, Offset::UTC, Some(3)),
            "2026-11-25T03:00:00.120Z"
        );
        assert_eq!(
            in_offset(t, kyiv, None),
            "2026-11-25T05:00:00.120000009+02:00"
        );
        // What Go wrote reads back, its "no time" too.
        for (text, second) in [
            ("2026-11-25T05:00:00.120000009+02:00", t.as_second()),
            ("2026-11-25T03:00:00Z", t.as_second()),
            ("0001-01-01T00:00:00Z", -62_135_596_800),
        ] {
            assert_eq!(
                text.parse::<Timestamp>().unwrap().as_second(),
                second,
                "{text}"
            );
        }
    }
}
