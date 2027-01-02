// SPDX-License-Identifier: MPL-2.0

//! The command line, in the form the agent has always had and its units use:
//! `-name=value`, `-name value`, `--name`; a switch needs no value.

use std::env;
use std::fmt;
use std::time::Duration;

/// The flags with their values.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Flags {
    pub socket: String,
    pub socket_group: String,
    pub state_dir: String,
    pub bootc: String,
    pub version_file: String,
    pub media_activity_url: String,
    pub media_cert: String,
    pub local_session_veto: bool,
    pub default_auto: String,
    pub reboot_command: String,
    pub check_interval: Duration,
    pub tick: Duration,
    pub start_delay: Duration,
    pub log_level: String,
    pub var_snapshots: bool,
    pub var_keep: i64,
    pub channels_url: String,
    pub channels_key: String,
    pub machine_id: String,
    pub session_socket: String,
    pub session_group: String,
    pub pkcheck: String,
}

impl Default for Flags {
    fn default() -> Self {
        Flags {
            socket: "/run/alpha-updated/api.sock".into(),
            socket_group: "alpha-admin".into(),
            state_dir: "/var/lib/alpha/updated".into(),
            bootc: "/usr/bin/bootc".into(),
            version_file: "/usr/share/alpha/version".into(),
            media_activity_url: "https://127.0.0.1:8487/api/v1/system/activity".into(),
            media_cert: "/var/lib/alpha-media/tls/server.crt".into(),
            local_session_veto: false,
            default_auto: "install".into(),
            reboot_command: "systemctl reboot".into(),
            check_interval: Duration::from_secs(6 * 3600),
            tick: Duration::from_secs(60),
            start_delay: Duration::from_secs(120),
            log_level: "info".into(),
            var_snapshots: true,
            var_keep: 3,
            channels_url: "https://denishumen.github.io/kinolune/updates/os/{channel}.json".into(),
            channels_key: "/usr/share/alpha/keys/channels.pub".into(),
            machine_id: "/etc/machine-id".into(),
            session_socket: String::new(),
            session_group: "kinolune".into(),
            pkcheck: "/usr/bin/pkcheck".into(),
        }
    }
}

/// Where the value of a flag goes.
enum Slot<'a> {
    Text(&'a mut String),
    Switch(&'a mut bool),
    Time(&'a mut Duration),
    Number(&'a mut i64),
}

impl Slot<'_> {
    fn set(&mut self, value: &str) -> Result<(), &'static str> {
        match self {
            Slot::Text(s) => **s = value.to_owned(),
            Slot::Switch(b) => {
                **b = match value {
                    "1" | "t" | "T" | "true" | "TRUE" | "True" => true,
                    "0" | "f" | "F" | "false" | "FALSE" | "False" => false,
                    _ => return Err("not true or false"),
                }
            }
            Slot::Time(d) => {
                **d = parse_duration(value).ok_or("not a duration like 90s, 30m or 6h")?
            }
            Slot::Number(n) => **n = value.parse().map_err(|_| "not a number")?,
        }
        Ok(())
    }
}

impl fmt::Display for Slot<'_> {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Slot::Text(s) => write!(f, "{s:?}"),
            Slot::Switch(b) => write!(f, "{b}"),
            Slot::Time(d) => write!(f, "{}s", d.as_secs_f64()),
            Slot::Number(n) => write!(f, "{n}"),
        }
    }
}

/// Why the program ends at its command line.
#[derive(Debug, PartialEq, Eq)]
pub enum Stop {
    /// -h: the text to show.
    Help(String),
    /// What is wrong.
    Wrong(String),
}

impl Flags {
    /// The defaults with what the environment of the unit says.
    pub fn from_env() -> Flags {
        let mut flags = Flags::default();
        let var = |name, to: &mut String| {
            if let Ok(value) = env::var(name) {
                *to = value;
            }
        };
        var("ALPHA_MEDIA_ACTIVITY_URL", &mut flags.media_activity_url);
        var("ALPHA_MEDIA_TLS_CERT", &mut flags.media_cert);
        var("ALPHA_CHANNELS_URL", &mut flags.channels_url);
        // Set by StateDirectory= of the unit.
        if let Some(dir) = env::var("STATE_DIRECTORY").ok().filter(|d| !d.is_empty()) {
            flags.state_dir = dir;
        }
        flags
    }

    /// Takes the arguments up to the first one that is not a flag.
    pub fn parse(mut self, args: impl IntoIterator<Item = String>) -> Result<Flags, Stop> {
        let defaults = self.clone();
        let mut args = args.into_iter();
        while let Some(arg) = args.next() {
            let Some(name) = arg.strip_prefix("--").or_else(|| arg.strip_prefix('-')) else {
                break;
            };
            if name.is_empty() {
                break;
            }
            let (name, value) = name
                .split_once('=')
                .map_or((name, None), |(n, v)| (n, Some(v.to_owned())));
            if matches!(name, "h" | "help") {
                return Err(Stop::Help(defaults.usage()));
            }
            let mut table = self.table();
            let Some((_, slot, _)) = table.iter_mut().find(|(n, ..)| *n == name) else {
                return Err(Stop::Wrong(format!(
                    "flag provided but not defined: -{name}"
                )));
            };
            let value = match (value, &slot) {
                (Some(value), _) => value,
                (None, Slot::Switch(_)) => "true".into(),
                (None, _) => args
                    .next()
                    .ok_or_else(|| Stop::Wrong(format!("flag needs an argument: -{name}")))?,
            };
            slot.set(&value).map_err(|why| {
                Stop::Wrong(format!("invalid value {value:?} for flag -{name}: {why}"))
            })?;
        }
        Ok(self)
    }

    fn usage(mut self) -> String {
        let mut text = "Usage of alpha-updated:\n".to_owned();
        for (name, slot, help) in self.table() {
            text.push_str(&format!("  -{name}\n    \t{help} (default {slot})\n"));
        }
        text
    }

    fn table(&mut self) -> [(&'static str, Slot<'_>, &'static str); 22] {
        use Slot::{Number, Switch, Text, Time};
        [
            (
                "socket",
                Text(&mut self.socket),
                "unix socket when not socket-activated",
            ),
            (
                "socket-group",
                Text(&mut self.socket_group),
                "group that may use the socket (when not socket-activated)",
            ),
            (
                "state-dir",
                Text(&mut self.state_dir),
                "settings and state directory",
            ),
            ("bootc", Text(&mut self.bootc), "bootc binary"),
            (
                "version-file",
                Text(&mut self.version_file),
                "image version file",
            ),
            (
                "media-activity-url",
                Text(&mut self.media_activity_url),
                "media server activity endpoint that can veto a reboot; empty disables the veto; http:// only for a server without TLS",
            ),
            (
                "media-cert",
                Text(&mut self.media_cert),
                "media server certificate whose SHA-256 is pinned for the activity request",
            ),
            (
                "local-session-veto",
                Switch(&mut self.local_session_veto),
                "no automatic reboot while this machine plays sound or its desktop is open (Kinolune OS Desktop, DIST-042)",
            ),
            (
                "default-auto",
                Text(&mut self.default_auto),
                "automatic mode until the user chooses one: off, download or install",
            ),
            (
                "reboot-command",
                Text(&mut self.reboot_command),
                "command that reboots the machine",
            ),
            (
                "check-interval",
                Time(&mut self.check_interval),
                "time between automatic checks",
            ),
            ("tick", Time(&mut self.tick), "scheduler step"),
            (
                "start-delay",
                Time(&mut self.start_delay),
                "wait before the first scheduler step (network, media server)",
            ),
            (
                "log-level",
                Text(&mut self.log_level),
                "debug, info, warn or error",
            ),
            (
                "var-snapshots",
                Switch(&mut self.var_snapshots),
                "snapshot the @var subvolume before an update and restore it after a failed one (DIST-010)",
            ),
            (
                "var-keep",
                Number(&mut self.var_keep),
                "how many /var snapshots to keep",
            ),
            (
                "channels-url",
                Text(&mut self.channels_url),
                "signed channel manifest, {channel} replaced (DIST-012)",
            ),
            (
                "channels-key",
                Text(&mut self.channels_key),
                "minisign key of the channel manifests; without it the staged rollout is off",
            ),
            (
                "machine-id",
                Text(&mut self.machine_id),
                "file with this device's id (rollout cohort)",
            ),
            (
                "session-socket",
                Text(&mut self.session_socket),
                "socket for the user of the Kinolune session when not socket-activated (DIST-036); empty: none",
            ),
            (
                "session-group",
                Text(&mut self.session_group),
                "group that may use the session socket (when not socket-activated)",
            ),
            (
                "pkcheck",
                Text(&mut self.pkcheck),
                "pkcheck binary that authorizes session requests",
            ),
        ]
    }
}

/// "6h", "1h30m", "1.5s", "0".
fn parse_duration(s: &str) -> Option<Duration> {
    if s == "0" {
        return Some(Duration::ZERO);
    }
    let (mut rest, mut total) = (s, Duration::ZERO);
    while !rest.is_empty() {
        let (number, tail) = rest.split_at(rest.find(|c: char| !c.is_ascii_digit() && c != '.')?);
        let (unit, tail) = tail.split_at(
            tail.find(|c: char| c.is_ascii_digit() || c == '.')
                .unwrap_or(tail.len()),
        );
        let seconds = match unit {
            "ns" => 1e-9,
            "us" | "µs" => 1e-6,
            "ms" => 1e-3,
            "s" => 1.0,
            "m" => 60.0,
            "h" => 3600.0,
            _ => return None,
        };
        let part = Duration::try_from_secs_f64(number.parse::<f64>().ok()? * seconds).ok()?;
        total = total.checked_add(part)?;
        rest = tail;
    }
    (!s.is_empty()).then_some(total)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn parse(args: &[&str]) -> Result<Flags, Stop> {
        Flags::default().parse(args.iter().map(|a| a.to_string()))
    }

    #[test]
    fn all_the_forms_of_go() {
        // As in the drop-in of Kinolune OS Desktop.
        let f = parse(&[
            "-media-activity-url=",
            "-default-auto=download",
            "-local-session-veto",
        ])
        .unwrap();
        let want = Flags {
            media_activity_url: String::new(),
            default_auto: "download".into(),
            local_session_veto: true,
            ..Flags::default()
        };
        assert_eq!(f, want);
        let f = parse(&[
            "--state-dir",
            "/x",
            "-tick",
            "1m30s",
            "-var-snapshots=false",
            "-var-keep=5",
            "rest",
            "-no",
        ]);
        let f = f.unwrap();
        assert_eq!(
            (f.state_dir.as_str(), f.tick, f.var_keep),
            ("/x", Duration::from_secs(90), 5)
        );
        assert!(!f.var_snapshots);
    }

    #[test]
    fn mistakes() {
        for args in [
            &["-nope"][..],
            &["-tick"],
            &["-tick", "soon"],
            &["-var-snapshots=maybe"],
            &["-var-keep=x"],
        ] {
            assert!(matches!(parse(args), Err(Stop::Wrong(_))), "{args:?}");
        }
        let Err(Stop::Help(text)) = parse(&["-h"]) else {
            panic!("no help")
        };
        assert!(
            text.contains("-session-socket") && text.contains("(default 21600s)"),
            "{text}"
        );
    }

    #[test]
    fn durations() {
        for (s, ms) in [
            ("6h", 21_600_000),
            ("1h30m", 5_400_000),
            ("1.5s", 1500),
            ("300ms", 300),
            ("0", 0),
        ] {
            assert_eq!(parse_duration(s), Some(Duration::from_millis(ms)), "{s}");
        }
        for s in ["", "5", "h", "1d", "-1s", "1h 2m"] {
            assert_eq!(parse_duration(s), None, "{s}");
        }
    }
}
