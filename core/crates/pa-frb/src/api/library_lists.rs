// SPDX-License-Identifier: MPL-2.0
//! Types of versions, collections and playlists (LIB-010) for Dart. The
//! calls are methods of [`CoreLibrary`](crate::api::library::CoreLibrary).

use pa_catalog as c;

/// A place a version can be played from (LIB-034).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreWay {
    pub file_id: i64,
    pub source_id: i64,
    /// Kind of the source: `local`, `kinolune`, `smb`…
    pub source_kind: String,
    /// Name the user gave the source.
    pub source_name: String,
    /// Path relative to the source root.
    pub rel_path: String,
    /// Absolute path for local sources.
    pub local_path: Option<String>,
}

impl From<c::Way> for CoreWay {
    fn from(w: c::Way) -> Self {
        Self {
            file_id: w.file_id,
            source_id: w.source_id,
            source_kind: w.source_kind,
            source_name: w.source_name,
            rel_path: w.rel_path,
            local_path: w.local_path,
        }
    }
}

/// One version of a movie or episode: a file (or a disc, a split file) that
/// plays the whole item.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreVersion {
    /// Id to pass to `set_default_version`.
    pub file_id: i64,
    /// `4K · HDR10 · Director's Cut`, else the release source or the file
    /// name (not translated: written in the release names).
    pub label: String,
    pub source_id: i64,
    /// Path relative to the source root.
    pub rel_path: String,
    /// Absolute path for local sources.
    pub local_path: Option<String>,
    pub size_bytes: i64,
    pub duration_ms: Option<i64>,
    /// `4K`, `1080p`, `720p`, `SD`, or as written in the name.
    pub resolution: Option<String>,
    pub hdr: Option<String>,
    pub edition: Option<String>,
    /// The version the item plays.
    pub is_default: bool,
    /// Why the player cannot play this version, as `CoreItem::unplayable`.
    pub unplayable: Option<String>,
    /// Where this very file is, the best way first: the version plays from
    /// it, and from the next one when it does not answer (LIB-034).
    pub ways: Vec<CoreWay>,
}

impl From<c::Version> for CoreVersion {
    fn from(v: c::Version) -> Self {
        Self {
            label: v.label(),
            unplayable: v.unplayable().map(|u| u.code().to_owned()),
            file_id: v.file_id,
            source_id: v.source_id,
            rel_path: v.rel_path,
            local_path: v.local_path,
            size_bytes: v.size_bytes,
            duration_ms: v.duration_ms,
            resolution: v.resolution,
            hdr: v.hdr,
            edition: v.edition,
            is_default: v.is_default,
            ways: v.ways.into_iter().map(Into::into).collect(),
        }
    }
}

/// A collection: the user's own or a TMDB one.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreCollection {
    pub id: i64,
    pub name: String,
    /// From provider metadata (`tmdb:collection:<id>`); not editable.
    pub is_external: bool,
    pub item_count: i64,
}

impl From<c::CollectionInfo> for CoreCollection {
    fn from(col: c::CollectionInfo) -> Self {
        Self {
            id: col.id,
            name: col.name,
            is_external: col.kind == c::CollectionKind::External,
            item_count: col.item_count,
        }
    }
}

/// A playlist (video, or audio for the music views).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CorePlaylist {
    pub id: i64,
    pub name: String,
    pub item_count: i64,
    pub updated_at_ms: i64,
    /// Audio playlists mirrored from a music server (MUS-012): the
    /// server's source name. Read-only in the app.
    pub server: Option<String>,
}

impl From<c::PlaylistInfo> for CorePlaylist {
    fn from(p: c::PlaylistInfo) -> Self {
        Self {
            id: p.id,
            name: p.name,
            item_count: p.item_count,
            updated_at_ms: p.updated_at_ms,
            server: p.server,
        }
    }
}
