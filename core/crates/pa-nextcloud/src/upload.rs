// SPDX-License-Identifier: MPL-2.0
//! Chunked upload v2 (Nextcloud 26+): big files in pieces that resume.
//!
//! 1. `MKCOL …/uploads/<user>/<id>` with `Destination: <target>`;
//! 2. `PUT …/<id>/1`, `…/2`, … — the pieces, [`CHUNK_SIZE`] each (more for
//!    files over ~90 GB: at most 10 000 pieces), the last one shorter;
//! 3. `MOVE …/<id>/.file` to the target: the server joins the pieces.
//!
//! The upload id is a hash of the target, the size and the first piece's
//! contents, so the same file uploaded again to the same place finds the
//! pieces a broken attempt left behind (the server keeps them for a day)
//! and sends only the rest. Another file of the same size gets another id.

use std::io::{self, Read};

use pa_vfs::{ErrorKind, Result, Vfs, VfsError, VfsPath};
use pa_vfs_webdav::WebDavFs;
use sha2::{Digest, Sha256};

use crate::encode_segment;
use crate::etag::NextcloudFs;

/// Size of one piece (the last one is shorter). Nextcloud wants 5 MiB to
/// 5 GiB; 10 MiB loses little on a broken connection.
pub const CHUNK_SIZE: usize = 10 * 1024 * 1024;

/// Nextcloud accepts at most this many pieces.
const MAX_CHUNKS: u64 = 10_000;

/// The piece size for a file of `total` bytes.
fn chunk_size(total: u64) -> u64 {
    (CHUNK_SIZE as u64).max(total.div_ceil(MAX_CHUNKS - 1))
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

/// Reads until `buf` is full or `data` ends.
fn fill(data: &mut dyn Read, buf: &mut [u8]) -> Result<usize> {
    let mut n = 0;
    while n < buf.len() {
        match data.read(&mut buf[n..]) {
            Ok(0) => break,
            Ok(k) => n += k,
            Err(e) if e.kind() == io::ErrorKind::Interrupted => {}
            Err(e) => {
                return Err(
                    VfsError::new(ErrorKind::Other, format!("upload data: {e}")).with_source(e)
                );
            }
        }
    }
    Ok(n)
}

fn short(path: &VfsPath) -> VfsError {
    VfsError::new(
        ErrorKind::Other,
        format!("{path}: the upload data ended early"),
    )
}

/// The absolute URL of `path` under the WebDAV root `root` (ends with `/`).
fn target_url(root: &str, path: &VfsPath) -> String {
    let rel: Vec<String> = path.components().map(encode_segment).collect();
    format!("{root}{}", rel.join("/"))
}

fn check(status: u16, what: &str, path: &VfsPath) -> Result<()> {
    if (200..300).contains(&status) {
        return Ok(());
    }
    let kind = match status {
        401 => ErrorKind::AuthenticationFailed,
        403 | 423 => ErrorKind::PermissionDenied,
        404 | 409 => ErrorKind::NotFound,
        507 => ErrorKind::StorageFull,
        408 | 504 => ErrorKind::TimedOut,
        429 | 502 | 503 => ErrorKind::Unavailable,
        _ => ErrorKind::Other,
    };
    Err(VfsError::new(
        kind,
        format!("{path}: chunked upload: {what}: HTTP {status}"),
    ))
}

/// Uploads `len` bytes of `data` to `path` in pieces, resuming a broken
/// upload of the same file. Returns `len`.
pub(crate) fn chunked(
    fs: &NextcloudFs,
    uploads: &WebDavFs,
    path: &VfsPath,
    data: &mut dyn Read,
    len: u64,
) -> Result<u64> {
    if path.is_root() {
        return Err(VfsError::new(
            ErrorKind::InvalidPath,
            "the source root cannot be written",
        ));
    }
    let piece = chunk_size(len);
    let pieces = len.div_ceil(piece);
    let size_of = |i: u64| -> u64 {
        if i < pieces {
            piece
        } else {
            len - piece * (pieces - 1)
        }
    };
    let mut buf = vec![0u8; usize::try_from(piece).unwrap_or(CHUNK_SIZE)];
    let first = usize::try_from(size_of(1)).unwrap_or(0);
    if fill(data, &mut buf[..first])? < first {
        return Err(short(path));
    }

    let destination = target_url(fs.webdav().url(), path);
    let id = {
        let mut h = Sha256::new();
        h.update(destination.as_bytes());
        h.update(len.to_le_bytes());
        h.update(Sha256::digest(&buf[..first]));
        format!("kinolune-{}", &hex(&h.finalize())[..32])
    };
    let dir = VfsPath::root()
        .join(&id)
        .map_err(|e| VfsError::new(ErrorKind::Other, e.to_string()))?;
    let dir_url = format!("{}{id}/", uploads.url());
    let total = len.to_string();
    let headers = [
        ("Destination", destination.as_str()),
        ("OC-Total-Length", total.as_str()),
    ];

    // Pieces a broken attempt left: 1..=done, each of the right size.
    let done = match uploads.list(&dir) {
        Ok(entries) => {
            let sizes: std::collections::HashMap<u64, u64> = entries
                .iter()
                .filter_map(|e| Some((e.name.parse().ok()?, e.metadata.size)))
                .collect();
            (1..=pieces)
                .take_while(|i| sizes.get(i) == Some(&size_of(*i)))
                .count() as u64
        }
        Err(e) if e.kind() == ErrorKind::NotFound => {
            let r = uploads.request("MKCOL", &dir_url, &headers, None, 4096)?;
            // 405: made in the meantime (a parallel attempt).
            if r.status != 405 {
                check(r.status, "MKCOL", path)?;
            }
            0
        }
        Err(e) => return Err(e),
    };

    for i in 1..=pieces {
        let n = usize::try_from(size_of(i)).unwrap_or(0);
        if i > 1 && fill(data, &mut buf[..n])? < n {
            return Err(short(path));
        }
        if i <= done {
            continue;
        }
        let r = uploads.request(
            "PUT",
            &format!("{dir_url}{i}"),
            &headers,
            Some(&buf[..n]),
            4096,
        )?;
        check(r.status, "PUT", path)?;
        fs.sent
            .fetch_add(n as u64, std::sync::atomic::Ordering::Relaxed);
    }

    let mut finish = headers.to_vec();
    finish.push(("Overwrite", "T"));
    // The server joins the pieces now: about 1 s per 100 MB on a NAS disk.
    let join = std::time::Duration::from_secs(120 + (len >> 27));
    let r = uploads.request_with_timeout(
        "MOVE",
        &format!("{dir_url}.file"),
        &finish,
        None,
        4096,
        Some(join),
    )?;
    check(r.status, "MOVE", path)?;
    Ok(len)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn piece_sizes() {
        assert_eq!(chunk_size(1 << 30), CHUNK_SIZE as u64);
        // 200 GB: more than 10 000 pieces of 10 MiB would be needed.
        let big = 200_000_000_000u64;
        assert!(big.div_ceil(chunk_size(big)) < MAX_CHUNKS);
    }

    #[test]
    fn target_is_escaped() {
        let p = VfsPath::parse("/Фото/a b.mp4").unwrap();
        assert_eq!(
            target_url("https://c/remote.php/dav/files/anna/", &p),
            "https://c/remote.php/dav/files/anna/%D0%A4%D0%BE%D1%82%D0%BE/a%20b.mp4"
        );
    }
}
