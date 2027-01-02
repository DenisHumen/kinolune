// SPDX-License-Identifier: MPL-2.0

//! The log on stderr, which systemd puts into the journal. Scripts and the
//! web control read these lines, so they keep the form of Go's `log/slog`:
//! one JSON object a line for the agent, `key=value` for `var-restore`.

use std::io::Write;
use std::str::FromStr;
use std::sync::{Arc, Mutex, PoisonError};

use chrono::{Local, SecondsFormat};
use serde_json::Value;

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum Level {
    Debug,
    Info,
    Warn,
    Error,
}

impl Level {
    fn name(self) -> &'static str {
        match self {
            Level::Debug => "DEBUG",
            Level::Info => "INFO",
            Level::Warn => "WARN",
            Level::Error => "ERROR",
        }
    }
}

impl FromStr for Level {
    type Err = String;

    fn from_str(s: &str) -> Result<Self, String> {
        [Level::Debug, Level::Info, Level::Warn, Level::Error]
            .into_iter()
            .find(|l| l.name().eq_ignore_ascii_case(s))
            .ok_or_else(|| format!("slog: level string {s:?}: unknown name"))
    }
}

#[derive(Clone, Copy, Debug)]
pub enum Format {
    Json,
    Text,
}

#[derive(Clone)]
pub struct Log {
    level: Level,
    format: Format,
    out: Arc<Mutex<dyn Write + Send>>,
}

impl Log {
    pub fn new(level: Level, format: Format, out: impl Write + Send + 'static) -> Self {
        Log {
            level,
            format,
            out: Arc::new(Mutex::new(out)),
        }
    }

    pub fn stderr(level: Level, format: Format) -> Self {
        Self::new(level, format, std::io::stderr())
    }

    /// Writes one line; the macro `log!` is the short way to call it.
    pub fn write(&self, level: Level, msg: &str, attrs: &[(&str, Value)]) {
        if level < self.level {
            return;
        }
        let line = match self.format {
            Format::Json => json_line(level, msg, attrs),
            Format::Text => text_line(level, msg, attrs),
        };
        let mut out = self.out.lock().unwrap_or_else(PoisonError::into_inner);
        // Nobody to tell when the journal is gone.
        let _ = out.write_all(line.as_bytes());
    }
}

fn json_line(level: Level, msg: &str, attrs: &[(&str, Value)]) -> String {
    let now = Local::now().to_rfc3339_opts(SecondsFormat::Nanos, true);
    let mut line = format!(
        "{{\"time\":\"{now}\",\"level\":\"{}\",\"msg\":{}",
        level.name(),
        Value::from(msg)
    );
    for (key, value) in attrs {
        line.push_str(&format!(",{}:{value}", Value::from(*key)));
    }
    line.push_str("}\n");
    line
}

fn text_line(level: Level, msg: &str, attrs: &[(&str, Value)]) -> String {
    let now = Local::now().to_rfc3339_opts(SecondsFormat::Millis, true);
    let mut line = format!("time={now} level={} msg={}", level.name(), quoted(msg));
    for (key, value) in attrs {
        let text = value
            .as_str()
            .map_or_else(|| value.to_string(), str::to_owned);
        line.push_str(&format!(" {key}={}", quoted(&text)));
    }
    line.push('\n');
    line
}

/// Quotes a value that would not read as one word.
fn quoted(s: &str) -> String {
    let plain = |c: char| !c.is_whitespace() && !c.is_control() && c != '"' && c != '=';
    if !s.is_empty() && s.chars().all(plain) {
        s.to_owned()
    } else {
        Value::from(s).to_string()
    }
}

/// `log!(log, Info, "update booted", "digest" = d, "version" = v)`
#[macro_export]
macro_rules! log {
    ($log:expr, $level:ident, $msg:expr $(, $key:literal = $value:expr)* $(,)?) => {
        $log.write($crate::log::Level::$level, $msg, &[$(($key, serde_json::json!($value))),*])
    };
}

#[cfg(test)]
pub mod tests {
    use super::*;

    /// A log that remembers what was written.
    #[derive(Clone, Default)]
    pub struct Buffer(Arc<Mutex<Vec<u8>>>);

    impl Buffer {
        pub fn text(&self) -> String {
            String::from_utf8(self.0.lock().unwrap().clone()).unwrap()
        }
        pub fn log(&self, format: Format) -> Log {
            Log::new(Level::Info, format, self.clone())
        }
    }

    impl Write for Buffer {
        fn write(&mut self, data: &[u8]) -> std::io::Result<usize> {
            self.0.lock().unwrap().extend_from_slice(data);
            Ok(data.len())
        }
        fn flush(&mut self) -> std::io::Result<()> {
            Ok(())
        }
    }

    #[test]
    fn json_lines_keep_the_order_of_the_keys() {
        let buf = Buffer::default();
        let log = buf.log(Format::Json);
        log!(log, Debug, "not shown");
        log!(
            log,
            Info,
            "alpha-updated started",
            "socket_activated" = true,
            "os_version" = "45.1",
            "n" = 3
        );
        let text = buf.text();
        let value: Value = serde_json::from_str(text.trim_end()).unwrap();
        assert_eq!(value["level"], "INFO");
        // distro/admin/tests/vm-ui-e2e.sh cuts the version out of this line.
        assert!(
            text.ends_with(
                "\"msg\":\"alpha-updated started\",\"socket_activated\":true,\"os_version\":\"45.1\",\"n\":3}\n"
            ),
            "{text}"
        );
    }

    #[test]
    fn text_lines_quote_what_is_not_one_word() {
        let buf = Buffer::default();
        log!(
            buf.log(Format::Text),
            Warn,
            "var-restore done",
            "booted" = "",
            "action" = "nothing",
            "err" = "a=b"
        );
        // distro/tests/vm-install.sh looks for action=nothing and action=restored.
        assert!(
            buf.text().ends_with(
                " level=WARN msg=\"var-restore done\" booted=\"\" action=nothing err=\"a=b\"\n"
            ),
            "{}",
            buf.text()
        );
    }

    #[test]
    fn levels() {
        assert_eq!("warn".parse(), Ok(Level::Warn));
        assert!("loud".parse::<Level>().is_err());
    }
}
