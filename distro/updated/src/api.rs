// SPDX-License-Identifier: MPL-2.0

//! The JSON API over unix sockets.
//!
//! ```text
//! GET    /healthz
//! GET    /v1/status
//! GET    /v1/update
//! POST   /v1/update/check
//! POST   /v1/update/download
//! POST   /v1/update/apply      {"when": "now" | "maintenance", "older": true}
//! DELETE /v1/update/apply      cancels a "maintenance" request
//! POST   /v1/rollback          {"reboot": true}
//! GET    /v1/settings
//! PUT    /v1/settings          {"channel", "auto", "window"} (any of them)
//! ```
//!
//! The socket itself is the access control: /run/alpha-updated/api.sock is
//! root:alpha-admin 0660, so only root and the backend of the web control
//! reach it. /run/alpha-updated/session.sock is for the person at the screen
//! of the device (DIST-036): polkit is asked about every change, and there are
//! no settings, which stay with the administrator. Every change is logged with
//! the uid, gid and pid of the peer.

use std::convert::Infallible;
use std::io;
use std::os::fd::AsFd;
use std::sync::Arc;
use std::time::Duration;

use bytes::Bytes;
use http_body_util::{BodyExt, Full, LengthLimitError, Limited};
use hyper::body::Incoming;
use hyper::header::{ALLOW, CACHE_CONTROL, CONTENT_TYPE, HeaderValue};
use hyper::server::conn::http1;
use hyper::service::service_fn;
use hyper::{Method, Request, Response, StatusCode};
use hyper_util::rt::{TokioIo, TokioTimer};
use serde::Serialize;
use serde::de::DeserializeOwned;
use serde_json::{Map, Value, json};
use tokio::io::Interest;
use tokio::net::{UnixListener, UnixStream};
use tokio::time::timeout;
use tokio_util::sync::CancellationToken;
use tokio_util::task::{AbortOnDropHandle, TaskTracker};

use crate::agent::{Agent, Error, Operation};
use crate::log;
use crate::log::{Level, Log};
use crate::polkit::{Authorizer, Peer};
use crate::settings::Patch;

const MAX_BODY: usize = 16 << 10;
/// For the head of a request, also while a connection waits for the next one.
const HEAD_TIMEOUT: Duration = Duration::from_secs(30);
const BODY_TIMEOUT: Duration = Duration::from_secs(30);

type Answer = Response<Full<Bytes>>;

/// Who comes through a socket.
#[derive(Clone)]
pub enum Door {
    /// The web control: everything.
    Admin,
    /// The person at the screen of the device.
    Session(Arc<dyn Authorizer>),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Route {
    Health,
    Status,
    Update,
    Check,
    Download,
    Apply,
    CancelApply,
    Rollback,
    Settings,
    SetSettings,
}

const ROUTES: [(&str, &[(Method, Route)]); 8] = [
    ("/healthz", &[(Method::GET, Route::Health)]),
    ("/v1/status", &[(Method::GET, Route::Status)]),
    ("/v1/update", &[(Method::GET, Route::Update)]),
    ("/v1/update/check", &[(Method::POST, Route::Check)]),
    ("/v1/update/download", &[(Method::POST, Route::Download)]),
    (
        "/v1/update/apply",
        &[
            (Method::DELETE, Route::CancelApply),
            (Method::POST, Route::Apply),
        ],
    ),
    ("/v1/rollback", &[(Method::POST, Route::Rollback)]),
    (
        SETTINGS,
        &[
            (Method::GET, Route::Settings),
            (Method::PUT, Route::SetSettings),
        ],
    ),
];
const SETTINGS: &str = "/v1/settings";

impl Route {
    /// The route, or the answer to a request that has none.
    fn find(door: &Door, method: &Method, path: &str) -> Result<Route, Answer> {
        let known = ROUTES
            .iter()
            .find(|(p, _)| *p == path && (matches!(door, Door::Admin) || *p != SETTINGS));
        let Some((_, methods)) = known else {
            return Err(plain(StatusCode::NOT_FOUND, "404 page not found\n"));
        };
        let wanted = if method == Method::HEAD {
            &Method::GET
        } else {
            method
        };
        methods
            .iter()
            .find(|(m, _)| m == wanted)
            .map(|(_, route)| *route)
            .ok_or_else(|| {
                let mut allow: Vec<&str> = methods.iter().map(|(m, _)| m.as_str()).collect();
                if allow.contains(&"GET") {
                    allow.insert(1, "HEAD");
                }
                let mut answer = plain(StatusCode::METHOD_NOT_ALLOWED, "Method Not Allowed\n");
                if let Ok(allow) = HeaderValue::from_str(&allow.join(", ")) {
                    answer.headers_mut().insert(ALLOW, allow);
                }
                answer
            })
    }

    fn changes(self) -> bool {
        !matches!(
            self,
            Route::Health | Route::Status | Route::Update | Route::Settings
        )
    }
}

pub struct Server {
    pub agent: Arc<Agent>,
    pub log: Log,
    /// Ends the serving; requests that came in are still answered.
    pub stop: CancellationToken,
    pub connections: TaskTracker,
}

impl Server {
    /// Serves a socket until `stop`.
    pub async fn serve(self: Arc<Self>, listener: UnixListener, door: Door) {
        while let Some(accepted) = self.stop.run_until_cancelled(listener.accept()).await {
            match accepted {
                Ok((stream, _)) => {
                    self.connections
                        .spawn(self.clone().connection(stream, door.clone()));
                }
                Err(e) => {
                    // Out of file descriptors, for example: that passes.
                    log!(
                        self.log,
                        Error,
                        "cannot accept a connection",
                        "err" = e.to_string()
                    );
                    tokio::time::sleep(Duration::from_secs(1)).await;
                }
            }
        }
    }

    async fn connection(self: Arc<Self>, stream: UnixStream, door: Door) {
        let peer = stream.peer_cred().ok().map(|c| Peer {
            uid: c.uid(),
            gid: c.gid(),
            pid: c.pid().unwrap_or_default(),
        });
        // Cancelled when the client goes away: nobody waits for the answer.
        let gone = CancellationToken::new();
        let _ended = gone.clone().drop_guard();
        let _watch = hang_up(&stream, gone.clone());
        let service = service_fn(|request| {
            let (server, door, gone) = (self.clone(), door.clone(), gone.clone());
            async move {
                // On its own: a client that goes away does not leave a change
                // half done.
                let answer =
                    tokio::spawn(async move { server.answer(request, &door, peer, &gone).await })
                        .await;
                Ok::<_, Infallible>(answer.unwrap_or_else(|_| {
                    failed(
                        StatusCode::INTERNAL_SERVER_ERROR,
                        "internal",
                        "internal error",
                    )
                }))
            }
        });
        let connection = http1::Builder::new()
            .timer(TokioTimer::new())
            .header_read_timeout(HEAD_TIMEOUT)
            .half_close(true)
            .serve_connection(TokioIo::new(stream), service);
        tokio::pin!(connection);
        // An error here is a client that went away or does not speak HTTP.
        tokio::select! {
            _ = connection.as_mut() => return,
            () = self.stop.cancelled() => {}
        }
        connection.as_mut().graceful_shutdown();
        let _ = connection.await;
    }

    async fn answer(
        &self,
        request: Request<Incoming>,
        door: &Door,
        peer: Option<Peer>,
        gone: &CancellationToken,
    ) -> Answer {
        let path = request.uri().path();
        let route = match Route::find(door, request.method(), path) {
            Ok(route) => route,
            Err(answer) => return answer,
        };
        if route.changes() {
            let mut about = vec![
                ("method", json!(request.method().as_str())),
                ("path", json!(path)),
            ];
            if let Door::Session(authorizer) = door
                && let Err(why) = authorize(authorizer.as_ref(), peer, gone).await
            {
                about.push(("known_peer", json!(peer.is_some())));
                about.extend(
                    peer.iter()
                        .flat_map(|p| [("uid", json!(p.uid)), ("pid", json!(p.pid))]),
                );
                about.extend(why.map(|why| ("err", json!(why))));
                self.log
                    .write(Level::Warn, "session request refused", &about);
                let text = "only the active local session of the Kinolune user may do this";
                return failed(StatusCode::FORBIDDEN, "forbidden", text);
            }
            about.extend(peer.iter().flat_map(|p| {
                [
                    ("uid", json!(p.uid)),
                    ("gid", json!(p.gid)),
                    ("pid", json!(p.pid)),
                ]
            }));
            self.log.write(Level::Info, "api request", &about);
        }
        self.handle(route, request.into_body(), gone)
            .await
            .unwrap_or_else(|answer| answer)
    }

    /// `Err` is an answer as well: what was wrong with the request.
    async fn handle(
        &self,
        route: Route,
        body: Incoming,
        gone: &CancellationToken,
    ) -> Result<Answer, Answer> {
        #[derive(Default, serde::Deserialize)]
        #[serde(default)]
        struct Apply {
            when: String,
            /// The build of the channel is older than the running one, and the
            /// person wants it all the same (BUG-387).
            older: bool,
        }
        #[derive(Default, serde::Deserialize)]
        #[serde(default)]
        struct Rollback {
            reboot: bool,
        }
        let agent = &self.agent;
        let ok = StatusCode::OK;
        Ok(match route {
            Route::Health => reply(ok, &json!({"service": "alpha-updated", "status": "ok"})),
            Route::Status => reply(ok, &agent.status(gone).await),
            Route::Update => reply(ok, &agent.status(gone).await.update),
            Route::Check => started(agent.check()),
            Route::Download => started(agent.download()),
            Route::Apply => {
                let Apply { when, older } = read_json(body, &["when", "older"], true).await?;
                if older {
                    agent.allow_older().await.map_err(|e| refusal(&e))?;
                }
                match agent.apply(&when).await {
                    Ok(None) => reply(StatusCode::ACCEPTED, &json!({"pending_apply": true})),
                    Ok(Some(op)) => started(Ok(op)),
                    Err(e) => started(Err(e)),
                }
            }
            Route::CancelApply => {
                agent.cancel_pending();
                reply(ok, &json!({"pending_apply": false}))
            }
            Route::Rollback => {
                let Rollback { reboot } = read_json(body, &["reboot"], true).await?;
                started(agent.rollback(reboot))
            }
            Route::Settings => reply(ok, &agent.settings()),
            Route::SetSettings => {
                let patch: Patch = read_json(body, &["channel", "auto", "window"], false).await?;
                let (settings, operation) = agent.set_settings(&patch).map_err(|e| refusal(&e))?;
                reply(ok, &json!({"settings": settings, "operation": operation}))
            }
        })
    }
}

/// Cancels `gone` when the other end of `stream` is closed. One that only said
/// that it sends no more still waits for its answer. `None`: cannot watch, and
/// the questions end by themselves.
fn hang_up(stream: &UnixStream, gone: CancellationToken) -> Option<AbortOnDropHandle<()>> {
    let end = stream.as_fd().try_clone_to_owned().ok()?;
    let end = UnixStream::from_std(end.into()).ok()?;
    Some(AbortOnDropHandle::new(tokio::spawn(async move {
        while let Ok(ready) = end.ready(Interest::WRITABLE).await {
            if ready.is_write_closed() {
                break;
            }
            // Seen; wait for the next event.
            let seen = || Err::<(), _>(io::ErrorKind::WouldBlock.into());
            let _ = end.try_io(Interest::WRITABLE, seen);
        }
        gone.cancel();
    })))
}

/// `Err`: refused, with the reason when it is not a plain "no".
async fn authorize(
    authorizer: &dyn Authorizer,
    peer: Option<Peer>,
    gone: &CancellationToken,
) -> Result<(), Option<String>> {
    match authorizer.allowed(gone, peer.ok_or(None)?).await {
        Ok(true) => Ok(()),
        Ok(false) => Err(None),
        Err(e) => Err(Some(e)),
    }
}

/// 202 with the operation, or why it did not start.
fn started(result: Result<Operation, Error>) -> Answer {
    match result {
        Ok(op) => reply(StatusCode::ACCEPTED, &json!({"operation": op})),
        Err(e @ Error::Busy(_)) => {
            let text = e.to_string();
            let Error::Busy(running) = e else {
                return refusal(&e);
            };
            reply(
                StatusCode::CONFLICT,
                &json!({"error": text, "code": "busy", "operation": running}),
            )
        }
        Err(e) => refusal(&e),
    }
}

/// The codes the web control and the app translate.
fn refusal(e: &Error) -> Answer {
    let (status, code) = match e {
        Error::Busy(_) => (StatusCode::CONFLICT, "busy"),
        Error::Invalid(_) => (StatusCode::BAD_REQUEST, "bad_request"),
        Error::NoUpdate | Error::NoRollback => (StatusCode::CONFLICT, "conflict"),
        Error::Halted => (StatusCode::CONFLICT, "halted"),
        Error::Version(..) | Error::Bootc(_) | Error::Failed(_) => {
            (StatusCode::INTERNAL_SERVER_ERROR, "internal")
        }
    };
    failed(status, code, &e.to_string())
}

fn failed(status: StatusCode, code: &str, error: &str) -> Answer {
    reply(status, &json!({"error": error, "code": code}))
}

fn reply(status: StatusCode, value: &impl Serialize) -> Answer {
    // Our own types with names for keys: this does not fail.
    let mut body = serde_json::to_vec(value).unwrap_or_default();
    body.push(b'\n');
    let mut answer = Response::new(Full::new(body.into()));
    *answer.status_mut() = status;
    answer
        .headers_mut()
        .insert(CONTENT_TYPE, HeaderValue::from_static("application/json"));
    answer
        .headers_mut()
        .insert(CACHE_CONTROL, HeaderValue::from_static("no-store"));
    answer
}

fn plain(status: StatusCode, text: &'static str) -> Answer {
    let mut answer = Response::new(Full::new(Bytes::from_static(text.as_bytes())));
    *answer.status_mut() = status;
    answer.headers_mut().insert(
        CONTENT_TYPE,
        HeaderValue::from_static("text/plain; charset=utf-8"),
    );
    answer
}

/// Reads a small JSON object with no other fields than `fields`; an empty body
/// is an empty object when it is `optional`.
async fn read_json<T: DeserializeOwned>(
    body: Incoming,
    fields: &[&str],
    optional: bool,
) -> Result<T, Answer> {
    let bad = |why: String| {
        failed(
            StatusCode::BAD_REQUEST,
            "bad_request",
            &format!("bad JSON: {why}"),
        )
    };
    let data = match timeout(BODY_TIMEOUT, Limited::new(body, MAX_BODY).collect()).await {
        Ok(Ok(data)) => data.to_bytes(),
        Ok(Err(e)) if e.is::<LengthLimitError>() => {
            return Err(bad("http: request body too large".into()));
        }
        Ok(Err(e)) => return Err(bad(e.to_string())),
        Err(_) => return Err(bad("the body did not arrive in time".into())),
    };
    let object = match serde_json::Deserializer::from_slice(&data)
        .into_iter::<Option<Map<String, Value>>>()
        .next()
    {
        None if optional => Map::new(),
        None => return Err(bad("EOF".into())),
        Some(object) => object.map_err(|e| bad(e.to_string()))?.unwrap_or_default(),
    };
    if let Some(unknown) = object.keys().find(|k| !fields.contains(&k.as_str())) {
        return Err(bad(format!("json: unknown field {unknown:?}")));
    }
    let mut object = Value::Object(object);
    crate::json::drop_nulls(&mut object);
    serde_json::from_value(object).map_err(|e| bad(e.to_string()))
}

#[cfg(test)]
mod tests;
