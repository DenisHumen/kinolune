// SPDX-License-Identifier: MPL-2.0
//! Setting up and running the own server from the app (SRV-021): the
//! folders of the server inside its allowed roots, its libraries (create,
//! rename, remove, rescan) and their state. Every call needs the owner (an
//! administrator signed in with a password, [`Client::setup`] or
//! [`Client::login`]); the server answers 403 otherwise.
//!
//! The server never lists anything outside its roots (`..` and links that
//! lead out are refused, SRV-005); the app only shows what it gets.

use reqwest::StatusCode;
use reqwest::header::CONTENT_TYPE;
use serde::{Deserialize, Serialize};

use crate::client::{encode, read_json, status_error};
use crate::{Client, Error, Result};

/// What a library holds (`content` of the server).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Content {
    /// Movies, shows, anime: recognized and matched with providers.
    #[default]
    Video,
    /// Music: tags are read.
    Music,
    /// Own videos: never recognized, never sent to a provider.
    Personal,
    /// A kind of a newer server.
    #[serde(other)]
    Other,
}

/// A folder on the server.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct Folder {
    pub name: String,
    /// Absolute path on the server.
    pub path: String,
}

/// The folders inside a folder of the server.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct FolderListing {
    /// The folder (canonical).
    pub path: String,
    /// Its parent while still inside a root.
    #[serde(default)]
    pub parent: Option<String>,
    /// Folders in it, by name.
    #[serde(default)]
    pub folders: Vec<Folder>,
    /// More than the listing holds.
    #[serde(default)]
    pub truncated: bool,
}

#[derive(Deserialize)]
struct Roots {
    roots: Vec<Folder>,
}

/// A library as the owner sees it.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct LibraryInfo {
    pub id: i64,
    pub name: String,
    /// Folder on the server.
    #[serde(default)]
    pub path: Option<String>,
    #[serde(default)]
    pub content: Content,
    /// `api` (can be changed here) or `config` (the server's config file:
    /// read-only).
    #[serde(default)]
    pub managed: String,
    /// Media files in it.
    #[serde(default)]
    pub files: u64,
    /// When its last scan ended (ms since the epoch).
    #[serde(default)]
    pub last_scan_finished_ms: Option<i64>,
    #[serde(default)]
    pub last_error: Option<String>,
}

impl LibraryInfo {
    /// Created from an app: can be renamed and removed there.
    pub fn editable(&self) -> bool {
        self.managed != "config"
    }
}

/// A running scan (`scan` of the status).
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct ScanState {
    #[serde(default)]
    pub library_id: Option<i64>,
    /// `connecting`, `listing`, `analyzing`, `recognizing`, `finishing`.
    #[serde(default)]
    pub stage: String,
    #[serde(default)]
    pub files_found: u64,
    #[serde(default)]
    pub processed: u64,
    #[serde(default)]
    pub total: Option<u64>,
}

/// The libraries and what the server does with them now.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct LibrariesStatus {
    pub libraries: Vec<LibraryInfo>,
    #[serde(default)]
    pub scan: Option<ScanState>,
    #[serde(default)]
    pub queued_scans: u64,
    /// Metadata from providers is on.
    #[serde(default)]
    pub metadata_enabled: bool,
}

/// A library to create.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct NewLibrary {
    pub name: String,
    /// Absolute folder on the server, inside a root.
    pub path: String,
    pub content: Content,
}

impl Client {
    /// The folders libraries may be created in.
    pub fn folder_roots(&self) -> Result<Vec<Folder>> {
        Ok(self.get_json::<Roots>("/api/v1/folders/roots")?.roots)
    }

    /// The folders inside `path` (absolute, inside a root).
    ///
    /// # Errors
    ///
    /// [`Error::Forbidden`] for a path outside the roots,
    /// [`Error::NotFound`] for a folder that does not exist.
    pub fn folders(&self, path: &str) -> Result<FolderListing> {
        self.get_json(&format!("/api/v1/folders?path={}", encode(path)))
    }

    /// The libraries with the state of scans.
    pub fn libraries_status(&self) -> Result<LibrariesStatus> {
        self.get_json("/api/v1/libraries/status")
    }

    /// Creates a library; the server scans it at once.
    pub fn create_library(&self, library: &NewLibrary) -> Result<LibraryInfo> {
        let url = self.url("/api/v1/libraries");
        let body = serde_json::to_string(library).map_err(|e| Error::Decode(e.to_string()))?;
        read_json(self.send(&|h| {
            h.post(&url)
                .header(CONTENT_TYPE, "application/json")
                .body(body.clone())
        })?)
    }

    /// Renames library `id` or changes what it holds.
    pub fn update_library(
        &self,
        id: i64,
        name: Option<&str>,
        content: Option<Content>,
    ) -> Result<LibraryInfo> {
        let url = self.url(&format!("/api/v1/libraries/{id}"));
        let mut body = serde_json::Map::new();
        if let Some(name) = name {
            body.insert("name".into(), name.into());
        }
        if let Some(content) = content {
            body.insert(
                "content".into(),
                serde_json::to_value(content).map_err(|e| Error::Decode(e.to_string()))?,
            );
        }
        let body = serde_json::Value::Object(body).to_string();
        read_json(self.send(&|h| {
            h.patch(&url)
                .header(CONTENT_TYPE, "application/json")
                .body(body.clone())
        })?)
    }

    /// Removes library `id` from the server (its files stay on disk).
    pub fn delete_library(&self, id: i64) -> Result<()> {
        let url = self.url(&format!("/api/v1/libraries/{id}"));
        let response = self.send(&|h| h.delete(&url))?;
        if response.status().is_success() {
            Ok(())
        } else {
            Err(status_error(response))
        }
    }

    /// Scans library `id` again (`None`: every library).
    pub fn rescan(&self, id: Option<i64>) -> Result<()> {
        let url = match id {
            Some(id) => self.url(&format!("/api/v1/libraries/{id}/scan")),
            None => self.url("/api/v1/libraries/scan"),
        };
        let response = self.send(&|h| h.post(&url))?;
        match response.status() {
            s if s.is_success() || s == StatusCode::ACCEPTED => Ok(()),
            _ => Err(status_error(response)),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bodies() {
        let lib = NewLibrary {
            name: "Фильмы".into(),
            path: "/media/movies".into(),
            content: Content::Video,
        };
        assert_eq!(
            serde_json::to_value(&lib).unwrap(),
            serde_json::json!({"name": "Фильмы", "path": "/media/movies", "content": "video"})
        );
        let status: LibrariesStatus = serde_json::from_value(serde_json::json!({
            "libraries": [{"id": 1, "name": "Music", "path": "/m", "kind": "local",
                "content": "music", "managed": "config", "files": 3,
                "last_scan_finished_ms": null, "last_error": null}],
            "scan": {"library_id": 1, "stage": "listing", "files_found": 2,
                "processed": 1, "total": null},
            "queued_scans": 0, "metadata": null, "last_metadata": null,
            "metadata_enabled": true, "new_field": 1
        }))
        .unwrap();
        assert_eq!(status.libraries[0].content, Content::Music);
        assert!(!status.libraries[0].editable());
        assert_eq!(status.scan.unwrap().files_found, 2);
        let odd: LibraryInfo =
            serde_json::from_value(serde_json::json!({"id": 2, "name": "x", "content": "3d"}))
                .unwrap();
        assert_eq!(odd.content, Content::Other);
        assert!(odd.editable());
    }
}
