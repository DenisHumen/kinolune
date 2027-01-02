// SPDX-License-Identifier: MPL-2.0

//! Events of programs that may log but not write: they go through the journal.

use std::{
    io::{BufRead, BufReader, ErrorKind, Write},
    os::unix::net::{UnixDatagram, UnixStream},
    process::{Command, Stdio, id},
};

use serde::Deserialize;
use serde_json::Value;

use crate::{
    error::{Error, Result},
    files, json, log,
    notify::{self, Event, Store},
    run::ended,
    time::Time,
};

const TAG: &str = "alpha-notify-event";

/// A warning (4) of a daemon (3 << 3), as syslog numbers them.
const PRIORITY: u8 = 28;

/// Writes an event to the journal for [`collect`], unless it tells nothing.
pub fn emit(event: &Event) -> Result<()> {
    if !event.add && event.resolve.is_empty() {
        return Ok(());
    }
    let (now, text) = (Time::now().stamp(), json::compact(event)?);
    let line = format!("<{PRIORITY}>{now} {TAG}[{}]: {text}\n", id());
    for path in ["/dev/log", "/var/run/syslog", "/var/run/log"] {
        let sent = UnixDatagram::unbound().and_then(|s| s.send_to(line.as_bytes(), path));
        let sent = match sent {
            Err(e) if e.kind() != ErrorKind::NotFound => {
                UnixStream::connect(path).and_then(|mut s| s.write_all(line.as_bytes()))
            }
            other => other.map(drop),
        };
        if sent.is_ok() {
            return Ok(());
        }
    }
    Err(Error::new("Unix syslog delivery error"))
}

/// Follows the journal for events from [`emit`] and records them; the cursor
/// in the folder of the notices makes a restart neither lose nor repeat one.
pub fn collect(store: &Store) -> Result<()> {
    let cursor_file = format!("{}/journal.cursor", notify::DIR);
    let from = match files::text(&cursor_file) {
        Some(c) if !c.is_empty() => format!("--after-cursor={}", c.trim()),
        _ => "-b".into(),
    };
    let mut journal = Command::new("journalctl")
        .args([
            "-f",
            "-o",
            "json",
            &format!("SYSLOG_IDENTIFIER={TAG}"),
            &from,
        ])
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        // Its "-- No entries --" and the like are nothing for the log.
        .stderr(Stdio::null())
        .spawn()
        .map_err(|e| Error::io("exec", "journalctl", &e))?;
    if let Some(out) = journal.stdout.take() {
        let mut out = BufReader::new(out);
        let mut line = Vec::new();
        while out.read_until(b'\n', &mut line)? > 0 {
            if let Some(cursor) = record(store, &line) {
                let _ = files::write(&cursor_file, cursor.as_bytes(), 0o660);
            }
            line.clear();
        }
    }
    let status = journal.wait()?;
    if status.success() {
        return Ok(());
    }
    Err(Error::new(ended(status)))
}

/// Records what one entry of the journal tells. Returns its cursor.
fn record(store: &Store, line: &[u8]) -> Option<String> {
    #[derive(Default, Deserialize)]
    #[serde(default)]
    struct Entry {
        /// Not text when it has strange bytes in it.
        #[serde(rename = "MESSAGE")]
        message: Value,
        #[serde(rename = "__CURSOR")]
        cursor: String,
    }
    let entry: Entry = json::parse(line).ok()?;
    let message = entry.message.as_str().unwrap_or_default();
    if let Ok(event) = json::parse::<Event>(message.as_bytes()) {
        if !event.resolve.is_empty() {
            let _ = store.resolve(&event.resolve);
        }
        if event.add
            && let Err(e) = store.raise(event.notice)
        {
            log::error("record", &[log::err(&e)]);
        }
    }
    Some(entry.cursor).filter(|c| !c.is_empty())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::notify::from_mdadm;

    #[test]
    fn entries() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::new(dir.path().to_str().unwrap());
        let entry = |message: &Value, cursor: &str| {
            let line = serde_json::json!({"MESSAGE": message, "__CURSOR": cursor}).to_string();
            record(&store, line.as_bytes())
        };
        let codes = || {
            let all = store.list().unwrap();
            all.into_iter().map(|n| n.code).collect::<Vec<_>>()
        };
        let said = |event: &str| json::compact(&from_mdadm(event, "/dev/md/tank", "")).unwrap();
        assert_eq!(
            entry(&said("DegradedArray").into(), "s=1").as_deref(),
            Some("s=1")
        );
        assert_eq!(codes(), ["raid_degraded"]);
        // Nothing of ours: the place is remembered all the same.
        assert_eq!(
            entry(&serde_json::json!([1, 2]), "s=2").as_deref(),
            Some("s=2")
        );
        assert_eq!(entry(&"hello".into(), "").as_deref(), None);
        assert_eq!(record(&store, b"{torn"), None);
        entry(&said("SpareActive").into(), "s=3");
        assert_eq!(codes(), ["raid_rebuilt"]);
    }
}
