// SPDX-License-Identifier: MPL-2.0
//! TV-009: what the Apple TV player gets from `CoreLibraryBrowser` — the
//! file of an item through the stream proxy (read back in-process, as
//! libmpv does through `pa-core://`), the resume position, sidecar
//! subtitles, the next episode — and the progress it saves.

use std::collections::HashMap;
use std::path::Path;
use std::sync::{Arc, Mutex};

use pa_catalog::Catalog;
use pa_ffi::{
    CoreLibraryBrowser, PlatformSecretStore, PlayCheck, SecretStoreError, secret_get, secrets_open,
    select_apple_engines, stream_is_local, stream_open,
};
use pa_playback::{AppleDevice, EngineKind, SourceKind};
use pa_scanner::CancelToken;

/// The Keychain of the TV, in memory.
#[derive(Default)]
struct Keychain(Mutex<HashMap<String, String>>);

impl PlatformSecretStore for Keychain {
    fn load(&self, key: String) -> Result<Option<String>, SecretStoreError> {
        Ok(self.0.lock().unwrap().get(&key).cloned())
    }
    fn save(&self, key: String, value: String) -> Result<(), SecretStoreError> {
        self.0.lock().unwrap().insert(key, value);
        Ok(())
    }
    fn remove(&self, key: String) -> Result<bool, SecretStoreError> {
        Ok(self.0.lock().unwrap().remove(&key).is_some())
    }
}

fn media(root: &Path, rel: &str, seed: u8) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..150_000u32)
        .map(|i| (i as u8).wrapping_mul(31).wrapping_add(seed))
        .collect();
    std::fs::write(path, data).unwrap();
}

struct Library {
    _dir: tempfile::TempDir,
    path: String,
}

/// A local source with three episodes of a show (E2 has an SRT next to
/// it), scanned as the phone app does; the TV opens the same file.
fn library() -> Library {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("media");
    media(
        &root,
        "Shows/Dark/Season 1/Dark.S01E01.Secrets.1080p.mkv",
        3,
    );
    media(&root, "Shows/Dark/Season 1/Dark.S01E02.Lies.1080p.mkv", 4);
    media(&root, "Shows/Dark/Season 1/Dark.S01E03.Past.1080p.mkv", 5);
    std::fs::write(
        root.join("Shows/Dark/Season 1/Dark.S01E02.Lies.1080p.en.srt"),
        "1\n00:00:01,000 --> 00:00:02,000\nHi\n",
    )
    .unwrap();
    let path = dir.path().join("kinolune-core.db");
    let cat = Catalog::open(&path).unwrap();
    cat.add_source(None, "local", "Media", root.to_str().unwrap(), None)
        .unwrap();
    cat.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
    drop(cat);
    Library {
        _dir: dir,
        path: path.to_string_lossy().into_owned(),
    }
}

fn episodes(lib: &Arc<CoreLibraryBrowser>) -> Vec<String> {
    let show = lib.shows().unwrap()[0].id.clone();
    lib.episodes(show)
        .unwrap()
        .into_iter()
        .map(|e| e.id)
        .collect()
}

#[test]
fn a_local_episode_plays_from_its_file_with_next_up() {
    let l = library();
    let lib = CoreLibraryBrowser::open(l.path.clone()).unwrap();
    let eps = episodes(&lib);
    assert_eq!(eps.len(), 3);

    let t = lib.play_target(eps[1].clone()).unwrap();
    assert_eq!(t.item_id, eps[1]);
    assert_eq!(t.uris.len(), 1);
    assert!(
        t.uris[0].starts_with("file://"),
        "local files play directly"
    );
    assert!(t.uris[0].ends_with("Dark.S01E02.Lies.1080p.mkv"));
    assert_eq!(t.start_position_ms, 0);
    assert_eq!(t.show_title.as_deref(), Some("Dark"));
    assert_eq!(t.season, Some(1));
    assert_eq!(t.episode, Some(2));
    assert!(!t.password_missing);
    assert_eq!(t.subtitles.len(), 1);
    assert_eq!(t.subtitles[0].language.as_deref(), Some("eng"));
    assert_eq!(
        t.next.as_ref().map(|n| n.item_id.clone()),
        Some(eps[2].clone())
    );
    assert_eq!(lib.play_target(eps[2].clone()).unwrap().next, None);
    assert_eq!(
        lib.check_play(t.source_id, t.rel_path.clone()),
        PlayCheck::Ready
    );

    // A show is not playable as such.
    let show = lib.shows().unwrap()[0].id.clone();
    assert!(lib.play_target(show).is_err());
}

/// A local file the user may not read is a denial, not a password
/// question: a local folder has no password to ask.
#[cfg(unix)]
#[test]
fn a_denied_local_file_does_not_ask_for_a_password() {
    use std::os::unix::fs::PermissionsExt;
    let l = library();
    let lib = CoreLibraryBrowser::open(l.path.clone()).unwrap();
    let eps = episodes(&lib);
    let t = lib.play_target(eps[0].clone()).unwrap();
    let file = l
        ._dir
        .path()
        .join("media")
        .join(t.rel_path.trim_start_matches('/'));
    std::fs::set_permissions(&file, std::fs::Permissions::from_mode(0o000)).unwrap();
    if std::fs::File::open(&file).is_ok() {
        // Root reads it anyway: nothing to check here.
        return;
    }
    let check = lib.check_play(t.source_id, t.rel_path.clone());
    std::fs::set_permissions(&file, std::fs::Permissions::from_mode(0o644)).unwrap();
    assert!(
        matches!(check, PlayCheck::Failed { ref details } if details.contains("access denied")),
        "{check:?}"
    );
}

#[test]
fn progress_saved_by_the_player_is_the_next_resume_point() {
    let l = library();
    let lib = CoreLibraryBrowser::open(l.path.clone()).unwrap();
    let eps = episodes(&lib);
    assert!(
        lib.save_progress(eps[0].clone(), 600_000, 3_000_000, false)
            .unwrap()
    );
    let t = lib.play_target(eps[0].clone()).unwrap();
    assert_eq!(t.start_position_ms, 600_000);
    let p = lib.progress(eps[0].clone()).unwrap().unwrap();
    assert_eq!(
        (p.position_ms, p.duration_ms, p.watched),
        (600_000, 3_000_000, false)
    );
    // In Continue Watching, like on every other device.
    assert!(
        lib.continue_watching(10)
            .unwrap()
            .iter()
            .any(|c| c.item.id == eps[0])
    );

    // Finished: watched, and the next play starts from the beginning.
    assert!(
        lib.save_progress(eps[0].clone(), 2_990_000, 3_000_000, true)
            .unwrap()
    );
    assert!(lib.progress(eps[0].clone()).unwrap().unwrap().watched);
    assert_eq!(
        lib.play_target(eps[0].clone()).unwrap().start_position_ms,
        0
    );

    // The same file another app opens sees it.
    let cat = Catalog::open(&l.path).unwrap();
    let id = eps[0].parse().unwrap();
    assert!(cat.progress(id).unwrap().unwrap().watched);
}

#[test]
fn network_files_go_through_the_stream_proxy_in_process() {
    // A local source served through the proxy, as a network one would be:
    // the proxy URL opens in-process (the path libmpv takes on Apple).
    let l = library();
    // An SMB source added on the phone: its password stays in the phone's
    // secret store, the library copy only names it.
    {
        let phone = Arc::new(pa_secrets::MemoryStore::new());
        let manager = pa_sources::SourceManager::open(&l.path, phone).unwrap();
        let mut nas = pa_sources::NewSource::new(
            pa_sources::SourceKind::Smb,
            "NAS",
            "smb://nas.invalid/media",
        );
        nas.username = Some("viewer".into());
        nas.password = Some(pa_secrets::SecretString::new("not-a-real-password"));
        nas.scan_into_library = false;
        manager.create(nas).unwrap();
    }
    let keychain = Arc::new(Keychain::default());
    secrets_open(Some(keychain.clone())).unwrap();
    let lib = CoreLibraryBrowser::open(l.path.clone()).unwrap();
    lib.connect_sources().unwrap();
    let sources = lib.sources().unwrap();
    assert_eq!(sources.len(), 2);
    let nas = sources.iter().find(|s| s.kind == "smb").unwrap();
    assert_eq!(nas.username.as_deref(), Some("viewer"));
    assert!(!nas.address.contains("password"));
    assert!(nas.password_missing, "the TV has no password for it yet");
    assert!(matches!(
        lib.check_source(nas.id),
        PlayCheck::PasswordNeeded { ref source_name, .. } if source_name == "NAS"
    ));
    // Entered on the TV: stored in its Keychain, the database keeps a key.
    lib.set_source_password(nas.id, "typed-on-the-remote".into())
        .unwrap();
    assert_eq!(keychain.0.lock().unwrap().len(), 1);
    let key = keychain.0.lock().unwrap().keys().next().unwrap().clone();
    assert_eq!(
        secret_get(key).unwrap().as_deref(),
        Some("typed-on-the-remote")
    );
    let nas = lib
        .sources()
        .unwrap()
        .into_iter()
        .find(|s| s.kind == "smb")
        .unwrap();
    assert!(!nas.password_missing);
    let sources: Vec<_> = lib
        .sources()
        .unwrap()
        .into_iter()
        .filter(|s| s.kind == "local")
        .collect();
    assert!(!sources[0].password_missing);
    assert_eq!(lib.check_source(sources[0].id), PlayCheck::Ready);

    let eps = episodes(&lib);
    let t = lib.play_target(eps[0].clone()).unwrap();
    let previews = lib.previews(
        t.source_id,
        t.rel_path.clone(),
        0,
        l._dir
            .path()
            .join("trickplay")
            .to_string_lossy()
            .into_owned(),
    );
    // No BIF or Jellyfin folder next to the file and no generation on TV.
    if let Some(p) = previews {
        assert!(p.frame_at(1_000).is_none());
    }
    // The proxy serves the files of every source, local ones too, and the
    // player reads them in-process.
    let url = lib.stream_url(t.source_id, t.rel_path.clone()).unwrap();
    assert!(url.starts_with("http://127.0.0.1:"));
    assert!(stream_is_local(url.clone()));
    let file = stream_open(url).unwrap();
    assert_eq!(file.size(), 150_000);
    let head = file.read_at(0, 4).unwrap();
    let want: Vec<u8> = (0..4u32)
        .map(|i| (i as u8).wrapping_mul(31).wrapping_add(3))
        .collect();
    assert_eq!(head, want);
    let missing = lib.check_play(t.source_id, "Shows/Dark/Season 1/none.mkv".into());
    assert!(matches!(missing, PlayCheck::NotFound { .. }), "{missing:?}");
}

/// PLAY-APL-002: HDR in MKV on an own server goes to the system player as
/// HLS, unless the library knows of tracks it would lose; the other engines
/// keep the file.
#[test]
fn hdr_in_mkv_of_the_own_server_is_hls_for_the_system_player() {
    let l = library();
    let lib = CoreLibraryBrowser::open(l.path.clone()).unwrap();
    let id = episodes(&lib)[0].clone();
    let set = |kind: &str, container: &str, audio: &str, subtitles: &str| {
        let conn = pa_library::open(&l.path).unwrap();
        conn.execute("UPDATE sources SET kind = ?1", [kind])
            .unwrap();
        conn.execute(
            r#"UPDATE files SET container = ?1, probed_at_ms = 1, audio_formats = '["eac3"]',
                 audio_langs = ?2, sub_langs = ?3, video_json = '{"codec":"hevc",
                 "profile":"Main 10","bit_depth":10,"hdr":["dolby_vision"],
                 "dolby_vision":{"profile":5}}'"#,
            [container, audio, subtitles],
        )
        .unwrap();
        lib.play_target(id.clone()).unwrap()
    };
    let engine = |t: &pa_ffi::PlayTarget| {
        let device = AppleDevice {
            engines: vec![EngineKind::AvFoundation, EngineKind::Mpv],
            hardware_av1: false,
        };
        select_apple_engines(t.media.clone(), device, false).engines[0]
    };
    let t = set("kinolune", "matroska,webm", r#"["eng"]"#, "[]");
    let hls = t.system_uri.clone().unwrap();
    assert!(hls.starts_with("http://127.0.0.1:") && hls.ends_with(".mkv/index.m3u8"));
    assert!(t.uris[0].ends_with(".mkv"), "the others play the file");
    assert_eq!(engine(&t), EngineKind::AvFoundation);

    for (kind, container, audio, subtitles) in [
        ("smb", "matroska,webm", r#"["eng"]"#, "[]"),
        ("kinolune", "matroska,webm", r#"["eng","ukr"]"#, "[]"),
        ("kinolune", "matroska,webm", r#"["eng"]"#, r#"["eng"]"#),
    ] {
        let t = set(kind, container, audio, subtitles);
        assert_eq!(t.system_uri, None, "{kind} {audio} {subtitles}");
        assert_eq!(engine(&t), EngineKind::Mpv);
    }
    // MP4 needs no server.
    let t = set("kinolune", "mov,mp4", r#"["eng"]"#, "[]");
    assert_eq!(t.system_uri, None);
    assert_eq!(engine(&t), EngineKind::AvFoundation);
}

/// PLAY-APL-002, PLAY-APL-011: HDR in MP4 goes to the system player, which
/// shows it as it is; SDR and an unknown file do not. The facts of the probe
/// reach the choice.
#[test]
fn hdr_in_mp4_is_for_the_system_player() {
    let l = library();
    let lib = CoreLibraryBrowser::open(l.path.clone()).unwrap();
    let eps = episodes(&lib);
    let media = |i: usize| lib.play_target(eps[i].clone()).unwrap().media;
    let device = AppleDevice {
        engines: vec![
            EngineKind::AvFoundation,
            EngineKind::VideoToolbox,
            EngineKind::Mpv,
        ],
        hardware_av1: false,
    };
    let system = |i: usize| {
        let choice = select_apple_engines(media(i), device.clone(), false);
        assert_eq!(choice.engines.last(), Some(&EngineKind::Mpv));
        choice.engines[0] == EngineKind::AvFoundation
    };
    assert!(!system(0), "not probed");
    assert_eq!(media(0).container, None);
    assert!(media(0).file_name.is_some());

    // What the probe would write for HEVC Dolby Vision with Atmos.
    let probed = |hdr: &str| {
        let conn = pa_library::open(&l.path).unwrap();
        conn.execute(
            "UPDATE files SET container = 'mov,mp4,m4a,3gp,3g2,mj2', probed_at_ms = 1,
                 audio_formats = '[\"eac3\",\"atmos\"]', video_json = ?1",
            [format!(
                r#"{{"codec":"hevc","profile":"Main 10","bit_depth":10,"width":3840,
                    "height":2160,"hdr":{hdr},"dolby_vision":{{"profile":8}}}}"#
            )],
        )
        .unwrap();
    };
    probed(r#"["dolby_vision","hdr10"]"#);
    assert!(system(0));
    assert!(system(1), "its subtitle file is SRT");
    assert_eq!(media(1).subtitles, ["srt"]);
    let facts = media(0);
    assert_eq!(facts.video_profile.as_deref(), Some("Main 10"));
    assert_eq!((facts.bit_depth, facts.dv_profile), (Some(10), Some(8)));
    assert_eq!(facts.source, Some(SourceKind::Local));
    assert!(!facts.split);
    probed("[]");
    assert!(!system(0), "SDR stays with libmpv");
}
