// SPDX-License-Identifier: MPL-2.0
//! Deleting films at the server from the app (SRV-030): the app names the
//! media files, the server says what goes with them and deletes itself, to
//! its trash or for good.
//!
//! Only the owner signed in with a password may. A device that was let in
//! without one asks through the session its owner opened in this run of the
//! app ([`keep_owner`]): the owner types the password once.

use std::collections::BTreeSet;
use std::sync::{Arc, Mutex, PoisonError, Weak};

use pa_vfs::media_delete::{DeletionPlan, PlannedEntry, Reason};
use pa_vfs::{ErrorKind, MediaDeleter, VfsError, VfsPath};
use serde::Deserialize;

use crate::client::Client;
use crate::fs::ServerFs;
use crate::{Error, Result, vfs_error};

/// First minor version of the API that deletes.
const API_MINOR: u32 = 21;

/// Sessions of owners, as long as somebody else holds them.
static OWNERS: Mutex<Vec<Weak<Client>>> = Mutex::new(Vec::new());

/// Lets deletions at the server of `owner` go through this session when the
/// source itself is signed in without the right. Ends with the last `Arc`.
pub fn keep_owner(owner: &Arc<Client>) {
    let mut all = OWNERS.lock().unwrap_or_else(PoisonError::into_inner);
    all.retain(|c| c.strong_count() > 0);
    all.push(Arc::downgrade(owner));
}

/// The sessions owners opened at the server of `client`, the latest first.
pub(crate) fn owners_of(client: &Client) -> Vec<Arc<Client>> {
    let all = OWNERS.lock().unwrap_or_else(PoisonError::into_inner);
    let mut all: Vec<Arc<Client>> = all.iter().filter_map(Weak::upgrade).collect();
    all.retain(|o| o.same_server(client));
    all.reverse();
    all
}

#[derive(Debug, Clone, Deserialize)]
pub(crate) struct PlanEntry {
    library_id: i64,
    path: String,
    folder: bool,
    size: u64,
    reason: String,
}

#[derive(Debug, Clone, Deserialize)]
pub(crate) struct Plan {
    entries: Vec<PlanEntry>,
    blocked: Option<String>,
}

impl Client {
    /// Sends `body` to `path` with this session, or, when it may not, with
    /// one the owner of the same server opened.
    fn as_owner<T: serde::de::DeserializeOwned>(
        &self,
        path: &str,
        body: &serde_json::Value,
    ) -> Result<T> {
        let refused = match self.post_json(path, body) {
            Err(Error::Forbidden(m)) => Error::Forbidden(m),
            Err(Error::NotFound(m)) => {
                let api = self.health()?.api;
                return Err(if api.minor < API_MINOR {
                    Error::Incompatible("the server is too old to delete".into())
                } else {
                    Error::NotFound(m)
                });
            }
            r => return r,
        };
        for owner in owners_of(self) {
            match owner.post_json(path, body) {
                // Signed out or not the owner after all: the next one.
                Err(Error::Forbidden(_) | Error::Unauthorized(_)) => {}
                r => return r,
            }
        }
        Err(refused)
    }

    /// Whether both talk to one server, as its certificate proves it; what a
    /// server says of itself is not asked, another one could say the same.
    fn same_server(&self, other: &Self) -> bool {
        match (&self.pinned, &other.pinned) {
            (Some(a), Some(b)) => a == b,
            (None, None) => self.address() == other.address(),
            _ => false,
        }
    }

    pub(crate) fn plan_deletion(&self, files: &[i64]) -> Result<Plan> {
        self.as_owner(
            "/api/v1/deletions/plan",
            &serde_json::json!({ "files": files }),
        )
    }

    pub(crate) fn delete_files(&self, files: &[i64], permanent: bool) -> Result<()> {
        self.as_owner::<serde::de::IgnoredAny>(
            "/api/v1/deletions",
            &serde_json::json!({ "files": files, "permanent": permanent }),
        )
        .map(|_| ())
    }
}

/// Something in the trash of a server.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct TrashItem {
    pub library_id: i64,
    /// Id inside the trash of that library.
    pub id: String,
    /// Where it was, inside the library.
    pub path: String,
    pub folder: bool,
    pub deleted_ms: i64,
    pub expires_ms: i64,
}

/// A film in the trash with what went with it: one thing for a person.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TrashedFilm {
    pub film: TrashItem,
    /// Its subtitles and pictures.
    pub with: Vec<TrashItem>,
}

/// Deleted together: one request takes less.
const TOGETHER_MS: u64 = 60_000;

/// Puts subtitles and pictures with their film, what was deleted last first.
fn films(items: Vec<TrashItem>) -> Vec<TrashedFilm> {
    let extra = |i: &TrashItem| {
        let name = i.path.rsplit('/').next().unwrap_or_default();
        !i.folder && pa_vfs::media_delete::is_accessory(name)
    };
    let (extras, films): (Vec<_>, Vec<_>) = items.into_iter().partition(extra);
    let mut out: Vec<TrashedFilm> = films
        .into_iter()
        .map(|film| TrashedFilm {
            film,
            with: Vec::new(),
        })
        .collect();
    for i in extras {
        let of = out.iter_mut().find(|f| {
            let path = &f.film.path;
            let name = path.rfind('/').map_or(0, |at| at + 1);
            let stem = path[name..].rfind('.').map_or(path.len(), |at| name + at);
            !f.film.folder
                && f.film.library_id == i.library_id
                && f.film.deleted_ms.abs_diff(i.deleted_ms) < TOGETHER_MS
                && i.path
                    .strip_prefix(&path[..stem])
                    .is_some_and(|rest| rest.starts_with(['.', '-', '_']))
        });
        match of {
            Some(f) => f.with.push(i),
            None => out.push(TrashedFilm {
                film: i,
                with: Vec::new(),
            }),
        }
    }
    out.sort_by_key(|f| std::cmp::Reverse(f.film.deleted_ms));
    out
}

impl Client {
    /// The trash of the server, for its owner; `None` for a server that does
    /// not delete yet.
    pub fn trash(&self) -> Result<Option<Vec<TrashedFilm>>> {
        match self.get_json("/api/v1/deletions") {
            Ok(items) => Ok(Some(films(items))),
            Err(Error::NotFound(_)) => Ok(None),
            Err(e) => Err(e),
        }
    }

    /// Brings `id` of the trash of `library` back to where it was.
    ///
    /// # Errors
    ///
    /// `Status(409)` when there is such a file again.
    pub fn restore_trashed(&self, library: i64, id: &str) -> Result<()> {
        let url = self.trash_url(library, id) + "/restore";
        self.done(&|h| h.post(&url))
    }

    /// Deletes `id` of the trash of `library` for good.
    pub fn purge_trashed(&self, library: i64, id: &str) -> Result<()> {
        let url = self.trash_url(library, id);
        self.done(&|h| h.delete(&url))
    }

    fn trash_url(&self, library: i64, id: &str) -> String {
        self.url(&format!(
            "/api/v1/deletions/{library}/{}",
            crate::client::encode(id)
        ))
    }
}

impl ServerFs {
    /// Ids at the server of the media files at `files`.
    fn ids(&self, files: &[VfsPath]) -> pa_vfs::Result<Vec<i64>> {
        let mut ids = BTreeSet::new();
        for path in files {
            ids.insert(self.media_id(path)?.ok_or_else(|| {
                VfsError::new(
                    ErrorKind::Unsupported,
                    format!("{path}: not a media file of the server"),
                )
            })?);
        }
        Ok(ids.into_iter().collect())
    }
}

impl MediaDeleter for ServerFs {
    fn plan(&self, files: &[VfsPath]) -> pa_vfs::Result<Option<DeletionPlan>> {
        let ids = self.ids(files)?;
        let plan = self
            .client()
            .plan_deletion(&ids)
            .map_err(|e| vfs_error(&e))?;
        if plan.blocked.is_some() {
            return Ok(None);
        }
        let mut entries = Vec::with_capacity(plan.entries.len());
        for e in plan.entries {
            let path = self.place(e.library_id, &e.path)?.ok_or_else(|| {
                VfsError::new(ErrorKind::Other, "a library that is not listed".to_owned())
            })?;
            entries.push(PlannedEntry {
                path,
                is_dir: e.folder,
                reason: match e.reason.as_str() {
                    "satellite" => Reason::Satellite,
                    "folder" => Reason::EmptyFolder,
                    _ => Reason::Media,
                },
                size: e.size,
            });
        }
        Ok(Some(DeletionPlan { entries }))
    }

    fn delete(&self, files: &[VfsPath], permanent: bool) -> pa_vfs::Result<()> {
        let ids = self.ids(files)?;
        self.client()
            .delete_files(&ids, permanent)
            .map_err(|e| vfs_error(&e))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn item(id: &str, path: &str, deleted_ms: i64) -> TrashItem {
        TrashItem {
            library_id: 1,
            id: id.into(),
            path: path.into(),
            folder: !path.contains(".m") && !path.contains(".s"),
            deleted_ms,
            expires_ms: 0,
        }
    }

    #[test]
    fn a_film_in_the_trash_keeps_its_subtitles() {
        let got = films(vec![
            item("a", "Dune.2021.mkv", 1_000),
            item("b", "Dune.2021.ru.srt", 1_005),
            item("c", "Dune.2021.srt", 500_000),
            item("d", "Heat (1995)", 2_000),
            item("e", "Season.1/Dark", 3_000),
        ]);
        let ids: Vec<_> = got
            .iter()
            .map(|f| {
                let with: Vec<_> = f.with.iter().map(|w| w.id.as_str()).collect();
                (f.film.id.as_str(), with)
            })
            .collect();
        assert_eq!(
            ids,
            [
                ("c", vec![]),
                ("e", vec![]),
                ("d", vec![]),
                ("a", vec!["b"])
            ]
        );
    }
}
