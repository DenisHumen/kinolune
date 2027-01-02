// SPDX-License-Identifier: MPL-2.0

//! What mdadm, smartd and the filesystems say, as notices, and their words.

use serde::{Deserialize, Serialize};

use super::{CRITICAL, INFO, Notice, Params, WARNING, texts};
use crate::{files, json::is_default};

/// A notice to record, a key to resolve, both or nothing. mdadm and smartd may
/// not write under /var/lib: their events go as JSON through the journal.
#[derive(Debug, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct Event {
    pub notice: Notice,
    #[serde(skip_serializing_if = "is_default")]
    pub resolve: String,
    pub add: bool,
}

impl From<Notice> for Event {
    fn from(notice: Notice) -> Self {
        Self {
            notice,
            add: true,
            ..Self::default()
        }
    }
}

/// An event of `mdadm --monitor` (its PROGRAM gets the event, the array and
/// maybe a member). Empty for events that tell nothing to the owner.
pub fn from_mdadm(event: &str, array: &str, member: &str) -> Event {
    let name = files::base(array);
    let mut params = vec![("array", name)];
    if !member.is_empty() {
        params.push(("disk", member));
    }
    let key = format!("raid:{name}");
    match event {
        "Fail" | "FailSpare" => Notice::new(key, "raid_disk_failed", CRITICAL, &params).into(),
        // Not SparesMissing: pools have no spare disks. It comes on every boot
        // when mdadm.conf says spares=1, as it did for arrays recorded during
        // their first sync, and the healthy pool was called degraded for good
        // (BUG-360).
        "DegradedArray" => Notice::new(key, "raid_degraded", CRITICAL, &params).into(),
        "RebuildFinished" | "SpareActive" => Event {
            resolve: key.clone(),
            ..Notice::new(key + ":rebuilt", "raid_rebuilt", INFO, &params).into()
        },
        _ => Event::default(),
    }
}

/// smartd's warning (`-M exec`, its `SMARTD_*` environment).
pub fn from_smartd(env: impl Fn(&str) -> String) -> Event {
    let (disk, kind) = (env("SMARTD_DEVICE"), env("SMARTD_FAILTYPE"));
    if disk.is_empty() || kind == "EmailTest" {
        return Event::default();
    }
    let level = match kind.as_str() {
        "Health" | "FailedHealthCheck" | "FailedOpenDevice" => CRITICAL,
        _ => WARNING,
    };
    let params = [
        ("disk", disk.as_str()),
        ("message", &env("SMARTD_MESSAGE")),
        ("info", &env("SMARTD_DEVICEINFO")),
    ];
    Notice::new(format!("smart:{disk}:{kind}"), "disk_smart", level, &params).into()
}

/// A filesystem at `path` used to the fraction `used`: a warning from 85 %,
/// critical from 95 % (research 05 §3.3), resolved when it has room again.
pub fn from_space(path: &str, used: f64, free: u64) -> Event {
    let key = format!("space:{path}");
    let (code, level) = match used {
        0.95.. => ("space_full", CRITICAL),
        0.85.. => ("space_low", WARNING),
        _ => {
            return Event {
                resolve: key,
                ..Event::default()
            };
        }
    };
    let params = [
        ("path", path),
        ("percent", &format!("{:.0}", used * 100.0)),
        ("free", &human_bytes(free)),
        ("free_bytes", &free.to_string()),
    ];
    Notice::new(key, code, level, &params).into()
}

fn human_bytes(n: u64) -> String {
    if n < 1000 {
        return format!("{n} B");
    }
    let (mut div, mut unit) = (1000, 0);
    while n / div >= 1000 {
        div *= 1000;
        unit += 1;
    }
    let unit = ["k", "M", "G", "T", "P", "E"][unit];
    format!("{:.1} {unit}B", n as f64 / div as f64)
}

/// A size of [`human_bytes`] as people write it: «500 ГБ», «1,5 ТБ».
fn room_in(size: &str, lang: &str) -> String {
    let size = size.replace(".0 ", " ");
    if lang != "ru" && lang != "uk" {
        return size;
    }
    [
        (" kB", " КБ"),
        (" MB", " МБ"),
        (" GB", " ГБ"),
        (" TB", " ТБ"),
        (" PB", " ПБ"),
        (" EB", " ЕБ"),
        (" B", " Б"),
        (".", ","),
    ]
    .iter()
    .fold(size, |s, (from, to)| s.replace(from, to))
}

/// The title and body of a notice in `lang` (ru, uk, en; en otherwise).
pub fn text(n: &Notice, lang: &str) -> (String, String) {
    let list = match lang {
        "ru" => texts::RU,
        "uk" => texts::UK,
        _ => texts::EN,
    };
    let Some((_, title, body)) = list.iter().find(|(code, ..)| *code == n.code) else {
        return (n.code.clone(), String::new());
    };
    (fill(title, &n.params, lang), fill(body, &n.params, lang))
}

fn fill(words: &str, params: &Params, lang: &str) -> String {
    params.iter().fold(words.into(), |s, (k, v)| {
        let gap = format!("{{{k}}}");
        if k == "free" {
            s.replace(&gap, &room_in(v, lang))
        } else {
            s.replace(&gap, v)
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::json;

    #[test]
    fn mdadm_events() {
        let e = from_mdadm("Fail", "/dev/md/media", "/dev/sdb");
        assert!(e.add && e.resolve.is_empty());
        assert_eq!(
            (e.notice.code.as_str(), e.notice.level.as_str()),
            ("raid_disk_failed", CRITICAL)
        );
        assert_eq!(
            (e.notice.params["disk"].as_str(), e.notice.key.as_str()),
            ("/dev/sdb", "raid:media")
        );
        let e = from_mdadm("RebuildFinished", "/dev/md/media", "");
        assert!(e.add && e.notice.code == "raid_rebuilt" && e.resolve == "raid:media");
        for quiet in ["NewArray", "SparesMissing"] {
            let e = from_mdadm(quiet, "/dev/md/media", "");
            assert!(!e.add && e.resolve.is_empty(), "{quiet}");
        }
    }

    /// What an older version has left in the journal is read after an update.
    #[test]
    fn event_as_go_writes() {
        let go = r#"{"notice":{"id":"","key":"raid:media:rebuilt","code":"raid_rebuilt","level":"info","params":{"array":"media"},"first":"0001-01-01T00:00:00Z","last":"0001-01-01T00:00:00Z","count":0,"read":false},"resolve":"raid:media","add":true}"#;
        let e = from_mdadm("SpareActive", "/dev/md/media", "");
        assert_eq!(json::compact(&e).unwrap(), go);
        let back: Event = json::parse(go.as_bytes()).unwrap();
        assert_eq!(
            (back.notice, back.resolve, back.add),
            (e.notice, e.resolve, e.add)
        );
    }

    #[test]
    fn smartd() {
        let env = |kind: &'static str| {
            move |k: &str| {
                match k {
                    "SMARTD_DEVICE" => "/dev/sdc",
                    "SMARTD_FAILTYPE" => kind,
                    "SMARTD_MESSAGE" => "FAILURE PREDICTION",
                    _ => "",
                }
                .to_string()
            }
        };
        let e = from_smartd(env("Health"));
        assert!(e.add && e.notice.level == CRITICAL && e.notice.key == "smart:/dev/sdc:Health");
        assert_eq!(e.notice.params["message"], "FAILURE PREDICTION");
        assert_eq!(
            from_smartd(env("CurrentPendingSector")).notice.level,
            WARNING
        );
        assert!(!from_smartd(env("EmailTest")).add);
        assert!(!from_smartd(|_| String::new()).add);
    }

    #[test]
    fn space() {
        let pool = "/var/srv/pools/media";
        let n = from_space(pool, 0.9, 500_000_000_000).notice;
        assert_eq!(n.code, "space_low");
        assert_eq!(
            (
                n.params["percent"].as_str(),
                n.params["free"].as_str(),
                n.params["free_bytes"].as_str()
            ),
            ("90", "500.0 GB", "500000000000")
        );
        assert!(text(&n, "ru").1.contains("свободно 500 ГБ."));
        let n = from_space(pool, 0.9, 1_500_000_000_000).notice;
        for (lang, want) in [
            ("ru", "свободно 1,5 ТБ."),
            ("uk", "вільно 1,5 ТБ."),
            ("en", "1.5 TB free."),
        ] {
            assert!(text(&n, lang).1.contains(want), "{lang}");
        }
        assert_eq!(from_space("/", 0.97, 1_000_000_000).notice.level, CRITICAL);
        let e = from_space("/", 0.5, 1_000_000_000_000);
        assert!(!e.add && e.resolve == "space:/");
        for (n, want) in [
            (999, "999 B"),
            (1000, "1.0 kB"),
            (999_999, "1000.0 kB"),
            (u64::MAX, "18.4 EB"),
        ] {
            assert_eq!(human_bytes(n), want);
        }
    }

    #[test]
    fn words() {
        let n = from_mdadm("Fail", "/dev/md/media", "/dev/sdb").notice;
        let (title, body) = text(&n, "ru");
        assert_eq!(title, "Отказал диск пула media");
        assert!(body.contains("/dev/sdb"));
        assert_eq!(text(&n, "de").0, "A disk of pool media failed");
        assert_eq!(
            text(&Notice::new("k", "what", INFO, &[]), "en"),
            ("what".into(), String::new())
        );
    }
}
