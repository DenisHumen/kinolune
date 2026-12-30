// SPDX-License-Identifier: MPL-2.0
//! Structured logs on stderr: `key=value` text or one JSON object per line.
//!
//! Secrets (passwords, tokens) never go into fields; request logs carry the
//! path without the query string.
//!
//! The newest lines also stay in memory for the server's web page (SRV-034):
//! whoever runs the server in Docker or as a service reads and saves them
//! there, without a terminal. They leave the server without secrets, names
//! of people's folders and names of files ([`pa_log::Redactor`], the rules
//! of the app's own report): people put such a log into a public issue. The
//! log on stderr stays as it is.

use std::collections::VecDeque;
use std::fmt::Write as _;
use std::sync::{Mutex, OnceLock};
use std::time::{SystemTime, UNIX_EPOCH};

use axum::Extension;
use axum::extract::{ConnectInfo, Query, State};
use axum::http::header;
use axum::response::{IntoResponse, Json, Response};
use pa_log::Redactor;
use serde::{Deserialize, Serialize};
use tracing::field::{Field, Visit};
use tracing_subscriber::layer::{Context, SubscriberExt as _};
use tracing_subscriber::util::SubscriberInitExt as _;
use tracing_subscriber::{EnvFilter, Layer};
use utoipa::{IntoParams, ToSchema};

use crate::Error;
use crate::api::ApiError;
use crate::auth::{Auth, AuthError, Principal};
use crate::config::{LogConfig, LogFormat};
use crate::http::PeerAddr;

/// Lines kept in memory.
const KEEP: usize = 2000;
/// A longer line is cut (bytes).
const LINE: usize = 4096;

/// Installs the global subscriber. Call once, before anything logs.
pub fn init(config: &LogConfig) -> Result<(), Error> {
    let filter = EnvFilter::try_new(&config.filter)
        .map_err(|e| Error::Config(format!("log filter {:?}: {e}", config.filter)))?;
    let stderr = tracing_subscriber::fmt::layer()
        .with_writer(std::io::stderr)
        .with_target(true);
    let kept = tracing_subscriber::registry()
        .with(filter)
        .with(Keep(&KEPT));
    let result = match config.format {
        LogFormat::Text => kept.with(stderr).try_init(),
        LogFormat::Json => kept.with(stderr.json().flatten_event(true)).try_init(),
    };
    result.map_err(|e| Error::Config(format!("logging: {e}")))
}

/// How serious a line is.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, ToSchema)]
#[serde(rename_all = "lowercase")]
pub enum LogLevel {
    /// Something did not work.
    Error,
    /// Something needs a look.
    Warn,
    /// What the server does.
    Info,
    /// Details, only when the settings ask for them.
    Debug,
}

impl From<&tracing::Level> for LogLevel {
    fn from(level: &tracing::Level) -> Self {
        match *level {
            tracing::Level::ERROR => Self::Error,
            tracing::Level::WARN => Self::Warn,
            tracing::Level::INFO => Self::Info,
            _ => Self::Debug,
        }
    }
}

/// A line of the log.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, ToSchema)]
pub struct LogLine {
    /// Grows by one with every line since the server started.
    pub id: u64,
    /// When, Unix milliseconds.
    pub at_ms: u64,
    /// How serious.
    pub level: LogLevel,
    /// The line: the part of the server, the message, `key=value` fields.
    pub text: String,
}

/// The newest lines of the log since the server started.
#[derive(Debug, Clone, Serialize, ToSchema)]
pub struct ServerLog {
    /// Oldest first; without secrets and names of files.
    pub lines: Vec<LogLine>,
    /// Lines between `after` and the first one here are gone already.
    pub gap: bool,
}

/// Which lines.
#[derive(Debug, Clone, Deserialize, IntoParams)]
#[into_params(parameter_in = Query)]
pub(crate) struct LogQuery {
    /// Only lines after this `id`: what is new since the last answer.
    #[serde(default)]
    after: u64,
}

#[derive(Default)]
struct Lines {
    last: u64,
    lines: VecDeque<LogLine>,
}

/// The newest lines, as they were logged.
struct Kept(Mutex<Lines>);

static KEPT: Kept = Kept::new();

impl Kept {
    const fn new() -> Self {
        Self(Mutex::new(Lines {
            last: 0,
            lines: VecDeque::new(),
        }))
    }

    fn lines(&self) -> std::sync::MutexGuard<'_, Lines> {
        self.0.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn push(&self, level: LogLevel, mut text: String) {
        if text.len() > LINE {
            text.truncate(text.floor_char_boundary(LINE));
            text.push('…');
        }
        let at_ms = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_or(0, |d| u64::try_from(d.as_millis()).unwrap_or(u64::MAX));
        let mut kept = self.lines();
        kept.last += 1;
        let id = kept.last;
        if kept.lines.len() == KEEP {
            kept.lines.pop_front();
        }
        kept.lines.push_back(LogLine {
            id,
            at_ms,
            level,
            text,
        });
    }

    /// The lines after `after`, fit to leave the server. Takes a while for
    /// a full log.
    fn after(&self, after: u64) -> ServerLog {
        let (mut lines, last) = {
            let kept = self.lines();
            // An id from before a restart: everything is new.
            let after = if after > kept.last { 0 } else { after };
            let new = kept.lines.iter().filter(|l| l.id > after).cloned();
            (new.collect::<Vec<_>>(), after)
        };
        for line in &mut lines {
            line.text = clean(&line.text);
        }
        let gap = lines.first().is_some_and(|l| l.id > last + 1);
        ServerLog { lines, gap }
    }
}

/// `text` without secrets, people's folders and names of files.
fn clean(text: &str) -> String {
    // One for the run: the same file is the same token in every answer.
    static RULES: OnceLock<Redactor> = OnceLock::new();
    let rules = RULES.get_or_init(|| Redactor::new(Vec::<String>::new()));
    // First the values the server itself keeps as secrets, wherever they are.
    rules.redact(&pa_secrets::redact(text)).into_owned()
}

/// Keeps the events of `tracing`.
struct Keep(&'static Kept);

impl<S: tracing::Subscriber> Layer<S> for Keep {
    fn on_event(&self, event: &tracing::Event<'_>, _: Context<'_, S>) {
        let mut text = Text::default();
        event.record(&mut text);
        let meta = event.metadata();
        self.0.push(
            meta.level().into(),
            format!("{}: {}{}", meta.target(), text.message, text.fields),
        );
    }
}

/// An event as a line.
#[derive(Default)]
struct Text {
    message: String,
    fields: String,
}

impl Visit for Text {
    fn record_debug(&mut self, field: &Field, value: &dyn std::fmt::Debug) {
        let _ = if field.name() == "message" {
            write!(self.message, "{value:?}")
        } else {
            write!(self.fields, " {}={value:?}", field.name())
        };
    }
}

/// The newest lines of the server's log, to read and to save.
///
/// Without passwords, keys, tokens, names of people's folders and names of
/// files. For administrators.
#[utoipa::path(
    get,
    path = "/api/v1/system/log",
    tag = "system",
    operation_id = "systemLog",
    params(LogQuery),
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "The lines", body = ServerLog),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
pub(crate) async fn log(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    who: Option<Extension<Principal>>,
    Query(query): Query<LogQuery>,
) -> Result<Response, AuthError> {
    auth.require_admin(who.map(|Extension(p)| p).as_ref(), peer.ip())?;
    let log = tokio::task::spawn_blocking(move || KEPT.after(query.after))
        .await
        .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()));
    Ok(([(header::CACHE_CONTROL, "no-store")], Json(log)).into_response())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn kept() -> &'static Kept {
        Box::leak(Box::new(Kept::new()))
    }

    #[test]
    fn events_become_lines() {
        let kept = kept();
        let subscriber = tracing_subscriber::registry().with(Keep(kept));
        tracing::subscriber::with_default(subscriber, || {
            tracing::info!(files = 37, "scan finished");
            tracing::warn!(error = "no answer", "disk");
        });
        let log = kept.after(0);
        assert!(!log.gap);
        let [a, b] = &log.lines[..] else {
            panic!("{log:?}")
        };
        assert_eq!((a.id, a.level), (1, LogLevel::Info));
        assert!(a.text.ends_with("tests: scan finished files=37"), "{a:?}");
        assert_eq!((b.id, b.level), (2, LogLevel::Warn));
        assert!(b.text.ends_with("disk error=\"no answer\""), "{b:?}");
    }

    #[test]
    fn nothing_secret_leaves() {
        let kept = kept();
        for line in [
            "auth: password=hunter2",
            "auth: code ABCD-2345-WXYZ-9876",
            "http: Bearer v4.public.eyJzdWIiOiJ4In0.c2ln",
            "relay: https://anna:hunter2@example.org/x",
            "scan: no permission path=\"/home/anna/Films/Solaris (1972).mkv\"",
            "scan: /mnt/disk2/Films/Solaris (1972).mkv is new",
        ] {
            kept.push(LogLevel::Info, line.to_owned());
        }
        for line in kept.after(0).lines {
            for secret in ["hunter2", "2345", "eyJ", "anna", "Solaris"] {
                assert!(!line.text.contains(secret), "{secret}: {}", line.text);
            }
        }
    }

    #[test]
    fn only_what_is_new() {
        let kept = kept();
        for i in 0..KEEP + 5 {
            kept.push(LogLevel::Info, format!("line {i}"));
        }
        let last = (KEEP + 5) as u64;
        let all = kept.after(0);
        assert_eq!(all.lines.len(), KEEP);
        assert!(all.gap);
        assert_eq!(all.lines[0].text, "line 5");
        let new = kept.after(last - 2);
        assert_eq!(new.lines.len(), 2);
        assert!(!new.gap);
        assert!(kept.after(last).lines.is_empty());
        // The page knows the ids of the server before a restart.
        assert_eq!(kept.after(last + 100).lines.len(), KEEP);
    }

    #[test]
    fn a_long_line_is_cut() {
        let kept = kept();
        kept.push(LogLevel::Info, "ї".repeat(LINE));
        assert!(kept.after(0).lines[0].text.len() <= LINE + '…'.len_utf8());
    }
}
