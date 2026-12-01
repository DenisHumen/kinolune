// SPDX-License-Identifier: MPL-2.0
//! `kinolune://setup?server=<id>`: open the setup of server `<id>`.
//!
//! Only the TXT `id` travels: the app looks the server up on the LAN and
//! takes its address and certificate from the announcement, so a link from
//! anywhere (a notification, a push, another app) cannot point the setup at
//! another address. The device-setup link `kinolune://setup?v=1&c=…` (SYNC)
//! has no `server` parameter and is not one of these.

/// Longest accepted id (UUIDs are 36 characters).
const ID_MAX: usize = 64;

/// The link that opens the setup of server `id`.
pub fn setup_link(id: &str) -> String {
    format!("kinolune://setup?server={}", encode(id))
}

/// The server id of a setup link, or `None` for anything else.
pub fn parse_setup_link(link: &str) -> Option<String> {
    let rest = link.trim().strip_prefix("kinolune://setup?")?;
    let value = rest
        .split('&')
        .find_map(|pair| pair.strip_prefix("server="))?;
    let id = decode(value)?;
    valid_id(&id).then_some(id)
}

/// Ids are UUIDs in practice; accept letters, digits, `-` and `_`.
pub fn valid_id(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= ID_MAX
        && id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
}

fn encode(id: &str) -> String {
    let mut out = String::with_capacity(id.len());
    for b in id.bytes() {
        if b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.' | b'~') {
            out.push(char::from(b));
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

fn decode(s: &str) -> Option<String> {
    let bytes = s.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        match bytes[i] {
            b'%' => {
                let hex = s.get(i + 1..i + 3)?;
                out.push(u8::from_str_radix(hex, 16).ok()?);
                i += 3;
            }
            b => {
                out.push(b);
                i += 1;
            }
        }
    }
    String::from_utf8(out).ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    const ID: &str = "0f6c3a52-7d61-4b8e-9a4e-2f1b7c0d9e11";

    #[test]
    fn round_trip() {
        let link = setup_link(ID);
        assert_eq!(link, format!("kinolune://setup?server={ID}"));
        assert_eq!(parse_setup_link(&link).as_deref(), Some(ID));
        assert_eq!(
            parse_setup_link(&format!("kinolune://setup?x=1&server={ID}")).as_deref(),
            Some(ID)
        );
    }

    #[test]
    fn other_links_are_not_setup_links() {
        // The device-setup QR of the sync family.
        assert_eq!(parse_setup_link("kinolune://setup?v=1&c=123456&n=TV"), None);
        assert_eq!(parse_setup_link("kinolune://item/42"), None);
        assert_eq!(parse_setup_link("https://setup?server=x"), None);
        assert_eq!(parse_setup_link("kinolune://setup?server="), None);
        // Nothing but an id: no addresses, no paths.
        assert_eq!(
            parse_setup_link("kinolune://setup?server=10.0.0.1%3A8443"),
            None
        );
        assert_eq!(
            parse_setup_link(&format!("kinolune://setup?server={}", "a".repeat(65))),
            None
        );
    }
}
