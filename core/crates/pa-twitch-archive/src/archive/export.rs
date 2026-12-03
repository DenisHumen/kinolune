// SPDX-License-Identifier: MPL-2.0
//! Export of a saved stream for TwitchDownloader (TWI-028).
//!
//! A saved file leaves the library as TwitchDownloader keeps a VOD: the
//! video and a chat JSON `<stem>.json` in TwitchDownloader's format
//! (`FileInfo`, `streamer`, `video` with `chapters`, `comments`). The
//! JSON carries everything that is not in the video: title, date, length,
//! channel, chapters with their games, and the chat (the messages of our
//! `.chat.json.gz` or of the imported file, as they are). Without a chat
//! the JSON still goes out with no comments: it holds the metadata. The
//! cover goes beside as `<stem>-thumb.<ext>`.
//!
//! The folder imports back ([`super::library::import_dir`]) with the same
//! title, date, chapters and chat, also after the VOD is gone from Twitch.

use std::fs;
use std::io::Read;
use std::path::{Path, PathBuf};

use pa_library::rusqlite::Connection;
use pa_library::twitch::AssetKind;
use serde_json::{Map, Value, json};

use super::library::{Entry, LibraryError, entries};

/// TwitchDownloader chat format version written (its `FileInfo.Version`).
const FILE_VERSION: (u32, u32, u32) = (1, 4, 0);

/// What [`export_twitch_downloader`] wrote.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ExportReport {
    pub video: PathBuf,
    /// `<stem>.json`.
    pub chat: PathBuf,
    pub thumbnail: Option<PathBuf>,
    /// Chat messages written.
    pub comments: usize,
    pub chapters: usize,
}

/// Exports the saved file `asset_id` into the folder `dest` (created if
/// needed) for TwitchDownloader. An existing video of the same size is
/// kept, other files are replaced. `dest` must not be the folder of the
/// file itself.
pub fn export_twitch_downloader(
    conn: &Connection,
    asset_id: i64,
    dest: &Path,
    now_ms: i64,
) -> Result<ExportReport, LibraryError> {
    let entry = entries(conn, None)?
        .into_iter()
        .find(|e| e.asset_id == asset_id)
        .ok_or_else(|| LibraryError::Invalid(format!("saved file {asset_id} not found")))?;
    let io = |what: &str, e: std::io::Error| LibraryError::Invalid(format!("{what}: {e}"));
    fs::create_dir_all(dest).map_err(|e| io("folder", e))?;
    let src_dir = entry.path.parent().unwrap_or_else(|| Path::new(""));
    if same_dir(src_dir, dest) {
        return Err(LibraryError::Invalid(
            "export folder is the folder of the file".to_owned(),
        ));
    }
    let name = entry
        .path
        .file_name()
        .ok_or_else(|| LibraryError::Invalid("file without a name".to_owned()))?;
    let stem = entry
        .path
        .file_stem()
        .map_or_else(String::new, |s| s.to_string_lossy().into_owned());

    // The chat first: a broken chat file stops before gigabytes are copied.
    let chat = match &entry.chat_path {
        Some(p) => Some(read_chat(p).map_err(|e| io("chat", e))?),
        None => None,
    };
    let doc = td_document(&entry, chat, now_ms);
    let comments = doc["comments"].as_array().map_or(0, Vec::len);
    let chapters = doc["video"]["chapters"].as_array().map_or(0, Vec::len);

    let video = dest.join(name);
    let same_size = fs::metadata(&video)
        .ok()
        .zip(fs::metadata(&entry.path).ok())
        .is_some_and(|(a, b)| a.len() == b.len());
    if !same_size {
        let part = dest.join(format!("{}.part", name.to_string_lossy()));
        fs::copy(&entry.path, &part).map_err(|e| io("video", e))?;
        fs::rename(&part, &video).map_err(|e| io("video", e))?;
    }

    let chat_out = dest.join(format!("{stem}.json"));
    let bytes = serde_json::to_vec(&doc).map_err(|e| LibraryError::Invalid(e.to_string()))?;
    let part = dest.join(format!("{stem}.json.part"));
    fs::write(&part, bytes).map_err(|e| io("chat", e))?;
    fs::rename(&part, &chat_out).map_err(|e| io("chat", e))?;

    let thumbnail = match &entry.thumbnail_path {
        Some(t) => {
            let ext = t
                .extension()
                .map_or_else(|| "jpg".to_owned(), |e| e.to_string_lossy().to_lowercase());
            let out = dest.join(format!("{stem}-thumb.{ext}"));
            fs::copy(t, &out).map_err(|e| io("thumbnail", e))?;
            Some(out)
        }
        None => None,
    };

    Ok(ExportReport {
        video,
        chat: chat_out,
        thumbnail,
        comments,
        chapters,
    })
}

fn same_dir(a: &Path, b: &Path) -> bool {
    match (a.canonicalize(), b.canonicalize()) {
        (Ok(a), Ok(b)) => a == b,
        _ => a == b,
    }
}

/// A chat file: JSON, or gzip-packed JSON.
fn read_chat(path: &Path) -> std::io::Result<Value> {
    let raw = fs::read(path)?;
    let bytes = if raw.starts_with(&[0x1f, 0x8b]) {
        let mut out = Vec::new();
        flate2::read::GzDecoder::new(raw.as_slice()).read_to_end(&mut out)?;
        out
    } else {
        raw
    };
    serde_json::from_slice(&bytes).map_err(std::io::Error::other)
}

/// A Twitch id as TwitchDownloader keeps it: a number when it is one.
fn id_value(id: &str) -> Value {
    id.parse::<u64>().map_or_else(|_| json!(id), |n| json!(n))
}

/// The TwitchDownloader document of `entry`: the chat's own fields kept,
/// `streamer` and `video` filled from the library.
fn td_document(entry: &Entry, chat: Option<Value>, now_ms: i64) -> Value {
    let mut doc = match chat {
        Some(Value::Object(m)) => m,
        _ => Map::new(),
    };
    let now = pa_twitch::format_rfc3339_ms(now_ms);
    let (major, minor, patch) = FILE_VERSION;
    let created = doc
        .get("FileInfo")
        .and_then(|f| f.get("CreatedAt"))
        .cloned()
        .unwrap_or_else(|| json!(now));
    doc.insert(
        "FileInfo".to_owned(),
        json!({
            "Version": {"Major": major, "Minor": minor, "Patch": patch},
            "CreatedAt": created,
            "UpdatedAt": now,
        }),
    );
    let login = entry.login.clone().unwrap_or_default();
    let name = entry
        .display_name
        .clone()
        .unwrap_or_else(|| login.clone());
    doc.insert(
        "streamer".to_owned(),
        json!({"name": name, "id": id_value(&entry.user_id), "login": login}),
    );

    let mut video = match doc.remove("video") {
        Some(Value::Object(m)) => m,
        _ => Map::new(),
    };
    let id = match entry.kind {
        AssetKind::Clip => entry.clip_slug.clone(),
        _ => entry.video_id.clone().or_else(|| entry.stream_id.clone()),
    };
    if let Some(id) = id {
        video.insert("id".to_owned(), json!(id));
    }
    if entry.kind == AssetKind::Recording && entry.video_id.is_none() {
        video.insert("kind".to_owned(), json!("live_recording"));
    }
    video.insert("title".to_owned(), json!(entry.title));
    if let Some(at) = entry.recorded_at_ms {
        video.insert(
            "created_at".to_owned(),
            json!(pa_twitch::format_rfc3339_ms(at)),
        );
    }
    video.insert("user_id".to_owned(), json!(entry.user_id));
    video.insert("user_name".to_owned(), json!(name));
    if let Some(d) = entry.duration_ms {
        let secs = d as f64 / 1000.0;
        video.entry("start".to_owned()).or_insert(json!(0));
        video.insert("end".to_owned(), json!(secs));
        video.insert("length".to_owned(), json!(secs));
    }
    if let Some(g) = entry.games.first().and_then(|g| g.name.clone()) {
        video.insert("game".to_owned(), json!(g));
    }
    let chapters: Vec<Value> = entry
        .chapter_list
        .iter()
        .enumerate()
        .map(|(i, c)| {
            let end = c.end_ms.or(entry.duration_ms).unwrap_or(c.start_ms);
            let name = c.name.clone().unwrap_or_default();
            json!({
                "id": format!("{}", i + 1),
                "startMilliseconds": c.start_ms,
                "lengthMilliseconds": end.saturating_sub(c.start_ms),
                "_type": "GAME_CHANGE",
                "description": name,
                "subDescription": "",
                "thumbnailUrl": "",
                "gameId": c.game_id,
                "gameDisplayName": name,
                "gameBoxArtUrl": c.box_art_url.clone().unwrap_or_default(),
            })
        })
        .collect();
    video.insert("chapters".to_owned(), Value::Array(chapters));
    doc.insert("video".to_owned(), Value::Object(video));
    doc.entry("comments".to_owned()).or_insert(json!([]));
    doc.entry("embeddedData".to_owned()).or_insert(Value::Null);
    Value::Object(doc)
}
