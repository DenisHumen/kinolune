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
        let owners: Vec<Arc<Client>> = OWNERS
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .iter()
            .filter_map(Weak::upgrade)
            .collect();
        for owner in owners.iter().rev() {
            if owner.same_server(self) {
                match owner.post_json(path, body) {
                    // Signed out or not the owner after all: the next one.
                    Err(Error::Forbidden(_) | Error::Unauthorized(_)) => {}
                    r => return r,
                }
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
    fn look_again(&self) {
        self.refresh();
    }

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
