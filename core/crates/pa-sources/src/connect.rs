// SPDX-License-Identifier: MPL-2.0
//! Building the [`Vfs`] backend of a source, the reachability check and
//! the speed test.

use std::collections::VecDeque;
use std::time::{Duration, Instant};

use pa_secrets::SecretString;
use pa_vfs::{EntryKind, LocalFs, Vfs, VfsError, VfsPath};
use pa_vfs_ftp::{FtpConfig, FtpFs, Security};
use pa_vfs_http::{PlaylistFs, PlaylistLocation};
use pa_vfs_nfs::{NfsConfig, NfsFs};
use pa_vfs_sftp::{HostKeyTrust, SftpConfig, SftpFs};
use pa_vfs_smb::{SmbConfig, SmbFs};
use pa_vfs_webdav::{TlsTrust, WebDavConfig, WebDavFs};

use crate::manager::Stored;
use crate::model::SpeedSample;
use crate::relocate;
use crate::{
    Error, PasswordChange, Result, ServerAddress, SmbAddress, SmbEncryption, SmbVersion,
    SourceKind, SourceManager, SourceStatus, SourceUpdate, file_uri_to_path, now_ms, scrub,
    ssh_auth,
};

/// Limits of [`SourceManager::speed_test`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SpeedTestOptions {
    /// Stop after reading this many bytes (default 32 MiB).
    pub max_bytes: u64,
    /// Stop reading after this long (default 5 s).
    pub max_duration: Duration,
    /// Size of one read (default 1 MiB).
    pub chunk_size: usize,
    /// Directories listed while looking for a file to read (default 32).
    pub max_dirs: usize,
}

impl Default for SpeedTestOptions {
    fn default() -> Self {
        Self {
            max_bytes: 32 * 1024 * 1024,
            max_duration: Duration::from_secs(5),
            chunk_size: 1024 * 1024,
            max_dirs: 32,
        }
    }
}

/// Result of [`SourceManager::speed_test`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SpeedReport {
    /// Round trip of one metadata request on a warm connection.
    pub latency_ms: u64,
    /// The file that was read; `None` if the source has no files.
    pub file: Option<VfsPath>,
    /// Bytes read.
    pub bytes_read: u64,
    /// Time spent reading.
    pub elapsed: Duration,
    /// Sequential throughput; `None` if nothing was read.
    pub bytes_per_sec: Option<u64>,
}

/// Maps a backend error to [`Error::Source`] with secrets masked.
fn source_error(id: i64, e: &VfsError, password: Option<&SecretString>) -> Error {
    Error::Source {
        id,
        kind: e.kind(),
        message: scrub(e.message(), password),
    }
}

/// Builds the backend; does not touch the network.
fn backend(
    manager: &SourceManager,
    stored: &Stored,
    password: Option<SecretString>,
) -> pa_vfs::Result<Box<dyn Vfs>> {
    let s = &stored.source;
    let o = &s.options;
    let invalid = |m: String| VfsError::new(pa_vfs::ErrorKind::InvalidPath, m);
    match s.kind {
        SourceKind::Local => {
            let root = file_uri_to_path(&s.uri)
                .ok_or_else(|| invalid(format!("not a file URI: {}", s.uri)))?;
            Ok(Box::new(LocalFs::new(root)?))
        }
        SourceKind::Smb => {
            let a = SmbAddress::parse(&s.uri).map_err(|e| invalid(e.to_string()))?;
            let mut c = SmbConfig::new(a.server, a.share)
                .with_root(&a.folder)
                .with_version(match o.smb_version {
                    SmbVersion::Any => pa_vfs_smb::Version::Any,
                    SmbVersion::Smb2 => pa_vfs_smb::Version::Any2,
                    SmbVersion::Smb3 => pa_vfs_smb::Version::Any3,
                })
                .with_signing(if o.smb_signing_required {
                    pa_vfs_smb::Signing::Required
                } else {
                    pa_vfs_smb::Signing::Auto
                })
                .with_encryption(match o.smb_encryption {
                    SmbEncryption::Auto => pa_vfs_smb::Encryption::Auto,
                    SmbEncryption::Required => pa_vfs_smb::Encryption::Required,
                    SmbEncryption::Off => pa_vfs_smb::Encryption::Off,
                });
            if let Some(user) = &s.username {
                let pass = password.as_ref().map_or("", SecretString::expose);
                let mut creds = pa_vfs_smb::Credentials::new(user.as_str(), pass);
                if let Some(domain) = &o.smb_domain {
                    creds = creds.with_domain(domain.as_str());
                }
                c = c.with_credentials(creds);
            }
            if let Some(t) = o.timeout_secs {
                c = c.with_timeout(Duration::from_secs(t.into()));
            }
            if let Some(b) = o.read_ahead_bytes {
                c = c.with_read_ahead(usize::try_from(b).unwrap_or(usize::MAX));
            }
            Ok(Box::new(SmbFs::new(c)?))
        }
        SourceKind::WebDav => {
            let mut c = WebDavConfig::new(s.uri.as_str());
            if let Some(user) = &s.username {
                let pass = password.as_ref().map_or("", SecretString::expose);
                c = c.with_credentials(pa_vfs_webdav::Credentials::new(user.as_str(), pass));
            }
            if let Some(pin) = &o.tls_pin {
                let fp = pin.parse().map_err(|e| invalid(format!("{e}")))?;
                c = c.with_tls(TlsTrust::Pinned(fp));
            }
            if let Some(t) = o.timeout_secs {
                c.timeout = Duration::from_secs(t.into());
            }
            if let Some(b) = o.read_ahead_bytes {
                c = c.with_read_ahead(usize::try_from(b).unwrap_or(usize::MAX));
            }
            if let Some(nc) = &o.nextcloud {
                // NET-025: ETag rescans, chunked uploads.
                return Ok(Box::new(pa_nextcloud::NextcloudFs::new(c, nc.chunked)?));
            }
            Ok(Box::new(WebDavFs::new(c)?))
        }
        SourceKind::Jellyfin | SourceKind::Emby => {
            Ok(Box::new(manager.jellyfin_tree(stored, password)?))
        }
        SourceKind::Sftp => {
            let a = ServerAddress::parse(&s.uri, "sftp", &["sftp"])
                .map_err(|e| invalid(e.to_string()))?;
            let user = s.username.clone().ok_or_else(|| {
                VfsError::new(
                    pa_vfs::ErrorKind::AuthenticationFailed,
                    "an SFTP source needs a user name",
                )
            })?;
            // The first connect stores the host key it sees (TOFU); from
            // then on only that key is accepted.
            let trust = match &o.ssh_host_key {
                Some(k) => HostKeyTrust::Pinned(k.parse()?),
                None => HostKeyTrust::FirstUseWith(manager.host_key_store(s.id)),
            };
            // `sftp://host/~/x` is under the home folder, `sftp://host` is
            // the home folder itself.
            let root = match a.path.strip_prefix("/~") {
                Some(rest) if rest.is_empty() || rest.starts_with('/') => format!("~{rest}"),
                _ => a.path.clone(),
            };
            let mut c = SftpConfig::new(a.host, user)
                .with_port(a.port.unwrap_or(22))
                .with_root(root)
                .with_auth(
                    password
                        .as_ref()
                        .map_or(pa_vfs_sftp::SftpAuth::None, |p| ssh_auth(p.expose())),
                )
                .with_host_key(trust)
                .with_rsa(crate::ssh_rsa_allowed());
            if let Some(t) = o.timeout_secs {
                c = c.with_timeout(Duration::from_secs(t.into()));
            }
            if let Some(b) = o.read_ahead_bytes {
                c = c.with_read_ahead(usize::try_from(b).unwrap_or(usize::MAX));
            }
            Ok(Box::new(SftpFs::new(c)?))
        }
        SourceKind::Ftp => {
            let a = ServerAddress::parse(&s.uri, "ftp", &["ftp", "ftpes", "ftps"])
                .map_err(|e| invalid(e.to_string()))?;
            let security = match a.scheme.as_str() {
                "ftpes" => Security::Explicit,
                "ftps" => Security::Implicit,
                _ => Security::Plain,
            };
            let mut c = FtpConfig::new(a.host)
                .with_port(a.port.unwrap_or(security.default_port()))
                .with_security(security)
                // RFC 1738 and curl: `ftp://host/dir` is under the login
                // folder, `ftp://host/%2Fdir` is absolute.
                .with_root(if a.absolute {
                    format!("/{}", a.path.trim_start_matches('/'))
                } else {
                    a.path.trim_start_matches('/').to_owned()
                });
            if let Some(user) = &s.username {
                let pass = password.as_ref().map_or("", SecretString::expose);
                c = c.with_credentials(pa_vfs_ftp::Credentials::new(user.as_str(), pass));
            }
            if let Some(pin) = &o.tls_pin {
                let fp = pin.parse().map_err(|e| invalid(format!("{e}")))?;
                c = c.with_tls(pa_vfs_ftp::TlsTrust::Pinned(fp));
            }
            if let Some(t) = o.timeout_secs {
                c = c.with_timeout(Duration::from_secs(t.into()));
            }
            if let Some(b) = o.read_ahead_bytes {
                c = c.with_read_ahead(usize::try_from(b).unwrap_or(usize::MAX));
            }
            Ok(Box::new(FtpFs::new(c)?))
        }
        SourceKind::Nfs => {
            let a = ServerAddress::parse(&s.uri, "nfs", &["nfs"])
                .map_err(|e| invalid(e.to_string()))?;
            let mut c = NfsConfig::new(a.host)
                .with_port(a.port.unwrap_or(2049))
                .with_root(a.path);
            if let Some(user) = &s.username {
                let (uid, gid) =
                    crate::address::nfs_user(user).map_err(|e| invalid(e.to_string()))?;
                c = c.with_user(uid, gid);
            }
            if let Some(t) = o.timeout_secs {
                c = c.with_timeout(Duration::from_secs(t.into()));
            }
            if let Some(b) = o.read_ahead_bytes {
                c = c.with_read_ahead(usize::try_from(b).unwrap_or(usize::MAX));
            }
            Ok(Box::new(NfsFs::new(c)?))
        }
        SourceKind::Subsonic => Ok(Box::new(manager.subsonic_tree(stored, password)?)),
        SourceKind::Plex => Ok(Box::new(manager.plex_tree(stored, password)?)),
        SourceKind::Kinolune => Ok(Box::new(manager.kinolune_tree(stored, password)?)),
        SourceKind::Mega | SourceKind::GoogleDrive | SourceKind::OneDrive | SourceKind::Dropbox => {
            Ok(Box::new(manager.cloud_tree(stored, password)?))
        }
        SourceKind::Dlna => {
            let url = url::Url::parse(&s.uri).map_err(|_| invalid("bad UPnP address".into()))?;
            Ok(Box::new(pa_dlna::DlnaFs::with_timeouts(
                url,
                http_timeouts(o),
            )?))
        }
        SourceKind::Playlist => {
            let location = match crate::address::playlist_file(&s.uri) {
                Some(path) => PlaylistLocation::File(path),
                None => PlaylistLocation::Url(
                    url::Url::parse(&s.uri).map_err(|_| invalid("bad playlist address".into()))?,
                ),
            };
            Ok(Box::new(PlaylistFs::with_timeouts(
                location,
                http_timeouts(o),
            )?))
        }
    }
}

/// Request timeouts of a DLNA server or a playlist: the source's timeout
/// for reads, if set.
fn http_timeouts(o: &crate::SourceOptions) -> pa_vfs_http::Timeouts {
    let mut t = pa_vfs_http::Timeouts::default();
    if let Some(secs) = o.timeout_secs {
        t.read = Duration::from_secs(secs.into());
    }
    t
}

/// Looks for the largest file in the first `max_dirs` directories
/// (breadth-first), stopping early at one of at least `enough` bytes.
fn find_file(vfs: &dyn Vfs, max_dirs: usize, enough: u64) -> pa_vfs::Result<Option<VfsPath>> {
    let mut queue = VecDeque::from([VfsPath::root()]);
    let mut best: Option<(u64, VfsPath)> = None;
    let mut listed = 0;
    while let Some(dir) = queue.pop_front() {
        if listed >= max_dirs {
            break;
        }
        listed += 1;
        let entries = match vfs.list(&dir) {
            Ok(entries) => entries,
            // The root must be readable; a subfolder may be denied.
            Err(e) if dir.is_root() => return Err(e),
            Err(_) => continue,
        };
        for e in entries {
            match e.metadata.kind {
                EntryKind::Dir => queue.push_back(e.path),
                EntryKind::File if e.metadata.size > best.as_ref().map_or(0, |b| b.0) => {
                    let size = e.metadata.size;
                    best = Some((size, e.path));
                    if size >= enough {
                        return Ok(best.map(|b| b.1));
                    }
                }
                _ => {}
            }
        }
    }
    Ok(best.map(|b| b.1))
}

fn measure(vfs: &dyn Vfs, limits: &SpeedTestOptions) -> pa_vfs::Result<SpeedReport> {
    // First request opens the connection; the second one is the latency.
    vfs.stat(&VfsPath::root())?;
    let start = Instant::now();
    vfs.stat(&VfsPath::root())?;
    let latency_ms = u64::try_from(start.elapsed().as_millis()).unwrap_or(u64::MAX);

    let file = find_file(vfs, limits.max_dirs.max(1), limits.max_bytes)?;
    let mut bytes_read = 0u64;
    let mut elapsed = Duration::ZERO;
    if let Some(path) = &file {
        let source = vfs.open(path)?;
        let mut buf = vec![0u8; limits.chunk_size.max(4096)];
        let start = Instant::now();
        while bytes_read < limits.max_bytes.min(source.size())
            && start.elapsed() < limits.max_duration
        {
            let n = source.read_at(bytes_read, &mut buf)?;
            if n == 0 {
                break;
            }
            bytes_read += n as u64;
        }
        elapsed = start.elapsed();
    }
    let bytes_per_sec = (bytes_read > 0).then(|| {
        let secs = elapsed.as_secs_f64().max(1e-6);
        // Truncation is fine: this is a rough figure for the UI.
        (bytes_read as f64 / secs) as u64
    });
    Ok(SpeedReport {
        latency_ms,
        file,
        bytes_read,
        elapsed,
        bytes_per_sec,
    })
}

impl SourceManager {
    /// The backend of a stored source. A source with a stable LAN name
    /// (BUG-004) is tried once at its saved address; when that does not
    /// answer, the server is looked for by its name, its new address saved
    /// and the backend built for it. Our own server is found by its
    /// certificate (BUG-887). Other sources are not touched.
    fn backend_of(
        &self,
        stored: &Stored,
        password: Option<SecretString>,
    ) -> pa_vfs::Result<Box<dyn Vfs>> {
        if stored.source.kind == SourceKind::Kinolune {
            return Ok(Box::new(self.kinolune_backend(stored, password)?));
        }
        let vfs = backend(self, stored, password.clone())?;
        let Some(identity) = relocate::identity(&stored.source) else {
            return Ok(vfs);
        };
        let err = match relocate::probe(stored.source.kind, vfs.as_ref()) {
            Err(e) if relocate::is_unreachable(&e) => e,
            _ => return Ok(vfs),
        };
        match self.relocate(stored, &identity) {
            Some(moved) => backend(self, &moved, password),
            None => Err(err),
        }
    }

    /// Looks for the server of `stored` by its stable name and saves its
    /// new address; `None` when it is not found or has not moved.
    fn relocate(&self, stored: &Stored, identity: &relocate::Identity) -> Option<Stored> {
        let s = &stored.source;
        let resolver = self.lan_resolver();
        let found = match identity {
            relocate::Identity::Host(name) => {
                let ip = resolver.host(name)?;
                relocate::with_host(&s.uri, ip)?
            }
            relocate::Identity::Dlna(udn) => resolver.dlna(udn)?,
            relocate::Identity::MediaServer(id) => resolver.media_server(s.kind, id)?,
        };
        let uri = crate::normalize_address(s.kind, &found).ok()?;
        if uri == s.uri {
            return None;
        }
        let mut options = s.options.clone();
        // A media server may answer at its old address again later (a
        // second network card, a VPN): keep it as another address.
        let alt = match (&mut options.jellyfin, &mut options.plex) {
            (Some(j), _) if s.kind.is_media_server() => Some(&mut j.alt_addresses),
            (_, Some(p)) if s.kind == SourceKind::Plex => Some(&mut p.alt_addresses),
            _ => None,
        };
        if let Some(alt) = alt {
            alt.retain(|a| *a != uri);
            if !alt.contains(&s.uri) {
                alt.insert(0, s.uri.clone());
            }
        }
        self.save_address(s.id, &uri, &options).ok()?;
        self.stored(s.id).ok()
    }

    /// The file system of the source, with its password from the secret
    /// store. A source found on the LAN that no longer answers at its saved
    /// IP is looked for by its stable name first (BUG-004); other errors
    /// of the address or the password show up on the first call.
    ///
    /// SMB needs libsmb2 at run time (ADR-0033); without it this fails with
    /// [`ErrorKind::Unsupported`](pa_vfs::ErrorKind::Unsupported).
    pub fn connect(&self, id: i64) -> Result<Box<dyn Vfs>> {
        let stored = self.stored(id)?;
        let password = self.password_of(&stored)?;
        let masked = password.clone();
        self.backend_of(&stored, password)
            .map_err(|e| source_error(id, &e, masked.as_ref()))
    }

    /// Lists the root of the source and records whether it is online and
    /// the error, if any. A source that cannot be reached is not an error
    /// of this call: see [`SourceStatus::online`] and
    /// [`SourceStatus::last_error`].
    pub fn check(&self, id: i64) -> Result<SourceStatus> {
        let stored = self.stored(id)?;
        let password = self.password_of(&stored)?;
        let masked = password.clone();
        let result = self
            .backend_of(&stored, password)
            .and_then(|vfs| vfs.list(&VfsPath::root()).map(|_| ()));
        let error = result.err().map(|e| scrub(&e.to_string(), masked.as_ref()));
        self.record_check(id, error.as_deref())?;
        if error.is_none() {
            // A source saved by IP before BUG-004: learn its name while
            // the IP still answers.
            self.learn_lan_name(id);
        }
        Ok(self.get(id)?.status)
    }

    /// Whether the source would open after `update`: its root is listed with
    /// the new settings and nothing is saved, so that a mistyped password
    /// does not replace the one that works (nor go to the other devices).
    ///
    /// # Errors
    ///
    /// [`Error::Source`] when it would not, with the password masked;
    /// [`Error::Invalid`] as [`update`](Self::update).
    pub fn try_update(&self, id: i64, update: &SourceUpdate) -> Result<()> {
        let mut stored = self.stored(id)?;
        let password = match &update.password {
            PasswordChange::Keep => self.password_of(&stored)?,
            PasswordChange::Clear => None,
            PasswordChange::Set(p) => {
                crate::manager::password(stored.source.kind, Some(p))?.cloned()
            }
        };
        stored.source = Self::changed(stored.source, update)?;
        if stored.source.kind == SourceKind::Sftp {
            // The key of the tried server is learned when it is saved.
            stored.source.id = 0;
        }
        let masked = password.clone();
        backend(self, &stored, password)
            .and_then(|vfs| vfs.list(&VfsPath::root()).map(|_| ()))
            .map_err(|e| source_error(id, &e, masked.as_ref()))
    }

    /// Lists folder `dir` of the source (`""` or `/` = its root), live
    /// through its backend: the file browser (UI-006) for sources that are
    /// not scanned into the library, and for files the last scan has not
    /// seen. The order is unspecified; nothing is recorded in the status.
    /// Errors are [`Error::Source`] with the password masked.
    pub fn list_folder(&self, id: i64, dir: &str) -> Result<Vec<pa_vfs::DirEntry>> {
        let stored = self.stored(id)?;
        let path = VfsPath::parse(dir).map_err(|e| source_error(id, &e, None))?;
        let password = self.password_of(&stored)?;
        let masked = password.clone();
        self.backend_of(&stored, password)
            .and_then(|vfs| vfs.list(&path))
            .map_err(|e| source_error(id, &e, masked.as_ref()))
    }

    /// Measures the latency of a metadata request and the sequential read
    /// speed of the largest file found near the root, within `limits`. The
    /// result is saved in the status; a failure is saved as the last error
    /// and returned as [`Error::Source`].
    pub fn speed_test(&self, id: i64, limits: SpeedTestOptions) -> Result<SpeedReport> {
        let stored = self.stored(id)?;
        let password = self.password_of(&stored)?;
        let masked = password.clone();
        let result = self
            .backend_of(&stored, password)
            .and_then(|vfs| measure(vfs.as_ref(), &limits));
        match result {
            Ok(report) => {
                self.record_speed(
                    id,
                    &SpeedSample {
                        bytes_per_sec: report.bytes_per_sec,
                        latency_ms: report.latency_ms,
                        measured_at_ms: now_ms(),
                    },
                )?;
                Ok(report)
            }
            Err(e) => {
                let err = source_error(id, &e, masked.as_ref());
                if let Error::Source { kind, message, .. } = &err {
                    self.record_check(id, Some(&format!("{kind}: {message}")))?;
                }
                Err(err)
            }
        }
    }
}
