// SPDX-License-Identifier: MPL-2.0
//! BUG-811: the words beside a song on the server. They are not in its
//! listings; the app asks for them by the song.

use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpListener;
use std::sync::{Arc, Mutex};

use pa_remote::{Client, Config, ServerFs, Trust};
use pa_vfs::{ByteSource, ErrorKind, Vfs, VfsPath};

const WORDS: &str = "[00:01.00]A line";

/// A server with two songs, the first with words; `knows`: it is of API 1.33.
fn server(knows: bool) -> (String, Arc<Mutex<Vec<String>>>) {
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let address = format!("http://{}", l.local_addr().unwrap());
    let asked = Arc::new(Mutex::new(Vec::new()));
    let log = Arc::clone(&asked);
    std::thread::spawn(move || {
        for s in l.incoming() {
            let mut s = s.unwrap();
            let mut r = BufReader::new(s.try_clone().unwrap());
            let mut first = String::new();
            r.read_line(&mut first).unwrap();
            let mut len = 0;
            loop {
                let mut h = String::new();
                r.read_line(&mut h).unwrap();
                let h = h.trim_end().to_ascii_lowercase();
                if h.is_empty() {
                    break;
                }
                if let Some(v) = h.strip_prefix("content-length:") {
                    len = v.trim().parse().unwrap();
                }
            }
            let mut body = vec![0; len];
            r.read_exact(&mut body).unwrap();
            let path = first.split(' ').nth(1).unwrap_or_default().to_owned();
            let (status, answer) = if path.starts_with("/api/v1/auth/login") {
                (
                    200,
                    r#"{"access_token":"a","token_type":"Bearer","expires_in":900,"refresh_token":"r","refresh_expires_in":9,"scope":"admin"}"#,
                )
            } else if path == "/api/v1/libraries" {
                (
                    200,
                    r#"{"server_id":"srv","libraries":[{"id":1,"name":"Music","kind":"local"}]}"#,
                )
            } else if path.starts_with("/api/v1/libraries/1/files") {
                (
                    200,
                    r#"{"files":[{"id":5,"path":"A/01 One.flac","size":9},{"id":6,"path":"A/02 Two.mp3","size":9}]}"#,
                )
            } else if path.starts_with("/api/v1/libraries/1/sidecars") {
                (200, r#"{"sidecars":[]}"#)
            } else if path == "/api/v1/files/5/lyrics" && knows {
                (200, WORDS)
            } else {
                (404, "")
            };
            log.lock().unwrap().push(path);
            write!(
                s,
                "HTTP/1.1 {status} X\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{answer}",
                answer.len()
            )
            .unwrap();
        }
    });
    (address, asked)
}

fn open(address: &str) -> ServerFs {
    let client = Client::new(&Config::new(address, Trust::System).unwrap()).unwrap();
    client.login("Admin", "a long password").unwrap();
    ServerFs::new(Arc::new(client))
}

fn path(p: &str) -> VfsPath {
    VfsPath::parse(p).unwrap()
}

#[test]
fn the_words_beside_a_song_open_like_a_file() {
    let (address, asked) = server(true);
    let fs = open(&address);
    let lrc = path("/Music/A/01 One.lrc");
    assert_eq!(fs.stat(&lrc).unwrap().size, WORDS.len() as u64);
    let file = fs.open(&lrc).unwrap();
    let mut read = vec![0; WORDS.len()];
    file.read_exact_at(0, &mut read).unwrap();
    assert_eq!(read, WORDS.as_bytes());
    let about = |what: &str| {
        let asked = asked.lock().unwrap();
        asked.iter().filter(|p| p.contains(what)).count()
    };
    assert_eq!(
        about("/files/5/lyrics"),
        1,
        "looked at and read: asked once"
    );

    for none in ["/Music/A/02 Two.lrc", "/Music/A/03 Three.lrc"] {
        let e = fs.stat(&path(none)).unwrap_err();
        assert_eq!(e.kind(), ErrorKind::NotFound, "{none}");
    }
    assert_eq!(about("/files/6/lyrics"), 1);
    let e = fs.stat(&path("/Music/A/02 Two.txt")).unwrap_err();
    assert_eq!(e.kind(), ErrorKind::NotFound);
    assert_eq!(about("/lyrics"), 2, "no other file is asked about");
}

#[test]
fn a_server_that_does_not_tell_has_no_words() {
    let (address, _) = server(false);
    let e = open(&address).stat(&path("/Music/A/01 One.lrc"));
    assert_eq!(e.unwrap_err().kind(), ErrorKind::NotFound);
}
