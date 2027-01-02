// SPDX-License-Identifier: MPL-2.0

//! Where notices go besides the page (DIST-073): a letter and an ntfy topic.
//! What a person set up is checked by `alpha-admin`, which writes it.

use std::{collections::BTreeMap, time::Duration};

use rustls::pki_types::CertificateDer;
use serde::{Deserialize, Serialize};

use super::{CRITICAL, INFO, Notice, Store, mail, mail::Trouble, ntfy, text, tls};
use crate::{
    error::{Error, Result},
    files::{self, Temp},
    json::{self, is_default},
    log,
    time::Time,
};

const BY_MAIL: &str = "mail";
const BY_NTFY: &str = "ntfy";

/// `/etc/alpha/notify.json`. Only root reads it: it has a password.
#[derive(Default, Deserialize)]
#[serde(default)]
struct Settings {
    #[serde(rename = "ntfy_url")]
    ntfy: String,
    /// What happened before is not told.
    ntfy_since: Time,
    mail: Option<Mail>,
    /// Topics nobody wants to hear of.
    off: Vec<String>,
    quiet: Option<Quiet>,
}

/// The mailbox letters are sent from, and where they go.
#[derive(Clone, Default, Deserialize)]
#[serde(default)]
pub struct Mail {
    pub to: String,
    pub host: String,
    /// Wider than a port is: a wrong one stops the letters, not the topic too.
    pub port: i64,
    pub user: String,
    pub password: String,
    pub since: Time,
}

/// Quiet hours, by the clock of the server. What is wrong with files is told
/// all the same, the rest waits for the morning.
#[derive(Default, Deserialize)]
#[serde(default)]
struct Quiet {
    from: String,
    to: String,
}

/// Minutes since midnight of `23:00`.
fn minutes(s: &str) -> Option<u32> {
    let (h, m) = s.split_once(':')?;
    let num = |s: &str, max| {
        let n: u32 = s.parse().ok()?;
        // `parse` takes "+1" too.
        (s.len() == 2 && !s.starts_with('+') && n < max).then_some(n)
    };
    Some(num(h, 24)? * 60 + num(m, 60)?)
}

impl Quiet {
    /// `now` is a quiet hour.
    fn at(&self, now: &Time) -> bool {
        let (Some(from), Some(to)) = (minutes(&self.from), minutes(&self.to)) else {
            return false;
        };
        let now = now.minute_of_day();
        if from < to {
            (from..to).contains(&now)
        } else {
            now >= from || now < to
        }
    }
}

/// The topic of a code. What is not known here belongs to the disks, which
/// cannot be turned off, so that nobody misses it.
fn about(code: &str) -> &'static str {
    match code {
        "space_low" | "space_full" | "pool_full_of_files" | "snapshots_pruned"
        | "snapshots_floor" => "space",
        "stopped_hard" => "power",
        "snapshot_failed" | "clock_wrong" => "copies",
        _ if code.starts_with("ups_") => "power",
        _ if code.starts_with("backup_") || code.starts_with("restore_") => "copies",
        _ => "disks",
    }
}

impl Settings {
    fn load(path: &str) -> Result<Self> {
        match files::read(path)? {
            None => Ok(Self::default()),
            Some(data) => json::parse(&data),
        }
    }

    /// `n` goes out, and does not wait for the morning.
    fn wants(&self, n: &Notice, now: &Time) -> bool {
        let about = about(&n.code);
        let disks = about == "disks";
        let grave = n.level == CRITICAL || disks && n.level != INFO;
        let quiet = self.quiet.as_ref().is_some_and(|q| q.at(now));
        (disks || !self.off.iter().any(|t| t == about)) && (grave || !quiet)
    }

    /// The way out `by`, if it is set up.
    fn way(&self, by: &str) -> Option<Way<'_>> {
        match &self.mail {
            Some(m) if by == BY_MAIL => Some(Way::Mail(m)),
            _ if by == BY_NTFY && !self.ntfy.is_empty() => Some(Way::Ntfy(&self.ntfy)),
            _ => None,
        }
    }
}

/// How one way out is doing. The pages show it.
#[derive(Debug, Default, Serialize, Deserialize)]
#[serde(default)]
struct Delivery {
    /// The alarm of a notice that has gone out, by its id.
    #[serde(skip_serializing_if = "is_default")]
    sent: BTreeMap<String, Time>,
    /// The last one that arrived.
    #[serde(skip_serializing_if = "is_default")]
    last: Time,
    /// Trouble since then: a code of [`Trouble::reason`].
    #[serde(skip_serializing_if = "is_default")]
    error: String,
    #[serde(skip_serializing_if = "is_default")]
    fails: u32,
    #[serde(skip_serializing_if = "is_default")]
    next: Time,
}

/// A notice that is older is not told any more.
const OLDEST: Duration = Duration::from_secs(24 * 3600);

/// Sends what has not gone out yet.
pub struct Sender<'a> {
    pub store: &'a Store,
    pub settings: String,
    pub sent: String,
    pub language: String,
    pub host: String,
    /// Certificates to trust; asked for only when something is sent.
    pub roots: fn() -> Vec<CertificateDer<'static>>,
}

impl<'a> Sender<'a> {
    pub fn new(store: &'a Store, language: String, host: String) -> Self {
        Self {
            store,
            settings: "/etc/alpha/notify.json".into(),
            sent: "/var/lib/alpha/notify-sent.json".into(),
            language,
            host,
            roots: tls::system_roots,
        }
    }

    /// Sends everything that is due. A way that fails is tried again later and
    /// later: a mail service locks a box that asks with a wrong password too
    /// often.
    pub fn send(&self, now: Time) -> Result<()> {
        let cfg = Settings::load(&self.settings)?;
        let mut list = self.store.list()?;
        list.reverse(); // the oldest first
        let old = files::text(&self.sent).unwrap_or_default();
        let mut state: BTreeMap<String, Delivery> = json::parse(old.as_bytes()).unwrap_or_default();
        for by in [BY_MAIL, BY_NTFY] {
            let d = state.entry(by.into()).or_default();
            self.send_by(&cfg, by, d, &list, now);
        }
        let new = json::compact(&state)?;
        if new == old {
            return Ok(());
        }
        let (dir, name) = (files::dir(&self.sent), files::base(&self.sent));
        Temp::new(dir, &format!(".{name}."))?.put(&self.sent, new.as_bytes(), 0o600, false)
    }

    fn send_by(&self, cfg: &Settings, by: &str, d: &mut Delivery, list: &[Notice], now: Time) {
        let Some(way) = cfg.way(by) else {
            *d = Delivery::default();
            return;
        };
        let since = match way {
            Way::Mail(m) => m.since,
            Way::Ntfy(_) => cfg.ntfy_since,
        };
        let alarm = |n: &Notice| if n.alarm.is_zero() { n.first } else { n.alarm };
        let due: Vec<_> = list
            .iter()
            .filter(|n| {
                let alarm = alarm(n);
                let sent = d.sent.get(&n.id).copied().unwrap_or_default();
                !n.read
                    && cfg.wants(n, &now)
                    && alarm >= since
                    && now.since(alarm) <= OLDEST
                    && alarm > sent
            })
            .collect();
        d.sent.retain(|id, _| list.iter().any(|n| n.id == *id));
        if due.is_empty() || now < d.next {
            return;
        }
        let (sent, trouble) = self.send_all(&way, &due);
        for n in &due[..sent] {
            d.sent.insert(n.id.clone(), alarm(n));
        }
        if sent > 0 {
            d.last = now;
        }
        let Some(e) = trouble else {
            (d.error, d.fails, d.next) = (String::new(), 0, Time::ZERO);
            return;
        };
        log::warn(
            "notices",
            &[
                ("by", by.into()),
                ("reason", e.reason().into()),
                log::err(&e),
            ],
        );
        d.error = e.reason().into();
        d.fails = d.fails.saturating_add(1);
        // 5, 10, 20 … minutes, at most six hours.
        d.next = now + Duration::from_secs((300 << (d.fails - 1).min(10)).min(6 * 3600));
    }

    /// Sends a notice that says it is only a test, as `settings` say, which are
    /// not kept yet. It goes the way of all others, so that a test that arrives
    /// means that they will too.
    pub fn test(&self, by: &str, settings: &[u8]) -> Result<Option<Trouble>> {
        let cfg: Settings = json::parse(settings)?;
        let Some(way) = cfg.way(by) else {
            return Err(Error::new(format!("{by:?} is not set up")));
        };
        let n = Notice::new("test", "test", INFO, &[("server", &self.host)]);
        Ok(self.send_all(&way, &[&n]).1)
    }

    /// Sends the notices and tells how many of them went.
    fn send_all(&self, way: &Way, list: &[&Notice]) -> (usize, Option<Trouble>) {
        let roots = (self.roots)();
        match way {
            Way::Ntfy(url) => {
                for (i, n) in list.iter().enumerate() {
                    if let Err(e) = ntfy::post(&roots, url, n, &self.language) {
                        return (i, Some(e));
                    }
                }
                (list.len(), None)
            }
            Way::Mail(m) => {
                let (subject, body) = self.one_letter(list);
                match mail::deliver(&roots, m, m.port == 465, &subject, &body, &self.host) {
                    Ok(()) => (list.len(), None),
                    Err(e) => (0, Some(e)),
                }
            }
        }
    }

    /// One letter for all: a night may bring many.
    fn one_letter(&self, list: &[&Notice]) -> (String, String) {
        let (mut subject, mut all) = (String::new(), String::new());
        for n in list {
            let (title, body) = text(n, &self.language);
            all += &format!("{title}\n{body}\n\n");
            if subject.is_empty() {
                subject = title;
            }
        }
        if list.len() > 1 {
            subject += &format!(" (+{})", list.len() - 1);
        }
        (subject, all + "— Kinolune OS, " + &self.host + "\n")
    }
}

enum Way<'a> {
    Mail(&'a Mail),
    Ntfy(&'a str),
}

#[cfg(test)]
mod tests {
    use std::{fs, os::unix::fs::PermissionsExt, sync::Mutex};

    use super::*;
    use crate::notify::{
        WARNING,
        mail::tests::{Post, read},
        ntfy::tests::web,
        tests::store,
    };

    #[test]
    fn topics() {
        for (code, want) in [
            ("space_low", "space"),
            ("ups_on_battery", "power"),
            ("backup_failed", "copies"),
            ("raid_degraded", "disks"),
            ("what_is_this", "disks"),
        ] {
            assert_eq!(about(code), want, "{code}");
        }
    }

    #[test]
    fn quiet_hours() {
        assert_eq!(
            (minutes("23:05"), minutes("24:00"), minutes("9:00")),
            (Some(23 * 60 + 5), None, None)
        );
        assert_eq!(minutes("+1:00"), None);
        let s =
            json::parse::<Settings>(br#"{"quiet":{"from":"23:00","to":"08:00"},"off":["power"]}"#)
                .unwrap();
        let at = |t: &str| {
            json::parse::<Time>(format!("\"2027-01-01T{t}:00+02:00\"").as_bytes()).unwrap()
        };
        let wants = |code, level, t| s.wants(&Notice::new("k", code, level, &[]), &at(t));
        assert!(
            wants("backup_stale", WARNING, "22:59") && !wants("backup_stale", WARNING, "23:00")
        );
        assert!(
            wants("backup_stale", WARNING, "08:00") && !wants("backup_stale", WARNING, "07:59")
        );
        assert!(
            wants("backup_failed", CRITICAL, "03:00") && wants("raid_degraded", WARNING, "03:00")
        );
        assert!(
            !wants("raid_rebuilt", INFO, "03:00") && !wants("ups_on_battery", CRITICAL, "12:00")
        );
        assert!(json::parse::<Settings>(b"{").is_err());
    }

    /// What `alpha-admin` (Go) has written comes back byte for byte.
    #[test]
    fn same_bytes_as_go() {
        let go = r#"{"mail":{"sent":{"00aa":"2027-01-01T21:00:00.5+02:00"},"last":"2027-01-01T21:00:01+02:00","error":"auth","fails":2,"next":"2027-01-01T21:10:01+02:00"},"ntfy":{}}"#;
        let state: BTreeMap<String, Delivery> = json::parse(go.as_bytes()).unwrap();
        assert_eq!(json::compact(&state).unwrap(), go);
    }

    /// The page asks for it before anything is kept.
    #[test]
    fn only_a_test() {
        let (url, posts) = web("");
        let (_dir, store, _) = store();
        let s = Sender::new(&store, "en".into(), "nas".into());
        let ntfy = |to: &str| {
            let text = format!(r#"{{"ntfy_url":"{to}","quiet":{{"from":"00:00","to":"23:59"}}}}"#);
            let trouble = s.test(BY_NTFY, text.as_bytes()).unwrap();
            trouble.map(|e| e.reason())
        };
        assert_eq!(ntfy(&format!("{url}/t")), None);
        assert!(posts.lock().unwrap()[0].2.contains("nas"));
        assert_eq!(ntfy("http://127.0.0.1:1/t"), Some("connect"));
        assert!(s.test(BY_MAIL, b"{}").is_err());
        assert!(s.test(BY_NTFY, b"{").is_err());
        assert!(store.list().unwrap().is_empty());
    }

    static ROOTS: Mutex<Vec<CertificateDer<'static>>> = Mutex::new(Vec::new());

    #[test]
    fn sender() {
        const MINUTE: Duration = Duration::from_secs(60);
        const HOUR: Duration = Duration::from_secs(3600);
        let post = Post::new();
        *ROOTS.lock().unwrap() = post.roots.clone();
        let (url, posts) = web("");
        let (dir, store, clock) = store();
        let at = |name: &str| dir.path().join(name).to_str().unwrap().to_string();
        let s = Sender {
            settings: at("settings.json"),
            sent: at("sent.json"),
            roots: || ROOTS.lock().unwrap().clone(),
            ..Sender::new(&store, "en".into(), "nas".into())
        };
        // 21:00 by the clock of the server, wherever it stands.
        let day = Time::unix(1_798_761_600);
        clock.set(
            day + Duration::from_secs(u64::from(21 * 60 + 24 * 60 - day.minute_of_day()) * 60),
        );
        let later = |d: Duration| clock.set(clock.get() + d);
        let set = |password: &str, more: &str| {
            let m = post.mail();
            let text = format!(
                r#"{{"ntfy_url":"{url}/t","ntfy_since":"2027-01-01T00:00:00Z","mail":{{"to":"{}","host":"{}","port":{},"user":"{}","password":"{password}"}}{more}}}"#,
                m.to, m.host, m.port, m.user
            );
            fs::write(&s.settings, text).unwrap();
        };
        let add = |key: &str, code, level| {
            store
                .add(Notice::new(
                    key,
                    code,
                    level,
                    &[("array", key), ("name", key), ("path", key)],
                ))
                .unwrap();
        };
        // Sends, and tells how many letters and posts came.
        let step = || {
            let came = || (post.state().letters.len(), posts.lock().unwrap().len());
            let before = came();
            s.send(clock.get()).unwrap();
            let after = came();
            (after.0 - before.0, after.1 - before.1)
        };
        let state = || {
            let all: BTreeMap<String, Delivery> = json::parse(&fs::read(&s.sent).unwrap()).unwrap();
            all
        };

        add("a", "raid_degraded", CRITICAL);
        assert_eq!(step(), (0, 0), "nobody has set it up");
        assert_eq!(files::text(&s.sent).unwrap(), r#"{"mail":{},"ntfy":{}}"#);
        set("app-pass", "");
        assert_eq!(step(), (1, 1));
        assert_eq!(step(), (0, 0));
        later(HOUR);
        add("a", "raid_degraded", CRITICAL);
        assert_eq!(step(), (0, 0), "the same trouble");
        add("b", "backup_failed", WARNING);
        add("c", "space_low", WARNING);
        assert_eq!(step(), (1, 2));
        let (subject, body) = read(&post.state().letters[1]);
        assert!(
            subject.ends_with(" (+1)") && body.matches("\r\n\r\n").count() == 2,
            "{subject} {body}"
        );
        assert!(body.ends_with("— Kinolune OS, nas\r\n"));
        later(MINUTE);
        add("c", "space_low", CRITICAL);
        assert_eq!(step(), (1, 1), "worse");

        // At night only what is wrong with the files; the rest in the morning.
        let night = r#","quiet":{"from":"23:00","to":"08:00"},"off":["power"]"#;
        set("app-pass", night);
        later(2 * HOUR);
        add("d", "backup_stale", WARNING);
        add("e", "ups_on_battery", WARNING);
        assert_eq!(step(), (0, 0));
        add("f", "raid_disk_failed", WARNING);
        assert_eq!(step(), (1, 1));
        later(9 * HOUR);
        assert_eq!(step(), (1, 1));

        // A wrong password is not tried every five minutes.
        set("wrong", night);
        post.state().tries = 0;
        add("g", "raid_disk_failed", CRITICAL);
        assert_eq!(step(), (0, 1));
        for _ in 0..12 * 6 {
            later(5 * MINUTE);
            s.send(clock.get()).unwrap();
        }
        let tries = post.state().tries;
        assert!((3..=8).contains(&tries), "{tries} tries");
        assert_eq!(
            (state()[BY_MAIL].error.as_str(), state()[BY_MAIL].fails),
            ("auth", tries)
        );
        // The page forgets the trouble when a person changes the settings.
        set("app-pass", night);
        let mut all = state();
        let d = all.get_mut(BY_MAIL).unwrap();
        (d.error, d.fails, d.next) = (String::new(), 0, Time::ZERO);
        fs::write(&s.sent, json::compact(&all).unwrap()).unwrap();
        assert_eq!(step(), (1, 0));
        let d = &state()[BY_MAIL];
        assert!(d.error.is_empty() && d.last == clock.get());
        assert_eq!(
            fs::metadata(&s.sent).unwrap().permissions().mode() & 0o777,
            0o600
        );

        // A notice that is gone is forgotten.
        store.resolve("g").unwrap();
        s.send(clock.get()).unwrap();
        assert_eq!(
            state()[BY_MAIL].sent.len(),
            store.list().unwrap().len() - 1,
            "all but «power»"
        );
    }
}
