// SPDX-License-Identifier: MPL-2.0

//! The settings of a person (channel, automatic mode, maintenance window) and
//! their file, settings.json in the state directory.

use std::io;
use std::path::PathBuf;

use chrono::{DateTime, Days, Duration, NaiveTime, TimeZone, Timelike};
use serde::{Deserialize, Deserializer, Serialize};

use crate::json;

/// Channels a device can follow. A channel is a tag in the image registry.
pub const CHANNELS: [&str; 2] = ["stable", "beta"];

/// What the agent does on its own.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum AutoMode {
    /// Only periodic checks, the person sees that an update is out.
    Off,
    /// Check and download, install when asked to.
    Download,
    /// Check, download, install and restart in the maintenance window when
    /// nobody is watching.
    Install,
}

impl AutoMode {
    pub fn parse(s: &str) -> Result<Self, String> {
        match s {
            "off" => Ok(AutoMode::Off),
            "download" => Ok(AutoMode::Download),
            "install" => Ok(AutoMode::Install),
            _ => Err(format!("auto: {s:?} is not off, download or install")),
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Settings {
    pub channel: String,
    pub auto: AutoMode,
    /// "HH:MM-HH:MM" in the local time of the device; may pass midnight.
    pub window: String,
}

impl Default for Settings {
    fn default() -> Self {
        Settings {
            channel: "stable".into(),
            auto: AutoMode::Install,
            window: "03:00-05:00".into(),
        }
    }
}

/// A partial change; what is not named stays.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(default)]
pub struct Patch {
    pub channel: Option<String>,
    #[serde(deserialize_with = "auto_or_bool")]
    pub auto: Option<String>,
    pub window: Option<String>,
}

/// `auto` is a word or true/false: true means install.
fn auto_or_bool<'de, D: Deserializer<'de>>(d: D) -> Result<Option<String>, D::Error> {
    #[derive(Deserialize)]
    #[serde(
        untagged,
        expecting = "auto: want \"off\", \"download\", \"install\" or a boolean"
    )]
    enum Auto {
        Bool(bool),
        Word(String),
    }
    Ok(Some(match Auto::deserialize(d)? {
        Auto::Bool(true) => "install".into(),
        Auto::Bool(false) => "off".into(),
        Auto::Word(w) => w,
    }))
}

impl Settings {
    /// These settings with the change applied, or what is wrong with it.
    pub fn with(&self, patch: &Patch) -> Result<Settings, String> {
        let channel = patch.channel.as_ref().unwrap_or(&self.channel).clone();
        if !CHANNELS.contains(&channel.as_str()) {
            return Err(format!(
                "channel: {channel:?} is not one of [{}]",
                CHANNELS.join(" ")
            ));
        }
        let auto = patch
            .auto
            .as_deref()
            .map_or(Ok(self.auto), AutoMode::parse)?;
        let window = patch.window.as_ref().unwrap_or(&self.window).clone();
        Window::parse(&window)?;
        Ok(Settings {
            channel,
            auto,
            window,
        })
    }
}

/// A daily range of time, in minutes since midnight.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Window {
    start: u32,
    end: u32,
}

impl Window {
    /// Parses "HH:MM-HH:MM".
    pub fn parse(s: &str) -> Result<Window, String> {
        let bad = || format!("window: {s:?} is not HH:MM-HH:MM");
        let &[h1, h2, b':', m1, m2, b'-', h3, h4, b':', m3, m4] = s.as_bytes() else {
            return Err(bad());
        };
        let num = |a: u8, b: u8| {
            (a.is_ascii_digit() && b.is_ascii_digit())
                .then(|| u32::from(a - b'0') * 10 + u32::from(b - b'0'))
        };
        let (Some(sh), Some(sm), Some(eh), Some(em)) =
            (num(h1, h2), num(m1, m2), num(h3, h4), num(m3, m4))
        else {
            return Err(bad());
        };
        if sh > 23 || eh > 23 || sm > 59 || em > 59 {
            return Err(format!("window: {s:?} has an invalid time"));
        }
        let w = Window {
            start: sh * 60 + sm,
            end: eh * 60 + em,
        };
        if w.start == w.end {
            return Err(format!("window: {s:?} is empty"));
        }
        Ok(w)
    }

    /// Whether `t` is inside, by the clock of its own zone. The last minute
    /// is not.
    pub fn contains<Tz: TimeZone>(self, t: &DateTime<Tz>) -> bool {
        let m = t.hour() * 60 + t.minute();
        if self.start < self.end {
            m >= self.start && m < self.end
        } else {
            m >= self.start || m < self.end // passes midnight
        }
    }

    /// The next moment the window opens; `t` itself when it is open.
    pub fn next_start<Tz: TimeZone>(self, t: &DateTime<Tz>) -> DateTime<Tz> {
        if self.contains(t) {
            return t.clone();
        }
        let today = midnight(t, 0) + Duration::minutes(i64::from(self.start));
        if today > *t {
            today
        } else {
            midnight(t, 1) + Duration::minutes(i64::from(self.start))
        }
    }
}

/// The start of the day `days` after the one of `t`.
fn midnight<Tz: TimeZone>(t: &DateTime<Tz>, days: u64) -> DateTime<Tz> {
    let day = t
        .date_naive()
        .checked_add_days(Days::new(days))
        .unwrap_or(t.date_naive())
        .and_time(NaiveTime::MIN);
    let zone = t.timezone();
    zone.from_local_datetime(&day)
        .earliest()
        // Clocks go forward at midnight: an hour before it exists.
        .or_else(|| {
            Some(
                zone.from_local_datetime(&(day - Duration::hours(1)))
                    .earliest()?
                    + Duration::hours(1),
            )
        })
        .unwrap_or_else(|| t.clone())
}

/// settings.json.
#[derive(Clone, Debug)]
pub struct Store {
    pub path: PathBuf,
    /// The automatic mode until a person chooses one.
    pub auto: AutoMode,
}

impl Store {
    pub fn defaults(&self) -> Settings {
        Settings {
            auto: self.auto,
            ..Settings::default()
        }
    }

    /// Reads the settings; without a file they are the defaults.
    pub fn load(&self) -> Result<Settings, String> {
        let at = |e: &dyn std::fmt::Display| format!("{}: {e}", self.path.display());
        match json::read::<Patch>(&self.path) {
            Ok(saved) => self.defaults().with(&saved).map_err(|e| at(&e)),
            Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(self.defaults()),
            Err(e) => Err(at(&e)),
        }
    }

    pub fn save(&self, s: &Settings) -> io::Result<()> {
        json::write_atomic(&self.path, s)
    }
}

#[cfg(test)]
mod tests {
    use std::fs;
    use std::os::unix::fs::PermissionsExt;

    use chrono::Utc;

    use super::*;

    fn at(h: u32, m: u32) -> DateTime<Utc> {
        Utc.with_ymd_and_hms(2026, 11, 25, h, m, 0).unwrap()
    }

    fn patch(body: &str) -> Patch {
        json::parse(body.as_bytes()).unwrap()
    }

    #[test]
    fn parse_window() {
        for (s, start, end) in [
            ("03:00-05:00", 180, 300),
            ("23:30-01:00", 1410, 60),
            ("00:00-23:59", 0, 1439),
        ] {
            assert_eq!(Window::parse(s), Ok(Window { start, end }), "{s}");
        }
        for s in [
            "",
            "3:00-5:00",
            "03:00-03:00",
            "24:00-01:00",
            "03:60-04:00",
            "03:00_05:00",
            "aa:bb-cc:dd",
            "03:00-05:00 ",
        ] {
            assert!(Window::parse(s).is_err(), "{s}");
        }
    }

    #[test]
    fn window_contains() {
        let w = Window::parse("03:00-05:00").unwrap();
        for (h, m, inside) in [
            (2, 59, false),
            (3, 0, true),
            (4, 59, true),
            (5, 0, false),
            (15, 0, false),
        ] {
            assert_eq!(w.contains(&at(h, m)), inside, "{h}:{m}");
        }
        let wrap = Window::parse("23:30-01:00").unwrap();
        for (h, m, inside) in [
            (23, 29, false),
            (23, 30, true),
            (0, 0, true),
            (0, 59, true),
            (1, 0, false),
            (12, 0, false),
        ] {
            assert_eq!(wrap.contains(&at(h, m)), inside, "{h}:{m}");
        }
    }

    #[test]
    fn window_next_start() {
        let w = Window::parse("03:00-05:00").unwrap();
        assert_eq!(w.next_start(&at(1, 0)), at(3, 0));
        assert_eq!(w.next_start(&at(4, 0)), at(4, 0));
        assert_eq!(w.next_start(&at(6, 0)), at(3, 0) + Duration::days(1));
        assert_eq!(
            Window::parse("23:30-01:00").unwrap().next_start(&at(12, 0)),
            at(23, 30)
        );
    }

    #[test]
    fn validate() {
        assert!(Settings::default().with(&Patch::default()).is_ok());
        for body in [
            r#"{"channel":"nightly"}"#,
            r#"{"auto":"always"}"#,
            r#"{"window":"soon"}"#,
        ] {
            assert!(Settings::default().with(&patch(body)).is_err(), "{body}");
        }
    }

    #[test]
    fn auto_mode_json() {
        for (body, want) in [
            (r#"{"auto":true}"#, AutoMode::Install),
            (r#"{"auto":false}"#, AutoMode::Off),
            (r#"{"auto":"download"}"#, AutoMode::Download),
            (r#"{"auto":null}"#, AutoMode::Install),
        ] {
            assert_eq!(
                Settings::default().with(&patch(body)).unwrap().auto,
                want,
                "{body}"
            );
        }
        assert!(json::parse::<Patch>(br#"{"auto":3}"#).is_err());
    }

    #[test]
    fn patch_keeps_the_rest() {
        let s = Settings::default()
            .with(&patch(r#"{"channel":"beta","window":"01:00-02:00"}"#))
            .unwrap();
        assert_eq!(
            s,
            Settings {
                channel: "beta".into(),
                auto: AutoMode::Install,
                window: "01:00-02:00".into()
            }
        );
    }

    #[test]
    fn store_default_auto() {
        let dir = tempfile::tempdir().unwrap();
        let st = Store {
            path: dir.path().join("settings.json"),
            auto: AutoMode::Download,
        };
        let mut s = st.load().unwrap();
        assert_eq!(
            s,
            Settings {
                auto: AutoMode::Download,
                ..Settings::default()
            }
        );
        // A choice of the person wins.
        s.auto = AutoMode::Install;
        st.save(&s).unwrap();
        assert_eq!(st.load().unwrap().auto, AutoMode::Install);
    }

    #[test]
    fn store() {
        let dir = tempfile::tempdir().unwrap();
        let st = Store {
            path: dir.path().join("sub/settings.json"),
            auto: AutoMode::Install,
        };
        assert_eq!(st.load(), Ok(Settings::default()));
        let want = Settings {
            channel: "beta".into(),
            auto: AutoMode::Download,
            window: "23:30-01:00".into(),
        };
        st.save(&want).unwrap();
        assert_eq!(st.load(), Ok(want));
        assert_eq!(
            fs::read_to_string(&st.path).unwrap(),
            "{\n  \"channel\": \"beta\",\n  \"auto\": \"download\",\n  \"window\": \"23:30-01:00\"\n}\n"
        );
        let mode = |p: &std::path::Path| fs::metadata(p).unwrap().permissions().mode() & 0o777;
        assert_eq!(
            (mode(&st.path), mode(&dir.path().join("sub"))),
            (0o600, 0o700)
        );
        assert_eq!(
            fs::read_dir(dir.path().join("sub")).unwrap().count(),
            1,
            "temporary files left"
        );
        for broken in ["{broken", r#"{"channel":"gamma"}"#] {
            fs::write(&st.path, broken).unwrap();
            assert!(st.load().is_err(), "{broken}");
        }
        // A field of a newer version does not lose the settings.
        fs::write(&st.path, r#"{"channel":"beta","colour":"red"}"#).unwrap();
        assert_eq!(st.load().unwrap().channel, "beta");
    }
}
