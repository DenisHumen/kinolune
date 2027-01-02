// SPDX-License-Identifier: MPL-2.0
//! Sending films from the app to the user's own server (SRV-037): in pieces,
//! going on from where a broken connection left them.
//!
//! Like deleting, it is the owner's: a device let in without a password sends
//! through the session its owner opened ([`crate::keep_owner`]).

use std::io::{Read as _, SeekFrom};
use std::time::{Duration, Instant};

use pa_vfs::files::{OnProgress, UploadData};
use pa_vfs::{ErrorKind, MediaReceiver, VfsError, VfsPath};
use reqwest::header::CONTENT_TYPE;
use serde::Deserialize;
use sha2::{Digest as _, Sha256};

use crate::client::{Client, encode, read_json};
use crate::fs::ServerFs;
use crate::{Error, Result, vfs_error};

/// Pieces grow on a fast line and shrink on a slow one, so that the progress
/// moves and no piece runs into the time a request may take.
const FIRST_PIECE: usize = 1 << 20;
const LEAST_PIECE: usize = 1 << 18;
const LARGEST_PIECE: usize = 8 << 20;
const QUICK: Duration = Duration::from_secs(1);
const SLOW: Duration = Duration::from_secs(5);
/// Read from each end of a file to tell it from others.
const KEY_BYTES: u64 = 1 << 20;
/// Another device sends the same film: how often to ask where it is now.
const MAX_MOVED: u32 = 20;

#[derive(Debug, Clone, Deserialize)]
struct State {
    received: u64,
    done: bool,
    #[serde(default)]
    path: Option<String>,
}

/// Where a file goes at the server.
struct Target<'a> {
    library: i64,
    key: String,
    path: &'a str,
    size: u64,
}

impl Target<'_> {
    fn url(&self, client: &Client) -> String {
        client.url(&format!(
            "/api/v1/libraries/{}/uploads/{}?path={}&size={}",
            self.library,
            self.key,
            encode(self.path),
            self.size
        ))
    }
}

impl Client {
    fn upload_state(&self, to: &Target<'_>) -> Result<State> {
        let url = to.url(self);
        read_json(self.send(&|h| h.get(&url))?)
    }

    fn upload_piece(&self, to: &Target<'_>, offset: u64, piece: &[u8]) -> Result<State> {
        let url = format!("{}&offset={offset}", to.url(self));
        read_json(self.send(&|h| {
            h.put(&url)
                .header(CONTENT_TYPE, "application/octet-stream")
                .body(piece.to_vec())
        })?)
    }

    fn upload_cancel(&self, to: &Target<'_>) -> Result<()> {
        let url = to.url(self);
        self.done(&|h| h.delete(&url))
    }
}

fn read_error(e: std::io::Error) -> VfsError {
    VfsError::from_io(e, "upload data")
}

/// What the server calls the file while it is not whole: the same for the
/// same file, whoever sends it.
fn key_of(data: &mut dyn UploadData, size: u64) -> pa_vfs::Result<String> {
    let mut hash = Sha256::new();
    hash.update(size.to_le_bytes());
    for at in [0, size.saturating_sub(KEY_BYTES)] {
        data.seek(SeekFrom::Start(at)).map_err(read_error)?;
        let mut end = Vec::new();
        data.take(KEY_BYTES)
            .read_to_end(&mut end)
            .map_err(read_error)?;
        hash.update(&end);
    }
    Ok(hash.finalize()[..16]
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect())
}

impl ServerFs {
    /// The library `path` is in, and the rest of it.
    fn library_of<'p>(&self, path: &'p VfsPath) -> pa_vfs::Result<(i64, &'p str)> {
        let inside = path.as_str().trim_start_matches('/');
        let (folder, rest) = inside.split_once('/').unwrap_or((inside, ""));
        self.library_at(folder)?
            .map(|id| (id, rest))
            .ok_or_else(|| {
                VfsError::new(
                    ErrorKind::NotFound,
                    format!("{folder}: no such library on the server"),
                )
            })
    }

    /// Asks with this session or, when it may not, with one of the owner.
    fn sender<T>(&self, ask: impl Fn(&Client) -> Result<T>) -> Result<(std::sync::Arc<Client>, T)> {
        let own = self.client();
        let refused = match ask(own) {
            Err(Error::Forbidden(m)) => Error::Forbidden(m),
            r => return r.map(|t| (std::sync::Arc::clone(own), t)),
        };
        for owner in crate::deletion::owners_of(own) {
            match ask(&owner) {
                Err(Error::Forbidden(_) | Error::Unauthorized(_)) => {}
                r => return r.map(|t| (owner, t)),
            }
        }
        Err(refused)
    }
}

impl MediaReceiver for ServerFs {
    fn receives(&self) -> pa_vfs::Result<bool> {
        let Some(library) = self.any_library()? else {
            return Ok(false);
        };
        let probe = Target {
            library,
            key: "0".repeat(32),
            path: "probe.mkv",
            size: 1,
        };
        match self.sender(|c| c.upload_state(&probe)) {
            Ok(_) => Ok(true),
            // Not the owner, a folder that cannot be written, an old server.
            Err(Error::Forbidden(_) | Error::NotFound(_) | Error::Status(405, _)) => Ok(false),
            Err(e) => Err(vfs_error(&e)),
        }
    }

    fn receive(
        &self,
        dir: &VfsPath,
        name: &str,
        data: &mut dyn UploadData,
        on_progress: OnProgress<'_>,
    ) -> pa_vfs::Result<VfsPath> {
        let full = dir.join(name)?;
        let (library, path) = self.library_of(&full)?;
        let size = data.seek(SeekFrom::End(0)).map_err(read_error)?;
        let to = Target {
            library,
            key: key_of(data, size)?,
            path,
            size,
        };
        let (client, mut state) = self
            .sender(|c| c.upload_state(&to))
            .map_err(|e| vfs_error(&e))?;
        let mut piece = FIRST_PIECE;
        let mut moved = 0;
        while !state.done {
            if !on_progress(state.received, size) {
                // The user does not want it, and nothing would show it.
                let _ = client.upload_cancel(&to);
                return Err(VfsError::new(ErrorKind::Cancelled, name.to_owned()));
            }
            let offset = state.received;
            data.seek(SeekFrom::Start(offset)).map_err(read_error)?;
            let mut bytes = Vec::with_capacity(piece);
            (&mut *data)
                .take(piece as u64)
                .read_to_end(&mut bytes)
                .map_err(read_error)?;
            if bytes.is_empty() && offset < size {
                return Err(VfsError::new(
                    ErrorKind::Other,
                    format!("{name}: became shorter while it was sent"),
                ));
            }
            let began = Instant::now();
            state = match client.upload_piece(&to, offset, &bytes) {
                Err(Error::Status(409, _)) if moved < MAX_MOVED => {
                    moved += 1;
                    client.upload_state(&to)
                }
                r => r,
            }
            .map_err(|e| vfs_error(&e))?;
            let took = began.elapsed();
            if took < QUICK {
                piece = (piece * 2).min(LARGEST_PIECE);
            } else if took > SLOW {
                piece = (piece / 2).max(LEAST_PIECE);
            }
        }
        on_progress(size, size);
        self.refresh();
        let there = state.path.unwrap_or_else(|| path.to_owned());
        self.place(library, &there)?
            .ok_or_else(|| VfsError::new(ErrorKind::NotFound, "the library is gone"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Cursor;

    #[test]
    fn the_key_tells_files_apart_and_not_names() {
        let key = |b: Vec<u8>| key_of(&mut Cursor::new(&b), b.len() as u64).unwrap();
        let film = vec![7u8; 3 << 20];
        let mut other = film.clone();
        *other.last_mut().unwrap() = 8;
        assert_eq!(key(film.clone()), key(film.clone()));
        assert_eq!(key(film.clone()).len(), 32);
        assert_ne!(key(film.clone()), key(other));
        assert_ne!(key(film), key(vec![7u8; 5]));
    }
}
