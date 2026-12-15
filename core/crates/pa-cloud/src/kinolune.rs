// SPDX-License-Identifier: MPL-2.0
//! Our cloud's sync storage as a [`Vfs`] (SUB-012, Kinolune+): the shared
//! folder of cloud sync (`pa_sync::folder` with sealed lines). Every request
//! carries a Kinolune+ service token (`aud = sync`) and a proof by this
//! device's key ([`SyncAuth`]); the backend keeps the files per account
//! (`GET /v1/sync/files`, `/stat`, `GET`/`PUT`/`DELETE /v1/sync/file`).
//!
//! Directories are implicit on the server: a directory exists once it was
//! created here or holds a file.

use std::collections::HashSet;
use std::fmt;
use std::io::Read;
use std::sync::{Arc, Mutex};

use pa_vfs::{
    ByteSource, DirEntry, EntryKind, ErrorKind, Metadata, Vfs, VfsError, VfsPath, VfsWrite,
};
use serde::Deserialize;

use crate::http::{Http, Request, encode, status_error};

/// Largest body of one write (the backend takes 256 KiB).
const CHUNK: usize = 192 * 1024;
/// Largest read of one request (the backend serves 1 MiB).
const READ: u64 = 1024 * 1024;

/// Credentials of the requests: the service token and the device proof.
pub trait SyncAuth: Send + Sync + fmt::Debug {
    /// A valid service token for `aud = sync`.
    fn token(&self) -> Result<String, VfsError>;
    /// The `Kinolune-Proof` header of a request: `path_query` exactly as
    /// sent (starting with `/`), the raw body and the token it carries.
    fn proof(
        &self,
        method: &str,
        path_query: &str,
        body: &[u8],
        token: &str,
    ) -> Result<String, VfsError>;
}

/// The sync storage of the signed-in account.
#[derive(Debug)]
pub struct KinoluneSyncFs {
    http: Http,
    base: String,
    auth: Arc<dyn SyncAuth>,
    dirs: Mutex<HashSet<String>>,
}

#[derive(Deserialize)]
struct FileInfo {
    path: String,
    size: u64,
    updated_ms: i64,
}

#[derive(Deserialize)]
struct Listing {
    files: Vec<FileInfo>,
}

/// The server's form of a path: no leading `/`.
fn rel(path: &VfsPath) -> &str {
    path.as_str().trim_start_matches('/')
}

fn file_meta(size: u64, modified: i64) -> Metadata {
    Metadata {
        kind: EntryKind::File,
        size,
        modified_ms: Some(modified),
    }
}

fn dir_meta() -> Metadata {
    Metadata {
        kind: EntryKind::Dir,
        size: 0,
        modified_ms: None,
    }
}

impl KinoluneSyncFs {
    /// `base`: the backend's origin (`https://…`, no trailing `/`).
    pub fn new(base: impl Into<String>, auth: Arc<dyn SyncAuth>) -> Self {
        Self {
            http: Http::default(),
            base: base.into().trim_end_matches('/').to_owned(),
            auth,
            dirs: Mutex::new(HashSet::new()),
        }
    }

    /// One authenticated request; non-2xx answers become errors (storage
    /// full: [`ErrorKind::StorageFull`]; read-only after the subscription:
    /// [`ErrorKind::PermissionDenied`]).
    fn call(
        &self,
        method: &'static str,
        path_query: &str,
        body: Vec<u8>,
    ) -> pa_vfs::Result<crate::http::Response> {
        let token = self.auth.token()?;
        let proof = self.auth.proof(method, path_query, &body, &token)?;
        let mut req = Request::get(format!("{}{path_query}", self.base))
            .bearer(&token)
            .header("kinolune-proof", proof);
        req.method = method;
        if !body.is_empty() || method == "PUT" {
            req = req.header("content-type", "application/octet-stream");
            req.body = body;
        }
        req.limit = READ + 1024;
        let r = self.http.send(req)?;
        if r.ok() {
            return Ok(r);
        }
        Err(match r.status {
            507 => VfsError::new(ErrorKind::StorageFull, "Kinolune+ cloud storage is full"),
            413 => VfsError::new(ErrorKind::StorageFull, "file too large for the cloud"),
            s => status_error("Kinolune+ cloud", s),
        })
    }

    fn known_dir(&self, path: &str) -> bool {
        path.is_empty() || self.dirs.lock().map(|d| d.contains(path)).unwrap_or(false)
    }

    fn list_rel(&self, dir: &str) -> pa_vfs::Result<Vec<FileInfo>> {
        let r = self.call(
            "GET",
            &format!("/v1/sync/files?dir={}", encode(dir)),
            Vec::new(),
        )?;
        Ok(r.json::<Listing>("Kinolune+ cloud listing")?.files)
    }
}

impl Vfs for KinoluneSyncFs {
    fn list(&self, dir: &VfsPath) -> pa_vfs::Result<Vec<DirEntry>> {
        let files = self.list_rel(rel(dir))?;
        if files.is_empty() && !self.known_dir(rel(dir)) {
            return Err(VfsError::new(
                ErrorKind::NotFound,
                "no such folder in the cloud",
            ));
        }
        files
            .into_iter()
            .map(|f| {
                let name = f.path.rsplit('/').next().unwrap_or(&f.path).to_owned();
                Ok(DirEntry {
                    path: dir.join(&name)?,
                    name,
                    metadata: file_meta(f.size, f.updated_ms),
                })
            })
            .collect()
    }

    fn stat(&self, path: &VfsPath) -> pa_vfs::Result<Metadata> {
        let p = rel(path);
        if p.is_empty() {
            return Ok(dir_meta());
        }
        match self.call(
            "GET",
            &format!("/v1/sync/stat?path={}", encode(p)),
            Vec::new(),
        ) {
            Ok(r) => {
                let f: FileInfo = r.json("Kinolune+ cloud stat")?;
                Ok(file_meta(f.size, f.updated_ms))
            }
            Err(e) if e.kind() == ErrorKind::NotFound => {
                if self.known_dir(p) || !self.list_rel(p)?.is_empty() {
                    Ok(dir_meta())
                } else {
                    Err(e)
                }
            }
            Err(e) => Err(e),
        }
    }

    fn open(&self, path: &VfsPath) -> pa_vfs::Result<Box<dyn ByteSource>> {
        let meta = self.stat(path)?;
        if meta.is_dir() {
            return Err(VfsError::new(
                ErrorKind::IsADirectory,
                "a folder, not a file",
            ));
        }
        Ok(Box::new(CloudFile {
            fs: self.clone_handle(),
            path: rel(path).to_owned(),
            size: meta.size,
        }))
    }

    fn as_write(&self) -> Option<&dyn VfsWrite> {
        Some(self)
    }
}

impl KinoluneSyncFs {
    fn clone_handle(&self) -> Arc<KinoluneSyncFs> {
        Arc::new(KinoluneSyncFs {
            http: self.http.clone(),
            base: self.base.clone(),
            auth: Arc::clone(&self.auth),
            dirs: Mutex::new(HashSet::new()),
        })
    }
}

impl VfsWrite for KinoluneSyncFs {
    fn create_dir(&self, path: &VfsPath) -> pa_vfs::Result<()> {
        let p = rel(path).to_owned();
        self.call(
            "POST",
            &format!("/v1/sync/dir?path={}", encode(&p)),
            Vec::new(),
        )?;
        if let Ok(mut d) = self.dirs.lock() {
            d.insert(p);
        }
        Ok(())
    }

    fn write_file(
        &self,
        path: &VfsPath,
        offset: u64,
        data: &mut dyn Read,
        len: u64,
    ) -> pa_vfs::Result<u64> {
        let p = encode(rel(path));
        let mut written = 0u64;
        let mut buf = vec![0u8; CHUNK];
        // Offset 0 creates or truncates (an empty file too).
        if len == 0 {
            self.call(
                "PUT",
                &format!("/v1/sync/file?path={p}&offset={offset}"),
                Vec::new(),
            )?;
            return Ok(0);
        }
        while written < len {
            let want = usize::try_from((len - written).min(CHUNK as u64)).unwrap_or(CHUNK);
            let mut got = 0;
            while got < want {
                let n = data
                    .read(&mut buf[got..want])
                    .map_err(|e| VfsError::new(ErrorKind::Other, format!("read: {}", e.kind())))?;
                if n == 0 {
                    break;
                }
                got += n;
            }
            if got == 0 {
                break;
            }
            let at = offset + written;
            self.call(
                "PUT",
                &format!("/v1/sync/file?path={p}&offset={at}"),
                buf[..got].to_vec(),
            )?;
            written += got as u64;
        }
        Ok(written)
    }

    fn rename(&self, _: &VfsPath, _: &VfsPath) -> pa_vfs::Result<()> {
        Err(VfsError::new(
            ErrorKind::Unsupported,
            "the cloud does not rename",
        ))
    }

    fn remove_file(&self, path: &VfsPath) -> pa_vfs::Result<()> {
        self.call(
            "DELETE",
            &format!("/v1/sync/file?path={}", encode(rel(path))),
            Vec::new(),
        )?;
        Ok(())
    }

    fn remove_dir(&self, path: &VfsPath) -> pa_vfs::Result<()> {
        if let Ok(mut d) = self.dirs.lock() {
            d.remove(rel(path));
        }
        Ok(())
    }
}

/// A file of the storage read by ranges.
#[derive(Debug)]
struct CloudFile {
    fs: Arc<KinoluneSyncFs>,
    path: String,
    size: u64,
}

impl ByteSource for CloudFile {
    fn size(&self) -> u64 {
        self.size
    }

    fn read_at(&self, offset: u64, buf: &mut [u8]) -> pa_vfs::Result<usize> {
        if offset >= self.size || buf.is_empty() {
            return Ok(0);
        }
        let len = (buf.len() as u64).min(READ).min(self.size - offset);
        let r = self.fs.call(
            "GET",
            &format!(
                "/v1/sync/file?path={}&start={offset}&len={len}",
                encode(&self.path)
            ),
            Vec::new(),
        )?;
        let n = r.body.len().min(buf.len());
        buf[..n].copy_from_slice(&r.body[..n]);
        Ok(n)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn server_paths_drop_the_leading_slash() {
        let p = VfsPath::parse("/.kinolune/state/k1.jsonl").unwrap();
        assert_eq!(rel(&p), ".kinolune/state/k1.jsonl");
        assert_eq!(encode(rel(&p)), ".kinolune%2Fstate%2Fk1.jsonl");
    }
}

/// Our relay's grant for this app and its home servers (SUB-011).
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct RelayGrant {
    /// The relay's URL.
    pub url: String,
    /// When the grant runs out (ms since the epoch); the app renews it
    /// well before.
    pub expires_ms: i64,
    /// The endpoints granted: this app's first.
    pub endpoints: Vec<String>,
}

/// Grants this app's iroh node `device` and the node ids of its home
/// servers `servers` the use of our relay (`POST /v1/relay/session`, a
/// Kinolune+ service token `aud = relay` and a proof by this device's key).
/// `base`: the backend's origin.
///
/// # Errors
///
/// [`ErrorKind::PermissionDenied`] without Kinolune+, others as the
/// backend answers.
pub fn relay_session(
    base: &str,
    auth: &dyn SyncAuth,
    device: &str,
    servers: &[String],
) -> pa_vfs::Result<RelayGrant> {
    const PATH: &str = "/v1/relay/session";
    let body = serde_json::json!({"device": device, "servers": servers});
    let token = auth.token()?;
    let bytes = body.to_string().into_bytes();
    let proof = auth.proof("POST", PATH, &bytes, &token)?;
    let req = Request::post(format!("{}{PATH}", base.trim_end_matches('/')))
        .bearer(&token)
        .header("kinolune-proof", proof)
        .json(&body);
    let r = Http::default().send(req)?;
    if r.ok() {
        return r.json("Kinolune+ relay grant");
    }
    Err(status_error("Kinolune+ relay", r.status))
}
