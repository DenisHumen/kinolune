// SPDX-License-Identifier: MPL-2.0
//! The web pages of the server (SRV-026, SRV-014): the first-run wizard and
//! the small administration page, plus what they need to know about the
//! network.
//!
//! - **Pages** are static files of `server/web`, built into the binary: no
//!   build step, no outside resources, no inline script (strict CSP). All
//!   data comes from the same documented API the apps use.
//! - **HTTPS and plain HTTP on one port.** A browser shows a warning for the
//!   server's self-signed certificate, so the printed address is `http://`:
//!   over plain HTTP from the network the server answers only with the pages
//!   and their public facts ([`info`], [`plain_guard`]). The page
//!   explains the warning and leads to HTTPS; passwords, codes and tokens
//!   never cross the network in the clear. On the machine itself
//!   (`http://localhost`) plain HTTP is enough for everything.
//! - **Visible on the network** ([`network`]): only another device can prove
//!   it. The server remembers the last one that reached it ([`Web::seen`]);
//!   the page shows a QR code of `/app` to open on a phone.

use std::collections::BTreeSet;
use std::net::{IpAddr, Ipv4Addr, SocketAddr, UdpSocket};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

use axum::Extension;
use axum::extract::{ConnectInfo, Path, Request, State};
use axum::http::{HeaderMap, HeaderValue, StatusCode, header};
use axum::middleware::Next;
use axum::response::{IntoResponse, Json, Response};
use serde::Serialize;
use utoipa::ToSchema;

use crate::api::ApiError;
use crate::auth::{Auth, AuthError, Principal};
use crate::http::{PeerAddr, from_elsewhere};

/// Public facts for the pages, before anybody signed in.
pub(crate) const INFO_PATH: &str = "/api/v1/web/info";
/// Opened on a phone from the QR code.
pub(crate) const APP_PATH: &str = "/app";
/// Prefix of the static files.
const ASSETS: &str = "/web/";

/// Only this server's own files and API; nothing inline, nothing framed.
const CSP: &str = "default-src 'none'; script-src 'self'; style-src 'self'; \
                   img-src 'self' data:; connect-src 'self'; base-uri 'none'; \
                   form-action 'none'; frame-ancestors 'none'";

macro_rules! files {
    ($($path:literal => $kind:literal),* $(,)?) => {
        &[$(($path, $kind, include_bytes!(concat!("../web/", $path)))),*]
    };
}

/// Path under `server/web`, content type, content.
static FILES: &[(&str, &str, &[u8])] = files! {
    "index.html" => "text/html; charset=utf-8",
    "app.css" => "text/css; charset=utf-8",
    "tokens.css" => "text/css; charset=utf-8",
    "icon.svg" => "image/svg+xml",
    "js/api.js" => "text/javascript; charset=utf-8",
    "js/app.js" => "text/javascript; charset=utf-8",
    "js/count.js" => "text/javascript; charset=utf-8",
    "js/night.js" => "text/javascript; charset=utf-8",
    "js/folders.js" => "text/javascript; charset=utf-8",
    "js/home.js" => "text/javascript; charset=utf-8",
    "js/i18n.js" => "text/javascript; charset=utf-8",
    "js/join.js" => "text/javascript; charset=utf-8",
    "js/link.js" => "text/javascript; charset=utf-8",
    "js/pictures.js" => "text/javascript; charset=utf-8",
    "js/trash.js" => "text/javascript; charset=utf-8",
    "js/twitch.js" => "text/javascript; charset=utf-8",
    "js/ui.js" => "text/javascript; charset=utf-8",
    "js/wizard.js" => "text/javascript; charset=utf-8",
    "i18n/en.json" => "application/json",
    "i18n/ru.json" => "application/json",
    "i18n/uk.json" => "application/json",
};

/// Whether `path` is a page or a file of one: public, without any data.
pub(crate) fn is_page(path: &str) -> bool {
    path == "/" || path == APP_PATH || path.starts_with(ASSETS)
}

fn file(path: &str, headers: &HeaderMap) -> Response {
    let Some((_, kind, body)) = FILES.iter().find(|(p, _, _)| *p == path) else {
        return (StatusCode::NOT_FOUND, Json(ApiError::new("no such page"))).into_response();
    };
    // The files change only with the server: revalidated by its version.
    let etag = format!("\"{}-{}\"", crate::VERSION, body.len());
    let fresh = headers
        .get(header::IF_NONE_MATCH)
        .is_some_and(|v| v.as_bytes() == etag.as_bytes());
    let mut response = if fresh {
        StatusCode::NOT_MODIFIED.into_response()
    } else {
        (*body).into_response()
    };
    let h = response.headers_mut();
    h.insert(header::CONTENT_TYPE, HeaderValue::from_static(kind));
    h.insert(header::CACHE_CONTROL, HeaderValue::from_static("no-cache"));
    h.insert(
        header::CONTENT_SECURITY_POLICY,
        HeaderValue::from_static(CSP),
    );
    if let Ok(etag) = HeaderValue::from_str(&etag) {
        h.insert(header::ETAG, etag);
    }
    response
}

/// `GET /` and `GET /app`: one page, the script looks at the path.
pub(crate) async fn page(headers: HeaderMap) -> Response {
    file("index.html", &headers)
}

/// `GET /web/{path}`: a file of the page.
pub(crate) async fn asset(Path(path): Path<String>, headers: HeaderMap) -> Response {
    file(&path, &headers)
}

/// What the pages know about this server.
#[derive(Clone)]
pub struct Web {
    inner: Arc<Inner>,
}

struct Inner {
    name: crate::name::ServerName,
    server_id: String,
    https: bool,
    /// The bound address.
    listen: SocketAddr,
    clients: crate::net::Clients,
    /// `[discovery] address`: how the network reaches a server that cannot
    /// see its own address (a container behind a bridge, Docker Desktop).
    address: Option<String>,
    announced: AtomicBool,
    seen: Mutex<Option<Seen>>,
}

/// The last other device that reached the server.
#[derive(Debug, Clone, Copy)]
struct Seen {
    at_ms: i64,
    app: bool,
}

impl Web {
    /// Facts of a bound server.
    pub(crate) fn new(
        config: &crate::Config,
        name: crate::name::ServerName,
        server_id: &str,
        https: bool,
        listen: SocketAddr,
    ) -> Self {
        Self {
            inner: Arc::new(Inner {
                name,
                server_id: server_id.to_owned(),
                https,
                listen,
                clients: config.clients,
                address: config
                    .discovery
                    .address
                    .as_deref()
                    .map(str::trim)
                    .filter(|a| !a.is_empty())
                    .map(str::to_owned),
                announced: AtomicBool::new(false),
                seen: Mutex::new(None),
            }),
        }
    }

    /// The mDNS announcement runs.
    pub(crate) fn set_announced(&self, on: bool) {
        self.inner.announced.store(on, Ordering::Relaxed);
    }

    /// Whether devices of the home network may connect at all.
    fn open_to_lan(&self) -> bool {
        self.inner.clients != crate::net::Clients::Local && !self.inner.listen.ip().is_loopback()
    }

    /// `host:port` of this server on the network, the most likely first.
    fn hosts(&self) -> Vec<String> {
        if let Some(address) = &self.inner.address {
            return vec![with_port(address, self.inner.listen.port())];
        }
        if !self.open_to_lan() {
            return Vec::new();
        }
        let ips = match self.inner.listen.ip() {
            ip if ip.is_unspecified() => lan_addresses(),
            ip => vec![ip],
        };
        ips.into_iter()
            .map(|ip| SocketAddr::new(ip, self.inner.listen.port()).to_string())
            .collect()
    }

    /// Remembers a request of another device. A container behind a bridge
    /// sees only the gateway: there the page opened by the network address
    /// on purpose (`/app`) or an app counts.
    fn note(&self, peer: SocketAddr, path: &str, headers: &HeaderMap) {
        let ip = peer.ip().to_canonical();
        if from_elsewhere(peer) || crate::net::is_local(ip) {
            return;
        }
        let last = *self.inner.seen.lock().unwrap_or_else(|e| e.into_inner());
        let app = headers
            .get(header::USER_AGENT)
            .and_then(|v| v.to_str().ok())
            .is_some_and(|ua| ua.starts_with("Kinolune/"));
        // Streams and images ask many times a second: one look is enough.
        let now = crate::sync::now_ms();
        if last.is_some_and(|l| now - l.at_ms < 5_000 && (l.app || !app)) {
            return;
        }
        let other = if self.inner.address.is_some() {
            (app || path == APP_PATH) && !loopback_name(headers)
        } else {
            (app || is_page(path) || path.starts_with("/api/")) && !own_address(ip)
        };
        if other {
            *self.inner.seen.lock().unwrap_or_else(|e| e.into_inner()) = Some(Seen {
                at_ms: now,
                app: app || last.is_some_and(|l| l.app),
            });
        }
    }
}

fn with_port(address: &str, port: u16) -> String {
    let bare = address
        .trim_start_matches("https://")
        .trim_start_matches("http://")
        .trim_end_matches('/');
    let has_port = bare.rsplit_once(':').is_some_and(|(host, p)| {
        p.parse::<u16>().is_ok() && (!host.contains(':') || host.ends_with(']'))
    });
    if has_port {
        bare.to_owned()
    } else {
        format!("{bare}:{port}")
    }
}

fn own_address(ip: IpAddr) -> bool {
    if_addrs::get_if_addrs().is_ok_and(|all| all.iter().any(|i| i.ip() == ip))
}

/// Interfaces of containers, virtual machines and tunnels: other devices at
/// home do not reach the server there.
fn virtual_interface(name: &str) -> bool {
    [
        "docker",
        "br-",
        "veth",
        "virbr",
        "vmnet",
        "vboxnet",
        "cni",
        "flannel",
        "podman",
        "lxc",
        "lxd",
        "tun",
        "tap",
        "wg",
        "tailscale",
        "zt",
        "utun",
        "bridge",
    ]
    .iter()
    .any(|p| name.starts_with(p))
}

/// IPv4 addresses of this machine at home; the one of the default route
/// first (asking the routing table sends nothing).
fn lan_addresses() -> Vec<IpAddr> {
    let main = UdpSocket::bind((Ipv4Addr::UNSPECIFIED, 0))
        .and_then(|s| {
            s.connect((Ipv4Addr::new(192, 0, 2, 1), 9))?;
            s.local_addr()
        })
        .map(|a| a.ip())
        .ok()
        .filter(|ip| !ip.is_loopback() && crate::net::is_lan(*ip));
    let mut rest: BTreeSet<IpAddr> = if_addrs::get_if_addrs()
        .unwrap_or_default()
        .into_iter()
        .filter(|i| !i.is_loopback() && !virtual_interface(&i.name))
        .map(|i| i.ip())
        .filter(|ip| matches!(ip, IpAddr::V4(v4) if v4.is_private()))
        .collect();
    if let Some(main) = main {
        rest.remove(&main);
    }
    main.into_iter().chain(rest).collect()
}

/// `Host` is a name of the machine the browser runs on.
fn loopback_name(headers: &HeaderMap) -> bool {
    headers
        .get(header::HOST)
        .and_then(|v| v.to_str().ok())
        .is_some_and(crate::http::loopback_host)
}

/// Marks a request over plain HTTP that may only read the public pages.
#[derive(Debug, Clone, Copy)]
pub(crate) struct PlainFromNetwork;

/// Plain HTTP on the HTTPS port: from the network only the pages and their
/// facts. A browser on the machine itself asks for
/// `localhost`, so nothing it sends crosses the network: it may use the
/// whole API (what it may do there is still decided by the sign-in).
pub(crate) async fn plain_guard(mut request: Request, next: Next) -> Response {
    if !loopback_name(request.headers()) {
        let path = request.uri().path();
        if !(is_page(path) || path == INFO_PATH) {
            return (
                StatusCode::FORBIDDEN,
                Json(ApiError::new("use https:// for this address")),
            )
                .into_response();
        }
        request.extensions_mut().insert(PlainFromNetwork);
    }
    next.run(request).await
}

/// Remembers other devices of the network ([`Web::seen`]).
pub(crate) async fn note_visitor(State(web): State<Web>, request: Request, next: Next) -> Response {
    if let Some(ConnectInfo(PeerAddr(peer))) = request.extensions().get::<ConnectInfo<PeerAddr>>() {
        web.note(*peer, request.uri().path(), request.headers());
    }
    next.run(request).await
}

/// How a person can sign in.
#[derive(Debug, Clone, Copy, Serialize, ToSchema)]
#[serde(rename_all = "lowercase")]
pub enum SignInMethod {
    /// A local account: name and password.
    Password,
}

/// Public facts for the web page.
#[derive(Debug, Serialize, ToSchema)]
pub struct WebInfo {
    /// Name of the server, as the apps show it.
    pub name: String,
    /// Id of the server (mDNS TXT `id`).
    pub server_id: String,
    /// Version of the server.
    pub version: String,
    /// No administrator yet: the first-run wizard.
    pub setup_required: bool,
    /// The wizard must ask for the code of `setup-code.txt`: the request
    /// does not come from the server's own machine.
    pub code_required: bool,
    /// The server has HTTPS on this port.
    pub https: bool,
    /// Passwords may be sent over this connection: HTTPS, the server's own
    /// machine, or a server set to plain HTTP. Otherwise switch to HTTPS.
    pub sign_in_here: bool,
    /// Ways to sign in. Clients skip the ones they do not know.
    pub sign_in: Vec<SignInMethod>,
}

/// Public facts for the web page.
///
/// Nothing here is secret: the server announces the same on the network.
#[utoipa::path(
    get,
    path = "/api/v1/web/info",
    tag = "web",
    operation_id = "webInfo",
    responses(
        (status = 200, description = "The facts", body = WebInfo),
        (status = 401, description = "Invalid access token", body = ApiError),
    )
)]
pub(crate) async fn info(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(web): State<Web>,
    State(auth): State<Auth>,
    plain: Option<Extension<PlainFromNetwork>>,
) -> Json<WebInfo> {
    let setup_required = !auth.has_admin();
    Json(WebInfo {
        name: web.inner.name.get(),
        server_id: web.inner.server_id.clone(),
        version: crate::VERSION.to_owned(),
        setup_required,
        code_required: setup_required && !crate::net::is_local(peer.ip()),
        https: web.inner.https,
        sign_in_here: plain.is_none(),
        sign_in: vec![SignInMethod::Password],
    })
}

/// A QR code as one SVG path of unit squares.
#[derive(Debug, Serialize, ToSchema)]
pub struct QrCode {
    /// Width and height with the quiet zone: the `viewBox`.
    pub size: u32,
    /// `d` of the path of the dark squares.
    pub path: String,
}

/// The last other device that reached the server.
#[derive(Debug, Serialize, ToSchema)]
pub struct SeenDevice {
    /// When, Unix ms.
    pub at_ms: i64,
    /// A Kinolune app was among the devices.
    pub app: bool,
}

/// How the home network sees this server.
#[derive(Debug, Serialize, ToSchema)]
pub struct NetworkCheck {
    /// Devices of the home network may connect; false when the server is
    /// set to its own machine only.
    pub open_to_lan: bool,
    /// The server announces itself, so the apps find it without an address.
    pub announced: bool,
    /// Addresses for a browser, the most likely first.
    pub addresses: Vec<String>,
    /// `host:port` for the app, when an address is known.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub app_address: Option<String>,
    /// The page to open on a phone: shows that the phone sees the server
    /// and opens the app.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub app_page: Option<String>,
    /// `app_page` as a QR code.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub qr: Option<QrCode>,
    /// The last other device that reached the server since it started:
    /// the proof that the network sees it.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub last_device: Option<SeenDevice>,
}

/// How the home network sees this server.
///
/// For administrators.
#[utoipa::path(
    get,
    path = "/api/v1/system/network",
    tag = "web",
    operation_id = "systemNetwork",
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "Addresses and the last device seen", body = NetworkCheck),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
pub(crate) async fn network(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(web): State<Web>,
    State(auth): State<Auth>,
    who: Option<Extension<Principal>>,
) -> Result<Json<NetworkCheck>, AuthError> {
    auth.require_admin(who.map(|Extension(p)| p).as_ref(), peer.ip())?;
    let hosts = web.hosts();
    let app_page = hosts.first().map(|h| format!("http://{h}{APP_PATH}"));
    let seen = *web.inner.seen.lock().unwrap_or_else(|e| e.into_inner());
    Ok(Json(NetworkCheck {
        open_to_lan: web.open_to_lan(),
        announced: web.inner.announced.load(Ordering::Relaxed),
        addresses: hosts.iter().map(|h| format!("http://{h}")).collect(),
        app_address: hosts.first().cloned(),
        qr: app_page.as_deref().and_then(qr_svg),
        app_page,
        last_device: seen.map(|s| SeenDevice {
            at_ms: s.at_ms,
            app: s.app,
        }),
    }))
}

/// Light squares around a QR code.
const QUIET: i32 = 4;

fn encode(text: &str) -> Option<qrcodegen::QrCode> {
    qrcodegen::QrCode::encode_text(text, qrcodegen::QrCodeEcc::Medium).ok()
}

fn qr_svg(text: &str) -> Option<QrCode> {
    use std::fmt::Write as _;
    let code = encode(text)?;
    let mut path = String::new();
    for y in 0..code.size() {
        for x in 0..code.size() {
            if code.get_module(x, y) {
                let _ = write!(path, "M{} {}h1v1h-1z", x + QUIET, y + QUIET);
            }
        }
    }
    Some(QrCode {
        size: u32::try_from(code.size() + 2 * QUIET).ok()?,
        path,
    })
}

/// `text` as a QR code for a terminal (`alpha-media qr <text>`): two
/// squares per character, dark on light by explicit colours so that it
/// scans on dark and light terminals alike.
pub fn qr_terminal(text: &str) -> Option<String> {
    let code = encode(text)?;
    let edge = 2;
    let dark = |x: i32, y: i32| code.get_module(x, y);
    let mut out = String::new();
    let mut y = -edge;
    while y < code.size() + edge {
        out.push_str("\x1b[30;107m");
        for x in -edge..code.size() + edge {
            out.push(match (dark(x, y), dark(x, y + 1)) {
                (true, true) => '█',
                (true, false) => '▀',
                (false, true) => '▄',
                (false, false) => ' ',
            });
        }
        out.push_str("\x1b[0m\n");
        y += 2;
    }
    Some(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn addresses_get_the_port() {
        assert_eq!(with_port("192.168.1.10", 8487), "192.168.1.10:8487");
        assert_eq!(
            with_port("http://192.168.1.10:9000/", 8487),
            "192.168.1.10:9000"
        );
        assert_eq!(with_port("[fd00::1]", 8487), "[fd00::1]:8487");
        assert_eq!(with_port("[fd00::1]:1", 8487), "[fd00::1]:1");
    }

    #[test]
    fn qr_codes() {
        let qr = qr_svg("http://192.168.1.10:8487/app").unwrap();
        assert!(qr.size > 29 && qr.path.starts_with("M4 4h1v1h-1z"));
        let text = qr_terminal("http://192.168.1.10:8487/").unwrap();
        assert!(text.lines().count() > 12 && text.contains('█'));
    }

    /// SUB-044: people compare the pictures with another screen, so number
    /// for number they are those of the app, each with a name.
    #[test]
    fn pictures_are_those_of_the_app() {
        let names = |text: &str, start: &str| -> Vec<String> {
            text.lines()
                .filter_map(|l| l.trim_start().strip_prefix(start))
                .map(|l| l.split('\'').next().unwrap().to_owned())
                .collect()
        };
        let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR"));
        let app = root.join("../clients/flutter/app/lib/sync/join_pictures.dart");
        let app = names(&std::fs::read_to_string(app).unwrap(), "('");
        let page = names(include_str!("../web/js/pictures.js"), "['");
        assert_eq!(app.len(), 64);
        assert_eq!(app, page);
        let en: serde_json::Value =
            serde_json::from_str(include_str!("../web/i18n/en.json")).unwrap();
        for name in page {
            assert!(en[format!("picture.{name}")].is_string(), "{name}");
        }
    }

    /// Every language has every string, and the pages name no colours of
    /// their own (docs/design/design-system-v2.md).
    #[test]
    fn strings_and_colours() {
        let keys = |name: &str| -> BTreeSet<String> {
            let (_, _, body) = FILES.iter().find(|(p, _, _)| *p == name).unwrap();
            let map: serde_json::Map<String, serde_json::Value> =
                serde_json::from_slice(body).unwrap();
            for (k, v) in &map {
                assert!(v.as_str().is_some_and(|s| !s.is_empty()), "{name}: {k}");
            }
            map.keys().cloned().collect()
        };
        let en = keys("i18n/en.json");
        assert_eq!(en, keys("i18n/ru.json"));
        assert_eq!(en, keys("i18n/uk.json"));
        let scripts: String = FILES
            .iter()
            .filter(|(p, _, _)| p.starts_with("js/"))
            .map(|(_, _, b)| String::from_utf8_lossy(b).into_owned())
            .collect();
        for key in &en {
            let base = key.rsplit_once('.').map_or(key.as_str(), |(b, _)| b);
            assert!(
                scripts.contains(&format!("'{key}'"))
                    || scripts.contains(&format!("tn('{base}'"))
                    || scripts.contains(&format!("t(`{base}.${{")),
                "unused string {key}"
            );
        }
        for (at, _) in scripts.match_indices("t('") {
            let called = !scripts[..at].ends_with(|c: char| c.is_ascii_alphanumeric());
            let key = scripts[at + 3..].split('\'').next().unwrap();
            assert!(!called || en.contains(key), "no string {key}");
        }
        let css = include_str!("../web/app.css");
        for line in css.lines() {
            let hex = line
                .split('#')
                .skip(1)
                .any(|rest| rest.len() >= 3 && rest.chars().take(3).all(|c| c.is_ascii_hexdigit()));
            assert!(!hex && !line.contains("rgb"), "a colour literal: {line}");
        }
    }

    /// `tokens.css` is the palette cut out of the generated design tokens.
    #[test]
    fn tokens_are_current() {
        let generated = include_str!("../../design/tokens/generated/web/tokens.css");
        let ours = include_str!("../web/tokens.css");
        for line in ours.lines().filter(|l| l.trim_start().starts_with("--pa-")) {
            assert!(
                generated.lines().any(|g| g.trim() == line.trim()),
                "stale token, copy it again: {line}"
            );
        }
    }
}
