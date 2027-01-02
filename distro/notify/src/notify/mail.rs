// SPDX-License-Identifier: MPL-2.0

//! A letter by SMTP (DIST-073). The connection is always encrypted: port 465
//! from the start, any other by STARTTLS, and without it nothing is said.

use std::{
    fmt::{self, Write as _},
    io::{self, BufRead, BufReader, ErrorKind, Read, Write},
    net::{TcpStream, ToSocketAddrs},
    sync::Arc,
    time::{Duration, Instant},
};

use base64::{
    Engine, alphabet,
    engine::{GeneralPurpose, GeneralPurposeConfig},
    prelude::BASE64_STANDARD,
};
use rustls::{
    ClientConfig, ClientConnection, RootCertStore, StreamOwned,
    crypto::CryptoProvider,
    pki_types::{CertificateDer, ServerName},
};

use super::{mime, outside::Mail};
use crate::{error::said, files, time::Time};

/// The whole letter, from the first connection on.
const LIMIT: Duration = Duration::from_secs(40);

/// Reads what services ask; some leave bits at the end that mean nothing.
const ASKED: GeneralPurpose = GeneralPurpose::new(
    &alphabet::STANDARD,
    GeneralPurposeConfig::new().with_decode_allow_trailing_bits(true),
);

/// Why nothing went out.
#[derive(Debug)]
pub enum Trouble {
    /// The service said no.
    Said(u16, String),
    /// It does not encrypt, or somebody else answers in its place.
    Tls(String),
    /// Nobody answers.
    Connect(String),
    Other(String),
}

impl Trouble {
    /// A code for the pages: auth (the name or password of the box), address
    /// (the service refused the letter), connect, tls, failed.
    pub fn reason(&self) -> &'static str {
        match self {
            Self::Said(530 | 534 | 535, _) => "auth",
            Self::Said(550..=554, _) => "address",
            Self::Tls(_) => "tls",
            Self::Connect(_) => "connect",
            Self::Said(..) | Self::Other(_) => "failed",
        }
    }
}

impl fmt::Display for Trouble {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Said(code, text) => write!(f, "{code:03} {text}"),
            Self::Tls(text) | Self::Connect(text) | Self::Other(text) => f.write_str(text),
        }
    }
}

impl From<io::Error> for Trouble {
    fn from(err: io::Error) -> Self {
        // rustls hides its errors in those of the stream.
        if let Some(e) = err
            .get_ref()
            .and_then(|e| e.downcast_ref::<rustls::Error>())
        {
            return e.clone().into();
        }
        match err.kind() {
            ErrorKind::UnexpectedEof | ErrorKind::InvalidData => Self::Other(said(&err)),
            _ => Self::Connect(said(&err)),
        }
    }
}

impl From<rustls::Error> for Trouble {
    fn from(err: rustls::Error) -> Self {
        let text = format!("tls: {err}");
        match err {
            rustls::Error::InvalidCertificate(_) | rustls::Error::InvalidMessage(_) => {
                Self::Tls(text)
            }
            rustls::Error::AlertReceived(_) => Self::Connect(text),
            _ => Self::Other(text),
        }
    }
}

type Result<T> = std::result::Result<T, Trouble>;

/// BUG-116: rustls deprecated its ring provider; the whole workspace keeps it
/// until aws-lc-rs builds on every platform.
#[allow(deprecated)]
fn ring() -> CryptoProvider {
    rustls::crypto::ring::default_provider()
}

/// The certificates the system trusts.
pub fn system_roots() -> Vec<CertificateDer<'static>> {
    rustls_native_certs::load_native_certs().certs
}

fn tls_config(roots: Vec<CertificateDer<'static>>) -> Result<Arc<ClientConfig>> {
    let mut store = RootCertStore::empty();
    store.add_parsable_certificates(roots);
    let provider = Arc::new(ring());
    let config = ClientConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()?
        .with_root_certificates(store)
        .with_no_client_auth();
    Ok(Arc::new(config))
}

/// A connection that ends at a moment, however slowly the other side speaks.
struct Timed {
    tcp: TcpStream,
    end: Instant,
}

impl Timed {
    fn left(&self) -> io::Result<Duration> {
        let left = self.end.saturating_duration_since(Instant::now());
        if left.is_zero() {
            return Err(io::Error::new(ErrorKind::TimedOut, "the time is over"));
        }
        Ok(left)
    }
}

impl Read for Timed {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        self.tcp.set_read_timeout(Some(self.left()?))?;
        self.tcp.read(buf)
    }
}

impl Write for Timed {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        self.tcp.set_write_timeout(Some(self.left()?))?;
        self.tcp.write(buf)
    }

    fn flush(&mut self) -> io::Result<()> {
        self.tcp.flush()
    }
}

fn connect(host: &str, port: i64) -> Result<Timed> {
    let port = u16::try_from(port)
        .map_err(|_| Trouble::Connect(format!("dial {host}: {port}: invalid port")))?;
    let end = Instant::now() + LIMIT;
    let trouble = |e: io::Error| Trouble::Connect(format!("dial {host}:{port}: {}", said(&e)));
    let all: Vec<_> = (host, port).to_socket_addrs().map_err(trouble)?.collect();
    let mut last = io::Error::new(ErrorKind::NotFound, "no such host");
    for (i, addr) in all.iter().enumerate() {
        // An address that does not answer must leave time for the next one.
        let left = end.saturating_duration_since(Instant::now()) / (all.len() - i) as u32;
        match TcpStream::connect_timeout(addr, left.max(Duration::from_secs(2))) {
            Ok(tcp) => return Ok(Timed { tcp, end }),
            Err(e) => last = e,
        }
    }
    Err(trouble(last))
}

/// What a service said that it can do: the word and the rest of its line.
type Skills = Vec<(String, String)>;

/// The talk with the service over any stream.
struct Talk<S: Read + Write> {
    stream: BufReader<S>,
    skills: Skills,
}

impl<S: Read + Write> Talk<S> {
    fn new(stream: S) -> Self {
        Self {
            stream: BufReader::new(stream),
            skills: Skills::new(),
        }
    }

    /// An answer: its code and its lines.
    fn answer(&mut self) -> Result<(u16, String)> {
        let mut text = Vec::new();
        loop {
            let mut line = Vec::new();
            let n = (&mut self.stream)
                .take(8 << 10)
                .read_until(b'\n', &mut line)?;
            if n == 0 {
                return Err(Trouble::Other("EOF".into()));
            }
            let line = String::from_utf8_lossy(&line);
            let line = line.trim_end_matches(['\r', '\n']);
            let code = line.get(..3).and_then(|c| c.parse().ok());
            let (Some(code), Some(more)) = (code, line.get(3..4).or(Some(""))) else {
                return Err(Trouble::Other(format!(
                    "no answer of a mail server: {line:?}"
                )));
            };
            text.push(line.get(4..).unwrap_or_default().to_string());
            if more != "-" {
                return Ok((code, text.join("\n")));
            }
            if text.len() > 200 {
                return Err(Trouble::Other("the mail server talks too much".into()));
            }
        }
    }

    /// Says a line and wants an answer that begins with `want`.
    fn say(&mut self, line: &str, want: &str) -> Result<(u16, String)> {
        let out = self.stream.get_mut();
        out.write_all(format!("{line}\r\n").as_bytes())?;
        out.flush()?;
        self.expect(want)
    }

    fn expect(&mut self, want: &str) -> Result<(u16, String)> {
        let (code, text) = self.answer()?;
        if code.to_string().starts_with(want) {
            Ok((code, text))
        } else {
            Err(Trouble::Said(code, text))
        }
    }

    fn hello(&mut self) -> Result<()> {
        let (_, text) = self.say("EHLO localhost", "250")?;
        self.skills = text
            .lines()
            .skip(1)
            .map(|l| {
                let (word, rest) = l.split_once(' ').unwrap_or((l, ""));
                (word.into(), rest.into())
            })
            .collect();
        Ok(())
    }

    /// For services that know only the old greeting.
    fn hello_or_helo(&mut self) -> Result<()> {
        if self.hello().is_err() {
            self.say("HELO localhost", "250")?;
        }
        Ok(())
    }

    fn can(&self, word: &str) -> Option<&str> {
        // Of a skill named twice the last line counts.
        let found = self.skills.iter().rfind(|(w, _)| w == word);
        found.map(|(_, rest)| rest.as_str())
    }

    /// Signs in. Only over an encrypted connection: see [`deliver`].
    fn sign_in(&mut self, m: &Mail) -> Result<()> {
        let b64 = |s: &str| BASE64_STANDARD.encode(s);
        let ways: Vec<_> = match self.can("AUTH") {
            Some(ways) => ways.split(' ').map(String::from).collect(),
            None => Vec::new(),
        };
        let has = |way: &str| ways.iter().any(|w| w == way);
        let (mut code, mut text);
        if has("LOGIN") && !has("PLAIN") {
            (code, text) = self.say("AUTH LOGIN", "")?;
            while code == 334 {
                let Ok(ask) = ASKED.decode(text.trim()) else {
                    break; // nobody knows what it asks: it gets no password
                };
                let user = ask.to_ascii_lowercase().starts_with(b"user");
                let what = if user { &m.user } else { &m.password };
                (code, text) = self.say(&b64(what), "")?;
            }
        } else {
            let secret = b64(&format!("\0{}\0{}", m.user, m.password));
            (code, text) = self.say(&format!("AUTH PLAIN {secret}"), "")?;
        }
        if code == 235 {
            return Ok(());
        }
        let _ = self.say("*", "501");
        let _ = self.say("QUIT", "221");
        if code == 334 {
            return Err(Trouble::Other("unexpected server challenge".into()));
        }
        Err(Trouble::Said(code, text))
    }

    /// Everything after the greeting.
    fn letter(mut self, m: &Mail, subject: &str, text: &str, host: &str) -> Result<()> {
        self.sign_in(m)?;
        // Services send only from the box that signed in.
        let from = if mime::is_address(&m.user) {
            &m.user
        } else {
            &m.to
        };
        let mut line = format!("MAIL FROM:<{from}>");
        for skill in ["8BITMIME", "SMTPUTF8"] {
            if self.can(skill).is_some() {
                line += if skill == "8BITMIME" {
                    " BODY=8BITMIME"
                } else {
                    " SMTPUTF8"
                };
            }
        }
        if [from, &m.to].iter().any(|a| a.contains(['\r', '\n'])) {
            return Err(Trouble::Other(
                "an address must not contain CR or LF".into(),
            ));
        }
        self.say(&line, "250")?;
        self.say(&format!("RCPT TO:<{}>", m.to), "25")?;
        self.say("DATA", "354")?;
        // No line of it begins with a dot: headers do not, nor does base64.
        let data = letter(from, &m.to, subject, text, host, &Time::now())?;
        self.say(&format!("{data}."), "250")?;
        let _ = self.say("QUIT", "221");
        Ok(())
    }
}

/// Sends `text` from the box `m`. `at_once`: encrypted from the first byte.
pub fn deliver(
    roots: Vec<CertificateDer<'static>>,
    m: &Mail,
    at_once: bool,
    subject: &str,
    text: &str,
    host: &str,
) -> Result<()> {
    let config = tls_config(roots)?;
    let mut tcp = connect(&m.host, m.port)?;
    let secure = |mut tcp: Timed| -> Result<_> {
        let name = ServerName::try_from(m.host.clone())
            .map_err(|e| Trouble::Other(format!("{}: {e}", m.host)))?;
        let mut tls = ClientConnection::new(config, name)?;
        while tls.is_handshaking() {
            tls.complete_io(&mut tcp)?;
        }
        Ok(Talk::new(StreamOwned::new(tls, tcp)))
    };
    let mut talk;
    if at_once {
        talk = secure(tcp)?;
        talk.expect("220")?;
        talk.hello_or_helo()?;
    } else {
        let mut open = Talk::new(tcp);
        open.expect("220")?;
        // One that does not even greet back does not encrypt either.
        if open.hello_or_helo().is_err() || open.can("STARTTLS").is_none() {
            return Err(Trouble::Tls(
                "the mail server does not encrypt the connection".into(),
            ));
        }
        open.say("STARTTLS", "220")?;
        // What came after the answer was said in the open: it is dropped with
        // the buffer, nobody believes it.
        tcp = open.stream.into_inner();
        talk = secure(tcp)?;
        talk.hello()?;
    }
    talk.letter(m, subject, text, host)
}

/// The letter with its headers, ready to be sent after `DATA`.
fn letter(
    from: &str,
    to: &str,
    subject: &str,
    text: &str,
    host: &str,
    now: &Time,
) -> Result<String> {
    let id = files::hex(12).map_err(|e| Trouble::Other(e.to_string()))?;
    let domain = from.rfind('@').map_or("", |at| &from[at..]);
    let mut out = String::new();
    for (k, v) in [
        ("From", mime::mailbox(&format!("Kinolune OS {host}"), from)),
        ("To", format!("<{to}>")),
        ("Subject", mime::header(subject)),
        ("Date", now.rfc1123()),
        ("Message-ID", format!("<{id}{domain}>")),
        ("Auto-Submitted", "auto-generated".into()),
        ("MIME-Version", "1.0".into()),
        ("Content-Type", "text/plain; charset=utf-8".into()),
        ("Content-Transfer-Encoding", "base64".into()),
    ] {
        let _ = write!(out, "{k}: {}\r\n", v.replace(['\r', '\n'], " "));
    }
    out += "\r\n";
    let body = BASE64_STANDARD.encode(text.replace('\n', "\r\n"));
    let mut rest = body.as_str();
    while rest.len() > 76 {
        let (line, more) = rest.split_at(76);
        let _ = write!(out, "{line}\r\n");
        rest = more;
    }
    Ok(out + rest + "\r\n")
}

#[cfg(test)]
pub mod tests {
    use std::{
        net::TcpListener,
        sync::{Mutex, MutexGuard},
        thread,
    };

    use rustls::{ServerConfig, ServerConnection, pki_types::PrivatePkcs8KeyDer};

    use super::*;

    /// How the service behaves, and what came.
    #[derive(Default)]
    pub struct Service {
        /// No STARTTLS.
        plain: bool,
        /// TLS from the first byte, as on port 465.
        at_once: bool,
        /// Ways to sign in.
        auth: &'static str,
        /// What it asks for after AUTH LOGIN, when not for the name.
        ask: Option<&'static str>,
        /// It answers this to every greeting.
        hello: Option<&'static str>,
        refuses: bool,
        pub letters: Vec<String>,
        /// A password came without TLS.
        open: bool,
        pub tries: u32,
    }

    /// A mail service on 127.0.0.1 with a certificate of its own.
    #[derive(Clone)]
    pub struct Post {
        state: Arc<Mutex<Service>>,
        pub roots: Vec<CertificateDer<'static>>,
        port: u16,
    }

    trait Stream: Read + Write {}
    impl<T: Read + Write> Stream for T {}

    impl Post {
        pub fn new() -> Self {
            let cert = rcgen::generate_simple_self_signed(["127.0.0.1".to_string()]).unwrap();
            let der = cert.cert.der().clone();
            let key = PrivatePkcs8KeyDer::from(cert.signing_key.serialize_der());
            let provider = Arc::new(ring());
            let config = ServerConfig::builder_with_provider(provider)
                .with_safe_default_protocol_versions()
                .unwrap()
                .with_no_client_auth()
                .with_single_cert(vec![der.clone()], key.into())
                .unwrap();
            let config = Arc::new(config);
            let ln = TcpListener::bind("127.0.0.1:0").unwrap();
            let post = Self {
                state: Arc::default(),
                roots: vec![der],
                port: ln.local_addr().unwrap().port(),
            };
            post.state().auth = "PLAIN LOGIN";
            let p = post.clone();
            thread::spawn(move || {
                for c in ln.incoming().flatten() {
                    let (p, config) = (p.clone(), Arc::clone(&config));
                    // A client that hangs up in the middle is a part of the tests.
                    thread::spawn(move || p.serve(c, config));
                }
            });
            post
        }

        pub fn state(&self) -> MutexGuard<'_, Service> {
            self.state.lock().unwrap()
        }

        /// TLS from the first byte.
        pub fn at_once(&self) {
            self.state().at_once = true;
        }

        pub fn mail(&self) -> Mail {
            Mail {
                to: "anna@example.com".into(),
                host: "127.0.0.1".into(),
                port: self.port.into(),
                user: "box@example.com".into(),
                password: "app-pass".into(),
                since: Time::ZERO,
            }
        }

        fn serve(&self, c: TcpStream, config: Arc<ServerConfig>) -> Option<()> {
            let secure = |c: TcpStream| -> BufReader<Box<dyn Stream>> {
                let tls = ServerConnection::new(Arc::clone(&config)).unwrap();
                BufReader::new(Box::new(StreamOwned::new(tls, c)))
            };
            let (plain, mut safe, auth, refuses, hello) = {
                let s = self.state();
                (s.plain, s.at_once, s.auth, s.refuses, s.hello)
            };
            let raw = c.try_clone().unwrap();
            let mut r = if safe {
                secure(c)
            } else {
                BufReader::new(Box::new(c) as Box<dyn Stream>)
            };
            let say = |r: &mut BufReader<Box<dyn Stream>>, s: &str| {
                let w = r.get_mut();
                w.write_all(format!("{s}\r\n").as_bytes())
                    .and_then(|()| w.flush())
                    .ok()
            };
            let line = |r: &mut BufReader<Box<dyn Stream>>| {
                let mut s = String::new();
                match r.read_line(&mut s) {
                    Ok(1..) => Some(s.trim_end().to_string()),
                    _ => None,
                }
            };
            let un = |s: &str| String::from_utf8(BASE64_STANDARD.decode(s).unwrap()).unwrap();
            let signed = |user: &str, pass: &str, safe: bool| {
                let mut s = self.state();
                s.tries += 1;
                s.open |= !safe;
                if (user, pass) == ("box@example.com", "app-pass") {
                    "235 ok"
                } else {
                    "535 5.7.8 no"
                }
            };
            say(&mut r, "220 hello")?;
            loop {
                let cmd = line(&mut r)?;
                let words: Vec<_> = cmd.split(' ').collect();
                match words[0] {
                    "EHLO" | "HELO" if hello.is_some() => say(&mut r, hello?)?,
                    "EHLO" => {
                        say(&mut r, "250-hi")?;
                        if !plain && !safe {
                            say(&mut r, "250-STARTTLS")?;
                        }
                        say(&mut r, &format!("250-AUTH {auth}\r\n250 HELP"))?;
                    }
                    "STARTTLS" => {
                        say(&mut r, "220 go")?;
                        r = secure(raw.try_clone().unwrap());
                        safe = true;
                    }
                    "AUTH" if words[1] == "LOGIN" => {
                        let ask = self.state().ask.map(String::from);
                        let ask = ask.unwrap_or_else(|| BASE64_STANDARD.encode("Username:"));
                        say(&mut r, &format!("334 {ask}"))?;
                        let user = line(&mut r)?;
                        if user == "*" {
                            say(&mut r, "501 as you like")?;
                            continue;
                        }
                        let user = un(&user);
                        say(
                            &mut r,
                            &format!("334 {}", BASE64_STANDARD.encode("Password:")),
                        )?;
                        let pass = un(&line(&mut r)?);
                        say(&mut r, signed(&user, &pass, safe))?;
                    }
                    "AUTH" => {
                        let secret = un(words[2]);
                        let x: Vec<_> = secret.split('\0').collect();
                        say(&mut r, signed(x[1], x[2], safe))?;
                    }
                    "RCPT" if refuses => say(&mut r, "550 no such box")?,
                    "DATA" => {
                        say(&mut r, "354 go")?;
                        let mut letter = String::new();
                        loop {
                            let l = line(&mut r)?;
                            if l == "." {
                                break;
                            }
                            letter += &(l + "\r\n");
                        }
                        self.state().letters.push(letter);
                        say(&mut r, "250 ok")?;
                    }
                    "QUIT" => return say(&mut r, "221 bye"),
                    _ => say(&mut r, "250 ok")?,
                }
            }
        }
    }

    /// The subject and the text of a letter.
    pub fn read(letter: &str) -> (String, String) {
        let (head, body) = letter.split_once("\r\n\r\n").unwrap();
        let subject = head
            .lines()
            .find_map(|l| l.strip_prefix("Subject: "))
            .unwrap();
        let body = BASE64_STANDARD.decode(body.replace("\r\n", "")).unwrap();
        (
            mime::tests::decode(subject),
            String::from_utf8(body).unwrap(),
        )
    }

    fn reason(r: Result<()>) -> &'static str {
        r.map_or_else(|e| e.reason(), |()| "")
    }

    fn send(p: &Post, m: &Mail, at_once: bool) -> &'static str {
        reason(deliver(
            p.roots.clone(),
            m,
            at_once,
            "Проверочное уведомление",
            "y\nСервер nas",
            "nas",
        ))
    }

    #[test]
    fn letters() {
        for auth in ["PLAIN LOGIN", "LOGIN"] {
            let p = Post::new();
            p.state().auth = auth;
            assert_eq!(send(&p, &p.mail(), false), "", "{auth}");
            {
                let s = p.state();
                let (subject, body) = read(&s.letters[0]);
                assert_eq!(
                    (subject.as_str(), body.as_str()),
                    ("Проверочное уведомление", "y\r\nСервер nas")
                );
                assert!(!s.open);
            }
            let mut m = p.mail();
            m.password = "other".into();
            assert_eq!(send(&p, &m, false), "auth");
            p.state().refuses = true;
            assert_eq!(send(&p, &p.mail(), false), "address");
        }
        let p = Post::new();
        p.state().at_once = true;
        assert_eq!(send(&p, &p.mail(), true), "");
        assert!(p.state().letters.len() == 1 && !p.state().open);
    }

    /// Never a password in the open, nor to somebody with a strange certificate.
    #[test]
    fn strangers_get_nothing() {
        let p = Post::new();
        let stranger = Post {
            roots: Post::new().roots,
            ..p.clone()
        };
        assert_eq!(send(&stranger, &p.mail(), false), "tls");
        p.state().plain = true;
        assert_eq!(send(&p, &p.mail(), false), "tls");
        // A service without TLS where it is expected from the first byte.
        assert_eq!(send(&p, &p.mail(), true), "tls");
        p.state().at_once = true;
        assert_eq!(send(&stranger, &p.mail(), true), "tls");
        assert_eq!(p.state().tries, 0);
        let mut m = p.mail();
        m.port = 1;
        assert_eq!(send(&p, &m, false), "connect");
    }

    /// What services do that do not keep to the rules.
    #[test]
    fn odd_services() {
        let p = Post::new();
        // The last line about a skill counts.
        p.state().auth = "PLAIN\r\n250-AUTH LOGIN";
        assert_eq!(send(&p, &p.mail(), false), "");
        // A question nobody can read gets no password for an answer.
        p.state().ask = Some("***");
        assert_eq!(send(&p, &p.mail(), false), "failed");
        assert_eq!(p.state().tries, 1);
        p.state().hello = Some("421 busy");
        assert_eq!(send(&p, &p.mail(), false), "tls");
        p.state().at_once = true;
        assert_eq!(send(&p, &p.mail(), true), "failed");
    }

    #[test]
    fn nobody_there() {
        let p = Post::new();
        for (host, port) in [("mail..test", 25), ("127.0.0.1", 70000), ("127.0.0.1", -1)] {
            let m = Mail {
                host: host.into(),
                port,
                ..p.mail()
            };
            assert_eq!(send(&p, &m, false), "connect", "{host}:{port}");
        }
    }

    #[test]
    fn letter_as_go_writes() {
        let l = letter(
            "box@example.com",
            "a@b.c",
            "x\ny",
            &"z".repeat(60),
            "nas",
            &Time::ZERO,
        )
        .unwrap();
        let id = l
            .find("<")
            .map(|_| l.split("Message-ID: <").nth(1).unwrap()[..24].to_string())
            .unwrap();
        let body = BASE64_STANDARD.encode("z".repeat(60));
        let want = format!(
            "From: \"Kinolune OS nas\" <box@example.com>\r\nTo: <a@b.c>\r\nSubject: x\ny\r\nDate: Mon, 01 Jan 0001 00:00:00 +0000\r\nMessage-ID: <{id}@example.com>\r\nAuto-Submitted: auto-generated\r\nMIME-Version: 1.0\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Transfer-Encoding: base64\r\n\r\n{}\r\n{}\r\n",
            &body[..76],
            &body[76..]
        );
        // A line end in a subject cannot begin a header of its own.
        assert_eq!(
            l,
            want.replace("x\ny", mime::header("x\ny").replace('\n', " ").as_str())
        );
    }
}
