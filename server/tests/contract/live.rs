// SPDX-License-Identifier: MPL-2.0
//! Requests to a running server, checked against a spec: the status must be
//! documented for the operation and a JSON body must match its schema.

use std::net::SocketAddr;

use serde_json::{Value, json};
use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader};
use tokio::net::TcpStream;

use crate::compat::resolve;

/// One request of a scenario.
pub struct Call {
    pub method: &'static str,
    /// Path and query.
    pub target: &'static str,
    /// Sends a WebSocket upgrade and reads only the response head.
    pub upgrade: bool,
    /// JSON request body.
    pub body: Option<&'static str>,
    /// The status this request must get.
    pub expect: u16,
}

const fn call(method: &'static str, target: &'static str, expect: u16) -> Call {
    Call {
        method,
        target,
        upgrade: false,
        body: None,
        expect,
    }
}

const fn json(method: &'static str, target: &'static str, body: &'static str, expect: u16) -> Call {
    Call {
        method,
        target,
        upgrade: false,
        body: Some(body),
        expect,
    }
}

const fn upgrade(target: &'static str) -> Call {
    Call {
        method: "GET",
        target,
        upgrade: true,
        body: None,
        expect: 101,
    }
}

/// Requests for every operation of the API, by `METHOD /path/template`.
/// Each operation of every checked spec must have an entry: an endpoint
/// without a contract test fails the suite.
///
/// The server is fresh: no administrator exists, so loopback administers
/// (SRV-003). No scenario may create one: the scenarios run once per spec.
pub fn scenarios() -> Vec<(&'static str, Vec<Call>)> {
    vec![
        ("GET /health", vec![call("GET", "/health", 200)]),
        ("GET /healthz", vec![call("GET", "/healthz", 200)]),
        (
            "GET /api/v1/sync",
            vec![upgrade("/api/v1/sync"), call("GET", "/api/v1/sync", 400)],
        ),
        (
            "GET /api/v1/pair",
            vec![upgrade("/api/v1/pair"), call("GET", "/api/v1/pair", 400)],
        ),
        (
            "GET /api/v1/pair/join",
            vec![
                upgrade("/api/v1/pair/join"),
                call("GET", "/api/v1/pair/join", 400),
            ],
        ),
        (
            "POST /api/v1/pair/invite",
            vec![
                call("POST", "/api/v1/pair/invite", 200),
                call("POST", "/api/v1/pair/invite?kind=code", 200),
                call("POST", "/api/v1/pair/invite?kind=qr", 200),
                call("POST", "/api/v1/pair/invite?kind=bogus", 400),
            ],
        ),
        (
            "GET /api/v1/pair/requests",
            vec![call("GET", "/api/v1/pair/requests", 200)],
        ),
        (
            "POST /api/v1/pair/requests/{id}/allow",
            vec![call("POST", "/api/v1/pair/requests/nobody/allow", 404)],
        ),
        (
            "POST /api/v1/pair/requests/{id}/decline",
            vec![call("POST", "/api/v1/pair/requests/nobody/decline", 404)],
        ),
        (
            "GET /api/v1/devices",
            vec![call("GET", "/api/v1/devices", 200)],
        ),
        (
            "DELETE /api/v1/devices/{id}",
            vec![call("DELETE", "/api/v1/devices/nobody", 404)],
        ),
        (
            "GET /api/v1/web/info",
            vec![call("GET", "/api/v1/web/info", 200)],
        ),
        (
            "GET /api/v1/system/network",
            vec![call("GET", "/api/v1/system/network", 200)],
        ),
        (
            "GET /api/v1/system/activity",
            vec![call("GET", "/api/v1/system/activity", 200)],
        ),
        (
            "POST /api/v1/auth/setup",
            vec![
                json("POST", "/api/v1/auth/setup", "{}", 400),
                json(
                    "POST",
                    "/api/v1/auth/setup",
                    r#"{"name":"Admin","password":"short"}"#,
                    400,
                ),
            ],
        ),
        (
            // 200 needs TLS (a certificate to prove): server/tests/first_connect.rs.
            "POST /api/v1/auth/setup/proof",
            vec![
                json("POST", "/api/v1/auth/setup/proof", "{}", 400),
                json(
                    "POST",
                    "/api/v1/auth/setup/proof",
                    r#"{"nonce":"not hex"}"#,
                    400,
                ),
                json(
                    "POST",
                    "/api/v1/auth/setup/proof",
                    r#"{"nonce":"0000000000000000000000000000000000000000000000000000000000000000"}"#,
                    409,
                ),
            ],
        ),
        (
            "POST /api/v1/auth/login",
            vec![
                json(
                    "POST",
                    "/api/v1/auth/login",
                    r#"{"name":"nobody","password":"wrong password"}"#,
                    401,
                ),
                json("POST", "/api/v1/auth/login", "[]", 400),
            ],
        ),
        (
            "POST /api/v1/auth/pin",
            vec![json(
                "POST",
                "/api/v1/auth/pin",
                r#"{"user_id":"nobody","pin":"1234"}"#,
                401,
            )],
        ),
        (
            "POST /api/v1/auth/challenge",
            vec![call("POST", "/api/v1/auth/challenge", 200)],
        ),
        (
            "POST /api/v1/auth/device",
            vec![
                json(
                    "POST",
                    "/api/v1/auth/device",
                    r#"{"device_id":"nobody","nonce":"00","challenge":"00","sig":"00"}"#,
                    401,
                ),
                json("POST", "/api/v1/auth/device", "{}", 400),
            ],
        ),
        (
            "POST /api/v1/auth/refresh",
            vec![
                json(
                    "POST",
                    "/api/v1/auth/refresh",
                    r#"{"refresh_token":"bogus"}"#,
                    401,
                ),
                json("POST", "/api/v1/auth/refresh", "{}", 400),
            ],
        ),
        (
            "POST /api/v1/auth/logout",
            vec![json(
                "POST",
                "/api/v1/auth/logout",
                r#"{"refresh_token":"bogus"}"#,
                204,
            )],
        ),
        (
            "GET /api/v1/auth/me",
            vec![call("GET", "/api/v1/auth/me", 401)],
        ),
        (
            "GET /api/v1/auth/profiles",
            vec![call("GET", "/api/v1/auth/profiles", 401)],
        ),
        ("GET /api/v1/users", vec![call("GET", "/api/v1/users", 200)]),
        (
            "POST /api/v1/users",
            vec![
                json("POST", "/api/v1/users", r#"{"name":"Kid"}"#, 400),
                json("POST", "/api/v1/users", "{}", 400),
            ],
        ),
        (
            "PATCH /api/v1/users/{id}",
            vec![json("PATCH", "/api/v1/users/nobody", "{}", 404)],
        ),
        (
            "DELETE /api/v1/users/{id}",
            vec![call("DELETE", "/api/v1/users/nobody", 404)],
        ),
        // Media API (SRV-006): a signed-in user only; the fresh server has
        // none, so every call gets 401. `server/tests/media.rs` covers the
        // successful answers.
        (
            "GET /api/v1/libraries",
            vec![call("GET", "/api/v1/libraries", 401)],
        ),
        // Library administration (SRV-005): the fresh server has no
        // administrator, so loopback administers. `server/tests/libraries.rs`
        // covers creating, changing and removing libraries.
        (
            "POST /api/v1/libraries",
            vec![
                json(
                    "POST",
                    "/api/v1/libraries",
                    r#"{"name":"Films","path":"relative"}"#,
                    400,
                ),
                json("POST", "/api/v1/libraries", "{}", 400),
            ],
        ),
        (
            "PATCH /api/v1/libraries/{id}",
            vec![json("PATCH", "/api/v1/libraries/999", "{}", 404)],
        ),
        (
            "DELETE /api/v1/libraries/{id}",
            vec![call("DELETE", "/api/v1/libraries/999", 404)],
        ),
        (
            "GET /api/v1/libraries/{id}/uploads/{key}",
            vec![
                call(
                    "GET",
                    "/api/v1/libraries/999/uploads/0123456789abcdef0123456789abcdef?path=Dune.mkv&size=4",
                    404,
                ),
                call(
                    "GET",
                    "/api/v1/libraries/999/uploads/0123456789abcdef0123456789abcdef?path=run.sh&size=4",
                    400,
                ),
            ],
        ),
        (
            "PUT /api/v1/libraries/{id}/uploads/{key}",
            vec![call(
                "PUT",
                "/api/v1/libraries/999/uploads/0123456789abcdef0123456789abcdef?path=Dune.mkv&size=4&offset=0",
                404,
            )],
        ),
        (
            "DELETE /api/v1/libraries/{id}/uploads/{key}",
            vec![call(
                "DELETE",
                "/api/v1/libraries/999/uploads/0123456789abcdef0123456789abcdef?path=Dune.mkv&size=4",
                404,
            )],
        ),
        (
            "GET /api/v1/deletions",
            vec![call("GET", "/api/v1/deletions", 200)],
        ),
        (
            "POST /api/v1/deletions",
            vec![
                json("POST", "/api/v1/deletions", "{}", 400),
                json("POST", "/api/v1/deletions", r#"{"items":["t1"]}"#, 400),
                json("POST", "/api/v1/deletions", r#"{"files":[999]}"#, 404),
            ],
        ),
        (
            "POST /api/v1/deletions/plan",
            vec![
                json("POST", "/api/v1/deletions/plan", "{}", 400),
                json(
                    "POST",
                    "/api/v1/deletions/plan",
                    r#"{"items":["m999"]}"#,
                    404,
                ),
            ],
        ),
        (
            "DELETE /api/v1/deletions/{library}/{id}",
            vec![call("DELETE", "/api/v1/deletions/999/1", 404)],
        ),
        (
            "POST /api/v1/deletions/{library}/{id}/restore",
            vec![call("POST", "/api/v1/deletions/999/1/restore", 404)],
        ),
        (
            "POST /api/v1/metadata/answers",
            vec![json(
                "POST",
                "/api/v1/metadata/answers",
                r#"{"keys":[]}"#,
                401,
            )],
        ),
        (
            "GET /api/v1/metadata/picture",
            vec![call(
                "GET",
                "/api/v1/metadata/picture?url=https%3A%2F%2Fimage.tmdb.org%2Ft%2Fp%2Fw342%2Fa.jpg",
                401,
            )],
        ),
        (
            "GET /api/v1/system/name",
            vec![call("GET", "/api/v1/system/name", 401)],
        ),
        (
            "PUT /api/v1/system/name",
            vec![
                json("PUT", "/api/v1/system/name", r#"{"name":"Den"}"#, 200),
                json("PUT", "/api/v1/system/name", r#"{"name":"a\nb"}"#, 400),
            ],
        ),
        (
            "GET /api/v1/system/language",
            vec![call("GET", "/api/v1/system/language", 401)],
        ),
        (
            "PUT /api/v1/system/language",
            vec![
                json(
                    "PUT",
                    "/api/v1/system/language",
                    r#"{"language":"uk-UA"}"#,
                    200,
                ),
                json(
                    "PUT",
                    "/api/v1/system/language",
                    r#"{"language":"uk"}"#,
                    400,
                ),
            ],
        ),
        (
            "GET /api/v1/system/notices",
            vec![call("GET", "/api/v1/system/notices", 200)],
        ),
        (
            "GET /api/v1/system/machine",
            vec![call("GET", "/api/v1/system/machine", 200)],
        ),
        (
            "GET /api/v1/review",
            vec![call("GET", "/api/v1/review?limit=5", 200)],
        ),
        (
            "GET /api/v1/review/poster",
            vec![call(
                "GET",
                "/api/v1/review/poster?url=http://10.0.0.1/a",
                400,
            )],
        ),
        (
            "PUT /api/v1/review/{work}",
            vec![
                json(
                    "PUT",
                    "/api/v1/review/999",
                    r#"{"decision":"own_video"}"#,
                    404,
                ),
                json("PUT", "/api/v1/review/999", r#"{"decision":"?"}"#, 400),
            ],
        ),
        (
            "POST /api/v1/review/{work}/search",
            vec![json(
                "POST",
                "/api/v1/review/999/search",
                r#"{"text":" "}"#,
                400,
            )],
        ),
        (
            "GET /api/v1/system/log",
            vec![call("GET", "/api/v1/system/log?after=0", 200)],
        ),
        (
            "GET /api/v1/libraries/status",
            vec![call("GET", "/api/v1/libraries/status", 200)],
        ),
        (
            "POST /api/v1/libraries/{id}/scan",
            vec![call("POST", "/api/v1/libraries/999/scan", 404)],
        ),
        (
            "POST /api/v1/libraries/scan",
            vec![call("POST", "/api/v1/libraries/scan", 202)],
        ),
        (
            "GET /api/v1/folders/roots",
            vec![call("GET", "/api/v1/folders/roots", 200)],
        ),
        (
            "GET /api/v1/folders",
            vec![
                call("GET", "/api/v1/folders?path=relative", 400),
                call(
                    "GET",
                    "/api/v1/folders?path=/no-such-folder-of-kinolune",
                    404,
                ),
            ],
        ),
        (
            "GET /api/v1/libraries/{id}/files",
            vec![call(
                "GET",
                "/api/v1/libraries/1/files?after=0&limit=10",
                401,
            )],
        ),
        (
            "GET /api/v1/libraries/{id}/sidecars",
            vec![call("GET", "/api/v1/libraries/1/sidecars", 401)],
        ),
        (
            "GET /api/v1/items",
            vec![call(
                "GET",
                "/api/v1/items?kind=show&sort=added&desc=true",
                401,
            )],
        ),
        (
            "GET /api/v1/items/{id}",
            vec![call("GET", "/api/v1/items/m1", 401)],
        ),
        (
            "GET /api/v1/items/{id}/images/{kind}",
            vec![call("GET", "/api/v1/items/m1/images/poster?width=300", 401)],
        ),
        (
            "GET /api/v1/search",
            vec![call("GET", "/api/v1/search?q=dune", 401)],
        ),
        (
            "GET /api/v1/files/{id}/lyrics",
            vec![call("GET", "/api/v1/files/1/lyrics", 401)],
        ),
        (
            "GET /api/v1/files/{id}",
            vec![call("GET", "/api/v1/files/1", 401)],
        ),
        (
            "GET /api/v1/sidecars/{id}",
            vec![call("GET", "/api/v1/sidecars/1", 401)],
        ),
        // Direct play (SRV-007): stream links need a signed-in user; the
        // link itself needs no credentials but a valid token.
        (
            "POST /api/v1/files/{id}/stream",
            vec![call("POST", "/api/v1/files/1/stream", 401)],
        ),
        (
            "POST /api/v1/sidecars/{id}/stream",
            vec![call("POST", "/api/v1/sidecars/1/stream", 401)],
        ),
        (
            "GET /api/v1/stream/{token}/{name}",
            vec![call("GET", "/api/v1/stream/bm90LWEtdG9rZW4/movie.mkv", 401)],
        ),
        // Transcoding (SRV-008): playback needs a signed-in user; HLS
        // parts need a valid transcode token.
        (
            "POST /api/v1/files/{id}/playback",
            vec![
                call("POST", "/api/v1/files/1/playback", 401),
                json(
                    "POST",
                    "/api/v1/files/1/playback",
                    r#"{"profile":{"containers":["mp4"]}}"#,
                    401,
                ),
            ],
        ),
        (
            "GET /api/v1/hls/{token}/{name}",
            vec![
                call("GET", "/api/v1/hls/bm90LWEtdG9rZW4/index.m3u8", 401),
                call("GET", "/api/v1/hls/bm90LWEtdG9rZW4/nope.txt", 404),
            ],
        ),
        (
            "DELETE /api/v1/hls/{token}",
            vec![call("DELETE", "/api/v1/hls/bm90LWEtdG9rZW4", 401)],
        ),
        // Optimized copies for download (SRV-012): a signed-in user.
        (
            "POST /api/v1/files/{id}/optimize",
            vec![json(
                "POST",
                "/api/v1/files/1/optimize",
                r#"{"bitrate_kbps":4000}"#,
                401,
            )],
        ),
        (
            "GET /api/v1/files/{id}/optimized",
            vec![call("GET", "/api/v1/files/1/optimized", 401)],
        ),
        (
            "GET /api/v1/files/{id}/optimized/{bitrate_kbps}",
            vec![call("GET", "/api/v1/files/1/optimized/4000", 401)],
        ),
        (
            "GET /api/v1/profile",
            vec![call("GET", "/api/v1/profile", 401)],
        ),
        (
            "GET /api/v1/progress",
            vec![call("GET", "/api/v1/progress", 401)],
        ),
        (
            "GET /api/v1/progress/{key}",
            vec![call("GET", "/api/v1/progress/tmdb:movie:603", 401)],
        ),
        (
            "PUT /api/v1/progress/{key}",
            vec![json(
                "PUT",
                "/api/v1/progress/tmdb:movie:603",
                r#"{"position_ms":1000}"#,
                401,
            )],
        ),
        // Jobs and events (SRV-011): loopback administers the fresh server.
        // `server/tests/jobs_events.rs` covers the flows.
        (
            "POST /api/v1/jobs",
            vec![
                json("POST", "/api/v1/jobs", r#"{"type":"library_scan"}"#, 201),
                json("POST", "/api/v1/jobs", r#"{"type":"bogus"}"#, 400),
                json(
                    "POST",
                    "/api/v1/jobs",
                    r#"{"type":"library_scan","params":{"library_id":999}}"#,
                    404,
                ),
                json(
                    "POST",
                    "/api/v1/jobs",
                    r#"{"type":"library_scan","params":{"path":"/"}}"#,
                    400,
                ),
            ],
        ),
        (
            "GET /api/v1/jobs",
            vec![
                call("GET", "/api/v1/jobs", 200),
                call(
                    "GET",
                    "/api/v1/jobs?state=running,queued&type=library_scan",
                    200,
                ),
                call("GET", "/api/v1/jobs?state=bogus", 400),
            ],
        ),
        (
            "GET /api/v1/jobs/{id}",
            vec![call("GET", "/api/v1/jobs/999999", 404)],
        ),
        (
            "DELETE /api/v1/jobs/{id}",
            vec![call("DELETE", "/api/v1/jobs/999999", 404)],
        ),
        (
            "POST /api/v1/jobs/{id}/{action}",
            vec![
                call("POST", "/api/v1/jobs/999999/pause", 404),
                call("POST", "/api/v1/jobs/1/bogus", 400),
            ],
        ),
        (
            "GET /api/v1/events",
            vec![
                upgrade("/api/v1/events"),
                call("GET", "/api/v1/events", 400),
            ],
        ), // Server family from an app (SRV-025): join, read the key, leave.
        // `server/tests/family_admin.rs` covers the flows.
        // Access from outside the home (SRV-029): `server/tests/remote_switch.rs`
        // covers what the server does with it.
        (
            "GET /api/v1/remote",
            vec![call("GET", "/api/v1/remote", 200)],
        ),
        (
            "PUT /api/v1/remote",
            vec![
                json("PUT", "/api/v1/remote", r#"{"relay":"ftp://nope"}"#, 400),
                json("PUT", "/api/v1/remote", r#"{"relay":"builtin"}"#, 400),
                json("PUT", "/api/v1/remote", r#"{"enabled":false}"#, 200),
            ],
        ),
        (
            "POST /api/v1/remote/plus",
            vec![call("POST", "/api/v1/remote/plus", 401)],
        ),
        (
            "DELETE /api/v1/remote/plus",
            vec![call("DELETE", "/api/v1/remote/plus", 401)],
        ),
        (
            "PUT /api/v1/auth/family-devices",
            vec![json(
                "PUT",
                "/api/v1/auth/family-devices",
                r#"{"allowed":true}"#,
                401,
            )],
        ),
        (
            "PUT /api/v1/auth/session/device",
            vec![json(
                "PUT",
                "/api/v1/auth/session/device",
                r#"{"device_id":"d","nonce":"n","challenge":"c","sig":"s","user":"u"}"#,
                401,
            )],
        ),
        (
            "GET /api/v1/family",
            vec![call("GET", "/api/v1/family", 200)],
        ),
        (
            "PUT /api/v1/family",
            vec![
                json("PUT", "/api/v1/family", r#"{"key":"short"}"#, 400),
                json("PUT", "/api/v1/family", "[]", 400),
                json(
                    "PUT",
                    "/api/v1/family",
                    r#"{"key":"a contract test family key","peers":["127.0.0.1:9"]}"#,
                    200,
                ),
            ],
        ),
        (
            "GET /api/v1/family/key",
            vec![call("GET", "/api/v1/family/key", 200)],
        ),
        (
            "DELETE /api/v1/family/members/{server_id}",
            vec![call("DELETE", "/api/v1/family/members/nobody", 404)],
        ),
        (
            "DELETE /api/v1/family",
            vec![call("DELETE", "/api/v1/family", 204)],
        ),
        // Not Kinolune OS here; with its agent: tests/os_update.rs.
        (
            "GET /api/v1/system/update",
            vec![call("GET", "/api/v1/system/update", 404)],
        ),
        (
            "POST /api/v1/system/update",
            vec![
                json(
                    "POST",
                    "/api/v1/system/update",
                    r#"{"action":"explode"}"#,
                    400,
                ),
                json(
                    "POST",
                    "/api/v1/system/update",
                    r#"{"action":"check"}"#,
                    404,
                ),
            ],
        ),
        (
            "PUT /api/v1/system/update",
            vec![json(
                "PUT",
                "/api/v1/system/update",
                r#"{"auto":"off"}"#,
                404,
            )],
        ),
        (
            "GET /api/v1/system/install-count",
            vec![call("GET", "/api/v1/system/install-count", 200)],
        ),
        (
            "GET /api/v1/system/night-update",
            vec![call("GET", "/api/v1/system/night-update", 200)],
        ),
        // No timer on this computer: nothing to switch.
        (
            "PUT /api/v1/system/night-update",
            vec![json(
                "PUT",
                "/api/v1/system/night-update",
                r#"{"enabled":false}"#,
                400,
            )],
        ),
        (
            "PUT /api/v1/system/install-count",
            vec![
                json(
                    "PUT",
                    "/api/v1/system/install-count",
                    r#"{"on":false}"#,
                    200,
                ),
                json("PUT", "/api/v1/system/install-count", "[]", 400),
            ],
        ),
        // SUB-044: a build without the account service; the sign-in itself is
        // tests/account.rs.
        (
            "GET /api/v1/system/account",
            vec![call("GET", "/api/v1/system/account", 200)],
        ),
        (
            "PUT /api/v1/system/account",
            vec![
                json("PUT", "/api/v1/system/account", r#"{"moves":true}"#, 200),
                json("PUT", "/api/v1/system/account", r#"{"stays":true}"#, 400),
            ],
        ),
        (
            "DELETE /api/v1/system/account",
            vec![
                call("DELETE", "/api/v1/system/account", 200),
                call("DELETE", "/api/v1/system/account?close=true", 200),
            ],
        ),
        (
            "POST /api/v1/system/account/sign-in",
            vec![json(
                "POST",
                "/api/v1/system/account/sign-in",
                r#"{"provider":"google"}"#,
                400,
            )],
        ),
        (
            "DELETE /api/v1/system/account/sign-in",
            vec![call("DELETE", "/api/v1/system/account/sign-in", 200)],
        ),
        ("GET /api/v1/anidb", vec![call("GET", "/api/v1/anidb", 200)]),
        // Hardware transcoding (SRV-009): read and test again; the runs
        // themselves are tests/hwaccel.rs.
        (
            "GET /api/v1/transcode/hwaccel",
            vec![call("GET", "/api/v1/transcode/hwaccel", 200)],
        ),
        (
            "POST /api/v1/transcode/hwaccel/test",
            vec![call("POST", "/api/v1/transcode/hwaccel/test", 200)],
        ),
        (
            // A valid account would make the server talk to AniDB: only
            // the refusals here (the account itself: tests/anidb_server.rs).
            "PUT /api/v1/anidb",
            vec![
                json(
                    "PUT",
                    "/api/v1/anidb",
                    r#"{"username":" ","password":"x"}"#,
                    400,
                ),
                json("PUT", "/api/v1/anidb", "[]", 400),
            ],
        ),
        (
            "DELETE /api/v1/anidb",
            vec![call("DELETE", "/api/v1/anidb", 204)],
        ),
        // PLAY-020: a virtual drive is in `server/tests/discs.rs`.
        ("GET /api/v1/discs", vec![call("GET", "/api/v1/discs", 401)]),
        (
            "GET /api/v1/discs/{id}/clips/{name}",
            vec![call("GET", "/api/v1/discs/0a/clips/00010.m2ts", 401)],
        ),
        (
            "GET /api/v1/files/{id}/trickplay",
            vec![call("GET", "/api/v1/files/1/trickplay", 401)],
        ),
        (
            "GET /api/v1/files/{id}/trickplay/{position_ms}",
            vec![call("GET", "/api/v1/files/1/trickplay/1000", 401)],
        ),
        // Twitch (SRV-016): no application id in tests, so not available
        // in any build; the monitor itself: `server/tests/twitch_server.rs`.
        (
            "GET /api/v1/twitch",
            vec![call("GET", "/api/v1/twitch", 200)],
        ),
        (
            "DELETE /api/v1/twitch",
            vec![call("DELETE", "/api/v1/twitch", 204)],
        ),
        (
            "POST /api/v1/twitch/login",
            vec![call("POST", "/api/v1/twitch/login", 409)],
        ),
        (
            "GET /api/v1/twitch/rules",
            vec![call("GET", "/api/v1/twitch/rules", 200)],
        ),
        (
            "PUT /api/v1/twitch/rules/{channel}",
            vec![
                json("PUT", "/api/v1/twitch/rules/a-b", "{}", 400),
                json("PUT", "/api/v1/twitch/rules/twitchdev", "{}", 409),
            ],
        ),
        (
            "DELETE /api/v1/twitch/rules/{channel}",
            vec![call("DELETE", "/api/v1/twitch/rules/141981764", 404)],
        ),
        // Storage (SRV-015): `server/tests/storage.rs` covers the flows.
        (
            "GET /api/v1/storage",
            vec![call("GET", "/api/v1/storage", 200)],
        ),
        (
            "PUT /api/v1/storage/targets/{id}",
            vec![
                json(
                    "PUT",
                    "/api/v1/storage/targets/x",
                    r#"{"kind":"music","path":"/"}"#,
                    400,
                ),
                json(
                    "PUT",
                    "/api/v1/storage/targets/x",
                    r#"{"kind":"downloads","path":"/no/such/kinolune/folder"}"#,
                    404,
                ),
                json("PUT", "/api/v1/storage/targets/x", "[]", 400),
            ],
        ),
        (
            "DELETE /api/v1/storage/targets/{id}",
            vec![call("DELETE", "/api/v1/storage/targets/nope", 404)],
        ),
        (
            "PUT /api/v1/storage/retention",
            vec![
                json(
                    "PUT",
                    "/api/v1/storage/retention",
                    r#"{"target_id":"nope","keep_last":1}"#,
                    404,
                ),
                json("PUT", "/api/v1/storage/retention", "[]", 400),
            ],
        ),
        (
            "DELETE /api/v1/storage/retention",
            vec![
                call("DELETE", "/api/v1/storage/retention?target_id=nope", 404),
                call("DELETE", "/api/v1/storage/retention", 400),
            ],
        ),
        (
            "GET /api/v1/storage/trash",
            vec![call("GET", "/api/v1/storage/trash", 200)],
        ),
        (
            "POST /api/v1/storage/trash/{id}/restore",
            vec![call("POST", "/api/v1/storage/trash/999999/restore", 404)],
        ),
        (
            "DELETE /api/v1/storage/trash/{id}",
            vec![call("DELETE", "/api/v1/storage/trash/999999", 404)],
        ),
        (
            "POST /api/v1/storage/cleanup",
            vec![call("POST", "/api/v1/storage/cleanup", 201)],
        ),
    ]
}

/// A response as read from the socket.
pub struct Reply {
    pub status: u16,
    pub content_type: Option<String>,
    pub body: String,
}

/// Minimal HTTP/1.1 client: no HTTP client crate needed.
pub async fn send(addr: SocketAddr, call: &Call) -> Reply {
    let mut stream = TcpStream::connect(addr).await.unwrap();
    let body = call.body.unwrap_or_default();
    let mut request = format!(
        "{} {} HTTP/1.1\r\nHost: localhost\r\nContent-Length: {}\r\n",
        call.method,
        call.target,
        body.len()
    );
    if call.body.is_some() {
        request.push_str("Content-Type: application/json\r\n");
    }
    if call.upgrade {
        request.push_str(
            "Connection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Version: 13\r\n\
             Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n",
        );
    } else {
        request.push_str("Connection: close\r\n\r\n");
        request.push_str(body);
    }
    stream.write_all(request.as_bytes()).await.unwrap();
    let mut reader = BufReader::new(stream);
    let mut line = String::new();
    reader.read_line(&mut line).await.unwrap();
    let status = line.split(' ').nth(1).unwrap().parse().unwrap();
    let mut content_type = None;
    loop {
        line.clear();
        reader.read_line(&mut line).await.unwrap();
        let header = line.trim_end();
        if header.is_empty() {
            break;
        }
        if let Some((name, value)) = header.split_once(':')
            && name.eq_ignore_ascii_case("content-type")
        {
            content_type = Some(value.trim().to_owned());
        }
    }
    let mut body = String::new();
    if !call.upgrade {
        reader.read_to_string(&mut body).await.unwrap();
    }
    Reply {
        status,
        content_type,
        body,
    }
}

/// Problems of `reply` to operation `op` of `spec`; empty when it conforms.
/// With `strict`, fields the spec does not describe are problems too (the
/// current spec must describe everything the server sends; older specs may
/// lack the fields added since).
pub fn check(spec: &Value, op: &Value, reply: &Reply, strict: bool) -> Vec<String> {
    let status = reply.status.to_string();
    let Some(response) = op["responses"].get(&status) else {
        return vec![format!("status {status} is not documented")];
    };
    let response = resolve(spec, response);
    let Some(content) = response["content"].as_object() else {
        return Vec::new();
    };
    let Some(schema) = content.get("application/json").map(|m| &m["schema"]) else {
        return Vec::new();
    };
    let mut problems = Vec::new();
    if !reply
        .content_type
        .as_deref()
        .is_some_and(|t| t.starts_with("application/json"))
    {
        problems.push(format!(
            "content type {:?} instead of application/json",
            reply.content_type
        ));
    }
    let body: Value = match serde_json::from_str(&reply.body) {
        Ok(body) => body,
        Err(e) => {
            problems.push(format!("body is not JSON ({e}): {}", reply.body));
            return problems;
        }
    };
    // OpenAPI 3.1 schemas are JSON Schema 2020-12; `$ref`s point into the
    // components of the spec, so they go along.
    let root = json!({
        "$schema": "https://json-schema.org/draft/2020-12/schema",
        "components": spec["components"],
        "allOf": [schema],
    });
    let validator = jsonschema::validator_for(&root).expect("the spec schema compiles");
    problems.extend(
        validator
            .iter_errors(&body)
            .map(|e| format!("{} at {}", e, e.instance_path())),
    );
    if strict {
        undocumented(spec, schema, &body, "", &mut problems);
    }
    problems
}

/// Object fields of `value` that `schema` does not describe.
fn undocumented(spec: &Value, schema: &Value, value: &Value, at: &str, out: &mut Vec<String>) {
    let schema = resolve(spec, schema);
    for part in schema["allOf"].as_array().into_iter().flatten() {
        undocumented(spec, part, value, at, out);
    }
    match value {
        Value::Object(fields) if schema["properties"].is_object() => {
            for (name, field) in fields {
                match schema["properties"].get(name) {
                    None => out.push(format!("field {at}/{name} is not in the spec")),
                    Some(prop) => undocumented(spec, prop, field, &format!("{at}/{name}"), out),
                }
            }
        }
        Value::Array(items) if schema["items"].is_object() => {
            for (i, item) in items.iter().enumerate() {
                undocumented(spec, &schema["items"], item, &format!("{at}/{i}"), out);
            }
        }
        _ => {}
    }
}
