// SPDX-License-Identifier: MPL-2.0
//! META-011 done-when, on a real folder and the AniDB UDP server emulator:
//! the ed2k job hashes the files, the AniDB run asks the emulator, a hash
//! that agrees with the name confirms the match, and a hash that
//! contradicts the name wins — the file moves to the anime AniDB named and
//! the user gets a notice. Nothing is asked twice; a ban stops the run and
//! outlives a new client.

use std::collections::HashMap;
use std::path::Path;
use std::sync::Arc;
use std::time::Duration;

use pa_catalog::anidb::AnidbRunOptions;
use pa_catalog::{Catalog, Ed2kOptions};
use pa_metadata::anidb::emulator::{Emulator, EmulatorSetup};
use pa_metadata::anidb::udp::{AnidbUdp, PACKET_INTERVAL, StdUdpTransport, UdpConfig};
use pa_metadata::anidb::{AnidbAccount, ClientId};
use pa_metadata::clock::ManualClock;
use pa_scanner::CancelToken;

/// Named as one anime, really another (a mislabelled release).
const WRONG: &str = "Anime/[Grp] Dungeon Meshi - 05 [ABCD1234].mkv";
/// Named right.
const RIGHT: &str = "Anime/[Grp] Sousou no Frieren - 03 [11223344].mkv";
/// AniDB does not know it.
const UNKNOWN: &str = "Anime/[Grp] Sousou no Frieren - 04 [55667788].mkv";

fn media(root: &Path, rel: &str, seed: u8) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..200_000u32)
        .map(|i| (i as u8).wrapping_mul(37).wrapping_add(seed))
        .collect();
    std::fs::write(path, data).unwrap();
}

struct Lib {
    _dir: tempfile::TempDir,
    cat: Catalog,
}

impl Lib {
    fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join("media");
        media(&root, WRONG, 1);
        media(&root, RIGHT, 2);
        media(&root, UNKNOWN, 3);
        let cat = Catalog::open(dir.path().join("db/library.db")).unwrap();
        cat.add_source(None, "local", "Media", root.to_str().unwrap(), None)
            .unwrap();
        let mut errors = Vec::new();
        cat.scan(None, &CancelToken::new(), &mut |u| errors.extend(u.error))
            .unwrap();
        assert!(errors.is_empty(), "{errors:?}");
        let r = cat
            .hash_ed2k(&Ed2kOptions::default(), &CancelToken::new(), &mut |_| {})
            .unwrap();
        assert_eq!(r.hashed, 3, "{r:?}");
        Self { _dir: dir, cat }
    }

    fn db(&self) -> pa_library::rusqlite::Connection {
        pa_library::open(self.cat.path()).unwrap()
    }

    /// `(ed2k, size)` of a file.
    fn hash(&self, path: &str) -> (String, u64) {
        self.db()
            .query_row(
                "SELECT ed2k, size_bytes FROM files WHERE ltrim(path, '/') = ?1",
                [path],
                |r| Ok((r.get(0)?, r.get::<_, i64>(1)? as u64)),
            )
            .unwrap()
    }

    /// `(work title, decided_by, work AniDB id, episode number)` of a file.
    fn matched(&self, path: &str) -> (String, String, Option<String>, Option<i64>) {
        self.db()
            .query_row(
                "SELECT w.title, m.decided_by,
                        (SELECT ext_id FROM external_ids x
                         WHERE x.work_id = w.id AND x.provider = 'anidb'),
                        (SELECT coalesce(e.episode_number, e.absolute_number) FROM match_episodes me
                         JOIN episodes e ON e.id = me.episode_id WHERE me.match_id = m.id)
                 FROM files f JOIN matches m ON m.file_id = f.id AND m.state <> 'rejected'
                 JOIN works w ON w.id = m.work_id WHERE ltrim(f.path, '/') = ?1",
                [path],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
            )
            .unwrap()
    }
}

fn line(aid: u32, eid: u32, romaji: &str, english: &str, epno: &str) -> String {
    format!("{eid}0|{aid}|{eid}|7|||2023|TV Series|{romaji}||{english}|{epno}|Episode {epno}")
}

fn rig(lib: &Lib) -> (Arc<ManualClock>, Emulator, AnidbUdp) {
    let (wrong, wrong_size) = lib.hash(WRONG);
    let (right, right_size) = lib.hash(RIGHT);
    let clock = Arc::new(ManualClock::at_unix(1_700_000_000));
    let emu = Emulator::start(
        EmulatorSetup {
            username: "viewer".into(),
            password: "secret".into(),
            client: ClientId::default(),
            files: HashMap::from([
                // The "Dungeon Meshi" file is Frieren episode 7.
                (
                    (wrong_size, wrong),
                    line(17617, 271402, "Sousou no Frieren", "Frieren", "07"),
                ),
                (
                    (right_size, right),
                    line(17617, 271398, "Sousou no Frieren", "Frieren", "03"),
                ),
            ]),
        },
        clock.clone(),
    )
    .unwrap();
    let client = AnidbUdp::new(
        AnidbAccount::new("viewer", "secret").unwrap(),
        UdpConfig {
            reply_timeout: Duration::from_millis(400),
            ..UdpConfig::default()
        },
        Box::new(StdUdpTransport::connect(&emu.addr().to_string(), 0).unwrap()),
        clock.clone(),
    );
    (clock, emu, client)
}

#[test]
fn the_hash_wins_over_the_name_and_the_user_is_told() {
    let lib = Lib::new();
    // Before: the names decide.
    assert_eq!(lib.matched(WRONG).0, "Dungeon Meshi");
    assert_eq!(lib.matched(RIGHT).0, "Sousou no Frieren");
    let (_clock, emu, client) = rig(&lib);

    let report = lib
        .cat
        .identify_by_anidb(
            &client,
            &AnidbRunOptions::default(),
            &CancelToken::new(),
            &mut |_, _| {},
        )
        .unwrap();
    assert_eq!(report.files, 3, "{report:?}");
    assert_eq!(report.asked, 3);
    assert_eq!(
        (report.confirmed, report.corrected, report.unknown),
        (1, 1, 1),
        "{report:?}"
    );
    assert!(report.error.is_none() && report.paused_until.is_none());
    assert!(!emu.flood_banned(), "the run flooded AniDB");

    // The right name is confirmed by the hash; its work takes the AniDB id.
    let (title, by, aid, ep) = lib.matched(RIGHT);
    assert_eq!(
        (title.as_str(), by.as_str(), aid.as_deref(), ep),
        ("Sousou no Frieren", "hash_anidb", Some("17617"), Some(3))
    );
    // The wrong name lost: same work as the right one, AniDB's episode.
    let (title, by, aid, ep) = lib.matched(WRONG);
    assert_eq!(
        (title.as_str(), by.as_str(), aid.as_deref(), ep),
        ("Sousou no Frieren", "hash_anidb", Some("17617"), Some(7))
    );
    // Unknown to AniDB: the name still decides.
    assert_eq!(lib.matched(UNKNOWN).1, "rule");
    // «Dungeon Meshi» had no other file, so it is gone.
    assert!(
        lib.cat
            .shows()
            .unwrap()
            .iter()
            .all(|s| s.title != "Dungeon Meshi")
    );

    // The user is told, once.
    let notices = lib.cat.match_notices().unwrap();
    assert_eq!(notices.len(), 1, "{notices:?}");
    let n = &notices[0];
    assert_eq!(n.path.trim_start_matches('/'), WRONG);
    assert_eq!(n.old_title.as_deref(), Some("Dungeon Meshi"));
    assert_eq!(n.new_title, "Sousou no Frieren");
    assert_eq!((n.provider.as_str(), n.ext_id.as_str()), ("anidb", "17617"));
    assert_eq!(lib.cat.mark_match_notices_seen(&[n.id]).unwrap(), 1);
    assert!(lib.cat.match_notices().unwrap().is_empty());

    // Packets four seconds apart, one login.
    let got = emu.received();
    assert_eq!(got.iter().filter(|p| p.command == "AUTH").count(), 1);
    for pair in got.windows(2) {
        assert!(pair[1].at - pair[0].at >= PACKET_INTERVAL);
    }

    // A second run asks nothing: known files are cached, the unknown one
    // waits 30 days, decided ones are done.
    let sent = emu.received().len();
    let again = lib
        .cat
        .identify_by_anidb(
            &client,
            &AnidbRunOptions::default(),
            &CancelToken::new(),
            &mut |_, _| {},
        )
        .unwrap();
    assert_eq!(again.asked, 0, "{again:?}");
    assert_eq!(emu.received().len(), sent);
    // A rescan keeps the hash's decision.
    lib.cat
        .scan(None, &CancelToken::new(), &mut |_| {})
        .unwrap();
    assert_eq!(lib.matched(WRONG).0, "Sousou no Frieren");
}

#[test]
fn a_user_decision_is_never_overridden() {
    let lib = Lib::new();
    let db = lib.db();
    db.execute(
        "UPDATE matches SET state = 'user_set', decided_by = 'user'
         WHERE file_id = (SELECT id FROM files WHERE ltrim(path, '/') = ?1)",
        [WRONG],
    )
    .unwrap();
    let (_clock, _emu, client) = rig(&lib);
    let report = lib
        .cat
        .identify_by_anidb(
            &client,
            &AnidbRunOptions::default(),
            &CancelToken::new(),
            &mut |_, _| {},
        )
        .unwrap();
    assert_eq!(report.corrected, 0, "{report:?}");
    assert_eq!(lib.matched(WRONG).0, "Dungeon Meshi");
    assert!(lib.cat.match_notices().unwrap().is_empty());
}

#[test]
fn a_ban_stops_the_run_and_outlives_the_client() {
    let lib = Lib::new();
    let (_clock, emu, client) = rig(&lib);
    emu.ban_next("test ban");
    let report = lib
        .cat
        .identify_by_anidb(
            &client,
            &AnidbRunOptions::default(),
            &CancelToken::new(),
            &mut |_, _| {},
        )
        .unwrap();
    let until = report.paused_until.expect("paused");
    assert_eq!(report.asked, 1);
    assert_eq!(emu.received().len(), 1);
    drop(client);

    // A new client (an app restart) on the same clock: nothing is sent.
    let (wrong, _) = lib.hash(WRONG);
    assert_eq!(wrong.len(), 32);
    let clock = Arc::new(ManualClock::at_unix(1_700_000_000));
    let fresh = AnidbUdp::new(
        AnidbAccount::new("viewer", "secret").unwrap(),
        UdpConfig::default(),
        Box::new(StdUdpTransport::connect(&emu.addr().to_string(), 0).unwrap()),
        clock,
    );
    let report = lib
        .cat
        .identify_by_anidb(
            &fresh,
            &AnidbRunOptions::default(),
            &CancelToken::new(),
            &mut |_, _| {},
        )
        .unwrap();
    assert_eq!(report.asked, 0);
    assert_eq!(report.paused_until, Some(until));
    assert_eq!(emu.received().len(), 1);
}
