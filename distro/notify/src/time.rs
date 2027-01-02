// SPDX-License-Identifier: MPL-2.0

//! Moments as the files of Kinolune OS keep them: RFC 3339 with the offset of
//! the writer and as many digits of a second as are needed, the way Go's
//! `time.Time` writes JSON. `alpha-admin` reads and writes the same files.

use std::{
    fmt,
    ops::{Add, Sub},
    time::{Duration, SystemTime, UNIX_EPOCH},
};

use serde::{Deserialize, Deserializer, Serialize, Serializer, de::Error as _};

use crate::sys;

const DAY: i64 = 86_400;
const DAYS: [&str; 7] = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
const MONTHS: [&str; 12] = [
    "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
];

#[derive(Debug, Clone, Copy)]
pub struct Time {
    secs: i64,
    nanos: u32,
    /// Seconds east of UTC, only for how it is written.
    offset: i32,
}

/// The calendar of a [`Time`] by its own offset.
struct Calendar {
    year: i64,
    month: u8,
    day: u8,
    weekday: u8,
    hour: u8,
    minute: u8,
    second: u8,
}

impl Time {
    /// Go's zero time, 1 January of year 1: «never».
    pub const ZERO: Self = Self {
        secs: -62_135_596_800,
        nanos: 0,
        offset: 0,
    };

    /// Now by the clock and the time zone of the server.
    pub fn now() -> Self {
        Self::from(SystemTime::now())
    }

    pub fn unix(secs: i64) -> Self {
        Self {
            secs,
            nanos: 0,
            offset: sys::utc_offset(secs),
        }
    }

    pub fn is_zero(&self) -> bool {
        *self == Self::ZERO
    }

    /// In UTC, to a whole second.
    pub fn utc_seconds(self) -> Self {
        Self {
            nanos: 0,
            offset: 0,
            ..self
        }
    }

    /// How long ago `earlier` was; zero when it is later.
    pub fn since(self, earlier: Self) -> Duration {
        let nanos = i128::from(self.secs - earlier.secs) * 1_000_000_000 + i128::from(self.nanos)
            - i128::from(earlier.nanos);
        u64::try_from(nanos.max(0)).map_or(Duration::MAX, Duration::from_nanos)
    }

    /// Minutes since midnight on the clock of the writer.
    pub fn minute_of_day(&self) -> u32 {
        let c = self.calendar();
        u32::from(c.hour) * 60 + u32::from(c.minute)
    }

    fn calendar(&self) -> Calendar {
        let local = self.secs + i64::from(self.offset);
        let (days, rest) = (local.div_euclid(DAY), local.rem_euclid(DAY));
        // Howard Hinnant's civil_from_days.
        let z = days + 719_468;
        let era = z.div_euclid(146_097);
        let doe = z.rem_euclid(146_097);
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
        let mp = (5 * doy + 2) / 153;
        let month = if mp < 10 { mp + 3 } else { mp - 9 };
        Calendar {
            year: yoe + era * 400 + i64::from(month <= 2),
            month: month as u8,
            day: (doy - (153 * mp + 2) / 5 + 1) as u8,
            weekday: (days + 4).rem_euclid(7) as u8,
            hour: (rest / 3600) as u8,
            minute: (rest % 3600 / 60) as u8,
            second: (rest % 60) as u8,
        }
    }

    /// As in a letter: `Fri, 01 Jan 2027 21:00:00 +0200`.
    pub fn rfc1123(&self) -> String {
        let c = self.calendar();
        let (sign, hours, minutes) = self.zone();
        format!(
            "{}, {:02} {} {:04} {:02}:{:02}:{:02} {sign}{hours:02}{minutes:02}",
            DAYS[usize::from(c.weekday)],
            c.day,
            MONTHS[usize::from(c.month) - 1],
            c.year,
            c.hour,
            c.minute,
            c.second
        )
    }

    /// As in syslog: `Jan  1 21:00:00`.
    pub fn stamp(&self) -> String {
        let c = self.calendar();
        format!(
            "{} {:2} {:02}:{:02}:{:02}",
            MONTHS[usize::from(c.month) - 1],
            c.day,
            c.hour,
            c.minute,
            c.second
        )
    }

    fn zone(&self) -> (char, i32, i32) {
        let sign = if self.offset < 0 { '-' } else { '+' };
        let minutes = self.offset.abs() / 60;
        (sign, minutes / 60, minutes % 60)
    }

    fn parse(s: &str) -> Option<Self> {
        let b = s.as_bytes();
        let num = |from: usize, len: usize| -> Option<i64> {
            let d = b.get(from..from + len)?;
            d.iter()
                .all(u8::is_ascii_digit)
                .then(|| d.iter().fold(0, |n, c| n * 10 + i64::from(c - b'0')))
        };
        let is = |at: usize, c: u8| (b.get(at) == Some(&c)).then_some(());
        let (year, month, day) = (num(0, 4)?, num(5, 2)?, num(8, 2)?);
        let (hour, minute, second) = (num(11, 2)?, num(14, 2)?, num(17, 2)?);
        for (at, c) in [(4, b'-'), (7, b'-'), (10, b'T'), (13, b':'), (16, b':')] {
            is(at, c)?;
        }
        let mut at = 19;
        let mut nanos = 0;
        if is(at, b'.').is_some() {
            let digits = b[at + 1..]
                .iter()
                .take_while(|c| c.is_ascii_digit())
                .count();
            if digits == 0 {
                return None;
            }
            for i in 0..9 {
                let d = if i < digits { b[at + 1 + i] - b'0' } else { 0 };
                nanos = nanos * 10 + u32::from(d);
            }
            at += 1 + digits;
        }
        let offset = match *b.get(at)? {
            b'Z' => {
                at += 1;
                0
            }
            sign @ (b'+' | b'-') => {
                let (h, m) = (num(at + 1, 2)?, num(at + 4, 2)?);
                is(at + 3, b':')?;
                if h > 24 || m > 60 {
                    return None;
                }
                at += 6;
                (h * 3600 + m * 60) as i32 * if sign == b'-' { -1 } else { 1 }
            }
            _ => return None,
        };
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
        let long = match month {
            2 => 28 + i64::from(leap),
            4 | 6 | 9 | 11 => 30,
            1..=12 => 31,
            _ => return None,
        };
        if at != b.len() || !(1..=long).contains(&day) || hour > 23 || minute > 59 || second > 59 {
            return None;
        }
        // Howard Hinnant's days_from_civil.
        let y = year - i64::from(month <= 2);
        let era = y.div_euclid(400);
        let yoe = y.rem_euclid(400);
        let doy = (153 * ((month + 9) % 12) + 2) / 5 + day - 1;
        let days = era * 146_097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719_468;
        Some(Self {
            secs: days * DAY + hour * 3600 + minute * 60 + second - i64::from(offset),
            nanos,
            offset,
        })
    }
}

impl From<SystemTime> for Time {
    fn from(t: SystemTime) -> Self {
        let (secs, nanos) = match t.duration_since(UNIX_EPOCH) {
            Ok(d) => (d.as_secs() as i64, d.subsec_nanos()),
            Err(e) => (-(e.duration().as_secs() as i64), 0),
        };
        Self {
            nanos,
            ..Self::unix(secs)
        }
    }
}

impl Default for Time {
    fn default() -> Self {
        Self::ZERO
    }
}

impl PartialEq for Time {
    fn eq(&self, other: &Self) -> bool {
        (self.secs, self.nanos) == (other.secs, other.nanos)
    }
}
impl Eq for Time {}
impl PartialOrd for Time {
    fn partial_cmp(&self, other: &Self) -> Option<std::cmp::Ordering> {
        Some(self.cmp(other))
    }
}
impl Ord for Time {
    fn cmp(&self, other: &Self) -> std::cmp::Ordering {
        (self.secs, self.nanos).cmp(&(other.secs, other.nanos))
    }
}

impl Add<Duration> for Time {
    type Output = Self;
    fn add(self, d: Duration) -> Self {
        let nanos = self.nanos + d.subsec_nanos();
        Self {
            secs: self.secs + d.as_secs() as i64 + i64::from(nanos / 1_000_000_000),
            nanos: nanos % 1_000_000_000,
            ..self
        }
    }
}

impl Sub<Duration> for Time {
    type Output = Self;
    fn sub(self, d: Duration) -> Self {
        let (nanos, less) = match self.nanos.checked_sub(d.subsec_nanos()) {
            Some(n) => (n, 0),
            None => (self.nanos + 1_000_000_000 - d.subsec_nanos(), 1),
        };
        Self {
            secs: self.secs - d.as_secs() as i64 - less,
            nanos,
            ..self
        }
    }
}

impl fmt::Display for Time {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let c = self.calendar();
        write!(
            f,
            "{:04}-{:02}-{:02}T{:02}:{:02}:{:02}",
            c.year, c.month, c.day, c.hour, c.minute, c.second
        )?;
        if self.nanos != 0 {
            write!(f, ".{}", format!("{:09}", self.nanos).trim_end_matches('0'))?;
        }
        if self.offset == 0 {
            return f.write_str("Z");
        }
        let (sign, hours, minutes) = self.zone();
        write!(f, "{sign}{hours:02}:{minutes:02}")
    }
}

impl Serialize for Time {
    fn serialize<S: Serializer>(&self, s: S) -> Result<S::Ok, S::Error> {
        s.collect_str(self)
    }
}

impl<'de> Deserialize<'de> for Time {
    fn deserialize<D: Deserializer<'de>>(d: D) -> Result<Self, D::Error> {
        let s = String::deserialize(d)?;
        Self::parse(&s).ok_or_else(|| D::Error::custom(format!("not a time: {s:?}")))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn written_as_go_does() {
        for s in [
            "0001-01-01T00:00:00Z",
            "1969-12-31T23:59:59.5Z",
            "2000-02-29T12:00:00+05:45",
            "2026-12-31T23:59:59.000000001-03:30",
            "2027-01-02T10:20:30.12345+02:00",
            "9999-12-31T23:59:59Z",
        ] {
            assert_eq!(Time::parse(s).unwrap().to_string(), s);
        }
        assert!(Time::parse("0001-01-01T00:00:00Z").unwrap().is_zero());
        for s in [
            "",
            "2027-02-29T00:00:00Z",
            "2027-01-02 10:20:30Z",
            "2027-01-02T10:20:30",
            "2027-01-02T10:20:30.Z",
            "2027-01-02T10:20:30Zx",
            "2027-1-02T10:20:30Z",
        ] {
            assert!(Time::parse(s).is_none(), "{s}");
        }
        let t = Time::parse("2027-01-01T21:05:06+02:00").unwrap();
        assert_eq!(t.rfc1123(), "Fri, 01 Jan 2027 21:05:06 +0200");
        assert_eq!(t.stamp(), "Jan  1 21:05:06");
        assert_eq!(t.minute_of_day(), 21 * 60 + 5);
        assert_eq!(t.utc_seconds().to_string(), "2027-01-01T19:05:06Z");
        let half = Duration::from_millis(1500);
        assert_eq!((t - half).to_string(), "2027-01-01T21:05:04.5+02:00");
        assert_eq!(t - half + half, t);
        assert_eq!(t.since(t - half), half);
        assert_eq!((t - half).since(t), Duration::ZERO);
    }
}
