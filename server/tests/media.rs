// SPDX-License-Identifier: MPL-2.0
//! SRV-006: the Media API on a real library folder — libraries, items,
//! details, images, search, files with `Range`, progress per account.

use std::collections::HashMap;
use std::net::SocketAddr;
use std::path::Path;

use pa_scanner::CancelToken;
use pa_server::{Config, Server};
use serde_json::{Value, json};
use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader};
use tokio::net::TcpStream;
use tokio::sync::oneshot;

const ADMIN_PASSWORD: &str = "correct horse battery";
const JPEG: &[u8] = &[0xFF, 0xD8, 0xFF, 0xE0, 0, 16, b'J', b'F', b'I', b'F', 0];

/// A fake media file with content unique to `seed`.
fn media(root: &Path, rel: &str, seed: u8) -> Vec<u8> {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..150_000u32)
        .map(|i| (i as u8).wrapping_mul(31).wrapping_add(seed))
        .collect();
    std::fs::write(path, &data).unwrap();
    data
}

struct Reply {
    status: u16,
    headers: HashMap<String, String>,
    body: Vec<u8>,
}

impl Reply {
    fn json(&self) -> Value {
        serde_json::from_slice(&self.body)
            .unwrap_or_else(|e| panic!("{e}: {}", String::from_utf8_lossy(&self.body)))
    }

    fn text(&self) -> String {
        String::from_utf8_lossy(&self.body).into_owned()
    }
}

async fn http(
    addr: SocketAddr,
    method: &str,
    path: &str,
    token: Option<&str>,
    headers: &[(&str, &str)],
    body: Option<Value>,
) -> Reply {
    let body = body.map(|b| b.to_string()).unwrap_or_default();
    let mut request = format!(
        "{method} {path} HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\
         Content-Type: application/json\r\nContent-Length: {}\r\n",
        body.len()
    );
    if let Some(token) = token {
        request.push_str(&format!("Authorization: Bearer {token}\r\n"));
    }
    for (name, value) in headers {
        request.push_str(&format!("{name}: {value}\r\n"));
    }
    request.push_str("\r\n");
    request.push_str(&body);
    let mut stream = TcpStream::connect(addr).await.unwrap();
    stream.write_all(request.as_bytes()).await.unwrap();
    let mut reader = BufReader::new(stream);
    let mut line = String::new();
    reader.read_line(&mut line).await.unwrap();
    let status = line.split(' ').nth(1).unwrap().parse().unwrap();
    let mut headers = HashMap::new();
    loop {
        line.clear();
        reader.read_line(&mut line).await.unwrap();
        let header = line.trim_end();
        if header.is_empty() {
            break;
        }
        if let Some((name, value)) = header.split_once(':') {
            headers.insert(name.to_ascii_lowercase(), value.trim().to_owned());
        }
    }
    let mut raw = Vec::new();
    reader.read_to_end(&mut raw).await.unwrap();
    let body = if headers
        .get("transfer-encoding")
        .is_some_and(|t| t.eq_ignore_ascii_case("chunked"))
    {
        dechunk(&raw)
    } else {
        raw
    };
    Reply {
        status,
        headers,
        body,
    }
}

fn dechunk(mut raw: &[u8]) -> Vec<u8> {
    let mut out = Vec::new();
    loop {
        let end = raw.windows(2).position(|w| w == b"\r\n").unwrap();
        let size =
            usize::from_str_radix(std::str::from_utf8(&raw[..end]).unwrap().trim(), 16).unwrap();
        raw = &raw[end + 2..];
        if size == 0 {
            return out;
        }
        out.extend_from_slice(&raw[..size]);
        raw = &raw[size + 2..];
    }
}

struct Running {
    addr: SocketAddr,
    stop: oneshot::Sender<()>,
    task: tokio::task::JoinHandle<Result<(), pa_server::Error>>,
}

impl Running {
    async fn call(
        &self,
        method: &str,
        path: &str,
        token: Option<&str>,
        body: Option<Value>,
    ) -> Reply {
        http(self.addr, method, path, token, &[], body).await
    }

    async fn get(&self, path: &str, token: &str) -> Reply {
        self.call("GET", path, Some(token), None).await
    }

    async fn stop(self) {
        self.stop.send(()).unwrap();
        self.task.await.unwrap().unwrap();
    }
}

/// A server with a scanned library folder.
async fn start(data: &Path, media_root: &Path) -> Running {
    let config = Config {
        listen: "127.0.0.1:0".parse().unwrap(),
        tls: pa_server::config::TlsConfig {
            enabled: false,
            ..Default::default()
        },
        metadata: pa_server::config::MetadataConfig {
            enabled: false,
            ..Default::default()
        },
        ..Config::default()
    };
    std::fs::create_dir_all(data).unwrap();
    let server = Server::bind(&config, data).await.unwrap();
    let catalog = server.media().catalog().clone();
    let root = media_root.to_owned();
    tokio::task::spawn_blocking(move || {
        catalog
            .add_source(None, "local", "Films", root.to_str().unwrap(), None)
            .unwrap();
        catalog
            .scan(None, &CancelToken::new(), &mut |_| {})
            .unwrap();
    })
    .await
    .unwrap();
    let addr = server.local_addr().unwrap();
    let (stop, stopped) = oneshot::channel::<()>();
    let task = tokio::spawn(server.run(async {
        let _ = stopped.await;
    }));
    Running { addr, stop, task }
}

/// Creates the administrator and a member; returns their access tokens.
async fn accounts(server: &Running) -> (String, String) {
    let r = server
        .call(
            "POST",
            "/api/v1/auth/setup",
            None,
            Some(json!({"name": "Admin", "password": ADMIN_PASSWORD})),
        )
        .await;
    assert_eq!(r.status, 201, "{}", r.text());
    let admin = r.json()["tokens"]["access_token"]
        .as_str()
        .unwrap()
        .to_owned();
    let r = server
        .call(
            "POST",
            "/api/v1/users",
            Some(&admin),
            Some(json!({"name": "Kira", "password": "kira's own password"})),
        )
        .await;
    assert_eq!(r.status, 201, "{}", r.text());
    let r = server
        .call(
            "POST",
            "/api/v1/auth/login",
            None,
            Some(json!({"name": "Kira", "password": "kira's own password"})),
        )
        .await;
    assert_eq!(r.status, 200, "{}", r.text());
    let member = r.json()["access_token"].as_str().unwrap().to_owned();
    (admin, member)
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn media_api_serves_the_library() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("media");
    let dune = media(&root, "Movies/Dune (2021)/Dune.2021.2160p.mkv", 1);
    std::fs::write(root.join("Movies/Dune (2021)/poster.jpg"), JPEG).unwrap();
    std::fs::write(
        root.join("Movies/Dune (2021)/Dune.2021.2160p.ru.srt"),
        "1\n00:00:01,000 --> 00:00:02,000\nПривет\n",
    )
    .unwrap();
    media(&root, "Movies/The Matrix 1999.mkv", 2);
    media(&root, "Shows/Dark/Season 1/Dark.S01E01.Secrets.mkv", 3);
    media(&root, "Shows/Dark/Season 1/Dark.S01E02.Lies.mkv", 4);
    std::fs::write(tmp.path().join("secret.txt"), b"not for clients").unwrap();
    let server = start(&tmp.path().join("data"), &root).await;
    let (admin, member) = accounts(&server).await;

    // Without a token: 401 everywhere.
    for path in [
        "/api/v1/libraries",
        "/api/v1/items",
        "/api/v1/items/m1",
        "/api/v1/search?q=dune",
        "/api/v1/files/1",
        "/api/v1/progress",
        "/api/v1/profile",
    ] {
        let r = server.call("GET", path, None, None).await;
        assert_eq!(r.status, 401, "{path}: {}", r.text());
    }

    // Libraries.
    let r = server.get("/api/v1/libraries", &member).await;
    assert_eq!(r.status, 200, "{}", r.text());
    assert_eq!(r.headers["cache-control"], "private");
    let libraries = r.json()["libraries"].clone();
    assert_eq!(libraries.as_array().unwrap().len(), 1);
    assert_eq!(libraries[0]["name"], "Films");
    assert_eq!(libraries[0]["kind"], "local");
    assert_eq!(libraries[0]["movies"], 2);
    assert_eq!(libraries[0]["shows"], 1);
    let library = libraries[0]["id"].as_i64().unwrap();
    // The stable server id namespaces item ids (forward compatible with
    // several servers merged into one library, SRV-022).
    let server_id = r.json()["server_id"].as_str().unwrap().to_owned();
    assert!(!server_id.is_empty());

    // Items: movies by title, then shows.
    let r = server.get("/api/v1/items", &member).await;
    assert_eq!(r.status, 200, "{}", r.text());
    let page = r.json();
    assert_eq!(page["total"], 2);
    let titles: Vec<_> = page["items"]
        .as_array()
        .unwrap()
        .iter()
        .map(|i| i["title"].as_str().unwrap().to_owned())
        .collect();
    assert_eq!(titles, ["Dune", "The Matrix"]);
    let dune_item = page["items"][0].clone();
    assert_eq!(dune_item["kind"], "movie");
    assert_eq!(dune_item["year"], 2021);
    assert_eq!(dune_item["library_id"], library);
    assert_eq!(dune_item["path"], "Movies/Dune (2021)/Dune.2021.2160p.mkv");
    assert_eq!(dune_item["has_poster"], true);
    let dune_id = dune_item["id"].as_str().unwrap();
    assert_eq!(dune_item["uid"], format!("{server_id}:{dune_id}"));
    // `<size>:<OSHash>` (LIB-034): the same file on another server has it too.
    let content = dune_item["sources"][0]["content_id"].as_str().unwrap();
    let (_, hash) = content.split_once(':').unwrap();
    assert_eq!(hash.len(), 16, "{content}");
    assert_eq!(
        dune_item["sources"],
        json!([{
            "server_id": server_id,
            "library_id": library,
            "path": "Movies/Dune (2021)/Dune.2021.2160p.mkv",
            "content_id": content,
        }])
    );
    let r = server
        .get("/api/v1/items?sort=year&desc=true&limit=1", &member)
        .await;
    assert_eq!(r.json()["items"][0]["title"], "Dune");
    assert_eq!(r.json()["total"], 2);
    let r = server
        .get(
            &format!("/api/v1/items?kind=show&library={library}"),
            &member,
        )
        .await;
    let shows = r.json();
    assert_eq!(shows["total"], 1);
    assert_eq!(shows["items"][0]["title"], "Dark");
    let show_id = shows["items"][0]["id"].as_str().unwrap().to_owned();
    let r = server.get("/api/v1/items?library=999", &member).await;
    assert_eq!(r.json()["total"], 0);
    let r = server.get("/api/v1/items?limit=x", &member).await;
    assert_eq!(r.status, 400);

    // Details: a show lists its episodes.
    let r = server
        .get(&format!("/api/v1/items/{show_id}"), &member)
        .await;
    assert_eq!(r.status, 200, "{}", r.text());
    let details = r.json();
    assert_eq!(details["item"]["kind"], "show");
    let episodes: Vec<_> = details["episodes"]
        .as_array()
        .unwrap()
        .iter()
        .map(|e| {
            (
                e["season"].as_i64().unwrap(),
                e["episode"].as_i64().unwrap(),
            )
        })
        .collect();
    assert_eq!(episodes, [(1, 1), (1, 2)]);
    let r = server.get("/api/v1/items/m999999", &member).await;
    assert_eq!(r.status, 404, "{}", r.text());
    let r = server.get("/api/v1/items/x1", &member).await;
    assert_eq!(r.status, 400, "{}", r.text());

    // Images: the poster next to the movie; no backdrop.
    let dune_id = dune_item["id"].as_str().unwrap();
    let r = server
        .get(
            &format!("/api/v1/items/{dune_id}/images/poster?width=300"),
            &member,
        )
        .await;
    assert_eq!(r.status, 200, "{}", r.text());
    assert_eq!(r.headers["content-type"], "image/jpeg");
    assert_eq!(r.body, JPEG);
    let r = server
        .get(&format!("/api/v1/items/{dune_id}/images/backdrop"), &member)
        .await;
    assert_eq!(r.status, 404, "{}", r.text());
    let r = server
        .get(&format!("/api/v1/items/{dune_id}/images/banner"), &member)
        .await;
    assert_eq!(r.status, 400, "{}", r.text());

    // Search.
    let r = server.get("/api/v1/search?q=matrix", &member).await;
    assert_eq!(r.status, 200, "{}", r.text());
    assert_eq!(r.json()["items"][0]["title"], "The Matrix");
    let r = server.get("/api/v1/search?q=%20", &member).await;
    assert_eq!(r.json()["items"].as_array().unwrap().len(), 0);

    // Files of the library, page by page.
    let mut files = Vec::new();
    let mut after = 0;
    loop {
        let r = server
            .get(
                &format!("/api/v1/libraries/{library}/files?limit=2&after={after}"),
                &member,
            )
            .await;
        assert_eq!(r.status, 200, "{}", r.text());
        let page = r.json();
        files.extend(page["files"].as_array().unwrap().iter().cloned());
        match page["next"].as_i64() {
            Some(next) => after = next,
            None => break,
        }
    }
    let paths: Vec<_> = files.iter().map(|f| f["path"].as_str().unwrap()).collect();
    for want in [
        "Movies/Dune (2021)/Dune.2021.2160p.mkv",
        "Movies/The Matrix 1999.mkv",
        "Shows/Dark/Season 1/Dark.S01E01.Secrets.mkv",
    ] {
        assert!(paths.contains(&want), "{want} in {paths:?}");
    }
    let dune_file = files
        .iter()
        .find(|f| f["path"] == "Movies/Dune (2021)/Dune.2021.2160p.mkv")
        .unwrap();
    assert_eq!(dune_file["size"], dune.len());
    assert_eq!(dune_file["work"]["kind"], "movie");
    assert_eq!(dune_file["work"]["title"], "Dune");
    let episode_file = files
        .iter()
        .find(|f| f["path"] == "Shows/Dark/Season 1/Dark.S01E02.Lies.mkv")
        .unwrap();
    assert_eq!(episode_file["episodes"][0]["season"], 1);
    assert_eq!(episode_file["episodes"][0]["episode"], 2);
    let r = server.get("/api/v1/libraries/999/files", &member).await;
    assert_eq!(r.status, 404);

    // Sidecars: the poster and the subtitles.
    let r = server
        .get(&format!("/api/v1/libraries/{library}/sidecars"), &member)
        .await;
    assert_eq!(r.status, 200, "{}", r.text());
    let sidecars = r.json()["sidecars"].clone();
    let poster = sidecars
        .as_array()
        .unwrap()
        .iter()
        .find(|s| s["path"] == "Movies/Dune (2021)/poster.jpg")
        .unwrap_or_else(|| panic!("poster in {sidecars}"));
    assert_eq!(poster["role"], "art");
    let subtitle = sidecars
        .as_array()
        .unwrap()
        .iter()
        .find(|s| s["path"] == "Movies/Dune (2021)/Dune.2021.2160p.ru.srt")
        .unwrap_or_else(|| panic!("subtitles in {sidecars}"));
    assert_eq!(subtitle["role"], "subtitle");
    let r = server
        .get(&format!("/api/v1/sidecars/{}", poster["id"]), &member)
        .await;
    assert_eq!(r.status, 200);
    assert_eq!(r.body, JPEG);
    let r = server.get("/api/v1/sidecars/999999", &member).await;
    assert_eq!(r.status, 404);

    // File bytes: whole and ranges.
    let id = dune_file["id"].as_i64().unwrap();
    let r = server.get(&format!("/api/v1/files/{id}"), &member).await;
    assert_eq!(r.status, 200);
    assert_eq!(r.headers["accept-ranges"], "bytes");
    assert_eq!(r.body, dune);
    let r = http(
        server.addr,
        "GET",
        &format!("/api/v1/files/{id}"),
        Some(&member),
        &[("Range", "bytes=100-199")],
        None,
    )
    .await;
    assert_eq!(r.status, 206);
    assert_eq!(
        r.headers["content-range"],
        format!("bytes 100-199/{}", dune.len())
    );
    assert_eq!(r.body, &dune[100..200]);
    let r = http(
        server.addr,
        "GET",
        &format!("/api/v1/files/{id}"),
        Some(&member),
        &[("Range", "bytes=-10")],
        None,
    )
    .await;
    assert_eq!(r.status, 206);
    assert_eq!(r.body, &dune[dune.len() - 10..]);
    let r = http(
        server.addr,
        "GET",
        &format!("/api/v1/files/{id}"),
        Some(&member),
        &[("Range", "bytes=999999999-")],
        None,
    )
    .await;
    assert_eq!(r.status, 416);
    assert_eq!(
        r.headers["content-range"],
        format!("bytes */{}", dune.len())
    );
    let r = server.get("/api/v1/files/999999", &member).await;
    assert_eq!(r.status, 404);

    // Progress: per account.
    let r = server.get("/api/v1/profile", &member).await;
    assert_eq!(r.status, 200, "{}", r.text());
    assert_eq!(r.json()["name"], "Kira");
    let member_profile = r.json()["id"].as_i64().unwrap();
    let r = server.get("/api/v1/profile", &admin).await;
    assert_ne!(r.json()["id"].as_i64().unwrap(), member_profile);

    let key = "tmdb:movie:438631";
    let r = server
        .get(&format!("/api/v1/progress/{key}"), &member)
        .await;
    assert_eq!(r.status, 404, "{}", r.text());
    let r = server
        .call(
            "PUT",
            &format!("/api/v1/progress/{key}"),
            Some(&member),
            Some(json!({"position_ms": 60_000, "duration_ms": 9_000_000})),
        )
        .await;
    assert_eq!(r.status, 200, "{}", r.text());
    let state = r.json();
    assert_eq!(state["media_key"], key);
    assert_eq!(state["kind"], "movie");
    assert_eq!(state["position_ms"], 60_000);
    assert_eq!(state["watched"], false);
    let r = server
        .get(&format!("/api/v1/progress/{key}"), &member)
        .await;
    assert_eq!(r.json()["position_ms"], 60_000);
    // The administrator's progress is separate.
    let r = server.get(&format!("/api/v1/progress/{key}"), &admin).await;
    assert_eq!(r.status, 404, "{}", r.text());
    let r = server
        .call(
            "PUT",
            &format!("/api/v1/progress/{key}"),
            Some(&member),
            Some(json!({"watched": true})),
        )
        .await;
    assert_eq!(r.json()["watched"], true);
    let r = server.get("/api/v1/progress", &member).await;
    let history = r.json()["items"].clone();
    assert_eq!(history.as_array().unwrap().len(), 1);
    assert_eq!(history[0]["media_key"], key);
    let r = server.get("/api/v1/progress", &admin).await;
    assert_eq!(r.json()["items"].as_array().unwrap().len(), 0);
    let r = server
        .call(
            "PUT",
            "/api/v1/progress/not-a-key",
            Some(&member),
            Some(json!({"position_ms": 1})),
        )
        .await;
    assert_eq!(r.status, 400, "{}", r.text());
    let r = server
        .call(
            "PUT",
            &format!("/api/v1/progress/{key}"),
            Some(&member),
            Some(json!({"position": 1})),
        )
        .await;
    assert_eq!(r.status, 400, "unknown fields are refused: {}", r.text());

    server.stop().await;
}

/// A FLAC with no sound and `picture` as its front cover.
fn song_with_cover(path: &Path, picture: &[u8]) {
    let mut info = vec![0x10, 0, 0x10, 0, 0, 0, 0, 0, 0, 0];
    info.extend_from_slice(&((44_100u64 << 44 | 1 << 41 | 15 << 36 | 44_100).to_be_bytes()));
    info.extend_from_slice(&[0; 16]);
    let mut art = Vec::new();
    art.extend_from_slice(&3u32.to_be_bytes());
    art.extend_from_slice(&10u32.to_be_bytes());
    art.extend_from_slice(b"image/jpeg");
    art.extend_from_slice(&[0; 20]);
    art.extend_from_slice(&u32::try_from(picture.len()).unwrap().to_be_bytes());
    art.extend_from_slice(picture);
    let mut file = b"fLaC".to_vec();
    for (kind, body) in [(0u8, &info), (0x86, &art)] {
        file.push(kind);
        file.extend_from_slice(&u32::try_from(body.len()).unwrap().to_be_bytes()[1..]);
        file.extend_from_slice(body);
    }
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(path, file).unwrap();
}

/// BUG-766: the cover most albums have is inside their songs.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn the_cover_inside_a_song_is_its_image() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("media");
    song_with_cover(&root.join("Music/Artist/Album/01 - One.flac"), JPEG);
    media(&root, "Music/Artist/Bare/01 - Two.mp3", 2);
    media(&root, "Music/Artist/Beside/01 - Three.mp3", 3);
    std::fs::write(root.join("Music/Artist/Beside/cover.jpg"), JPEG).unwrap();
    let server = start(&tmp.path().join("data"), &root).await;
    let (_, member) = accounts(&server).await;
    for (title, covered) in [("One", true), ("Two", false)] {
        let r = server
            .get(&format!("/api/v1/search?q={title}"), &member)
            .await;
        let item = r.json()["items"][0].clone();
        assert_eq!(item["title"], title, "{}", r.text());
        assert_eq!(item["has_poster"], covered, "{item}");
        let id = item["id"].as_str().unwrap();
        let r = server
            .get(&format!("/api/v1/items/{id}/images/poster"), &member)
            .await;
        if covered {
            assert_eq!(r.status, 200, "{}", r.text());
            assert_eq!(r.headers["content-type"], "image/jpeg");
            assert_eq!(r.body, JPEG);
        } else {
            assert_eq!(r.status, 404, "{}", r.text());
        }
    }

    // The cover beside the songs is a sidecar: an app lists it like the
    // poster beside a film and finds it in the folder of the album.
    let r = server.get("/api/v1/libraries", &member).await;
    let library = r.json()["libraries"][0]["id"].clone();
    let list = format!("/api/v1/libraries/{library}/sidecars");
    let r = server.get(&list, &member).await;
    let covers = r.json()["sidecars"].as_array().unwrap().clone();
    assert_eq!(covers.len(), 1, "{}", r.text());
    assert_eq!(covers[0]["path"], "Music/Artist/Beside/cover.jpg");
    assert_eq!(covers[0]["role"], "art");
    let id = covers[0]["id"].as_i64().unwrap();
    let r = server.get(&format!("/api/v1/sidecars/{id}"), &member).await;
    assert_eq!((r.status, r.body), (200, JPEG.to_vec()));
    let r = server
        .get(&format!("/api/v1/sidecars/{}", id + 100), &member)
        .await;
    assert_eq!(r.status, 404);
    let r = server.get(&format!("{list}?after={id}"), &member).await;
    assert_eq!(r.json()["sidecars"], json!([]));

    // BUG-811: the words beside a song, whatever the case of the name.
    std::fs::write(
        root.join("Music/Artist/Album/01 - One.LRC"),
        "[00:01.00]Line",
    )
    .unwrap();
    let r = server
        .get(&format!("/api/v1/libraries/{library}/files"), &member)
        .await;
    let files = r.json()["files"].as_array().unwrap().clone();
    for (name, words) in [("One.flac", Some("[00:01.00]Line")), ("Two.mp3", None)] {
        let song = files
            .iter()
            .find(|f| f["path"].as_str().unwrap().ends_with(name));
        let file = song.unwrap()["id"].clone();
        let r = server
            .get(&format!("/api/v1/files/{file}/lyrics"), &member)
            .await;
        match words {
            Some(w) => assert_eq!((r.status, r.text()), (200, w.to_owned())),
            None => assert_eq!(r.status, 404, "{}", r.text()),
        }
    }

    // Words that are a link to something outside the library stay there.
    #[cfg(unix)]
    {
        std::fs::write(tmp.path().join("secret.txt"), b"not for clients").unwrap();
        std::os::unix::fs::symlink(
            tmp.path().join("secret.txt"),
            root.join("Music/Artist/Bare/01 - Two.lrc"),
        )
        .unwrap();
        let two = files
            .iter()
            .find(|f| f["path"].as_str().unwrap().ends_with("Two.mp3"));
        let file = two.unwrap()["id"].clone();
        let r = server
            .get(&format!("/api/v1/files/{file}/lyrics"), &member)
            .await;
        assert_eq!(r.status, 404, "{}", r.text());
    }
}

/// `[[libraries]]` of the config are added and scanned at start; a second
/// start with a renamed library keeps one source.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn config_libraries_are_scanned_at_start() {
    let tmp = tempfile::tempdir().unwrap();
    let root = tmp.path().join("movies");
    media(&root, "Arrival (2016)/Arrival.2016.mkv", 9);
    let data = tmp.path().join("data");
    std::fs::create_dir_all(&data).unwrap();
    for name in ["Кино", "Фильмы"] {
        let config = Config {
            listen: "127.0.0.1:0".parse().unwrap(),
            tls: pa_server::config::TlsConfig {
                enabled: false,
                ..Default::default()
            },
            libraries: vec![pa_server::config::LibraryConfig {
                name: name.to_owned(),
                path: root.clone(),
            }],
            metadata: pa_server::config::MetadataConfig {
                enabled: false,
                ..Default::default()
            },
            ..Config::default()
        };
        let server = Server::bind(&config, &data).await.unwrap();
        let catalog = server.media().catalog().clone();
        let (stop, stopped) = oneshot::channel::<()>();
        let task = tokio::spawn(server.run(async {
            let _ = stopped.await;
        }));
        // The second start finds the movie already there: wait for the
        // rename of the library too.
        let mut state = (Vec::new(), Vec::new());
        for _ in 0..100 {
            let c = catalog.clone();
            state =
                tokio::task::spawn_blocking(move || (c.movies().unwrap(), c.sources().unwrap()))
                    .await
                    .unwrap();
            if !state.0.is_empty() && state.1.first().is_some_and(|s| s.name == name) {
                break;
            }
            tokio::time::sleep(std::time::Duration::from_millis(50)).await;
        }
        let (movies, sources) = state;
        assert_eq!(movies.len(), 1, "scanned at start");
        assert_eq!(movies[0].title, "Arrival");
        assert_eq!(sources.len(), 1);
        assert_eq!(sources[0].name, name);
        stop.send(()).unwrap();
        task.await.unwrap().unwrap();
    }
}
