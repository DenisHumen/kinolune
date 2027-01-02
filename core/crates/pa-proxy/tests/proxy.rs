// SPDX-License-Identifier: MPL-2.0
//! The proxy over real sockets: ranges, HEAD, the token, errors,
//! keep-alive, the connection limit, and `curl` when it is installed.

use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpStream;
use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::{Duration, Instant};

use pa_proxy::{Opener, Proxy, ProxyOptions};
use pa_vfs::{ByteSource, LocalFs, Vfs, VfsPath};

/// Serves a local folder: the resource is the path inside it.
struct Folder(LocalFs);

impl Opener for Folder {
    fn open(&self, resource: &str) -> pa_vfs::Result<Arc<dyn ByteSource>> {
        Ok(Arc::from(self.0.open(&VfsPath::parse(resource)?)?))
    }
}

fn data() -> Vec<u8> {
    (0..300_000u32).map(|i| (i % 251) as u8).collect()
}

fn setup(options: ProxyOptions) -> (tempfile::TempDir, Proxy) {
    let dir = tempfile::tempdir().unwrap();
    std::fs::create_dir(dir.path().join("Фильмы")).unwrap();
    std::fs::write(dir.path().join("Фильмы/Dune (2021).mkv"), data()).unwrap();
    let opener = Folder(LocalFs::new(dir.path()).unwrap());
    let proxy = Proxy::start(Arc::new(opener), options).unwrap();
    (dir, proxy)
}

/// Path part of a proxy URL.
fn path_of(url: &str) -> String {
    let rest = url.strip_prefix("http://").unwrap();
    rest[rest.find('/').unwrap()..].to_owned()
}

struct Reply {
    status: u16,
    headers: Vec<(String, String)>,
    body: Vec<u8>,
}

impl Reply {
    fn header(&self, name: &str) -> Option<&str> {
        self.headers
            .iter()
            .find(|(n, _)| n.eq_ignore_ascii_case(name))
            .map(|(_, v)| v.as_str())
    }
}

fn read_reply(r: &mut BufReader<TcpStream>, head_only: bool) -> Reply {
    let mut line = String::new();
    r.read_line(&mut line).unwrap();
    let status = line.split_whitespace().nth(1).unwrap().parse().unwrap();
    let mut headers = Vec::new();
    loop {
        line.clear();
        r.read_line(&mut line).unwrap();
        let l = line.trim_end();
        if l.is_empty() {
            break;
        }
        let (n, v) = l.split_once(':').unwrap();
        headers.push((n.to_owned(), v.trim().to_owned()));
    }
    let mut reply = Reply {
        status,
        headers,
        body: Vec::new(),
    };
    if !head_only {
        let len: usize = reply.header("content-length").unwrap().parse().unwrap();
        reply.body = vec![0; len];
        r.read_exact(&mut reply.body).unwrap();
    }
    reply
}

fn connect(proxy: &Proxy) -> BufReader<TcpStream> {
    let s = TcpStream::connect(proxy.local_addr()).unwrap();
    s.set_read_timeout(Some(Duration::from_secs(10))).unwrap();
    BufReader::new(s)
}

fn request(r: &mut BufReader<TcpStream>, method: &str, path: &str, extra: &str) -> Reply {
    write!(
        r.get_mut(),
        "{method} {path} HTTP/1.1\r\nHost: 127.0.0.1\r\n{extra}\r\n"
    )
    .unwrap();
    read_reply(r, method == "HEAD")
}

#[test]
fn serves_whole_files_and_ranges_on_one_connection() {
    let (_dir, proxy) = setup(ProxyOptions::default());
    let path = path_of(&proxy.url("Фильмы/Dune (2021).mkv"));
    let all = data();
    let mut c = connect(&proxy);

    let full = request(&mut c, "GET", &path, "");
    assert_eq!(full.status, 200);
    assert_eq!(full.header("accept-ranges"), Some("bytes"));
    assert_eq!(full.header("content-type"), Some("video/x-matroska"));
    assert_eq!(full.body, all);

    let part = request(&mut c, "GET", &path, "Range: bytes=1000-1999\r\n");
    assert_eq!(part.status, 206);
    assert_eq!(part.header("content-range"), Some("bytes 1000-1999/300000"));
    assert_eq!(part.body, all[1000..2000]);

    let tail = request(&mut c, "GET", &path, "Range: bytes=-10\r\n");
    assert_eq!(tail.body, all[299_990..]);

    let open = request(&mut c, "GET", &path, "Range: bytes=299000-\r\n");
    assert_eq!(open.body, all[299_000..]);

    let head = request(&mut c, "HEAD", &path, "");
    assert_eq!(head.status, 200);
    assert_eq!(head.header("content-length"), Some("300000"));

    let past = request(&mut c, "GET", &path, "Range: bytes=300000-\r\n");
    assert_eq!(past.status, 416);
    assert_eq!(past.header("content-range"), Some("bytes */300000"));
}

#[test]
fn requests_without_the_token_are_forbidden() {
    let (_dir, proxy) = setup(ProxyOptions::default());
    let good = path_of(&proxy.url("Фильмы/Dune (2021).mkv"));
    let token = good.split('/').nth(1).unwrap().to_owned();
    let mut c = connect(&proxy);
    for path in [
        "/".to_owned(),
        "/Фильмы/Dune%20(2021).mkv".to_owned(),
        good.replacen(&token, "0123456789abcdef0123456789abcdef", 1),
        format!("/{token}"),
        format!("/{token}/"),
        format!("/x{token}/Фильмы/Dune%20(2021).mkv"),
    ] {
        assert_eq!(request(&mut c, "GET", &path, "").status, 403, "{path}");
    }
    assert!(!format!("{proxy:?}").contains(&token));
}

#[test]
fn errors_map_to_statuses() {
    let (_dir, proxy) = setup(ProxyOptions::default());
    let mut c = connect(&proxy);
    let missing = path_of(&proxy.url("Фильмы/nope.mkv"));
    assert_eq!(request(&mut c, "GET", &missing, "").status, 404);
    let dir = path_of(&proxy.url("Фильмы"));
    assert_eq!(request(&mut c, "GET", &dir, "").status, 404);
    let escape = format!("{}/..%2Fetc", proxy.base_url());
    assert_eq!(request(&mut c, "GET", &path_of(&escape), "").status, 400);
    let broken = format!("{}/%zz", proxy.base_url());
    assert_eq!(request(&mut c, "GET", &path_of(&broken), "").status, 400);

    let mut c = connect(&proxy);
    write!(c.get_mut(), "DELETE / HTTP/1.1\r\n\r\n").unwrap();
    assert_eq!(read_reply(&mut c, false).status, 405);
}

#[test]
fn connections_over_the_limit_get_503() {
    let (_dir, proxy) = setup(ProxyOptions {
        max_connections: 2,
        ..ProxyOptions::default()
    });
    let path = path_of(&proxy.url("Фильмы/Dune (2021).mkv"));
    let mut a = connect(&proxy);
    let mut b = connect(&proxy);
    assert_eq!(request(&mut a, "HEAD", &path, "").status, 200);
    assert_eq!(request(&mut b, "HEAD", &path, "").status, 200);
    let mut c = connect(&proxy);
    assert_eq!(read_reply(&mut c, false).status, 503);
    drop(a);
    // The slot comes back once the server notices the close.
    let mut ok = false;
    for _ in 0..50 {
        std::thread::sleep(Duration::from_millis(20));
        if proxy.connections() < 2 {
            let mut d = connect(&proxy);
            ok = request(&mut d, "HEAD", &path, "").status == 200;
            break;
        }
    }
    assert!(ok);
}

#[test]
fn a_client_that_goes_away_mid_body_frees_its_slot() {
    let (_dir, proxy) = setup(ProxyOptions {
        chunk_size: 4096,
        ..ProxyOptions::default()
    });
    let path = path_of(&proxy.url("Фильмы/Dune (2021).mkv"));
    {
        let mut c = connect(&proxy);
        write!(c.get_mut(), "GET {path} HTTP/1.1\r\nHost: x\r\n\r\n").unwrap();
        let mut first = [0u8; 64];
        c.read_exact(&mut first).unwrap();
    }
    for _ in 0..100 {
        if proxy.connections() == 0 {
            return;
        }
        std::thread::sleep(Duration::from_millis(20));
    }
    panic!("connection still counted");
}

#[test]
fn dropping_the_proxy_stops_listening() {
    let (_dir, proxy) = setup(ProxyOptions::default());
    let addr = proxy.local_addr();
    drop(proxy);
    // On macOS a socket gets close-on-exec only after it is created, so a
    // child spawned at that moment by another test (curl) can inherit the
    // listening socket and keep the port open until it exits. Linux
    // creates sockets close-on-exec atomically: the first try fails there.
    let deadline = Instant::now() + Duration::from_secs(10);
    while TcpStream::connect_timeout(&addr, Duration::from_millis(500)).is_ok() {
        assert!(Instant::now() < deadline, "{addr} still listening");
        std::thread::sleep(Duration::from_millis(50));
    }
}

/// NET-007 "done when": curl reads a file through the proxy (skipped
/// when curl is not installed).
#[test]
fn curl_reads_through_the_proxy() {
    if std::process::Command::new("curl")
        .arg("--version")
        .output()
        .is_err()
    {
        eprintln!("curl not installed: skipped");
        return;
    }
    let (_dir, proxy) = setup(ProxyOptions::default());
    let url = proxy.url("Фильмы/Dune (2021).mkv");
    let out = std::process::Command::new("curl")
        .args(["-sf", "-r", "100-199", &url])
        .output()
        .unwrap();
    assert!(out.status.success());
    assert_eq!(out.stdout, data()[100..200]);
    let code = std::process::Command::new("curl")
        .args(["-s", "-o", "/dev/null", "-w", "%{http_code}"])
        .arg(format!("http://{}/Фильмы/x.mkv", proxy.local_addr()))
        .output()
        .unwrap();
    assert_eq!(String::from_utf8_lossy(&code.stdout), "403");
}

/// PLAY-AND-003: a URL of a live proxy of this process opens without HTTP.
#[test]
fn open_local_skips_the_socket() {
    let (_dir, proxy) = setup(ProxyOptions::default());
    let url = proxy.url("Фильмы/Dune (2021).mkv");

    let source = pa_proxy::open_local(&url).expect("ours").unwrap();
    assert_eq!(source.size(), data().len() as u64);
    let mut buf = vec![0; 100];
    source.read_exact_at(1000, &mut buf).unwrap();
    assert_eq!(buf, data()[1000..1100]);
    // Query and fragment are ignored, like the server does.
    assert!(
        pa_proxy::open_local(&format!("{url}?x=1#t"))
            .unwrap()
            .is_ok()
    );
    // localhost is the same address.
    let host = url.replace("127.0.0.1", "localhost");
    assert!(pa_proxy::open_local(&host).unwrap().is_ok());

    // Ours, but nothing there: the error kinds the server maps to statuses.
    let missing = pa_proxy::open_local(&proxy.url("Фильмы/none.mkv")).unwrap();
    assert_eq!(missing.unwrap_err().kind(), pa_vfs::ErrorKind::NotFound);
    let base = proxy.base_url();
    let empty = pa_proxy::open_local(&format!("{base}/")).unwrap();
    assert_eq!(empty.unwrap_err().kind(), pa_vfs::ErrorKind::InvalidPath);
    let broken = pa_proxy::open_local(&format!("{base}/%zz")).unwrap();
    assert_eq!(broken.unwrap_err().kind(), pa_vfs::ErrorKind::InvalidPath);

    // Not ours: wrong token, other port, other host, other scheme.
    let port = proxy.local_addr().port();
    let wrong_token = format!("http://127.0.0.1:{port}/00000000/x.mkv");
    assert!(pa_proxy::open_local(&wrong_token).is_none());
    let other_port = url.replace(&format!(":{port}/"), &format!(":{}/", port.wrapping_add(1)));
    assert!(pa_proxy::open_local(&other_port).is_none());
    assert!(pa_proxy::open_local(&url.replace("127.0.0.1", "192.0.2.1")).is_none());
    assert!(pa_proxy::open_local(&url.replace("http://", "https://")).is_none());
    assert!(pa_proxy::open_local("file:///movie.mkv").is_none());

    // Two proxies at once: each URL finds its own.
    let (_dir2, second) = setup(ProxyOptions::default());
    let second_url = second.url("Фильмы/Dune (2021).mkv");
    assert!(pa_proxy::open_local(&second_url).unwrap().is_ok());
    assert!(pa_proxy::open_local(&url).unwrap().is_ok());

    // A stopped proxy serves nothing, also not in-process.
    drop(proxy);
    assert!(pa_proxy::open_local(&url).is_none());
    assert!(pa_proxy::open_local(&second_url).unwrap().is_ok());
}

#[test]
fn is_local_matches_open_local_without_opening() {
    let (_dir, proxy) = setup(ProxyOptions::default());
    let url = proxy.url("Фильмы/Dune (2021).mkv");
    assert!(pa_proxy::is_local(&url));
    assert!(pa_proxy::is_local(&url.replace("127.0.0.1", "localhost")));
    // Ours even when nothing is there: opening it reports the error.
    assert!(pa_proxy::is_local(&proxy.url("Фильмы/none.mkv")));
    assert!(pa_proxy::is_local(&format!("{}/", proxy.base_url())));

    let port = proxy.local_addr().port();
    assert!(!pa_proxy::is_local(&format!(
        "http://127.0.0.1:{port}/00000000/x.mkv"
    )));
    assert!(!pa_proxy::is_local(&url.replace("127.0.0.1", "192.0.2.1")));
    assert!(!pa_proxy::is_local(&url.replace("http://", "https://")));
    assert!(!pa_proxy::is_local("file:///movie.mkv"));

    drop(proxy);
    assert!(!pa_proxy::is_local(&url));
}

/// A file whose server gives its size and then refuses every read, or every
/// read after the first `good` bytes.
#[derive(Debug)]
struct Away {
    good: u64,
    asked: Arc<AtomicUsize>,
}

impl ByteSource for Away {
    fn size(&self) -> u64 {
        1000
    }

    fn read_at(&self, offset: u64, buf: &mut [u8]) -> pa_vfs::Result<usize> {
        self.asked.fetch_add(1, Ordering::SeqCst);
        if offset >= self.good {
            return Err(pa_vfs::VfsError::new(
                pa_vfs::ErrorKind::TimedOut,
                "the server is off",
            ));
        }
        let n = buf.len().min(usize::try_from(self.good - offset).unwrap());
        buf[..n].fill(7);
        Ok(n)
    }
}

struct Sleeping {
    good: u64,
    asked: Arc<AtomicUsize>,
}

impl Opener for Sleeping {
    fn open(&self, _: &str) -> pa_vfs::Result<Arc<dyn ByteSource>> {
        Ok(Arc::new(Away {
            good: self.good,
            asked: Arc::clone(&self.asked),
        }))
    }
}

/// BUG-509: the player used to get «200» and an empty body, and asked again
/// and again for three quarters of a minute.
#[test]
fn a_source_that_is_away_is_refused_at_once() {
    let asked = Arc::new(AtomicUsize::new(0));
    let opener = Sleeping {
        good: 0,
        asked: Arc::clone(&asked),
    };
    let proxy = Proxy::start(Arc::new(opener), ProxyOptions::default()).unwrap();
    let path = path_of(&proxy.url("film.mkv"));
    let mut r = connect(&proxy);
    assert_eq!(request(&mut r, "GET", &path, "").status, 504);
    assert_eq!(asked.load(Ordering::SeqCst), 2, "one more try, no more");
    let start = request(&mut r, "GET", &path, "Range: bytes=0-\r\n");
    assert_eq!(start.status, 504);
    // The size is known all the same.
    assert_eq!(request(&mut r, "HEAD", &path, "").status, 200);
}

/// The part read ahead of the answer is neither lost nor sent twice.
#[test]
fn the_first_part_is_sent_once() {
    let opener = Sleeping {
        good: 1000,
        asked: Arc::default(),
    };
    let options = ProxyOptions {
        chunk_size: 64,
        ..ProxyOptions::default()
    };
    let proxy = Proxy::start(Arc::new(opener), options).unwrap();
    let path = path_of(&proxy.url("film.mkv"));
    let mut r = connect(&proxy);
    assert_eq!(request(&mut r, "GET", &path, "").body, vec![7; 1000]);
    let part = request(&mut r, "GET", &path, "Range: bytes=0-99\r\n");
    assert_eq!((part.status, part.body.len()), (206, 100));
}

/// BUG-802: a player asks for a segment again at once and leaves it out after
/// a number of refusals, so they do not come faster than the network returns.
#[test]
fn a_segment_is_refused_slowly_while_the_server_is_away() {
    let opener = Sleeping {
        good: 0,
        asked: Arc::default(),
    };
    let proxy = Proxy::start(Arc::new(opener), ProxyOptions::default()).unwrap();
    let path = path_of(&proxy.url("film.mkv/12.m4s"));
    let mut r = connect(&proxy);
    let asked = std::time::Instant::now();
    assert_eq!(request(&mut r, "GET", &path, "").status, 504);
    assert!(asked.elapsed() >= std::time::Duration::from_millis(1900));
}
