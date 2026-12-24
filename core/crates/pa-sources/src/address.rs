// SPDX-License-Identifier: MPL-2.0
//! Addresses of sources: validation and normalization to the `sources.uri`
//! form, which never holds credentials.
//!
//! | Kind | Accepted | Stored |
//! |---|---|---|
//! | `local` | absolute path, `file://` URI | `file:///…` (percent-encoded) |
//! | `smb` | `smb://host[:port]/share[/folder]` | as given, slashes normalized |
//! | `webdav` | `http(s)://…`, `webdav(s)://…`, `davs://…` | `http(s)://…` |
//! | `jellyfin`, `emby` | `http(s)://host[:port][/base]` | without trailing `/` |
//! | `plex` | `http(s)://host[:port]` (the best connection of the sign-in) | without trailing `/` |
//! | `sftp` | `sftp://host[:port][/path]`, `host[/path]` | `sftp://…`, see [`ServerAddress`] |
//! | `ftp` | `ftp://`, `ftpes://` (explicit TLS), `ftps://` (implicit TLS), `host[/path]` | as given, see [`ServerAddress`] |
//! | `nfs` | `nfs://host[:port][/path]`, `host[/path]` | `nfs://…`, see [`ServerAddress`] |
//! | `subsonic` | `http(s)://host[:port][/base][/rest]` | without `/rest` and trailing `/` |
//! | `dlna` | `http(s)://host:port/description.xml` (from the LAN search) | as given |
//! | `playlist` | `http(s)://…/list.m3u[8]`, absolute path, `file://` URI | as given; files as `m3u+file:///…` |
//! | `mega`, `gdrive`, `onedrive`, `dropbox` | `<cloud>:/<folder>`, the folder alone | `<cloud>:/<folder>` (`<cloud>:/` for all of it) |
//! | `mega` (public link) | `https://mega.nz/folder/<id>#<key>`, `…/file/…`, old `#F!` forms | `https://mega.nz/folder/<id>`, the key is the secret |
//!
//! The `file://` encoding is the same as in `pa-catalog`, so sources added
//! by either crate are the same rows.

use std::path::{Path, PathBuf};

use crate::{Error, Result, SourceKind};

/// Error text for `user:pass@host` addresses. It must not echo the address:
/// the password is in it.
const CREDENTIALS_IN_ADDRESS: &str =
    "the address must not contain a user name or password; use the login fields";

/// Normalizes `address` of a source of `kind` to the stored URI.
pub(crate) fn normalize(kind: SourceKind, address: &str) -> Result<String> {
    let address = address.trim();
    if address.is_empty() {
        return Err(Error::Invalid("empty address".into()));
    }
    match kind {
        SourceKind::Local => {
            let path = if address.starts_with("file://") {
                file_uri_to_path(address)
                    .ok_or_else(|| Error::Invalid(format!("malformed file URI: {address}")))?
            } else {
                PathBuf::from(address)
            };
            if !is_absolute(&path) {
                return Err(Error::Invalid(format!("not an absolute path: {address}")));
            }
            Ok(path_to_file_uri(&path))
        }
        SourceKind::Smb => SmbAddress::parse(address).map(|a| a.to_uri()),
        SourceKind::Jellyfin | SourceKind::Emby => {
            if address.contains('@') {
                return Err(Error::Invalid(CREDENTIALS_IN_ADDRESS.into()));
            }
            pa_jellyfin::normalize_address(address).map_err(|e| Error::Invalid(e.to_string()))
        }
        SourceKind::Kinolune => {
            pa_remote::normalize_address(address).map_err(|e| Error::Invalid(e.to_string()))
        }
        SourceKind::Plex => {
            if address.contains('@') {
                return Err(Error::Invalid(CREDENTIALS_IN_ADDRESS.into()));
            }
            pa_plex::normalize_address(address).map_err(|e| Error::Invalid(e.to_string()))
        }
        SourceKind::Sftp => ServerAddress::parse(address, "sftp", &["sftp"]).map(|a| a.to_uri()),
        SourceKind::Ftp => {
            ServerAddress::parse(address, "ftp", &["ftp", "ftpes", "ftps"]).map(|a| a.to_uri())
        }
        SourceKind::Nfs => {
            // `nas:/volume1/video`, as in fstab and `mount`.
            let fstab = match address.split_once(":/") {
                Some((host, path)) if !host.contains(['/', ':', '[']) && !path.starts_with('/') => {
                    Some(format!("{host}/{path}"))
                }
                _ => None,
            };
            ServerAddress::parse(fstab.as_deref().unwrap_or(address), "nfs", &["nfs"])
                .map(|a| a.to_uri())
        }
        SourceKind::Subsonic => {
            if address.contains('@') {
                return Err(Error::Invalid(CREDENTIALS_IN_ADDRESS.into()));
            }
            pa_subsonic::normalize_address(address).map_err(|e| Error::Invalid(e.to_string()))
        }
        SourceKind::Dlna => http_link(address, "UPnP"),
        SourceKind::Playlist => {
            let address = address
                .strip_prefix(PLAYLIST_FILE_PREFIX)
                .unwrap_or(address);
            if address.contains("://") && !address.starts_with("file://") {
                return http_link(address, "playlist");
            }
            let path = if address.starts_with("file://") {
                file_uri_to_path(address)
                    .ok_or_else(|| Error::Invalid(format!("malformed file URI: {address}")))?
            } else {
                PathBuf::from(address)
            };
            if !is_absolute(&path) {
                return Err(Error::Invalid(format!("not an absolute path: {address}")));
            }
            Ok(format!("{PLAYLIST_FILE_PREFIX}{}", path_to_file_uri(&path)))
        }
        SourceKind::WebDav => {
            let (scheme, rest) = address
                .split_once("://")
                .ok_or_else(|| Error::Invalid("WebDAV address needs http:// or https://".into()))?;
            let scheme = match scheme.to_ascii_lowercase().as_str() {
                "http" | "webdav" => "http",
                "https" | "webdavs" | "davs" => "https",
                _ => {
                    return Err(Error::Invalid(
                        "WebDAV address needs http:// or https://".into(),
                    ));
                }
            };
            let authority = authority(rest)?;
            if authority.is_empty() {
                return Err(Error::Invalid("WebDAV address has no host".into()));
            }
            Ok(format!("{scheme}://{rest}"))
        }
        SourceKind::Mega if pa_cloud::mega::PublicLink::is_link(address) => {
            // The key never goes into the address; it is the secret.
            pa_cloud::mega::PublicLink::address_of(address)
                .map_err(|e| Error::Invalid(e.message().to_owned()))
        }
        SourceKind::Mega | SourceKind::GoogleDrive | SourceKind::OneDrive | SourceKind::Dropbox => {
            cloud_address(kind, address)
        }
    }
}

/// The user and group number of an NFS source from its user name: `uid` or
/// `uid:gid` (the group is the user's number when it is not given).
pub(crate) fn nfs_user(user: &str) -> Result<(u32, u32)> {
    let (uid, gid) = user.split_once(':').unwrap_or((user, user));
    match (uid.trim().parse(), gid.trim().parse()) {
        (Ok(uid), Ok(gid)) => Ok((uid, gid)),
        _ => Err(Error::Invalid(
            "an NFS user is a number, `1000` or `1000:100`".into(),
        )),
    }
}

/// `<cloud>:/<folder>`: the folder of the cloud that is the source root
/// (`<cloud>:/` for all of it). Accepts the folder alone (`Movies/4K`).
fn cloud_address(kind: SourceKind, address: &str) -> Result<String> {
    let scheme = kind.as_str();
    let path = address
        .strip_prefix(&format!("{scheme}:"))
        .unwrap_or(address);
    // `anna@…` in front is a login; a folder may have `@` in its name.
    let login = path
        .split(['/', '\\'])
        .next()
        .is_some_and(|p| p.contains('@'));
    if path.contains("://") || login {
        return Err(Error::Invalid(format!(
            "a {scheme} address is {scheme}:/<folder>"
        )));
    }
    let parts: Vec<&str> = path
        .split(['/', '\\'])
        .map(str::trim)
        .filter(|p| !p.is_empty() && *p != ".")
        .collect();
    if parts.contains(&"..") {
        return Err(Error::Invalid(format!("{scheme}: no .. in the folder")));
    }
    Ok(format!("{scheme}:/{}", parts.join("/")))
}

/// The folder inside the cloud of a stored cloud address (`/` for all of
/// it), `None` for a MEGA public link.
pub(crate) fn cloud_root(uri: &str) -> Option<pa_vfs::VfsPath> {
    let (scheme, path) = uri.split_once(":/")?;
    if scheme.contains('/') || path.starts_with('/') {
        return None;
    }
    pa_vfs::VfsPath::parse(path).ok()
}

/// Prefix of the address of a playlist file on this device:
/// `m3u+file:///…`. Not `file://`, which the catalog takes for a folder
/// whose files have local paths.
pub const PLAYLIST_FILE_PREFIX: &str = "m3u+";

/// The path of a playlist file from its stored address, `None` for a link.
#[must_use]
pub fn playlist_file(uri: &str) -> Option<PathBuf> {
    file_uri_to_path(uri.strip_prefix(PLAYLIST_FILE_PREFIX)?)
}

/// An `http(s)` link without credentials (DLNA, playlists).
fn http_link(address: &str, what: &str) -> Result<String> {
    let bad = || Error::Invalid(format!("the {what} address needs http:// or https://"));
    let url = url::Url::parse(address).map_err(|_| bad())?;
    if !matches!(url.scheme(), "http" | "https") || url.host_str().is_none_or(str::is_empty) {
        return Err(bad());
    }
    if !url.username().is_empty() || url.password().is_some() {
        return Err(Error::Invalid(CREDENTIALS_IN_ADDRESS.into()));
    }
    Ok(url.to_string())
}

/// `C:/x` counts as absolute on every platform: the database is shared. So
/// does `/mnt/x` on Windows, where [`file_uri_to_path`] gives `\mnt\x`.
fn is_absolute(path: &Path) -> bool {
    let s = path.to_string_lossy();
    let b = s.as_bytes();
    path.is_absolute()
        || s.starts_with('/')
        || (cfg!(windows) && s.starts_with('\\'))
        || (b.len() >= 3
            && b[0].is_ascii_alphabetic()
            && b[1] == b':'
            && matches!(b[2], b'/' | b'\\'))
}

/// The authority part of `rest` (after `scheme://`); refuses user info.
fn authority(rest: &str) -> Result<&str> {
    let end = rest.find(['/', '?', '#']).unwrap_or(rest.len());
    let authority = &rest[..end];
    if authority.contains('@') {
        return Err(Error::Invalid(CREDENTIALS_IN_ADDRESS.into()));
    }
    Ok(authority)
}

/// Parts of an `smb://host[:port]/share[/folder]` address.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SmbAddress {
    /// `host`, `host:port` or `[ipv6]:port`.
    pub server: String,
    /// Share name.
    pub share: String,
    /// Folder inside the share, `/`-separated, without leading or trailing
    /// slashes; empty for the share root.
    pub folder: String,
}

impl SmbAddress {
    /// Parses an `smb://` address. Refuses user info and `?`, which SMB
    /// names cannot contain. `#` is an ordinary character of a share or
    /// folder name: an SMB address has no fragment (BUG-234).
    pub fn parse(address: &str) -> Result<Self> {
        let rest = address
            .get(..6)
            .filter(|s| s.eq_ignore_ascii_case("smb://"))
            .map(|_| &address[6..])
            .ok_or_else(|| Error::Invalid("SMB address needs smb://host/share".into()))?;
        let server = authority(rest)?;
        let path = &rest[server.len()..];
        if path.contains('?') || path.starts_with('#') {
            return Err(Error::Invalid(
                "SMB address must not have a query, nor `#` in the server".into(),
            ));
        }
        let mut parts = path.split(['/', '\\']).filter(|p| !p.is_empty());
        let share = parts.next().unwrap_or_default();
        if server.is_empty() || share.is_empty() {
            return Err(Error::Invalid("SMB address needs smb://host/share".into()));
        }
        Ok(Self {
            server: server.to_owned(),
            share: share.to_owned(),
            folder: parts.collect::<Vec<_>>().join("/"),
        })
    }

    /// `smb://server/share[/folder]`.
    pub fn to_uri(&self) -> String {
        let mut uri = format!("smb://{}/{}", self.server, self.share);
        if !self.folder.is_empty() {
            uri.push('/');
            uri.push_str(&self.folder);
        }
        uri
    }
}

/// Parts of an `sftp://`, `nfs://` or `ftp://` / `ftpes://` / `ftps://`
/// address.
///
/// The path is a folder on the server, as curl reads it: for SFTP it is
/// absolute, `/~/…` is under the home folder and an empty path is the home
/// folder; for NFS it is the path on the server, starting with the export;
/// for FTP it is relative to the login folder (RFC 1738), an empty
/// path is the login folder and `/%2F…` is absolute. `%XX` escapes are
/// decoded; the stored URI escapes only `%` itself.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ServerAddress {
    /// Lower-case scheme.
    pub scheme: String,
    /// Host name or IP address, IPv6 without brackets.
    pub host: String,
    /// Port, if given.
    pub port: Option<u16>,
    /// Folder: empty, or `/`-separated starting with `/`, no trailing `/`.
    pub path: String,
    /// The path started with `/%2F` (an absolute FTP path).
    pub absolute: bool,
}

impl ServerAddress {
    /// Parses `address`; one without `scheme://` gets `default_scheme`.
    /// Refuses other schemes, user info, queries and fragments.
    pub fn parse(address: &str, default_scheme: &str, schemes: &[&str]) -> Result<Self> {
        let address = address.trim();
        let (scheme, rest) = match address.split_once("://") {
            Some((s, r)) => (s.to_ascii_lowercase(), r),
            None => (default_scheme.to_owned(), address),
        };
        let wanted = || {
            let list: Vec<_> = schemes.iter().map(|s| format!("{s}://")).collect();
            Error::Invalid(format!("the address needs {}", list.join(", ")))
        };
        if !schemes.contains(&scheme.as_str()) {
            return Err(wanted());
        }
        let auth = authority(rest)?;
        if rest.contains(['?', '#']) {
            return Err(Error::Invalid(
                "the address must not have a query or fragment".into(),
            ));
        }
        let (host, port) = match auth.strip_prefix('[') {
            Some(v6) => {
                let (host, after) = v6
                    .split_once(']')
                    .ok_or_else(|| Error::Invalid("unclosed `[` in the address".into()))?;
                (host, after.strip_prefix(':'))
            }
            None => match auth.rsplit_once(':') {
                Some((h, p)) if !h.contains(':') => (h, Some(p)),
                _ => (auth, None),
            },
        };
        if host.is_empty() {
            return Err(Error::Invalid("the address has no host".into()));
        }
        let port = port
            .map(|p| {
                p.parse::<u16>()
                    .ok()
                    .filter(|&p| p > 0)
                    .ok_or_else(|| Error::Invalid(format!("bad port {p:?}")))
            })
            .transpose()?;
        let raw_path = &rest[auth.len()..];
        let absolute = raw_path
            .get(..4)
            .is_some_and(|p| p.eq_ignore_ascii_case("/%2f"));
        let path = percent_decode(raw_path)
            .ok_or_else(|| Error::Invalid("bad `%` escape in the address".into()))?;
        let parts: Vec<_> = path
            .split(['/', '\\'])
            .filter(|p| !p.is_empty() && *p != ".")
            .collect();
        if parts.contains(&"..") || path.contains(['\0', '\r', '\n']) {
            return Err(Error::Invalid("the folder must not contain `..`".into()));
        }
        Ok(Self {
            scheme,
            host: host.to_owned(),
            port,
            path: parts.iter().map(|p| format!("/{p}")).collect(),
            absolute,
        })
    }

    /// `scheme://host[:port][/path]`.
    pub fn to_uri(&self) -> String {
        let host = if self.host.contains(':') {
            format!("[{}]", self.host)
        } else {
            self.host.clone()
        };
        let port = self.port.map(|p| format!(":{p}")).unwrap_or_default();
        let path = self.path.replace('%', "%25");
        let path = if self.absolute {
            format!("/%2F{}", path.trim_start_matches('/'))
        } else {
            path
        };
        format!("{}://{host}{port}{path}", self.scheme)
    }
}

/// Decodes `%XX` escapes; `None` for a malformed escape or non-UTF-8.
fn percent_decode(s: &str) -> Option<String> {
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'%' {
            out.push(u8::from_str_radix(s.get(i + 1..i + 3)?, 16).ok()?);
            i += 3;
        } else {
            out.push(b[i]);
            i += 1;
        }
    }
    String::from_utf8(out).ok()
}

/// `file://` URI of an absolute local path (percent-encoded outside the
/// unreserved set, `/` and `:`).
pub fn path_to_file_uri(path: &Path) -> String {
    let s = path.to_string_lossy().replace('\\', "/");
    let mut out = String::from("file://");
    if !s.starts_with('/') {
        // `C:/Media` → `file:///C:/Media`.
        out.push('/');
    }
    for b in s.bytes() {
        if b.is_ascii_alphanumeric() || b"-._~/:".contains(&b) {
            out.push(char::from(b));
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

/// Local path of a `file://` URI; `None` for other schemes or a malformed
/// escape.
pub fn file_uri_to_path(uri: &str) -> Option<PathBuf> {
    let rest = uri.strip_prefix("file://")?;
    // Drop an authority (`file://localhost/…`).
    let rest = if rest.starts_with('/') {
        rest
    } else {
        &rest[rest.find('/')?..]
    };
    let bytes = rest.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' {
            let hex = rest.get(i + 1..i + 3)?;
            out.push(u8::from_str_radix(hex, 16).ok()?);
            i += 3;
        } else {
            out.push(bytes[i]);
            i += 1;
        }
    }
    let mut s = String::from_utf8(out).ok()?;
    // `/C:/Media` → `C:/Media`.
    if s.len() >= 3 && s.as_bytes()[0] == b'/' && s.as_bytes()[2] == b':' {
        s.remove(0);
    }
    // BUG-022: native separators (`C:\Media` on Windows).
    Some(pa_vfs::host::host_path(&s))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ok(kind: SourceKind, address: &str) -> String {
        normalize(kind, address).unwrap()
    }

    fn invalid(kind: SourceKind, address: &str) -> String {
        match normalize(kind, address) {
            Err(Error::Invalid(m)) => m,
            other => panic!("{address}: {other:?}"),
        }
    }

    #[test]
    fn local_paths() {
        assert_eq!(
            ok(SourceKind::Local, "/mnt/My Movies"),
            "file:///mnt/My%20Movies"
        );
        assert_eq!(ok(SourceKind::Local, "file:///mnt/a"), "file:///mnt/a");
        assert_eq!(ok(SourceKind::Local, "C:\\Media"), "file:///C:/Media");
        assert_eq!(
            file_uri_to_path(&ok(SourceKind::Local, "/home/x/Фильмы")).unwrap(),
            PathBuf::from("/home/x/Фильмы")
        );
        invalid(SourceKind::Local, "relative/dir");
        invalid(SourceKind::Local, "  ");
    }

    #[test]
    fn smb_addresses() {
        assert_eq!(
            ok(SourceKind::Smb, "smb://nas.local/media//Movies/4K/"),
            "smb://nas.local/media/Movies/4K"
        );
        let a = SmbAddress::parse("SMB://[fe80::1]:4445/share").unwrap();
        assert_eq!(
            (a.server.as_str(), a.share.as_str(), a.folder.as_str()),
            ("[fe80::1]:4445", "share", "")
        );
        invalid(SourceKind::Smb, "smb://nas");
        invalid(SourceKind::Smb, "//nas/share");
        invalid(SourceKind::Smb, "smb://nas/share?x=1");
        // BUG-234: `#` is an ordinary character of an SMB name.
        for uri in ["smb://nas/media/Films #1", "smb://nas/C# courses/#new"] {
            assert_eq!(ok(SourceKind::Smb, uri), uri);
        }
        let a = SmbAddress::parse("smb://nas/media/Films #1").unwrap();
        assert_eq!(
            (a.server.as_str(), a.share.as_str(), a.folder.as_str()),
            ("nas", "media", "Films #1")
        );
        invalid(SourceKind::Smb, "smb://nas#1/media");
    }

    #[test]
    fn webdav_addresses() {
        assert_eq!(
            ok(SourceKind::WebDav, "davs://cloud.example/remote.php/dav/"),
            "https://cloud.example/remote.php/dav/"
        );
        assert_eq!(ok(SourceKind::WebDav, "http://nas:8080"), "http://nas:8080");
        invalid(SourceKind::WebDav, "ftp://nas/");
        invalid(SourceKind::WebDav, "https:///x");
    }

    #[test]
    fn sftp_and_ftp_addresses() {
        assert_eq!(
            ok(SourceKind::Sftp, "SFTP://nas.local:2222/srv//media/"),
            "sftp://nas.local:2222/srv/media"
        );
        assert_eq!(ok(SourceKind::Sftp, "nas.local"), "sftp://nas.local");
        assert_eq!(
            ok(SourceKind::Sftp, "sftp://nas/~/Фильмы и сериалы"),
            "sftp://nas/~/Фильмы и сериалы"
        );
        assert_eq!(
            ok(SourceKind::Sftp, "sftp://[fe80::1]:22/My%20Movies/100%25"),
            "sftp://[fe80::1]:22/My Movies/100%25"
        );
        let a = ServerAddress::parse("sftp://[fe80::1]:22/My Movies/100%25", "sftp", &["sftp"])
            .unwrap();
        assert_eq!(
            (a.host.as_str(), a.port, a.path.as_str()),
            ("fe80::1", Some(22), "/My Movies/100%")
        );
        assert_eq!(
            ok(SourceKind::Ftp, "ftpes://nas/video"),
            "ftpes://nas/video"
        );
        assert_eq!(ok(SourceKind::Ftp, "nas:2121"), "ftp://nas:2121");
        assert_eq!(ok(SourceKind::Ftp, "FTPS://nas/"), "ftps://nas");
        // curl: an absolute FTP path is written `/%2F…`.
        assert_eq!(
            ok(SourceKind::Ftp, "ftp://nas/%2fsrv/ftp"),
            "ftp://nas/%2Fsrv/ftp"
        );
        let a = ServerAddress::parse("ftp://nas/%2Fsrv/ftp", "ftp", &["ftp"]).unwrap();
        assert!(a.absolute);
        assert_eq!(a.path, "/srv/ftp");
        assert!(
            !ServerAddress::parse("ftp://nas/video", "ftp", &["ftp"])
                .unwrap()
                .absolute
        );
        assert_eq!(ok(SourceKind::Ftp, "ftp://nas/%2F"), "ftp://nas/%2F");
        invalid(SourceKind::Sftp, "ftp://nas/");
        invalid(SourceKind::Ftp, "sftp://nas/");
        invalid(SourceKind::Ftp, "ftp:///x");
        invalid(SourceKind::Ftp, "ftp://nas:0/");
        invalid(SourceKind::Ftp, "ftp://nas:99999/");
        invalid(SourceKind::Sftp, "sftp://nas/a/../b");
        invalid(SourceKind::Sftp, "sftp://nas/%zz");
        invalid(SourceKind::Ftp, "ftp://nas/a?x=1");
    }

    #[test]
    fn nfs_addresses_and_users() {
        for typed in [
            "nfs://nas.local/volume1/Video",
            "NFS://nas.local/volume1/Video/",
            "nas.local/volume1/Video",
            "nas.local:/volume1/Video",
        ] {
            assert_eq!(
                ok(SourceKind::Nfs, typed),
                "nfs://nas.local/volume1/Video",
                "{typed}"
            );
        }
        assert_eq!(ok(SourceKind::Nfs, "nas"), "nfs://nas");
        assert_eq!(
            ok(SourceKind::Nfs, "nfs://[fd00::5]:12049/srv"),
            "nfs://[fd00::5]:12049/srv"
        );
        assert_eq!(ok(SourceKind::Nfs, "nas:2050/srv"), "nfs://nas:2050/srv");
        invalid(SourceKind::Nfs, "smb://nas/media");
        invalid(SourceKind::Nfs, "nfs://");
        invalid(SourceKind::Nfs, "nfs://1000@nas/srv");

        assert_eq!(nfs_user("1026:100").unwrap(), (1026, 100));
        assert_eq!(nfs_user("1000").unwrap(), (1000, 1000));
        for bad in ["anna", "1000:", "1000:users", "-1", "1:2:3"] {
            assert!(nfs_user(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn credentials_in_addresses_are_refused_without_echo() {
        for (kind, address) in [
            (SourceKind::Smb, "smb://anna:Pa55word@nas/media"),
            (
                SourceKind::WebDav,
                "https://anna:Pa55word@cloud.example/dav/",
            ),
            (SourceKind::Smb, "smb://anna@nas/media"),
            (SourceKind::Sftp, "sftp://anna:Pa55word@nas/media"),
            (SourceKind::Ftp, "ftp://anna:Pa55word@nas/media"),
        ] {
            let message = invalid(kind, address);
            assert!(!message.contains("Pa55word"), "{message}");
            assert_eq!(message, CREDENTIALS_IN_ADDRESS);
        }
    }
}
