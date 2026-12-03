// SPDX-License-Identifier: MPL-2.0
//! The base URL of an OpenAI-compatible endpoint.

use crate::AiError;

/// A checked base URL (`http(s)://host[:port][/path]`, no trailing slash,
/// no credentials, query or fragment in it).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Endpoint {
    base: String,
    https: bool,
    loopback: bool,
}

impl Endpoint {
    /// Parses a base URL from the settings.
    pub fn parse(raw: &str) -> Result<Self, AiError> {
        let base = raw.trim().trim_end_matches('/');
        let bad = |why: &str| AiError::BadEndpoint(why.to_owned());
        let (https, rest) = if let Some(rest) = strip_scheme(base, "https://") {
            (true, rest)
        } else if let Some(rest) = strip_scheme(base, "http://") {
            (false, rest)
        } else {
            return Err(bad("only http:// and https:// are supported"));
        };
        if base.chars().any(|c| c.is_whitespace() || c.is_control()) {
            return Err(bad("spaces in the URL"));
        }
        if rest.contains(['?', '#']) {
            return Err(bad("no query or fragment, only the base URL"));
        }
        let authority = rest.split('/').next().unwrap_or_default();
        if authority.contains('@') {
            return Err(bad("no credentials in the URL; set the key instead"));
        }
        let host = host_of(authority);
        if host.is_empty() {
            return Err(bad("no host"));
        }
        Ok(Self {
            base: base.to_owned(),
            https,
            loopback: is_loopback(host),
        })
    }

    /// The base URL, without a trailing slash.
    pub fn as_str(&self) -> &str {
        &self.base
    }

    /// True for `https`.
    pub fn is_https(&self) -> bool {
        self.https
    }

    /// True for `localhost`, `127.0.0.0/8` and `[::1]`.
    pub fn is_loopback(&self) -> bool {
        self.loopback
    }

    /// True when a key may go there: `https`, or this very machine.
    pub fn safe_for_key(&self) -> bool {
        self.https || self.loopback
    }
}

fn strip_scheme<'a>(url: &'a str, scheme: &str) -> Option<&'a str> {
    url.get(..scheme.len())
        .filter(|head| head.eq_ignore_ascii_case(scheme))
        .map(|_| &url[scheme.len()..])
}

/// `host` of `host[:port]` or `[v6][:port]`.
fn host_of(authority: &str) -> &str {
    if let Some(v6) = authority.strip_prefix('[') {
        return v6.split(']').next().unwrap_or_default();
    }
    authority.split(':').next().unwrap_or_default()
}

fn is_loopback(host: &str) -> bool {
    let host = host.to_ascii_lowercase();
    host == "localhost"
        || host.ends_with(".localhost")
        || host == "::1"
        || host
            .parse::<std::net::Ipv4Addr>()
            .is_ok_and(|ip| ip.is_loopback())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_local_and_remote_endpoints() {
        let local = Endpoint::parse(" http://localhost:11434/v1/ ").unwrap();
        assert_eq!(local.as_str(), "http://localhost:11434/v1");
        assert!(local.is_loopback() && !local.is_https() && local.safe_for_key());

        let lan = Endpoint::parse("http://192.168.1.20:8080/v1").unwrap();
        assert!(!lan.is_loopback() && !lan.safe_for_key());

        let v6 = Endpoint::parse("http://[::1]:8080/v1").unwrap();
        assert!(v6.is_loopback());
        assert!(
            Endpoint::parse("http://127.0.0.2/v1")
                .unwrap()
                .is_loopback()
        );

        let api = Endpoint::parse("HTTPS://api.example.org/v1").unwrap();
        assert!(api.is_https() && api.safe_for_key());
    }

    #[test]
    fn refuses_what_is_not_a_base_url() {
        for raw in [
            "",
            "localhost:11434",
            "ftp://example.org",
            "file:///tmp/model",
            "https://",
            "https://user:pass@api.example.org/v1",
            "https://api.example.org/v1?key=x",
            "https://api.example.org/v 1",
        ] {
            assert!(
                matches!(Endpoint::parse(raw), Err(AiError::BadEndpoint(_))),
                "{raw}"
            );
        }
    }
}
