// SPDX-License-Identifier: MPL-2.0
//! TWI-028: a saved stream keeps everything together and offline — the
//! library gives the offline player the chapters, the chat file and the
//! cover of a saved file; the export for TwitchDownloader carries title,
//! date, chapters and chat, and importing it back gives the same. Made-up
//! files only: no Twitch, no FFmpeg.

#![cfg(all(pa_twitch_archive, pa_twitch_native))]

use std::fs;
use std::io::{Read, Write};
use std::path::Path;

use pa_library::twitch::AssetKind;
use pa_twitch_archive::export::export_twitch_downloader;
use pa_twitch_archive::library::{self, Entry, import_dir};
use serde_json::json;

const NOW: i64 = 1_800_000_000_000;

fn write(path: &Path, bytes: &[u8]) {
    fs::create_dir_all(path.parent().unwrap()).unwrap();
    fs::write(path, bytes).unwrap();
}

fn write_gz(path: &Path, v: &serde_json::Value) {
    let mut gz = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::fast());
    gz.write_all(&serde_json::to_vec(v).unwrap()).unwrap();
    write(path, &gz.finish().unwrap());
}

/// A TwitchDownloader chat JSON with two chapters and `comments` lines.
fn tdl_chat(video_id: &str, comments: usize) -> serde_json::Value {
    json!({
        "FileInfo": {"Version": {"Major": 1, "Minor": 4, "Patch": 0}},
        "streamer": {"name": "MadeUpStreamer", "id": 4040},
        "video": {
            "title": "Practice run: all bosses",
            "id": video_id,
            "created_at": "2026-11-12T18:00:00Z",
            "start": 0, "end": 10800, "length": 10800,
            "viewCount": 12,
            "chapters": [
                {"id": "c1", "startMilliseconds": 0, "lengthMilliseconds": 3_600_000,
                 "_type": "GAME_CHANGE", "gameId": "512953", "gameDisplayName": "Elden Ring"},
                {"id": "c2", "startMilliseconds": 3_600_000, "lengthMilliseconds": 7_200_000,
                 "_type": "GAME_CHANGE", "gameId": "1159690097", "gameDisplayName": "Hades II"}
            ]
        },
        "comments": (0..comments).map(|i| json!({
            "_id": format!("m{i}"),
            "created_at": "2026-11-12T18:00:00Z",
            "content_offset_seconds": 10 + i * 60,
            "commenter": {"display_name": "Viewer", "_id": "9", "name": "viewer"},
            "message": {"body": format!("hi {i}"), "fragments": [{"text": format!("hi {i}"), "emoticon": null}]}
        })).collect::<Vec<_>>(),
        "embeddedData": null
    })
}

/// What the offline player shows of a saved file.
fn shown(e: &Entry) -> serde_json::Value {
    json!({
        "title": e.title,
        "user": e.user_id,
        "login": e.login,
        "video": e.video_id,
        "at": e.recorded_at_ms,
        "duration": e.duration_ms,
        "chat": e.has_chat,
        "chapters": e.chapter_list.iter().map(|c| json!([c.start_ms, c.end_ms, c.game_id, c.name])).collect::<Vec<_>>(),
    })
}

fn chat_lines(path: &Path) -> Vec<(f64, String)> {
    let raw = fs::read(path).unwrap();
    let bytes = if raw.starts_with(&[0x1f, 0x8b]) {
        let mut out = Vec::new();
        flate2::read::GzDecoder::new(raw.as_slice())
            .read_to_end(&mut out)
            .unwrap();
        out
    } else {
        raw
    };
    let v: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
    v["comments"]
        .as_array()
        .unwrap()
        .iter()
        .map(|c| {
            (
                c["content_offset_seconds"].as_f64().unwrap(),
                c["message"]["body"].as_str().unwrap().to_owned(),
            )
        })
        .collect()
}

#[test]
fn imported_twitch_downloader_vod_has_chat_chapters_and_cover_for_the_player() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("TwitchDownloader");
    write(&root.join("777000111.mp4"), b"video");
    write(&root.join("777000111.jpg"), b"cover");
    write_gz(&root.join("777000111.json.gz"), &tdl_chat("777000111", 3));

    let mut conn = pa_library::open_in_memory().unwrap();
    import_dir(&mut conn, &root, "TwitchDownloader", "import", None, NOW).unwrap();
    let e = &library::entries(&conn, Some(AssetKind::Vod)).unwrap()[0];
    assert_eq!(
        e.chat_path.as_deref(),
        Some(root.join("777000111.json.gz").as_path())
    );
    assert_eq!(
        e.thumbnail_path.as_deref(),
        Some(root.join("777000111.jpg").as_path())
    );
    assert_eq!(
        shown(e)["chapters"],
        json!([
            [0, 3_600_000, "512953", "Elden Ring"],
            [3_600_000, 10_800_000, "1159690097", "Hades II"]
        ])
    );

    // The chat file gone from disk: no chat, the video still plays.
    fs::remove_file(root.join("777000111.json.gz")).unwrap();
    let e = &library::entries(&conn, Some(AssetKind::Vod)).unwrap()[0];
    assert!(!e.has_chat && e.chat_path.is_none());
}

#[test]
fn own_download_cover_and_chapters_past_the_end_of_a_part() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("twitch");
    let base = "2026-11-12 Run [v777000333]";
    write(&root.join(format!("{base}.mkv")), b"mkv");
    write(&root.join(format!("{base}-thumb.jpg")), b"jpg");
    fs::write(
        root.join(format!("{base}.info.json")),
        serde_json::to_vec(&json!({
            "format": "kinolune.twitch.vod/1",
            "video": {"id": "777000333", "user_id": "4040", "user_login": "made_up_streamer",
                      "title": "Run", "created_at": "2026-11-12T18:00:00Z", "type": "archive"},
            "chapters": [
                {"start_ms": 0, "end_ms": 1_000_000, "title": "Elden Ring", "game_id": "512953"},
                {"start_ms": 5_000_000, "title": "Hades II", "game_id": "1159690097"}
            ],
            "file": {"name": format!("{base}.mkv"), "duration_ms": 3_600_000},
        }))
        .unwrap(),
    )
    .unwrap();
    let mut conn = pa_library::open_in_memory().unwrap();
    import_dir(&mut conn, &root, "Twitch", "desktop", None, NOW).unwrap();
    let e = &library::entries(&conn, None).unwrap()[0];
    assert_eq!(
        e.thumbnail_path.as_deref(),
        Some(root.join(format!("{base}-thumb.jpg")).as_path())
    );
    // The second chapter starts after the end of the file.
    assert_eq!(e.chapter_list.len(), 1);
    assert_eq!(e.chapter_list[0].name.as_deref(), Some("Elden Ring"));
}

#[test]
fn export_for_twitch_downloader_imports_back_the_same() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("TwitchDownloader");
    write(&root.join("777000111.mp4"), b"video bytes");
    write(&root.join("777000111.png"), b"cover");
    write_gz(&root.join("777000111.json.gz"), &tdl_chat("777000111", 4));
    let mut conn = pa_library::open_in_memory().unwrap();
    import_dir(&mut conn, &root, "TwitchDownloader", "import", None, NOW).unwrap();
    let before = library::entries(&conn, None).unwrap().remove(0);

    // Its own folder is refused.
    assert!(export_twitch_downloader(&conn, before.asset_id, &root, NOW).is_err());
    assert!(export_twitch_downloader(&conn, 999, &dir.path().join("x"), NOW).is_err());

    let out = dir.path().join("export");
    let r = export_twitch_downloader(&conn, before.asset_id, &out, NOW).unwrap();
    assert_eq!(r.video, out.join("777000111.mp4"));
    assert_eq!(fs::read(&r.video).unwrap(), b"video bytes");
    assert_eq!(r.chat, out.join("777000111.json"));
    assert_eq!(r.thumbnail, Some(out.join("777000111-thumb.png")));
    assert_eq!((r.comments, r.chapters), (4, 2));

    // TwitchDownloader's shape: plain JSON, numeric streamer id, chapters
    // in milliseconds, the messages as they were.
    let doc: serde_json::Value = serde_json::from_slice(&fs::read(&r.chat).unwrap()).unwrap();
    assert_eq!(doc["FileInfo"]["Version"]["Major"], 1);
    assert_eq!(doc["streamer"]["id"], 4040);
    assert_eq!(doc["video"]["id"], "777000111");
    assert_eq!(doc["video"]["created_at"], "2026-11-12T18:00:00Z");
    assert_eq!(doc["video"]["length"], 10800.0);
    assert_eq!(doc["video"]["viewCount"], 12, "unknown fields are kept");
    assert_eq!(doc["video"]["chapters"][1]["startMilliseconds"], 3_600_000);
    assert_eq!(doc["video"]["chapters"][1]["lengthMilliseconds"], 7_200_000);
    assert_eq!(doc["video"]["chapters"][1]["gameDisplayName"], "Hades II");
    assert_eq!(
        chat_lines(&r.chat),
        chat_lines(&root.join("777000111.json.gz"))
    );

    // Exporting again keeps the copied video and rewrites the rest.
    export_twitch_downloader(&conn, before.asset_id, &out, NOW).unwrap();

    // Another device (an empty library) imports the export: the same.
    let mut other = pa_library::open_in_memory().unwrap();
    let rep = import_dir(&mut other, &out, "export", "import", None, NOW).unwrap();
    assert_eq!(rep.added.len(), 1, "{rep:?}");
    let after = library::entries(&other, None).unwrap().remove(0);
    assert_eq!(shown(&after), shown(&before));
    assert_eq!(after.thumbnail_path, Some(out.join("777000111-thumb.png")));
    assert_eq!(
        chat_lines(after.chat_path.as_deref().unwrap()),
        chat_lines(before.chat_path.as_deref().unwrap())
    );
}

#[test]
fn recording_without_vod_exports_as_a_recording() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("twitch");
    let base = "2026-11-13 Late [s90001]";
    write(&root.join(format!("{base}.mkv")), b"mkv");
    fs::write(
        root.join(format!("{base}.info.json")),
        serde_json::to_vec(&json!({
            "format": "kinolune.twitch.live/1",
            "stream": {"stream_id": "90001", "user_id": "4040", "login": "made_up_streamer",
                       "display_name": "Made Up", "title": "Late", "started_at_ms": NOW},
            "file": {"name": format!("{base}.mkv"), "duration_ms": 7_200_000},
        }))
        .unwrap(),
    )
    .unwrap();
    write_gz(
        &root.join(format!("{base}.chat.json.gz")),
        &json!({"streamer": {"name": "Made Up", "id": "4040", "login": "made_up_streamer"},
                "video": {"id": "90001", "kind": "live_recording", "start": 0, "end": 7200},
                "comments": [{"_id": "a", "content_offset_seconds": 5.5,
                              "commenter": {"_id": "9", "name": "viewer", "display_name": "Viewer"},
                              "message": {"body": "gg", "fragments": []}}]}),
    );
    let mut conn = pa_library::open_in_memory().unwrap();
    import_dir(&mut conn, &root, "Twitch", "desktop", None, NOW).unwrap();
    let before = library::entries(&conn, None).unwrap().remove(0);
    assert_eq!(before.kind, AssetKind::Recording);

    let out = dir.path().join("export");
    let r = export_twitch_downloader(&conn, before.asset_id, &out, NOW).unwrap();
    assert_eq!(r.comments, 1);
    let mut other = pa_library::open_in_memory().unwrap();
    import_dir(&mut other, &out, "export", "import", None, NOW).unwrap();
    let after = library::entries(&other, None).unwrap().remove(0);
    assert_eq!(after.kind, AssetKind::Recording);
    assert_eq!(after.stream_id.as_deref(), Some("90001"));
    assert_eq!(after.title, "Late");
    assert_eq!(after.recorded_at_ms, Some(NOW));
    assert_eq!(
        chat_lines(after.chat_path.as_deref().unwrap()),
        vec![(5.5, "gg".to_owned())]
    );
}
