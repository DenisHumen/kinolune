// SPDX-License-Identifier: MPL-2.0
//! Nextcloud on top of [`pa_vfs_webdav`] (NET-025, ADR-0202).
//!
//! A Nextcloud source is a WebDAV source whose server is known to be
//! Nextcloud (or ownCloud, where the API is the same). This crate adds
//! what plain WebDAV cannot do:
//!
//! - [`discover`]: the user types only the server address (`cloud.example`,
//!   with or without `https://`, a subfolder, or a link copied from the
//!   browser); `status.php` tells whether it is Nextcloud and where it
//!   lives.
//! - [`LoginFlow`]: Login Flow v2. The app opens the server's login page in
//!   the browser, the user signs in there (with 2FA, SSO, anything the
//!   server has) and grants access; the app gets an app password. The
//!   user's own password never passes through the app, and the access is
//!   revoked in the server's security settings.
//! - [`Account`]: the user id and the WebDAV address
//!   (`remote.php/dav/files/<user>/`), shares ("Shared with me"),
//!   external storages and previews of photos and videos.
//! - [`NextcloudFs`]: the [`pa_vfs::Vfs`] of the source. A rescan of an
//!   unchanged folder tree costs one `PROPFIND` (a folder's ETag changes
//!   whenever anything below it changes), and big uploads go in chunks
//!   (chunked upload v2) that resume after a broken connection.
//!
//! All calls block (ADR-0013): run them on worker threads.

mod account;
mod address;
mod etag;
mod login;
mod upload;

pub use account::{Account, ExternalStorage, SharedFolder};
pub use address::{ServerInfo, candidates, discover};
pub use etag::{EtagCache, NextcloudFs};
pub use login::{LoginFlow, LoginGrant};
pub use pa_vfs_webdav::{Fingerprint, TlsTrust, fetch_fingerprint};
pub use upload::CHUNK_SIZE;

/// `OCS-APIRequest: true`: Nextcloud refuses OCS calls without it (CSRF).
pub(crate) const OCS_HEADER: (&str, &str) = ("OCS-APIRequest", "true");

/// Largest JSON reply read (a few thousand shares).
pub(crate) const MAX_JSON: u64 = 8 * 1024 * 1024;

/// Percent-encodes one path segment (RFC 3986 unreserved characters kept).
pub(crate) fn encode_segment(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for b in s.bytes() {
        if b.is_ascii_alphanumeric() || matches!(b, b'-' | b'.' | b'_' | b'~') {
            out.push(char::from(b));
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

/// Percent-encodes a `/`-separated path, keeping the slashes.
pub(crate) fn encode_path(path: &str) -> String {
    path.split('/')
        .map(encode_segment)
        .collect::<Vec<_>>()
        .join("/")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn encoding() {
        assert_eq!(encode_segment("anna@mail.example"), "anna%40mail.example");
        assert_eq!(encode_segment("Фото 1"), "%D0%A4%D0%BE%D1%82%D0%BE%201");
        assert_eq!(encode_path("/Photos/a b.jpg"), "/Photos/a%20b.jpg");
    }
}
