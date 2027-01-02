// SPDX-License-Identifier: MPL-2.0

//! A notice to an ntfy topic: <https://ntfy.sh>/topic or one's own server.

use std::{
    env, io,
    net::IpAddr,
    time::{Duration, Instant},
};

use rustls::pki_types::CertificateDer;
use ureq::{
    Agent, Error as HttpError, Proxy,
    http::{Response, Uri},
    unversioned::{
        resolver::DefaultResolver,
        transport::{ConnectProxyConnector, Connector, TcpConnector},
    },
};
use url::{ParseError, Url};

use super::{CRITICAL, INFO, Notice, WARNING, mail::Trouble, mime, text, tls};
use crate::error::said;

/// All of it, with every redirect.
const LIMIT: Duration = Duration::from_secs(15);

/// As many as Go's client and a browser follow, more is a circle.
const REDIRECTS: usize = 10;

pub fn post(
    roots: &[CertificateDer<'static>],
    url: &str,
    n: &Notice,
    lang: &str,
) -> Result<(), Trouble> {
    let (title, body) = text(n, lang);
    let priority = match n.level.as_str() {
        CRITICAL => "urgent",
        WARNING => "high",
        INFO => "default",
        _ => "",
    };
    let headers = [
        ("Title", mime::header(&title)),
        ("Priority", priority.into()),
        ("Tags", format!("kinolune,{}", n.level)),
    ];
    let config = Agent::config_builder()
        .http_status_as_error(false)
        // Here, because ureq does not send a body a second time.
        .max_redirects(0)
        .build();
    let ways =
        ().chain(ConnectProxyConnector::default())
            .chain(TcpConnector::default())
            .chain(tls::Https(tls::config(roots)?));
    let agent = Agent::with_parts(config, ways, DefaultResolver::default());
    // A topic may have spaces or Cyrillic letters in it: they go encoded.
    let parsed = Url::parse(url).map_err(|e| {
        let text = format!("Post {url:?}: {e}");
        match e {
            ParseError::InvalidPort => Trouble::Connect(text),
            _ => Trouble::Other(text),
        }
    })?;
    let (mut url, mut body) = (parsed, Some(body));
    let end = Instant::now() + LIMIT;
    for _ in 0..REDIRECTS {
        let left = end.saturating_duration_since(Instant::now());
        if left.is_zero() {
            return Err(Trouble::Connect(format!(
                "Post {:?}: the time is over",
                url.as_str()
            )));
        }
        let answer = match &body {
            Some(text) => headers
                .iter()
                .fold(
                    agent
                        .post(url.as_str())
                        .config()
                        .timeout_global(Some(left))
                        .proxy(proxy(url.as_str()))
                        .build(),
                    |r, (k, v)| r.header(*k, v),
                )
                .send(text.as_str()),
            None => headers
                .iter()
                .fold(
                    agent
                        .get(url.as_str())
                        .config()
                        .timeout_global(Some(left))
                        .proxy(proxy(url.as_str()))
                        .build(),
                    |r, (k, v)| r.header(*k, v),
                )
                .call(),
        };
        let answer = answer.map_err(|e| trouble(url.as_str(), e))?;
        let status = answer.status();
        match (status.as_u16(), location(&url, &answer)) {
            (307 | 308, Some(to)) => url = to,
            (301..=303, Some(to)) => (url, body) = (to, None),
            (..=299, _) => return Ok(()),
            _ => return Err(Trouble::Other(format!("ntfy: {status}"))),
        }
    }
    Err(Trouble::Other("ntfy: stopped after 10 redirects".into()))
}

/// Where a redirect leads.
fn location<B>(from: &Url, answer: &Response<B>) -> Option<Url> {
    let to = answer.headers().get("location")?;
    if to.is_empty() {
        return None;
    }
    from.join(&String::from_utf8_lossy(to.as_bytes())).ok()
}

/// The proxy of the environment for `url`; never for this computer itself.
fn proxy(url: &str) -> Option<Proxy> {
    let uri: Uri = url.parse().ok()?;
    let host = uri.host()?.trim_matches(['[', ']']);
    if host == "localhost" || host.parse().is_ok_and(|ip: IpAddr| ip.is_loopback()) {
        return None;
    }
    let var = |names: [&str; 2]| names.into_iter().find_map(|n| env::var(n).ok());
    let proxy = Proxy::new(&var(if uri.scheme_str() == Some("https") {
        ["HTTPS_PROXY", "https_proxy"]
    } else {
        ["HTTP_PROXY", "http_proxy"]
    })?)
    .ok()?;
    let mut with = Proxy::builder(proxy.protocol())
        .host(proxy.host())
        .port(proxy.port());
    if let (Some(user), Some(password)) = (proxy.username(), proxy.password()) {
        with = with.username(user).password(password);
    }
    for host in var(["NO_PROXY", "no_proxy"]).unwrap_or_default().split(',') {
        with = with.no_proxy(host.trim());
    }
    with.build().ok()
}

fn trouble(url: &str, err: HttpError) -> Trouble {
    let text = |what: String| format!("Post {url:?}: {what}");
    match err {
        HttpError::Io(e) => {
            if let Some(e) = e.get_ref().and_then(|e| e.downcast_ref::<rustls::Error>()) {
                return untrusted(&text(format!("tls: {e}")), e);
            }
            let ended = matches!(
                e.kind(),
                io::ErrorKind::UnexpectedEof | io::ErrorKind::InvalidData
            );
            let what = text(said(&e));
            if ended {
                Trouble::Other(what)
            } else {
                Trouble::Connect(what)
            }
        }
        HttpError::Rustls(e) => untrusted(&text(format!("tls: {e}")), &e),
        e @ (HttpError::Timeout(_) | HttpError::HostNotFound | HttpError::ConnectionFailed) => {
            Trouble::Connect(text(e.to_string()))
        }
        e => Trouble::Other(text(e.to_string())),
    }
}

/// Not `InvalidMessage` as in a letter: that is a server without TLS here.
fn untrusted(text: &str, e: &rustls::Error) -> Trouble {
    match e {
        rustls::Error::InvalidCertificate(_) => Trouble::Tls(text.into()),
        rustls::Error::AlertReceived(_) => Trouble::Connect(text.into()),
        _ => Trouble::Other(text.into()),
    }
}

#[cfg(test)]
pub mod tests {
    use std::{
        io::{BufRead, BufReader, Read, Write},
        net::TcpListener,
        sync::{Arc, Mutex},
        thread,
    };

    use rustls::{ServerConfig, ServerConnection, StreamOwned};

    use super::{
        super::{
            mail::tests::{Post, Stream},
            tls::tests::{params, server},
        },
        *,
    };

    /// What came: the first line, the headers as they are and the body.
    pub type Posts = Arc<Mutex<Vec<(String, String, String)>>>;

    /// A server that answers `answer` to the path `/t` and 200 to others, or
    /// the other way round when `answer` is empty.
    pub fn web(answer: &'static str) -> (String, Posts) {
        serve(answer, None)
    }

    fn serve(answer: &'static str, safe: Option<Arc<ServerConfig>>) -> (String, Posts) {
        let ln = TcpListener::bind("127.0.0.1:0").unwrap();
        let s = if safe.is_some() { "s" } else { "" };
        let url = format!("http{s}://{}", ln.local_addr().unwrap());
        let posts = Posts::default();
        let p = Arc::clone(&posts);
        thread::spawn(move || {
            for c in ln.incoming().flatten() {
                let c: Box<dyn Stream> = match &safe {
                    None => Box::new(c),
                    Some(config) => {
                        let tls = ServerConnection::new(Arc::clone(config)).unwrap();
                        Box::new(StreamOwned::new(tls, c))
                    }
                };
                let mut r = BufReader::new(c);
                let mut lines = Vec::new();
                while let Some(Ok(l)) = (&mut r).lines().next() {
                    if l.is_empty() {
                        break;
                    }
                    lines.push(l);
                }
                let long = lines
                    .iter()
                    .find_map(|l| {
                        l.to_lowercase()
                            .strip_prefix("content-length: ")?
                            .parse()
                            .ok()
                    })
                    .unwrap_or(0);
                let mut body = vec![0; long];
                r.read_exact(&mut body).unwrap();
                if lines.is_empty() {
                    continue; // it did not like the certificate
                }
                let first = lines.remove(0);
                let say = if first.contains(" /t ") && !answer.is_empty() {
                    answer
                } else {
                    "200 OK"
                };
                p.lock()
                    .unwrap()
                    .push((first, lines.join("\n"), String::from_utf8(body).unwrap()));
                let _ = write!(
                    r.get_mut(),
                    "HTTP/1.1 {say}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                );
            }
        });
        (url, posts)
    }

    fn header<'a>(all: &'a str, name: &str) -> &'a str {
        all.lines()
            .filter_map(|l| l.split_once(": "))
            .find_map(|(k, v)| k.eq_ignore_ascii_case(name).then_some(v))
            .unwrap_or_default()
    }

    fn notice() -> Notice {
        Notice::new(
            "raid:media",
            "raid_disk_failed",
            CRITICAL,
            &[("array", "media"), ("disk", "/dev/sdb")],
        )
    }

    #[test]
    fn what_goes_out() {
        let (url, posts) = web("");
        post(&[], &(url + "/t"), &notice(), "en").unwrap();
        let p = posts.lock().unwrap();
        let (first, head, body) = &p[0];
        assert_eq!(first, "POST /t HTTP/1.1");
        assert_eq!(header(head, "title"), "A disk of pool media failed");
        assert_eq!(header(head, "priority"), "urgent");
        assert_eq!(header(head, "tags"), "kinolune,critical");
        assert!(body.contains("/dev/sdb"));
    }

    #[test]
    fn answers() {
        let (url, _) = web("503 Service Unavailable");
        let e = post(&[], &(url + "/t"), &notice(), "en").unwrap_err();
        assert_eq!(
            (e.to_string().as_str(), e.reason()),
            ("ntfy: 503 Service Unavailable", "failed")
        );
        let e = post(&[], "http://127.0.0.1:1/t", &notice(), "en").unwrap_err();
        assert_eq!(e.reason(), "connect");

        let (url, posts) = web("308 Permanent Redirect\r\nLocation: /new");
        post(&[], &(url + "/t"), &notice(), "en").unwrap();
        let p = posts.lock().unwrap();
        assert_eq!(p[1].0, "POST /new HTTP/1.1");
        assert_eq!(p[0].2, p[1].2);
        let (url, posts) = web("302 Found\r\nLocation: new");
        post(&[], &(url + "/t"), &notice(), "en").unwrap();
        assert_eq!(posts.lock().unwrap()[1].0, "GET /new HTTP/1.1");
    }

    /// `alpha-admin` takes such topics, so they have to work.
    #[test]
    fn topics_in_every_language() {
        let (url, posts) = web("307 X\r\nLocation: ../нов а");
        post(&[], &(url.clone() + "/t"), &notice(), "en").unwrap();
        post(&[], &(url + "/мій дім"), &notice(), "en").unwrap();
        let p = posts.lock().unwrap();
        assert_eq!(p[1].0, "POST /%D0%BD%D0%BE%D0%B2%20%D0%B0 HTTP/1.1");
        assert_eq!(
            p[2].0,
            "POST /%D0%BC%D1%96%D0%B9%20%D0%B4%D1%96%D0%BC HTTP/1.1"
        );
        let e = post(&[], "http://приклад.invalid/t", &notice(), "en").unwrap_err();
        assert_eq!(e.reason(), "connect", "{e}");
    }

    #[test]
    fn strange_certificate() {
        let p = Post::new();
        p.at_once();
        let url = format!("https://127.0.0.1:{}/t", p.mail().port);
        let e = post(&[], &url, &notice(), "en").unwrap_err();
        assert_eq!(e.reason(), "tls", "{e}");
    }

    /// The certificate of a server at home that the owner added to the trusted
    /// ones: the test notice of the page goes there, so notices have to.
    #[test]
    fn its_own_authority() {
        for ca in [true, false] {
            let (config, cert) = server(&params(ca));
            let (url, posts) = serve("307 X\r\nLocation: /new", Some(config));
            post(&[cert], &format!("{url}/t"), &notice(), "en").unwrap();
            let (_, other) = server(&params(ca));
            for roots in [vec![], vec![other]] {
                let e = post(&roots, &url, &notice(), "en").unwrap_err();
                assert_eq!(e.reason(), "tls", "{e}");
            }
            let p = posts.lock().unwrap();
            let came: Vec<_> = p.iter().map(|p| p.0.as_str()).collect();
            assert_eq!(came, ["POST /t HTTP/1.1", "POST /new HTTP/1.1"]);
            assert!(p[1].2.contains("/dev/sdb"));
        }
    }
}
