// SPDX-License-Identifier: MPL-2.0
//! The file behind an address the players get: a path, a `file://` URL, a
//! URL of this app's loopback proxy, or a plain web link.

use std::path::{Path, PathBuf};
use std::sync::{Arc, OnceLock};

use pa_vfs::{ByteSource, ErrorKind, LocalFs, Vfs, VfsError, VfsPath};
use pa_vfs_http::{HttpClient, LinkPolicy};
use url::Url;

/// Opens `uri`; blocks. Errors never carry the address, it may have a token.
pub(crate) fn open(uri: &str) -> pa_vfs::Result<Arc<dyn ByteSource>> {
    static HTTP: OnceLock<Arc<HttpClient>> = OnceLock::new();
    let refused = |why: &str| VfsError::new(ErrorKind::InvalidPath, why.to_owned());
    // A network source: straight from the proxy of this process.
    if let Some(opened) = pa_proxy::open_local(uri) {
        return opened;
    }
    if uri.starts_with("http://") || uri.starts_with("https://") {
        let url = Url::parse(uri).map_err(|_| refused("a broken link"))?;
        let http = HTTP.get_or_init(|| Arc::new(HttpClient::new(LinkPolicy::typed())));
        let size = http.probe(&url)?.size;
        let size = size.ok_or_else(|| refused("a stream without a length"))?;
        return Ok(Arc::new(http.open(url, size)?));
    }
    let path = if uri.starts_with("file://") {
        let url = Url::parse(uri).map_err(|_| refused("a broken link"))?;
        url.to_file_path().map_err(|()| refused("not a file"))?
    } else if uri.contains("://") {
        return Err(refused("not a file or a link"));
    } else {
        PathBuf::from(uri)
    };
    local(&path).ok_or_else(|| refused("not a file"))?
}

fn local(path: &Path) -> Option<pa_vfs::Result<Arc<dyn ByteSource>>> {
    let (dir, name) = (path.parent()?, path.file_name()?.to_str()?);
    let open = || LocalFs::new(dir)?.open(&VfsPath::root().join(name)?);
    Some(open().map(Arc::from))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_path_and_its_url_are_the_same_file() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("Ёлка 1%.dsf");
        std::fs::write(&path, b"music").unwrap();
        let url = Url::from_file_path(&path).unwrap();
        for uri in [path.to_str().unwrap(), url.as_str()] {
            assert_eq!(open(uri).unwrap().size(), 5, "{uri}");
        }
    }

    #[test]
    fn what_cannot_be_opened() {
        for uri in ["edl://b", "", "file://", "/kinolune-no-such-dir/a.dsf"] {
            assert!(open(uri).is_err(), "{uri}");
        }
    }
}
