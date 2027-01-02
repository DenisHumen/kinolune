// SPDX-License-Identifier: MPL-2.0

//! Moments as text: RFC 3339 with the offset of this device, `Z` in UTC. The
//! files and the API have always had this form.

use jiff::Timestamp;
use jiff::fmt::temporal::DateTimePrinter;
use jiff::tz::{Offset, TimeZone};

/// `digits` of the second; `None`: as many as there are.
pub fn text(t: Timestamp, digits: Option<u8>) -> String {
    in_offset(t, TimeZone::system().to_offset(t), digits)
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
    use super::*;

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
