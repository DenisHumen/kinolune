// SPDX-License-Identifier: MPL-2.0
//! BUG-726: a film that plays does not wait for a new listing of the
//! library, and does not stop when one fails.

use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpListener;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use pa_remote::live::live_path;
use pa_remote::{Client, Config, ServerFs, Trust};
use pa_vfs::{ByteSource, ErrorKind, Vfs, VfsPath};

const SIZE: usize = 1000;

/// What the server does now, and what it was asked.
#[derive(Debug)]
struct Server {
    /// The id of the film; files with another one are not there.
    id: i64,
    /// Listings fail.
    no_listing: bool,
    size: usize,
    asked: Vec<String>,
    /// Pages that did not have to be sent.
    unchanged: usize,
}

impl Server {
    fn listings(&self) -> usize {
        let is = |r: &&String| r.starts_with("GET /api/v1/libraries ");
        self.asked.iter().filter(is).count()
    }
}

type Answer = (u16, String, Vec<u8>);

fn answer(s: &mut Server, first: &str, etag: Option<&str>) -> Answer {
    let json = |body: String| (200, String::new(), body.into_bytes());
    let (id, size) = (s.id, s.size);
    let mark = format!("\"{id}-{size}\"");
    let listing = |body: String, unchanged: &mut usize| {
        if etag == Some(mark.as_str()) {
            *unchanged += 1;
            return (304, String::new(), Vec::new());
        }
        (200, format!("etag: {mark}\r\n"), body.into_bytes())
    };
    let path = first.split(' ').nth(1).unwrap_or_default();
    let file = format!("/api/v1/files/{id}/");
    if path.starts_with("/api/v1/auth/login") {
        json(
            r#"{"access_token":"a","token_type":"Bearer","expires_in":900,"refresh_token":"r","refresh_expires_in":9,"scope":"admin"}"#
                .into(),
        )
    } else if path.starts_with("/api/v1/libraries") && s.no_listing {
        (500, String::new(), Vec::new())
    } else if path == "/api/v1/libraries" {
        json(r#"{"server_id":"srv","libraries":[{"id":1,"name":"Films","kind":"local"}]}"#.into())
    } else if path.starts_with("/api/v1/libraries/1/files") {
        let body = format!(r#"{{"files":[{{"id":{id},"path":"Film.mkv","size":{size}}}]}}"#);
        listing(body, &mut s.unchanged)
    } else if path.starts_with("/api/v1/libraries/1/sidecars") {
        listing(r#"{"sidecars":[]}"#.into(), &mut s.unchanged)
    } else if path == format!("{file}playback") {
        json(
            r#"{"method":"transcode","url":"/hls/index.m3u8","expires_ms":9999999999999,"content_type":"application/vnd.apple.mpegurl"}"#
                .into(),
        )
    } else if path == format!("{file}optimized") {
        json(format!(
            r#"{{"copies":[{{"file_id":{id},"bitrate_kbps":4000,"state":"ready","size":77}}]}}"#
        ))
    } else if path == format!("{file}stream") {
        json(format!(
            r#"{{"url":"/film","expires_ms":9999999999999,"size":{size},"content_type":"video/x-matroska"}}"#
        ))
    } else if path.starts_with("/hls/") {
        (200, String::new(), b"piece".to_vec())
    } else if path == "/film" {
        (200, String::new(), vec![7; size])
    } else {
        (404, String::new(), Vec::new())
    }
}

fn start() -> (String, Arc<Mutex<Server>>) {
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let address = format!("http://{}", l.local_addr().unwrap());
    let server = Arc::new(Mutex::new(Server {
        id: 1,
        no_listing: false,
        size: SIZE,
        asked: Vec::new(),
        unchanged: 0,
    }));
    let shared = Arc::clone(&server);
    std::thread::spawn(move || {
        for s in l.incoming() {
            let mut s = s.unwrap();
            let mut r = BufReader::new(s.try_clone().unwrap());
            let mut first = String::new();
            r.read_line(&mut first).unwrap();
            let (mut len, mut etag) = (0, None);
            loop {
                let mut h = String::new();
                r.read_line(&mut h).unwrap();
                let h = h.trim_end();
                if h.is_empty() {
                    break;
                }
                let Some((name, value)) = h.split_once(':') else {
                    continue;
                };
                match name.to_ascii_lowercase().as_str() {
                    "content-length" => len = value.trim().parse().unwrap(),
                    "if-none-match" => etag = Some(value.trim().to_owned()),
                    _ => {}
                }
            }
            let mut body = vec![0; len];
            r.read_exact(&mut body).unwrap();
            let (status, headers, body) = {
                let mut server = shared.lock().unwrap();
                server.asked.push(first.trim_end().to_owned());
                answer(&mut server, &first, etag.as_deref())
            };
            let head = format!(
                "HTTP/1.1 {status} X\r\n{headers}content-length: {}\r\nconnection: close\r\n\r\n",
                body.len()
            );
            // A client that has enough may be gone.
            let _ = s.write_all(head.as_bytes());
            let _ = s.write_all(&body);
        }
    });
    (address, server)
}

fn client(address: &str) -> Client {
    Client::new(&Config::new(address, Trust::System).unwrap()).unwrap()
}

/// A tree whose listing is old at once, listed a first time.
fn setup() -> (String, ServerFs, Arc<Mutex<Server>>) {
    let (address, server) = start();
    let c = client(&address);
    c.login("Kira", "a long password").unwrap();
    let fs = ServerFs::new(Arc::new(c)).with_ttl(Duration::ZERO);
    assert_eq!(
        fs.list(&VfsPath::parse("/Films").unwrap()).unwrap().len(),
        1
    );
    assert_eq!(server.lock().unwrap().listings(), 1);
    (address, fs, server)
}

fn film() -> VfsPath {
    VfsPath::parse("/Films/Film.mkv").unwrap()
}

fn piece() -> VfsPath {
    live_path(&film(), 2000, None, None).unwrap()
}

fn read(file: &dyn ByteSource) -> Vec<u8> {
    let mut all = vec![0; usize::try_from(file.size()).unwrap()];
    file.read_exact_at(0, &mut all).unwrap();
    all
}

#[test]
fn a_film_goes_on_from_an_old_listing() {
    let (_, fs, server) = setup();
    server.lock().unwrap().no_listing = true;
    assert_eq!(read(&*fs.open(&piece()).unwrap()), b"piece");
    assert_eq!(read(&*fs.open(&film()).unwrap()), vec![7; SIZE]);
    let copy = format!("/.kinolune-optimized/4000{}", film().as_str());
    assert_eq!(fs.stat(&VfsPath::parse(&copy).unwrap()).unwrap().size, 77);
    // Also when somebody asked for a new listing.
    fs.refresh();
    assert_eq!(read(&*fs.open(&piece()).unwrap()), b"piece");
    assert_eq!(server.lock().unwrap().listings(), 1);
    // Whoever looks at the library still learns that it cannot be listed.
    assert!(fs.list(&VfsPath::root()).is_err());
    assert!(fs.stat(&film()).is_err());
}

#[test]
fn a_film_the_server_has_under_another_id_is_found_again() {
    let (_, fs, server) = setup();
    server.lock().unwrap().id = 2;
    assert_eq!(read(&*fs.open(&piece()).unwrap()), b"piece");
}

#[test]
fn a_replaced_file_has_its_new_size() {
    let (_, fs, server) = setup();
    server.lock().unwrap().size = 500;
    assert_eq!(read(&*fs.open(&film()).unwrap()), vec![7; 500]);
    assert_eq!(server.lock().unwrap().listings(), 2);
}

#[test]
fn a_new_route_does_not_fetch_the_listing_again() {
    let (address, fs, server) = setup();
    let other = ServerFs::new(Arc::new(client(&address).with_session_of(fs.client())));
    assert_eq!(other.stat(&film()).unwrap().size, SIZE as u64);
    assert_eq!(server.lock().unwrap().unchanged, 2, "files and sidecars");
    assert_eq!(
        other
            .stat(&VfsPath::parse("/Films/nothing.mkv").unwrap())
            .unwrap_err()
            .kind(),
        ErrorKind::NotFound
    );
}
