// SPDX-License-Identifier: MPL-2.0

//! Words of other alphabets in the headers of letters (RFC 2047).

use base64::{Engine, prelude::BASE64_STANDARD};

/// So many bytes of text fit into one encoded word of 75 letters.
const WORD: usize = 45;

/// Plain text stays as it is, the rest becomes words in base64.
pub fn header(s: &str) -> String {
    if s.bytes().all(|b| b == b'\t' || (b' '..=b'~').contains(&b)) {
        return s.into();
    }
    words(s)
}

fn words(s: &str) -> String {
    let mut out = String::new();
    let mut rest = s;
    loop {
        // A letter is never cut in two.
        let (word, more) = rest.split_at(rest.floor_char_boundary(WORD));
        out += &format!("=?utf-8?b?{}?=", BASE64_STANDARD.encode(word));
        if more.is_empty() {
            return out;
        }
        out.push(' ');
        rest = more;
    }
}

/// `name <address>`.
pub fn mailbox(name: &str, address: &str) -> String {
    if name
        .bytes()
        .all(|b| b == b'\t' || (b' '..=b'~').contains(&b))
    {
        let name = name.replace('\\', "\\\\").replace('"', "\\\"");
        return format!("\"{name}\" <{address}>");
    }
    format!("{} <{address}>", words(name))
}

/// One address and nothing else: no name, no quotes, no line ends.
pub fn is_address(s: &str) -> bool {
    let atoms = |s: &str| {
        s.split('.').all(|part| {
            !part.is_empty()
                && part.chars().all(|c| {
                    c.is_ascii_alphanumeric() || !c.is_ascii() || "!#$%&'*+-/=?^_`{|}~".contains(c)
                })
        })
    };
    s.split_once('@')
        .is_some_and(|(user, domain)| atoms(user) && atoms(domain))
}

#[cfg(test)]
pub mod tests {
    use super::*;

    /// The text of a header, as a mail program shows it.
    pub fn decode(s: &str) -> String {
        if !s.starts_with("=?") {
            return s.into();
        }
        s.split(' ')
            .map(|w| {
                let b = w
                    .strip_prefix("=?utf-8?b?")
                    .unwrap()
                    .strip_suffix("?=")
                    .unwrap();
                String::from_utf8(BASE64_STANDARD.decode(b).unwrap()).unwrap()
            })
            .collect()
    }

    /// The answers of Go's mime and net/mail.
    #[test]
    fn as_go_encodes() {
        assert_eq!(header("A disk \"x\""), "A disk \"x\"");
        assert_eq!(header("Отказал"), "=?utf-8?b?0J7RgtC60LDQt9Cw0Ls=?=");
        let long = "Отказал диск пула media, замените его поскорее";
        assert_eq!(
            header(long),
            "=?utf-8?b?0J7RgtC60LDQt9Cw0Lsg0LTQuNGB0Log0L/Rg9C70LAgbWVkaWEsINC30LA=?= =?utf-8?b?0LzQtdC90LjRgtC1INC10LPQviDQv9C+0YHQutC+0YDQtdC1?="
        );
        assert_eq!(decode(&header(long)), long);
        assert_eq!(
            mailbox("Kinolune OS nas", "a@b.c"),
            "\"Kinolune OS nas\" <a@b.c>"
        );
    }

    #[test]
    fn addresses() {
        for ok in ["a@b.c", "first.last+x@mail.example.com", "box@localhost"] {
            assert!(is_address(ok), "{ok}");
        }
        for bad in [
            "",
            "box",
            "Anna <a@b.c>",
            "a@b.c\r\nBcc: x@y.z",
            "a..b@c",
            "a@b@c",
            "\"a b\"@c",
            "@b",
            "a@",
        ] {
            assert!(!is_address(bad), "{bad}");
        }
    }
}
