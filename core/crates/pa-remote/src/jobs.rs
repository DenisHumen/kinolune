// SPDX-License-Identifier: MPL-2.0
//! Jobs of the server and its live event stream (SRV-011, tag `jobs` and
//! `events` of `docs/api/openapi.json`).
//!
//! - [`Job`] and the job calls of [`Client`](crate::Client):
//!   [`create_job`](crate::Client::create_job),
//!   [`scan_library`](crate::Client::scan_library),
//!   [`jobs`](crate::Client::jobs), [`job`](crate::Client::job),
//!   [`control_job`](crate::Client::control_job),
//!   [`delete_job`](crate::Client::delete_job).
//! - [`Event`] — one frame of `GET /api/v1/events`;
//!   [`Client::events`](crate::Client::events) opens the stream as an
//!   [`EventStream`]: a blocking iterator over WebSocket (TLS pinned like
//!   every other call). The first event is [`Event::Hello`]; after
//!   [`Event::Lagged`] the caller reloads what it shows over REST.
//!
//! Unknown event types of a newer server become [`Event::Other`]; unknown
//! fields are ignored (ADR-0118).

use std::io::{self, Read, Write};
use std::net::{TcpStream, ToSocketAddrs};
use std::sync::Arc;
use std::time::{Duration, Instant};

use rustls::pki_types::ServerName;
use serde::Deserialize;
use serde_json::Value;
use tungstenite::client::IntoClientRequest;
use tungstenite::http::HeaderValue;
use tungstenite::protocol::WebSocket;

use crate::model::ApiVersion;
use crate::{Error, Result};

/// Job type of a library scan.
pub const LIBRARY_SCAN: &str = "library_scan";

/// A job of the server queue.
#[derive(Debug, Clone, PartialEq, Deserialize)]
pub struct Job {
    pub id: i64,
    /// `library_scan`, or a type of a newer server.
    #[serde(rename = "type")]
    pub kind: String,
    /// `queued`, `waiting_resources`, `running`, `paused`, `retrying`,
    /// `done`, `failed`, `cancelled`; see [`Job::is_finished`].
    pub state: String,
    #[serde(default)]
    pub priority: i64,
    #[serde(default)]
    pub params: Value,
    /// 0.0..=1.0, if known.
    #[serde(default)]
    pub progress: Option<f64>,
    #[serde(default)]
    pub bytes_done: u64,
    #[serde(default)]
    pub bytes_total: Option<u64>,
    #[serde(default)]
    pub attempts: u32,
    #[serde(default)]
    pub max_attempts: u32,
    #[serde(default)]
    pub result: Option<Value>,
    #[serde(default)]
    pub error: Option<String>,
    #[serde(default)]
    pub pause_reason: Option<String>,
    #[serde(default)]
    pub wait_reason: Option<String>,
    #[serde(default)]
    pub created_ms: i64,
    #[serde(default)]
    pub updated_ms: i64,
}

impl Job {
    /// `done`, `failed` or `cancelled`.
    pub fn is_finished(&self) -> bool {
        matches!(self.state.as_str(), "done" | "failed" | "cancelled")
    }
}

#[derive(Debug, Clone, Deserialize)]
pub(crate) struct JobList {
    pub jobs: Vec<Job>,
}

/// What to do with a job ([`Client::control_job`](crate::Client::control_job)).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum JobAction {
    Pause,
    Resume,
    Cancel,
    Retry,
}

impl JobAction {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Pause => "pause",
            Self::Resume => "resume",
            Self::Cancel => "cancel",
            Self::Retry => "retry",
        }
    }
}

/// One frame of the event stream, by its `type`.
#[derive(Debug, Clone, PartialEq, Deserialize)]
#[serde(tag = "type")]
#[non_exhaustive]
pub enum Event {
    /// First frame: who the server is and what this connection gets.
    #[serde(rename = "hello")]
    Hello {
        server_id: String,
        api: ApiVersion,
        /// True if job, scan, playback and discovery events come too.
        #[serde(default)]
        admin: bool,
    },
    /// A job was queued.
    #[serde(rename = "job.added")]
    JobAdded { job: Job },
    /// A job changed state (not to a final one).
    #[serde(rename = "job.state")]
    JobState {
        job: Job,
        #[serde(default)]
        from: Option<String>,
    },
    /// A job reached `done`, `failed` or `cancelled`.
    #[serde(rename = "job.done")]
    JobDone {
        job: Job,
        #[serde(default)]
        from: Option<String>,
    },
    /// A running job reported progress.
    #[serde(rename = "job.progress")]
    JobProgress {
        id: i64,
        #[serde(default)]
        job_type: String,
        #[serde(default)]
        progress: Option<f64>,
        #[serde(default)]
        bytes_done: u64,
        #[serde(default)]
        bytes_total: Option<u64>,
    },
    /// A finished job was deleted.
    #[serde(rename = "job.removed")]
    JobRemoved { id: i64 },
    /// A library scan moved on.
    #[serde(rename = "scan.progress")]
    ScanProgress {
        job_id: i64,
        #[serde(default)]
        library_id: Option<i64>,
        /// `connecting`, `listing`, … `done`; new steps may come.
        step: String,
        #[serde(default)]
        files_found: u64,
        #[serde(default)]
        processed: u64,
        #[serde(default)]
        total: Option<u64>,
        /// Whole job, 0.0..=1.0.
        #[serde(default)]
        progress: f64,
        #[serde(default)]
        error: Option<String>,
    },
    /// Lists, counts and search of these libraries changed (empty: all).
    #[serde(rename = "library.updated")]
    LibraryUpdated {
        #[serde(default)]
        library_ids: Vec<i64>,
        #[serde(default)]
        reason: String,
    },
    /// A disc was put into a drive of the server or taken out (PLAY-020):
    /// [`Client::discs`](crate::Client::discs) says what is there.
    #[serde(rename = "discs.changed")]
    DiscsChanged {
        #[serde(default)]
        ids: Vec<String>,
    },
    /// What a device plays.
    #[serde(rename = "playback.now")]
    NowPlaying {
        profile: String,
        media_key: String,
        /// `playing`, `paused` or `stopped`.
        state: String,
        position_ms: u64,
        #[serde(default)]
        duration_ms: Option<u64>,
        device_id: String,
        #[serde(default)]
        ttl_ms: u64,
    },
    /// Another Kinolune server on the LAN that is not set up yet.
    #[serde(rename = "server.discovered")]
    ServerDiscovered {
        server_id: String,
        name: String,
        address: String,
        #[serde(default)]
        fingerprint: Option<String>,
        #[serde(default)]
        api_major: u32,
    },
    /// The connection missed `missed` events: reload over REST.
    #[serde(rename = "events.lagged")]
    Lagged { missed: u64 },
    /// An event of a newer server.
    #[serde(other)]
    Other,
}

/// Plain TCP or TLS under the WebSocket.
pub(crate) enum Transport {
    Plain(TcpStream),
    Tls(Box<rustls::StreamOwned<rustls::ClientConnection, TcpStream>>),
}

impl Transport {
    fn tcp(&self) -> &TcpStream {
        match self {
            Self::Plain(s) => s,
            Self::Tls(s) => s.get_ref(),
        }
    }
}

impl Read for Transport {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        match self {
            Self::Plain(s) => s.read(buf),
            Self::Tls(s) => s.read(buf),
        }
    }
}

impl Write for Transport {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        match self {
            Self::Plain(s) => s.write(buf),
            Self::Tls(s) => s.write(buf),
        }
    }

    fn flush(&mut self) -> io::Result<()> {
        match self {
            Self::Plain(s) => s.flush(),
            Self::Tls(s) => s.flush(),
        }
    }
}

/// How long a read may wait before the stream counts as dead: the server
/// pings every 30 s.
pub const IDLE_TIMEOUT: Duration = Duration::from_secs(90);

/// The live event stream of a server; iterate to get [`Event`]s. Each
/// `next` blocks until a frame comes; the iterator ends when the server
/// closes the stream and yields an error when the connection breaks (then
/// open a new one).
pub struct EventStream {
    socket: WebSocket<Transport>,
    /// When the server last sent anything, a ping too.
    heard: Instant,
}

/// What came while [`EventStream::wait`] waited.
#[derive(Debug, Clone, PartialEq)]
pub enum Waited {
    Event(Box<Event>),
    /// Nothing, but the server is there: its pings come.
    Quiet,
    /// The server closed the stream.
    Closed,
}

/// Why nothing was read.
enum Unread {
    /// Nothing came in time.
    Quiet,
    Failed(Error),
}

impl std::fmt::Debug for EventStream {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("EventStream").finish_non_exhaustive()
    }
}

impl EventStream {
    /// Changes how long `next` waits for a frame before it fails
    /// (default [`IDLE_TIMEOUT`]). `None`: forever.
    pub fn set_read_timeout(&mut self, timeout: Option<Duration>) -> Result<()> {
        self.socket
            .get_ref()
            .tcp()
            .set_read_timeout(timeout)
            .map_err(|e| Error::Network(e.to_string()))
    }

    /// The next event; `Ok(None)` once the server closed the stream.
    pub fn next_event(&mut self) -> Result<Option<Event>> {
        self.read().map_err(|e| match e {
            Unread::Quiet => Error::Network("the server did not answer in time".into()),
            Unread::Failed(e) => e,
        })
    }

    /// Waits for an event for `step`, for one who has something else to look
    /// at in between. An error means the stream is dead, also when the
    /// server sent nothing for [`IDLE_TIMEOUT`], not even a ping.
    pub fn wait(&mut self, step: Duration) -> Result<Waited> {
        self.set_read_timeout(Some(step))?;
        match self.read() {
            Ok(Some(event)) => Ok(Waited::Event(Box::new(event))),
            Ok(None) => Ok(Waited::Closed),
            Err(Unread::Quiet) if self.heard.elapsed() < IDLE_TIMEOUT => Ok(Waited::Quiet),
            Err(Unread::Quiet) => Err(Error::Network("the server fell silent".into())),
            Err(Unread::Failed(e)) => Err(e),
        }
    }

    fn read(&mut self) -> std::result::Result<Option<Event>, Unread> {
        use tungstenite::Message;
        loop {
            let read = self.socket.read();
            if read.is_ok() {
                self.heard = Instant::now();
            }
            match read {
                Ok(Message::Text(text)) => {
                    return serde_json::from_str(text.as_str())
                        .map(Some)
                        .map_err(|e| Unread::Failed(Error::Decode(e.to_string())));
                }
                // Pings are answered by tungstenite on the next read/write.
                Ok(
                    Message::Ping(_) | Message::Pong(_) | Message::Binary(_) | Message::Frame(_),
                ) => {
                    let _ = self.socket.flush();
                }
                Ok(Message::Close(_))
                | Err(tungstenite::Error::ConnectionClosed | tungstenite::Error::AlreadyClosed) => {
                    return Ok(None);
                }
                Err(tungstenite::Error::Io(e))
                    if matches!(
                        e.kind(),
                        io::ErrorKind::WouldBlock | io::ErrorKind::TimedOut
                    ) =>
                {
                    return Err(Unread::Quiet);
                }
                Err(e) => return Err(Unread::Failed(Error::Network(e.to_string()))),
            }
        }
    }

    /// Closes the stream.
    pub fn close(mut self) {
        let _ = self.socket.close(None);
        let _ = self.socket.flush();
    }
}

impl Iterator for EventStream {
    type Item = Result<Event>;

    fn next(&mut self) -> Option<Self::Item> {
        self.next_event().transpose()
    }
}

/// Why opening the stream failed.
pub(crate) enum OpenError {
    /// The server answered 401: refresh the token and try again.
    Unauthorized(String),
    Other(Error),
}

impl From<Error> for OpenError {
    fn from(e: Error) -> Self {
        Self::Other(e)
    }
}

/// Opens `GET /api/v1/events` on `base` (`https://host:port`) with the
/// access token; `tls` is `None` for `http://`.
pub(crate) fn open(
    base: &str,
    tls: Option<Arc<rustls::ClientConfig>>,
    access: &str,
    connect_timeout: Duration,
) -> std::result::Result<EventStream, OpenError> {
    let (scheme, authority) = base
        .split_once("://")
        .ok_or_else(|| Error::Address(base.to_owned()))?;
    let ws = if scheme == "https" { "wss" } else { "ws" };
    let mut request = format!("{ws}://{authority}/api/v1/events")
        .into_client_request()
        .map_err(|e| Error::Address(e.to_string()))?;
    request.headers_mut().insert(
        "authorization",
        HeaderValue::from_str(&format!("Bearer {access}"))
            .map_err(|e| Error::Decode(e.to_string()))?,
    );
    let addr = authority
        .to_socket_addrs()
        .map_err(|e| Error::Network(format!("cannot resolve the server: {e}")))?
        .next()
        .ok_or_else(|| Error::Network("cannot resolve the server".into()))?;
    let tcp = TcpStream::connect_timeout(&addr, connect_timeout)
        .map_err(|_| Error::Network("cannot connect to the server".into()))?;
    tcp.set_read_timeout(Some(connect_timeout.max(Duration::from_secs(10))))
        .and_then(|()| tcp.set_write_timeout(Some(connect_timeout.max(Duration::from_secs(10)))))
        .map_err(|e| Error::Network(e.to_string()))?;
    let _ = tcp.set_nodelay(true);
    let transport = match tls {
        None => Transport::Plain(tcp),
        Some(config) => {
            let host = authority
                .rsplit_once(':')
                .map_or(authority, |(h, _)| h)
                .trim_start_matches('[')
                .trim_end_matches(']');
            let name =
                ServerName::try_from(host.to_owned()).map_err(|e| Error::Address(e.to_string()))?;
            let conn = rustls::ClientConnection::new(config, name)
                .map_err(|e| Error::Network(format!("TLS: {e}")))?;
            Transport::Tls(Box::new(rustls::StreamOwned::new(conn, tcp)))
        }
    };
    let socket = match tungstenite::client::client(request, transport) {
        Ok((socket, _)) => socket,
        Err(tungstenite::HandshakeError::Failure(tungstenite::Error::Http(response))) => {
            let status = response.status().as_u16();
            let message = response
                .body()
                .as_deref()
                .and_then(|b| serde_json::from_slice::<Value>(b).ok())
                .and_then(|v| v["error"].as_str().map(str::to_owned))
                .unwrap_or_else(|| format!("HTTP {status}"));
            return Err(match status {
                401 => OpenError::Unauthorized(message),
                403 => Error::Forbidden(message).into(),
                404 => {
                    Error::Incompatible("the server has no event stream (API < 1.3)".into()).into()
                }
                s => Error::Status(s, message).into(),
            });
        }
        Err(tungstenite::HandshakeError::Failure(tungstenite::Error::Io(e))) => {
            return Err(io_error(&e).into());
        }
        Err(e) => return Err(Error::Network(e.to_string()).into()),
    };
    let mut stream = EventStream {
        socket,
        heard: Instant::now(),
    };
    stream.set_read_timeout(Some(IDLE_TIMEOUT))?;
    Ok(stream)
}

fn io_error(e: &io::Error) -> Error {
    if let Some(r) = e.get_ref().and_then(|i| i.downcast_ref::<rustls::Error>())
        && matches!(r, rustls::Error::InvalidCertificate(_))
    {
        return Error::Untrusted(r.to_string());
    }
    if matches!(
        e.kind(),
        io::ErrorKind::WouldBlock | io::ErrorKind::TimedOut
    ) {
        return Error::Network("the server did not answer in time".into());
    }
    Error::Network(e.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A server that only pings is alive: the screens of the server do not
    /// open the stream anew every 90 s. One that is silent is not.
    #[test]
    fn pings_keep_a_quiet_stream_alive() {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let (say, said) = std::sync::mpsc::channel::<tungstenite::Message>();
        let server = std::thread::spawn(move || {
            let (tcp, _) = listener.accept().unwrap();
            let mut ws = tungstenite::accept(tcp).unwrap();
            for m in said {
                ws.send(m).unwrap();
            }
        });
        let mut stream = open(
            &format!("http://{addr}"),
            None,
            "token",
            Duration::from_secs(5),
        )
        .unwrap_or_else(|_| panic!("not opened"));
        let long_ago = Instant::now().checked_sub(IDLE_TIMEOUT).unwrap();
        let step = Duration::from_millis(500);

        stream.heard = long_ago;
        say.send(tungstenite::Message::Ping(Default::default()))
            .unwrap();
        assert_eq!(stream.wait(step).unwrap(), Waited::Quiet);

        stream.heard = long_ago;
        assert!(stream.wait(Duration::from_millis(50)).is_err());

        say.send(r#"{"type":"library.updated"}"#.into()).unwrap();
        let Waited::Event(e) = stream.wait(step).unwrap() else {
            panic!("no event");
        };
        assert!(matches!(*e, Event::LibraryUpdated { .. }), "{e:?}");
        drop(say);
        server.join().unwrap();
        assert!(!matches!(
            stream.wait(step),
            Ok(Waited::Quiet | Waited::Event(_))
        ));
    }

    #[test]
    fn events_decode_and_unknown_ones_are_other() {
        let e: Event = serde_json::from_str(
            r#"{"type":"job.progress","id":3,"job_type":"library_scan","progress":0.5,"bytes_done":0,"new":1}"#,
        )
        .unwrap();
        assert_eq!(
            e,
            Event::JobProgress {
                id: 3,
                job_type: "library_scan".into(),
                progress: Some(0.5),
                bytes_done: 0,
                bytes_total: None
            }
        );
        let e: Event = serde_json::from_str(r#"{"type":"future.thing","x":1}"#).unwrap();
        assert_eq!(e, Event::Other);
        let e: Event = serde_json::from_str(
            r#"{"type":"job.done","from":"running","job":{"id":1,"type":"library_scan","state":"done","result":{"files":4}}}"#,
        )
        .unwrap();
        let Event::JobDone { job, .. } = e else {
            panic!("{e:?}")
        };
        assert!(job.is_finished());
        assert_eq!(job.result.unwrap()["files"], 4);
    }
}
