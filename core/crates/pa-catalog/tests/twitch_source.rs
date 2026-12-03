// SPDX-License-Identifier: MPL-2.0
//! TWI-015: sync keys and source selection for Twitch VODs and recordings.
//! A VOD started online on the phone continues on the TV from the file on
//! the server; a recording linked to its VOD shares the position with it.

use std::path::Path;

use pa_catalog::{Catalog, Reach, Route};
use pa_library::rusqlite::{Connection, params};
use pa_library::twitch::{self as lib, Asset, AssetKind};
use pa_model::{BroadcasterType, MediaKey, Streamer, Video, VideoAvailability, VideoType};

const HOUR: i64 = 3_600_000;
const NOW: i64 = 1_764_000_000_000;

fn vod(id: &str) -> MediaKey {
    MediaKey::TwitchVod {
        video_id: id.to_owned(),
    }
}

fn rec(id: &str) -> MediaKey {
    MediaKey::TwitchRecording {
        stream_id: id.to_owned(),
    }
}

fn open(dir: &Path, name: &str) -> (Catalog, Connection) {
    let path = dir.join(format!("{name}.db"));
    let cat = Catalog::open(&path).unwrap();
    let conn = Connection::open(&path).unwrap();
    (cat, conn)
}

fn source(conn: &Connection, id: i64, kind: &str, uri: &str) {
    conn.execute(
        "INSERT INTO sources (id, kind, name, uri, created_at_ms) VALUES (?1, ?2, ?3, ?4, 0)",
        params![id, kind, kind, uri],
    )
    .unwrap();
}

fn file(conn: &Connection, id: i64, source_id: i64, path: &str) {
    conn.execute(
        "INSERT INTO files (id, source_id, path, size_bytes, added_at_ms) VALUES (?1, ?2, ?3, 1, 0)",
        params![id, source_id, path],
    )
    .unwrap();
}

fn channel(conn: &Connection, t: BroadcasterType) {
    lib::upsert_streamer(
        conn,
        &Streamer {
            user_id: "100".into(),
            login: "streamer".into(),
            display_name: "Streamer".into(),
            broadcaster_type: t,
            description: None,
            avatar_url: None,
            offline_banner_url: None,
            last_seen_live_at_ms: None,
            updated_at_ms: NOW,
        },
        NOW,
    )
    .unwrap();
}

fn video(conn: &Connection, id: &str, published_at_ms: i64, availability: VideoAvailability) {
    lib::upsert_video(
        conn,
        &Video {
            video_id: id.into(),
            user_id: "100".into(),
            stream_id: Some("41000".into()),
            video_type: VideoType::Archive,
            title: "Stream".into(),
            published_at_ms,
            duration_ms: 3 * HOUR as u64,
            view_count: 1,
            thumbnail_url: None,
            is_sub_only: Some(false),
            availability,
        },
        NOW,
    )
    .unwrap();
}

fn asset(
    conn: &Connection,
    file_id: i64,
    kind: AssetKind,
    video: Option<&str>,
    stream: Option<&str>,
) {
    lib::add_asset(
        conn,
        &Asset {
            id: 0,
            file_id,
            kind,
            user_id: "100".into(),
            video_id: video.map(str::to_owned),
            stream_id: stream.map(str::to_owned),
            clip_slug: None,
            title: "Stream".into(),
            recorded_at_ms: None,
            duration_ms: None,
            quality: None,
            has_ads_marked: false,
            offset_rec_to_vod_ms: None,
            origin: "desktop".into(),
            created_at_ms: 0,
        },
        NOW,
    )
    .unwrap();
}

/// A TV: the user's server as a source (with a VOD it downloaded), an
/// SMB share with the same VOD, and an archive folder on the device.
fn tv_library(conn: &Connection, with_device_file: bool) {
    source(conn, 1, "kinolune", "https://kinolune.example:8420");
    source(conn, 2, "smb", "smb://nas.example/media");
    file(
        conn,
        10,
        1,
        "/Twitch/streamer [100]/2026/Stream [v2001].mkv",
    );
    file(conn, 11, 2, "/Twitch/Stream [v2001].mkv");
    // Another VOD whose id starts the same: not a match.
    file(
        conn,
        12,
        1,
        "/Twitch/streamer [100]/2026/Other [v20011].mkv",
    );
    if with_device_file {
        source(conn, 3, "twitch_archive", "file:///home/user/Twitch");
        file(conn, 13, 3, "/streamer [100]/2026/Stream [v2001].mkv");
        asset(conn, 13, AssetKind::Vod, Some("2001"), None);
    }
}

fn lan(_: i64, _: &str) -> Reach {
    Reach::Lan
}

#[test]
fn vod_started_online_on_the_phone_continues_from_the_server_file_on_the_tv() {
    let dir = tempfile::tempdir().unwrap();
    let (phone, _) = open(dir.path(), "phone");
    let (tv, tv_conn) = open(dir.path(), "tv");
    phone.enable_sync("phone").unwrap();
    tv.enable_sync("tv").unwrap();
    tv_library(&tv_conn, false);

    // The phone plays the VOD online and reports its position.
    let key = vod("2001");
    let phone_sources = phone.twitch_sources(&key, &lan, NOW).unwrap();
    assert_eq!(phone_sources.len(), 1);
    assert_eq!(phone_sources[0].route, Route::Online);
    let watched_to = 5_025_340;
    phone
        .save_twitch_progress(&key, watched_to, 3 * HOUR, NOW, false)
        .unwrap();
    for op in phone.pending_ops(64).unwrap() {
        tv.apply_remote(&op).unwrap();
    }

    // The TV picks the server's file in the home network and resumes.
    let sources = tv.twitch_sources(&key, &lan, NOW).unwrap();
    let first = &sources[0];
    assert_eq!(first.route, Route::Lan);
    assert!(first.on_server);
    assert_eq!(first.play_key, key);
    assert_eq!(
        first.rel_path.as_deref(),
        Some("Twitch/streamer [100]/2026/Stream [v2001].mkv")
    );
    let resume = tv.twitch_resume(&key).unwrap().expect("synced position");
    assert_eq!(resume.from, key);
    let at = first.position_ms(resume.position_ms).unwrap();
    assert!(
        at.abs_diff(watched_to as u64) <= 2_000,
        "{at} vs {watched_to}"
    );
}

#[test]
fn sources_are_ordered_device_lan_remote_online() {
    let dir = tempfile::tempdir().unwrap();
    let (tv, conn) = open(dir.path(), "tv");
    tv_library(&conn, true);
    let key = vod("2001");

    let routes = |reach: &dyn Fn(i64, &str) -> Reach| {
        tv.twitch_sources(&key, reach, NOW)
            .unwrap()
            .iter()
            .map(|s| (s.route, s.file_id))
            .collect::<Vec<_>>()
    };
    // At home: the device file, the own server, the NAS share, Twitch.
    assert_eq!(
        routes(&lan),
        vec![
            (Route::Device, Some(13)),
            (Route::Lan, Some(10)),
            (Route::Lan, Some(11)),
            (Route::Online, None),
        ]
    );
    // Away: the server through iroh; the NAS share is not offered.
    assert_eq!(
        routes(&|_, _| Reach::Remote),
        vec![
            (Route::Device, Some(13)),
            (Route::Remote, Some(10)),
            (Route::Online, None),
        ]
    );
    // Offline network sources: device file, then Twitch.
    assert_eq!(
        routes(&|_, _| Reach::Unreachable),
        vec![(Route::Device, Some(13)), (Route::Online, None)]
    );
    let device = &tv.twitch_sources(&key, &lan, NOW).unwrap()[0];
    assert!(
        device
            .local_path
            .as_deref()
            .is_some_and(|p| p.ends_with("Stream [v2001].mkv")),
        "{device:?}"
    );

    // A missing file or a disabled source is not offered.
    conn.execute("UPDATE files SET missing_since_ms = 1 WHERE id = 13", [])
        .unwrap();
    conn.execute("UPDATE sources SET enabled = 0 WHERE id = 2", [])
        .unwrap();
    assert_eq!(
        routes(&lan),
        vec![(Route::Lan, Some(10)), (Route::Online, None)]
    );
}

#[test]
fn online_only_while_twitch_has_the_vod() {
    let dir = tempfile::tempdir().unwrap();
    let (cat, conn) = open(dir.path(), "dev");
    let online = |id: &str| {
        cat.twitch_sources(&vod(id), &lan, NOW)
            .unwrap()
            .iter()
            .any(|s| s.route == Route::Online)
    };
    // Unknown VOD (opened by a link): offered.
    assert!(online("3001"));
    channel(&conn, BroadcasterType::Normal);
    // A regular channel keeps past broadcasts 7 days.
    video(
        &conn,
        "3002",
        NOW - 2 * 24 * HOUR,
        VideoAvailability::Online,
    );
    video(
        &conn,
        "3003",
        NOW - 8 * 24 * HOUR,
        VideoAvailability::Online,
    );
    video(&conn, "3004", NOW - HOUR, VideoAvailability::Deleted);
    assert!(online("3002"));
    assert!(!online("3003"));
    assert!(!online("3004"));
    // A recording without a VOD has no online source.
    assert!(
        cat.twitch_sources(&rec("41000"), &lan, NOW)
            .unwrap()
            .is_empty()
    );
}

#[test]
fn a_recording_and_its_vod_share_the_position() {
    let dir = tempfile::tempdir().unwrap();
    let (cat, mut conn) = open(dir.path(), "tv");
    channel(&conn, BroadcasterType::Partner);
    video(&conn, "2001", NOW - HOUR, VideoAvailability::Online);
    source(&conn, 3, "twitch_archive", "file:///home/user/Twitch");
    file(&conn, 20, 3, "/streamer [100]/2026/Stream [s41000].mkv");
    asset(&conn, 20, AssetKind::Recording, None, Some("41000"));
    // Before the link: the recording plays from its file only.
    let only = cat.twitch_sources(&rec("41000"), &lan, NOW).unwrap();
    assert_eq!(only.len(), 1);
    assert_eq!(only[0].play_key, rec("41000"));
    // The recording started 4 s before the VOD: VOD = recording - 4 s.
    let offset = -4_000;
    assert_eq!(
        lib::link_recording(&mut conn, "41000", "2001", offset).unwrap(),
        1
    );

    // Asked for the VOD: the recording file first (with its offset), then
    // Twitch.
    let for_vod = cat.twitch_sources(&vod("2001"), &lan, NOW).unwrap();
    assert_eq!(
        for_vod
            .iter()
            .map(|s| (s.route, s.play_key.clone()))
            .collect::<Vec<_>>(),
        vec![(Route::Device, rec("41000")), (Route::Online, vod("2001"))]
    );
    assert_eq!(for_vod[0].position_ms(60_000), Some(64_000));
    // Asked for the recording: its file, then the VOD online.
    let for_rec = cat.twitch_sources(&rec("41000"), &lan, NOW).unwrap();
    assert_eq!(for_rec[1].play_key, vod("2001"));
    assert_eq!(for_rec[1].position_ms(64_000), Some(60_000));
    // The first 4 s of the recording are not in the VOD.
    assert_eq!(for_rec[1].position_ms(3_000), None);

    // Watched on the TV from the recording: the VOD gets the same moment,
    // so a phone with the VOD alone continues there.
    cat.save_twitch_progress(&rec("41000"), 1_804_000, 3 * HOUR + 4_000, NOW, false)
        .unwrap();
    let p = cat.key_progress(&vod("2001")).unwrap().expect("mirrored");
    assert_eq!(
        (p.position_ms, p.duration_ms),
        (1_800_000, Some(3 * HOUR as u64))
    );
    // Later watched online on the VOD: the recording resumes there.
    cat.save_twitch_progress(&vod("2001"), 2_400_000, 3 * HOUR, NOW + 60_000, false)
        .unwrap();
    let r = cat
        .twitch_resume(&rec("41000"))
        .unwrap()
        .expect("from the VOD");
    assert_eq!((r.position_ms, r.from), (2_404_000, vod("2001")));
    let at = for_rec[0].position_ms(r.position_ms).unwrap();
    assert_eq!(at, 2_404_000);
    // Watched to the end: nothing to resume.
    cat.save_twitch_progress(&vod("2001"), 3 * HOUR, 3 * HOUR, NOW + 120_000, true)
        .unwrap();
    assert!(cat.twitch_resume(&rec("41000")).unwrap().is_none());
}

#[test]
fn only_vod_and_recording_keys() {
    let dir = tempfile::tempdir().unwrap();
    let (cat, _) = open(dir.path(), "dev");
    let clip = MediaKey::TwitchClip {
        slug: "Some-Clip".into(),
    };
    assert!(cat.twitch_sources(&clip, &lan, NOW).is_err());
    assert!(cat.twitch_resume(&MediaKey::TmdbMovie { id: 603 }).is_err());
    assert!(cat.save_twitch_progress(&clip, 1, 2, 3, false).is_err());
    assert!(cat.twitch_resume(&vod("2001")).unwrap().is_none());
}
