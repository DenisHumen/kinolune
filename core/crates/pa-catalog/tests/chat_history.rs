// SPDX-License-Identifier: MPL-2.0
//! TWI-053: the history of chat of a family — recorded, synced through a
//! storage (a local folder stands for the cloud and for the user's folder)
//! and over the home network. Every nick and message is invented.

#[path = "support/family.rs"]
mod family;

use std::collections::HashMap;
use std::path::{Path, PathBuf};

use pa_catalog::chat_history::{ChatLimits, ChatRecorder};
use pa_catalog::pa_sync::folder::{FolderTrust, Refusal};
use pa_catalog::pa_sync::pages;
use pa_catalog::pa_sync::seal::SealKey;
use pa_catalog::{Catalog, ProfileSettings};
use pa_library::backups;
use pa_library::twitch_chat::{Dest, Forget, Line, Me, Moderation, Scope, WordFilter};
use pa_vfs::{ByteSource, DirEntry, LocalFs, Metadata, Vfs, VfsPath};

const DAY: i64 = 24 * 60 * 60 * 1000;

fn now() -> i64 {
    i64::try_from(
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_millis(),
    )
    .unwrap()
}

fn me() -> Me {
    Me {
        id: "1001".into(),
        login: "test_me".into(),
    }
}

fn line(id: &str, author: &str, ts_ms: i64, text: &str) -> Line {
    let author_id = if author == "test_me" {
        "1001".to_owned()
    } else {
        format!("id_{author}")
    };
    Line {
        message_id: id.into(),
        channel_id: "2001".into(),
        channel: "test_channel".into(),
        author_id,
        author: author.into(),
        author_name: author.into(),
        ts_ms,
        text: text.into(),
        ..Line::default()
    }
}

fn answer(id: &str, to: &Line, ts_ms: i64, text: &str) -> Line {
    Line {
        reply_id: to.message_id.clone(),
        reply_user_id: to.author_id.clone(),
        reply_user: to.author.clone(),
        reply_name: to.author_name.clone(),
        reply_text: to.text.clone(),
        ..line(id, "test_me", ts_ms, text)
    }
}

fn key(epoch: u32) -> SealKey {
    SealKey::new("fam", epoch, &[u8::try_from(epoch).unwrap() + 3; 32])
}

struct Device {
    id: &'static str,
    catalog: Catalog,
    dir: tempfile::TempDir,
}

fn device(id: &'static str) -> Device {
    let dir = tempfile::tempdir().unwrap();
    let catalog = Catalog::open(dir.path().join("library.db")).unwrap();
    catalog.set_cloud_sync(true, id).unwrap();
    catalog.set_chat_sync(true).unwrap();
    Device { id, catalog, dir }
}

impl Device {
    fn round_with(&self, cloud: &dyn Vfs, key: &SealKey, limits: ChatLimits) -> bool {
        self.catalog
            .chat_files_round(Dest::Cloud, self.trust(), cloud, key, limits)
            .unwrap()
    }

    fn round(&self, cloud: &dyn Vfs) -> bool {
        self.round_with(cloud, &key(1), ChatLimits::default())
    }

    fn trust(&self) -> &'static dyn FolderTrust {
        family::trust(self.id).unwrap()
    }

    fn say(&self, lines: &[Line]) {
        let r = self.catalog.record_chat(me(), true).unwrap();
        for l in lines {
            r.line(l.clone());
        }
        r.finish();
    }

    fn ids(&self) -> Vec<String> {
        ids(&self.catalog)
    }

    fn found(&self, query: &str) -> Vec<String> {
        self.catalog
            .chat_search(query, &WordFilter::default(), 100)
            .unwrap()
            .into_iter()
            .map(|f| f.line.message_id)
            .collect()
    }
}

/// Every conversation line, the newest first.
fn ids(c: &Catalog) -> Vec<String> {
    let mut out: Vec<(i64, String)> = Vec::new();
    for p in c.chat_people("", 1000).unwrap() {
        for f in c.chat_talk(p.id, None, 10_000).unwrap() {
            out.push((f.id, f.line.message_id));
        }
    }
    out.sort();
    out.dedup();
    out.into_iter().rev().map(|(_, id)| id).collect()
}

fn storage() -> (tempfile::TempDir, LocalFs) {
    let dir = tempfile::tempdir().unwrap();
    let fs = LocalFs::new(dir.path()).unwrap();
    (dir, fs)
}

/// All text in the page files of a storage, opened with `key`.
fn plain(cloud: &dyn Vfs, key: &SealKey) -> String {
    let mut out = String::new();
    for f in pages::CHAT.list(cloud).unwrap() {
        for p in pages::CHAT.read(cloud, key, &f.device, None).unwrap().pages {
            out.push_str(std::str::from_utf8(&p).unwrap());
            out.push('\n');
        }
    }
    out
}

fn raw(cloud: &Path) -> String {
    let mut out = String::new();
    for e in std::fs::read_dir(cloud.join(".kinolune/state")).unwrap() {
        out.push_str(&std::fs::read_to_string(e.unwrap().path()).unwrap());
    }
    out
}

fn tick() {
    std::thread::sleep(std::time::Duration::from_millis(5));
}

// --- Recording ----------------------------------------------------------------

#[test]
fn a_chat_is_recorded_and_survives_a_restart() {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.db");
    let t = now() - 60_000;
    let asked = line("q", "viewer_one", t, "which game is it");
    {
        let c = Catalog::open(&db).unwrap();
        let r = c.record_chat(me(), true).unwrap();
        r.line(asked.clone());
        r.line(line("c1", "viewer_two", t + 1, "crowd talk"));
        r.line(answer("a", &asked, t + 2, "the old one"));
        r.line(line("m", "viewer_three", t + 3, "@Test_Me, привет"));
        r.line(Line {
            reply_thread: "a".into(),
            ..line("th", "viewer_four", t + 4, "me too")
        });
        r.flush();
        assert_eq!(r.status().error, None);
        // The asked line came over from the crowd.
        assert_eq!(ids(&c), ["th", "m", "a", "q"]);
    }
    let c = Catalog::open(&db).unwrap();
    assert_eq!(ids(&c), ["th", "m", "a", "q"]);
    let search = |q: &str| c.chat_search(q, &WordFilter::default(), 10).unwrap();
    assert_eq!(search("ПРИВЕТ")[0].line.message_id, "m");
    assert_eq!(search("@viewer_one")[0].line.message_id, "q");
    assert!(search("crowd").is_empty());
    let recent = c
        .chat_search_recent("crowd", &WordFilter::default(), 10)
        .unwrap();
    assert_eq!(recent[0].line.message_id, "c1");
    let around: Vec<String> = c
        .chat_around("test_channel", t + 2, 2)
        .unwrap()
        .into_iter()
        .map(|l| l.message_id)
        .collect();
    assert_eq!(around, ["q", "c1", "a", "m"]);
    // The thread is known after the restart too.
    let r = c.record_chat(me(), true).unwrap();
    r.line(Line {
        reply_thread: "a".into(),
        ..line("th2", "viewer_five", t + 5, "later")
    });
    r.flush();
    assert_eq!(ids(&c)[0], "th2");
}

#[test]
fn moderation_is_about_the_lines_before_it() {
    let (_dir, c) = open();
    let t = now() - 1000;
    let r = c.record_chat(me(), true).unwrap();
    r.line(line("a", "viewer_one", t, "@test_me rude"));
    r.line(line("b", "viewer_one", t + 1, "rude crowd"));
    r.moderated(Moderation::Person {
        channel: "test_channel".into(),
        login: "viewer_one".into(),
    });
    r.line(line("c", "viewer_one", now() + 1000, "@test_me sorry"));
    r.flush();
    let f = WordFilter::default();
    assert!(c.chat_search("rude", &f, 10).unwrap().is_empty());
    assert!(c.chat_search_recent("rude", &f, 10).unwrap().is_empty());
    assert_eq!(c.chat_search("sorry", &f, 10).unwrap().len(), 1);
    assert_eq!(ids(&c), ["c", "a"]);
}

fn named(name: &str) -> ProfileSettings {
    ProfileSettings {
        name: name.into(),
        ..ProfileSettings::default()
    }
}

fn open() -> (tempfile::TempDir, Catalog) {
    let dir = tempfile::tempdir().unwrap();
    let c = Catalog::open(dir.path().join("library.db")).unwrap();
    (dir, c)
}

#[test]
fn switches_and_forgets_hold_while_a_chat_runs() {
    let (_dir, c) = open();
    let t = now() - 1000;
    let r = c.record_chat(me(), true).unwrap();
    let say = |r: &ChatRecorder, id: &str, who: &str, text: &str| {
        r.line(line(id, who, t, text));
        r.flush();
    };
    say(&r, "a", "viewer_one", "@test_me one");
    let revision = c.chat_revision();
    c.chat_forget(Forget::new(Scope::Person, "id_viewer_one", "viewer_one", now()).forever())
        .unwrap();
    assert!(c.chat_revision() > revision);
    say(&r, "b", "viewer_one", "@test_me two");
    say(&r, "b2", "viewer_one", "crowd two");
    say(&r, "c", "viewer_two", "@test_me three");
    assert_eq!(ids(&c), ["c"]);
    let f = WordFilter::default();
    assert!(c.chat_search_recent("two", &f, 10).unwrap().is_empty());

    c.set_chat_keep(false).unwrap();
    say(&r, "d", "viewer_two", "@test_me four");
    assert_eq!(ids(&c), ["c"]);
    say(&r, "e", "viewer_two", "crowd five");
    assert!(c.chat_size().unwrap().recent_bytes > 0);
    c.set_chat_recent_mb(Some(0)).unwrap();
    say(&r, "f", "viewer_two", "crowd six");
    assert_eq!(c.chat_size().unwrap().recent_bytes, 0);

    // The replay of a recording: the crowd is in the recording.
    c.set_chat_recent_mb(None).unwrap();
    c.set_chat_keep(true).unwrap();
    r.replayed(line("g", "viewer_two", t, "crowd seven"));
    r.replayed(line("h", "viewer_two", t, "@test_me eight"));
    r.flush();
    assert!(c.chat_search_recent("seven", &f, 10).unwrap().is_empty());
    assert_eq!(c.chat_search("eight", &f, 10).unwrap().len(), 1);
}

#[test]
fn signed_out_there_is_only_the_crowd() {
    let (_dir, c) = open();
    let r = c.record_chat(Me::default(), true).unwrap();
    r.line(line("a", "viewer_one", now(), "@test_me hello"));
    r.flush();
    assert!(ids(&c).is_empty());
    let found = c
        .chat_search_recent("hello", &WordFilter::default(), 10)
        .unwrap();
    assert_eq!(found.len(), 1);
}

#[test]
fn another_profile_does_not_see_it() {
    let (_dir, c) = open();
    let mine = c.active_profile().unwrap().id;
    let other = c
        .create_profile(
            &ProfileSettings {
                name: "Other".into(),
                ..ProfileSettings::default()
            },
            None,
        )
        .unwrap();
    let r = c.record_chat(me(), true).unwrap();
    c.switch_profile(other.id, None, None).unwrap();
    // The chat was opened by the first profile: its lines are theirs.
    r.line(line("a", "viewer_one", now(), "@test_me hello"));
    r.line(line("b", "viewer_one", now(), "crowd hello"));
    r.flush();
    let f = WordFilter::default();
    assert!(ids(&c).is_empty());
    assert!(c.chat_search_recent("hello", &f, 10).unwrap().is_empty());
    c.switch_profile(mine, None, None).unwrap();
    assert_eq!(ids(&c), ["a"]);
}

/// The clock of the device is three minutes behind Twitch's: a line has just
/// come «from the future», and still goes with everything else.
#[test]
fn a_wrong_clock_does_not_save_what_is_deleted() {
    let (_dir, c) = open();
    let twitch = || now() + 180_000;
    let f = WordFilter::default();
    let hears = |id: &str| {
        let r = c.record_chat(me(), true).unwrap();
        r.line(line(id, "viewer_one", twitch(), "@test_me hello"));
        r.line(line(
            &format!("{id}-crowd"),
            "viewer_two",
            twitch(),
            "hello all",
        ));
        r.finish();
        assert_eq!(ids(&c), [id]);
    };
    let gone = |what: &str| {
        assert!(ids(&c).is_empty(), "{what}");
    };
    hears("a");
    c.chat_delete(None, Scope::Message, "a", "", false).unwrap();
    gone("a message");
    hears("b");
    c.chat_delete(None, Scope::Person, "id_viewer_one", "viewer_one", false)
        .unwrap();
    gone("a conversation");
    assert_eq!(c.chat_search_recent("hello", &f, 9).unwrap().len(), 2);
    // Again in the same moment: it counts too.
    let r = c.record_chat(me(), true).unwrap();
    r.line(line("d", "viewer_one", twitch(), "@test_me hello"));
    r.finish();
    assert_eq!(ids(&c), ["d"]);
    c.chat_delete(None, Scope::Person, "id_viewer_one", "viewer_one", false)
        .unwrap();
    gone("the same once more");
    c.chat_delete(None, Scope::All, "", "", false).unwrap();
    assert!(c.chat_search_recent("hello", &f, 9).unwrap().is_empty());
    // What is said afterwards is kept.
    let r = c.record_chat(me(), true).unwrap();
    r.line(line("e", "viewer_one", twitch() + 1000, "@test_me hello"));
    r.finish();
    assert_eq!(ids(&c), ["e"]);
}

/// And a clock that is ahead does not swallow what is said after.
#[test]
fn a_fast_clock_does_not_refuse_the_next_lines() {
    let (_dir, c) = open();
    let t = now() - 600_000;
    let r = c.record_chat(me(), true).unwrap();
    r.line(line("a", "viewer_one", t, "@test_me one"));
    r.flush();
    c.chat_delete(None, Scope::Person, "id_viewer_one", "viewer_one", false)
        .unwrap();
    assert!(ids(&c).is_empty());
    r.line(line("b", "viewer_one", t + 60_000, "@test_me two"));
    r.flush();
    assert_eq!(ids(&c), ["b"]);
}

/// The same right after a start, before any chat was opened: an answer of
/// Twitch has told the time.
#[test]
fn a_fast_clock_is_known_without_a_chat() {
    let day = 24 * 60 * 60 * 1000;
    let (_dir, c) = open();
    // What Twitch calls now: the device is a day ahead.
    let twitch = || now() - day;
    c.set_chat_time(-day);
    c.chat_delete(None, Scope::All, "", "", false).unwrap();
    let r = c.record_chat(me(), true).unwrap();
    r.replayed(line("a", "viewer_one", twitch() + 60_000, "@test_me hello"));
    r.finish();
    assert_eq!(ids(&c), ["a"]);
}

/// The profile was switched while «Undo» was on the screen.
#[test]
fn a_message_goes_from_the_profile_it_was_deleted_in() {
    let (_dir, c) = open();
    let mine = c.active_profile().unwrap();
    let r = c.record_chat(me(), true).unwrap();
    r.line(line("a", "viewer_one", now(), "@test_me hello"));
    r.finish();
    let other = c.create_profile(&named("Other"), None).unwrap();
    c.switch_profile(other.id, None, None).unwrap();
    let r = c.record_chat(me(), true).unwrap();
    r.line(line("a", "viewer_one", now(), "@test_me hello"));
    r.finish();
    c.chat_delete(Some(&mine.sync_id), Scope::Message, "a", "", false)
        .unwrap();
    assert_eq!(ids(&c), ["a"], "the other profile keeps its own");
    c.switch_profile(mine.id, None, None).unwrap();
    assert!(ids(&c).is_empty());
    // A profile that is no more: nothing to do, and not an error.
    c.chat_delete(Some("gone"), Scope::Message, "a", "", false)
        .unwrap();
}

/// The library is busy when the chat is closed: closing does not wait, and
/// the conversation is written later.
#[test]
fn closing_a_chat_neither_waits_nor_loses() {
    let (_dir, c) = open();
    let film = pa_library::twitch_chat::connect(c.path()).unwrap();
    film.execute_batch("BEGIN IMMEDIATE").unwrap();
    let r = c.record_chat(me(), true).unwrap();
    r.line(line("a", "viewer_one", now(), "@test_me important"));
    let start = std::time::Instant::now();
    drop(r);
    assert!(start.elapsed() < std::time::Duration::from_secs(1));
    // Longer than one write waits for the library.
    std::thread::sleep(std::time::Duration::from_secs(7));
    film.execute_batch("COMMIT").unwrap();
    let mut left = 100;
    while ids(&c).is_empty() && left > 0 {
        std::thread::sleep(std::time::Duration::from_millis(100));
        left -= 1;
    }
    assert_eq!(ids(&c), ["a"]);
}

/// Quitting right after closing: the last lines are on the disk.
#[test]
fn quitting_writes_what_was_just_said() {
    let (dir, c) = open();
    let r = c.record_chat(me(), true).unwrap();
    r.line(line("a", "viewer_one", now(), "@test_me bye"));
    drop(r);
    c.checkpoint().unwrap();
    let copy = dir.path().join("copy.db");
    std::fs::copy(c.path(), &copy).unwrap();
    assert_eq!(ids(&Catalog::open(&copy).unwrap()), ["a"]);
}

/// Strangers' messages are kept for a day also when no chat runs any more.
#[test]
fn the_recent_chat_does_not_outlive_its_day() {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.db");
    let recent = {
        let c = Catalog::open(&db).unwrap();
        let sync_id = c.active_profile().unwrap().sync_id;
        pa_library::twitch_chat::recent_dir(&db, &sync_id)
    };
    let old = |recent: &Path| {
        let t = now() - 10 * DAY;
        let mut w = pa_library::twitch_chat::recent::Writer::new(recent.to_path_buf(), 1 << 30);
        w.add(&[line("old", "viewer_two", t, "crowd")], t).unwrap();
        assert!(pa_library::twitch_chat::recent::size(recent) > 0);
    };
    old(&recent);
    // The library opens.
    let c = Catalog::open(&db).unwrap();
    assert_eq!(c.chat_size().unwrap().recent_bytes, 0);
    // A chat where nothing for the recent chat comes.
    old(&recent);
    let r = c.record_chat(me(), true).unwrap();
    r.line(line("a", "viewer_one", now(), "@test_me hi"));
    r.finish();
    assert_eq!(c.chat_size().unwrap().recent_bytes, 0);
}

#[test]
fn a_deleted_profile_leaves_no_recent_chat() {
    let (_dir, c) = open();
    let mine = c.active_profile().unwrap().id;
    let settings = ProfileSettings {
        name: "Other".into(),
        ..ProfileSettings::default()
    };
    let other = c.create_profile(&settings, None).unwrap();
    c.switch_profile(other.id, None, None).unwrap();
    let r = c.record_chat(me(), true).unwrap();
    r.line(line("b", "viewer_one", now(), "crowd hello"));
    r.line(line("a", "viewer_one", now(), "@test_me hello"));
    r.finish();
    let recent = pa_library::twitch_chat::recent_dir(c.path(), &other.sync_id);
    assert!(recent.exists());
    c.switch_profile(mine, None, None).unwrap();
    c.delete_profile(other.id, None).unwrap();
    assert!(!recent.exists());
}

/// A deleted profile takes its conversation out of the copies as well, and a
/// library that goes back to one does not bring it back.
#[test]
fn a_deleted_profile_leaves_the_copies() {
    let (_dir, c) = open();
    let mine = c.active_profile().unwrap().id;
    let other = c.create_profile(&named("Other"), None).unwrap();
    c.switch_profile(other.id, None, None).unwrap();
    let r = c.record_chat(me(), true).unwrap();
    r.line(line("a", "viewer_one", now(), "@test_me walrus"));
    r.finish();
    let conn = pa_library::twitch_chat::connect(c.path()).unwrap();
    let copy = backups::make_copy(&conn, c.path(), backups::CopyKind::Daily).unwrap();
    let has = || {
        let bytes = std::fs::read(&copy).unwrap();
        bytes.windows(6).any(|w| w == b"walrus")
    };
    assert!(has());
    c.switch_profile(mine, None, None).unwrap();
    c.delete_profile(other.id, None).unwrap();
    for _ in 0..100 {
        if !pa_library::twitch_chat::unfinished(&conn).unwrap() {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(100));
    }
    assert!(!has());
    assert!(backups::is_intact(&copy));
}

/// The app has one Twitch sign-in for all profiles: signing out takes the
/// conversations of the account from each of them.
#[test]
fn an_account_is_deleted_in_every_profile() {
    let (_dir, c) = open();
    let mine = c.active_profile().unwrap().id;
    let settings = ProfileSettings {
        name: "Other".into(),
        ..ProfileSettings::default()
    };
    let r = c.record_chat(me(), true).unwrap();
    r.line(line("a", "viewer_one", now(), "@test_me hello"));
    r.finish();
    let other = c.create_profile(&settings, None).unwrap();
    c.switch_profile(other.id, None, None).unwrap();
    assert_eq!(c.chat_account_lines("1001").unwrap(), 1);
    assert_eq!(c.chat_account_lines("2002").unwrap(), 0);
    c.chat_delete(None, Scope::Account, "1001", "", false)
        .unwrap();
    assert_eq!(c.chat_account_lines("1001").unwrap(), 0);
    c.switch_profile(mine, None, None).unwrap();
    assert!(ids(&c).is_empty());
}

/// The power went right after «Delete»: the next start finishes it, in the
/// copies too.
#[test]
fn a_deletion_goes_on_after_a_crash() {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.db");
    {
        let c = Catalog::open(&db).unwrap();
        let r = c.record_chat(me(), true).unwrap();
        r.line(line("a", "viewer_one", now(), "@test_me walrus"));
        r.finish();
    }
    let conn = pa_library::open(&db).unwrap();
    let copy = backups::make_copy(&conn, &db, backups::CopyKind::Daily).unwrap();
    pa_library::twitch_chat::remember(&conn, 1, &[Forget::all(now())]).unwrap();
    drop(conn);
    let c = Catalog::open(&db).unwrap();
    let conn = pa_library::twitch_chat::connect(&db).unwrap();
    let mut left = 100;
    while pa_library::twitch_chat::unfinished(&conn).unwrap() && left > 0 {
        std::thread::sleep(std::time::Duration::from_millis(100));
        left -= 1;
    }
    assert!(ids(&c).is_empty());
    let bytes = std::fs::read(&copy).unwrap();
    assert!(!bytes.windows(6).any(|w| w == b"walrus"));
}

/// Closing the chat takes what a moderator deleted out of the copies.
#[test]
fn moderated_text_leaves_the_copies_with_the_chat() {
    let (_dir, c) = open();
    let r = c.record_chat(me(), true).unwrap();
    r.line(line("a", "viewer_one", now(), "@test_me walrus"));
    r.flush();
    let conn = pa_library::twitch_chat::connect(c.path()).unwrap();
    let copy = backups::make_copy(&conn, c.path(), backups::CopyKind::Daily).unwrap();
    let has = || {
        let bytes = std::fs::read(&copy).unwrap();
        bytes.windows(6).any(|w| w == b"walrus")
    };
    assert!(has());
    r.moderated(Moderation::Message {
        message_id: "a".into(),
    });
    r.finish();
    assert!(!has());
}

// --- Through files --------------------------------------------------------------

#[test]
fn a_reinstall_brings_the_conversations_back() {
    let (dir, cloud) = storage();
    let t = now() - 300 * DAY;
    let phone = device("phone");
    let asked = line("q", "viewer_one", t, "which game is it");
    phone.say(&[asked.clone(), answer("a", &asked, t + 1, "the secret one")]);
    // The whole round of cloud sync does it, not only its part.
    let round = |d: &Device| {
        d.catalog.set_seal_key(Some(key(1))).unwrap();
        let run = d
            .catalog
            .run_cloud_sync(d.id, family::trust(d.id), &cloud)
            .unwrap();
        assert_eq!(run.status.last_error, None);
    };
    round(&phone);
    let status = phone.catalog.chat_files_status(Dest::Cloud).unwrap();
    assert!(status.last_ms.is_some() && status.error.is_none() && !status.deleting);

    // Another device, and the same one after a reinstall under its old id.
    for id in ["tv", "phone"] {
        let fresh = device(id);
        round(&fresh);
        assert_eq!(fresh.ids(), ["a", "q"]);
        assert_eq!(fresh.found("secret"), ["a"]);
        assert_eq!(fresh.found("@viewer_one"), ["q"]);
    }
    let text = raw(dir.path());
    for word in ["secret", "viewer_one", "test_me", "test_channel", "game"] {
        assert!(!text.contains(word), "{word} in the storage");
    }
}

#[test]
fn another_key_reads_nothing() {
    let (_dir, cloud) = storage();
    let phone = device("phone");
    phone.say(&[line("a", "viewer_one", now(), "@test_me secret")]);
    phone.round(&cloud);
    assert!(plain(&cloud, &key(1)).contains("secret"));
    let tv = device("tv");
    // Another account's key: another family, or the same id by chance.
    for other in [
        SealKey::new("other", 1, &[9; 32]),
        SealKey::new("fam", 1, &[9; 32]),
    ] {
        assert!(!tv.round_with(&cloud, &other, ChatLimits::default()));
        assert!(tv.ids().is_empty());
        assert!(!plain(&cloud, &other).contains("secret"));
    }
}

/// Counts what is asked of a storage.
#[derive(Debug)]
struct Counted {
    fs: LocalFs,
    calls: std::sync::atomic::AtomicUsize,
    writable: bool,
}

impl Counted {
    fn new(dir: &Path, writable: bool) -> Self {
        Self {
            fs: LocalFs::new(dir).unwrap(),
            calls: std::sync::atomic::AtomicUsize::new(0),
            writable,
        }
    }

    fn take(&self) -> usize {
        self.calls.swap(0, std::sync::atomic::Ordering::Relaxed)
    }

    fn count(&self) {
        self.calls
            .fetch_add(1, std::sync::atomic::Ordering::Relaxed);
    }
}

impl Vfs for Counted {
    fn list(&self, dir: &VfsPath) -> pa_vfs::Result<Vec<DirEntry>> {
        self.count();
        self.fs.list(dir)
    }
    fn stat(&self, path: &VfsPath) -> pa_vfs::Result<Metadata> {
        self.count();
        self.fs.stat(path)
    }
    fn open(&self, path: &VfsPath) -> pa_vfs::Result<Box<dyn ByteSource>> {
        self.count();
        self.fs.open(path)
    }
    fn as_write(&self) -> Option<&dyn pa_vfs::VfsWrite> {
        self.writable.then(|| self.fs.as_write()).flatten()
    }
}

#[test]
fn a_quiet_round_costs_a_listing_and_without_consent_nothing() {
    let (dir, _) = storage();
    let cloud = Counted::new(dir.path(), true);
    let phone = device("phone");
    let tv = device("tv");
    phone.say(&[line("a", "viewer_one", now(), "@test_me hi")]);
    phone.catalog.set_chat_sync(false).unwrap();
    phone.round(&cloud);
    assert_eq!(cloud.take(), 0);
    phone.catalog.set_chat_sync(true).unwrap();
    phone.round(&cloud);
    tv.round(&cloud);
    phone.round(&cloud);
    cloud.take();
    phone.round(&cloud);
    tv.round(&cloud);
    assert_eq!(cloud.take(), 2);
}

#[test]
fn a_storage_that_is_only_read_still_restores() {
    let (dir, cloud) = storage();
    let phone = device("phone");
    phone.say(&[line("a", "viewer_one", now(), "@test_me hi")]);
    phone.round(&cloud);
    let tv = device("tv");
    tv.say(&[line("b", "viewer_two", now(), "@test_me hi")]);
    let locked = Counted::new(dir.path(), false);
    tv.round(&locked);
    assert_eq!(tv.ids().len(), 2);
    let st = tv.catalog.chat_files_status(Dest::Cloud).unwrap();
    assert!(st.read_only && st.error.is_none());
    // Paid again: what waited goes out.
    tv.round(&cloud);
    phone.round(&cloud);
    assert_eq!(phone.ids().len(), 2);
}

#[test]
fn a_deletion_reaches_the_cloud_and_a_device_that_was_away() {
    let (_dir, cloud) = storage();
    let t = now() - 40 * DAY;
    let (phone, tv, laptop) = (device("phone"), device("tv"), device("laptop"));
    phone.say(&[
        line("a", "viewer_one", t, "@test_me secret from phone"),
        line("k", "viewer_two", t + 1, "@test_me keep this"),
    ]);
    laptop.say(&[
        line("b", "viewer_one", t + 2, "@test_me secret from laptop"),
        line("l", "viewer_two", t + 3, "@test_me keep that"),
    ]);
    for d in [&phone, &laptop, &tv, &phone, &laptop] {
        d.round(&cloud);
        tick();
    }
    assert_eq!(phone.ids().len(), 4);
    // The laptop goes away with a line it has not sent yet.
    laptop.say(&[line("n", "viewer_one", t + 4, "@test_me secret unsent")]);

    tv.catalog
        .chat_forget(Forget::new(
            Scope::Person,
            "id_viewer_one",
            "viewer_one",
            now(),
        ))
        .unwrap();
    assert!(tv.catalog.chat_files_status(Dest::Cloud).unwrap().deleting);
    assert_eq!(tv.catalog.chat_deleting().unwrap(), [Dest::Cloud]);
    tv.round(&cloud);
    // At once, without waiting for the owners of the files.
    assert!(!tv.catalog.chat_files_status(Dest::Cloud).unwrap().deleting);
    let text = plain(&cloud, &key(1));
    assert!(!text.contains("secret"), "{text}");
    assert!(text.contains("keep this") && text.contains("keep that"));

    for d in [&phone, &laptop, &tv, &phone, &laptop, &tv] {
        tick();
        d.round(&cloud);
        assert!(!plain(&cloud, &key(1)).contains("secret"), "after {}", d.id);
    }
    for d in [&phone, &laptop, &tv] {
        assert_eq!(d.ids(), ["l", "k"], "{}", d.id);
        assert!(d.found("secret").is_empty());
    }
    // A new device gets what is left.
    let fresh = device("ka");
    fresh.round(&cloud);
    assert_eq!(fresh.ids(), ["l", "k"]);
}

#[test]
fn deleted_by_a_moderator_everywhere() {
    let (_dir, cloud) = storage();
    let t = now() - 60_000;
    let (phone, tv) = (device("phone"), device("tv"));
    phone.say(&[line("a", "viewer_one", t, "@test_me rude")]);
    phone.round(&cloud);
    tv.round(&cloud);
    // Only the TV sees it deleted.
    let r = tv.catalog.record_chat(me(), true).unwrap();
    r.moderated(Moderation::Message {
        message_id: "a".into(),
    });
    r.finish();
    for d in [&tv, &phone, &tv] {
        tick();
        d.round(&cloud);
    }
    assert!(phone.found("rude").is_empty());
    assert_eq!(phone.ids(), ["a"]);
    assert!(!plain(&cloud, &key(1)).contains("rude"));
}

/// The phone writes a message down and is closed; the TV that never had it
/// sees the deletion. The text stays nowhere.
#[test]
fn deleted_by_a_moderator_while_it_was_on_the_way() {
    let (_dir, cloud) = storage();
    let t = now() - 60_000;
    let (phone, tv) = (device("phone"), device("tv"));
    let asked = line("q", "viewer_two", t - 1, "rude question");
    phone.say(&[
        line("a", "viewer_one", t, "@test_me rude"),
        answer("r", &asked, t, "fine"),
    ]);
    let r = tv.catalog.record_chat(me(), true).unwrap();
    for id in ["a", "q"] {
        r.moderated(Moderation::Message {
            message_id: id.into(),
        });
    }
    r.finish();
    for d in [&phone, &tv, &phone, &tv, &phone] {
        tick();
        d.round(&cloud);
    }
    for d in [&phone, &tv] {
        assert!(d.found("rude").is_empty(), "{}", d.id);
        assert_eq!(d.found("fine"), ["r"]);
        assert_eq!(d.ids().len(), 2);
    }
    assert!(!plain(&cloud, &key(1)).contains("rude"));
}

#[test]
fn a_library_that_went_back_catches_up_and_stays_clean() {
    let (_dir, cloud) = storage();
    let t = now() - 5 * DAY;
    let mut phone = device("phone");
    let tv = device("tv");
    phone.say(&[
        line("a", "viewer_one", t, "@test_me old"),
        line("s", "viewer_two", t + 1, "@test_me secret"),
    ]);
    phone.round(&cloud);
    tv.round(&cloud);
    phone.catalog.checkpoint().unwrap();
    let db = phone.catalog.path().to_path_buf();
    let copy: PathBuf = phone.dir.path().join("copy.db");
    std::fs::copy(&db, &copy).unwrap();

    phone.say(&[line("b", "viewer_one", t + 2, "@test_me new")]);
    phone
        .catalog
        .chat_forget(Forget::new(
            Scope::Person,
            "id_viewer_two",
            "viewer_two",
            now(),
        ))
        .unwrap();
    phone.round(&cloud);
    let gone = Catalog::open(phone.dir.path().join("other.db")).unwrap();
    drop(std::mem::replace(&mut phone.catalog, gone));
    for ext in ["-wal", "-shm"] {
        let _ = std::fs::remove_file(format!("{}{ext}", db.display()));
    }
    std::fs::copy(&copy, &db).unwrap();
    phone.catalog = Catalog::open(&db).unwrap();
    // The list beside the copies: deleted stays deleted before any round.
    assert_eq!(phone.ids(), ["a"]);
    tick();
    phone.round(&cloud);
    assert_eq!(phone.ids(), ["b", "a"]);
    tick();
    tv.round(&cloud);
    assert_eq!(tv.ids(), ["b", "a"]);
    assert!(!plain(&cloud, &key(1)).contains("secret"));
    // And it goes on writing.
    phone.say(&[line("c", "viewer_one", t + 3, "@test_me newer")]);
    phone.round(&cloud);
    tick();
    tv.round(&cloud);
    assert_eq!(tv.ids(), ["c", "b", "a"]);
}

#[test]
fn the_files_have_a_limit_and_the_oldest_lines_stay_on_the_devices() {
    let (_dir, cloud) = storage();
    let limits = ChatLimits {
        file: 20_000,
        family: 60_000,
        added: 10_000,
        lines: 100_000,
    };
    let (phone, tv) = (device("phone"), device("tv"));
    let t = now() - 100 * DAY;
    let many: Vec<Line> = (0..1500)
        .map(|i| {
            let word = i * 7919 % 10_007;
            line(
                &format!("m{i:05}-{word:x}"),
                "viewer_one",
                t + i * 1000,
                &format!("@test_me message {word} of {i}"),
            )
        })
        .collect();
    for part in many.chunks(100) {
        phone.say(part);
        phone.round_with(&cloud, &key(1), limits);
        tick();
        tv.round_with(&cloud, &key(1), limits);
        let size: u64 = pages::CHAT
            .list(&cloud)
            .unwrap()
            .iter()
            .map(|f| f.size)
            .sum();
        assert!(size <= 60_000 + 20_000, "{size}");
    }
    assert_eq!(phone.ids().len(), 1500);
    // The TV was there all the time.
    assert_eq!(tv.ids().len(), 1500);
    let floor = phone
        .catalog
        .chat_files_status(Dest::Cloud)
        .unwrap()
        .older_only_here_ms
        .unwrap();
    // A new one gets the newest part, without holes.
    let fresh = device("laptop");
    fresh.round_with(&cloud, &key(1), limits);
    let got = fresh.ids();
    let newer = many.iter().filter(|l| l.ts_ms > floor).count();
    assert!(newer > 100 && got.len() >= newer, "{} {newer}", got.len());
    assert_eq!(got[..newer], phone.ids()[..newer]);
}

#[test]
fn a_new_family_key_and_a_removed_device() {
    let (_dir, cloud) = storage();
    let (phone, tv) = (device("phone"), device("tv"));
    let t = now() - DAY;
    phone.say(&[line("a", "viewer_one", t, "@test_me one")]);
    tv.say(&[line("b", "viewer_one", t + 1, "@test_me two")]);
    for d in [&phone, &tv, &phone] {
        tick();
        d.round(&cloud);
    }
    // The key changes; the TV never comes back.
    let limits = ChatLimits::default();
    tick();
    phone.round_with(&cloud, &key(2), limits);
    let fresh = device("laptop");
    fresh.round_with(&cloud, &key(2), limits);
    assert_eq!(fresh.ids(), ["b", "a"], "the lines of the TV went over");
    // The TV with the old key reads nothing new and breaks nothing.
    tv.round_with(&cloud, &key(1), limits);
    assert_eq!(tv.ids(), ["b", "a"]);
    assert!(plain(&cloud, &key(2)).contains("one"));
    // With the new one it is in again.
    tv.say(&[line("c", "viewer_one", t + 2, "@test_me three")]);
    tick();
    tv.round_with(&cloud, &key(2), limits);
    phone.round_with(&cloud, &key(2), limits);
    assert_eq!(phone.ids(), ["c", "b", "a"]);
}

/// The family after the TV was removed from it.
struct WithoutTv(&'static dyn FolderTrust);

impl FolderTrust for WithoutTv {
    fn device_id(&self) -> &str {
        self.0.device_id()
    }
    fn sign(&self, text: &str) -> String {
        self.0.sign(text)
    }
    fn check_device(&self, device: &str) -> Result<(), Refusal> {
        if device == "tv" {
            return Err(Refusal::Revoked);
        }
        self.0.check_device(device)
    }
    fn verify(&self, device: &str, text: &str, sig: &str) -> Result<(), Refusal> {
        self.0.verify(device, text, sig)
    }
}

#[test]
fn the_file_of_a_removed_device_goes_and_its_lines_stay() {
    let (_dir, cloud) = storage();
    let (phone, tv) = (device("phone"), device("tv"));
    tv.say(&[line("b", "viewer_one", now(), "@test_me two")]);
    tv.round(&cloud);
    phone.round(&cloud);
    phone
        .catalog
        .chat_files_round(
            Dest::Cloud,
            &WithoutTv(phone.trust()),
            &cloud,
            &key(2),
            ChatLimits::default(),
        )
        .unwrap();
    let files = pages::CHAT.list(&cloud).unwrap();
    assert_eq!(files.len(), 1);
    assert_eq!(files[0].device, "phone");
    assert!(plain(&cloud, &key(2)).contains("two"));
}

#[test]
fn turned_off_the_own_file_goes() {
    let (dir, cloud) = storage();
    let phone = device("phone");
    phone.say(&[line("a", "viewer_one", now(), "@test_me hi")]);
    phone.round(&cloud);
    assert_eq!(pages::CHAT.list(&cloud).unwrap().len(), 1);
    let status = || phone.catalog.chat_files_status(Dest::Cloud).unwrap();
    phone.catalog.set_chat_sync(false).unwrap();
    // The subscription ended first: the file stays, and that is said.
    phone.round(&Counted::new(dir.path(), false));
    assert_eq!(pages::CHAT.list(&cloud).unwrap().len(), 1);
    assert!(status().holds && status().read_only && !status().deleting);
    phone
        .catalog
        .chat_delete(None, Scope::Message, "gone", "", false)
        .unwrap();
    assert!(status().deleting);
    phone.round(&cloud);
    assert!(pages::CHAT.list(&cloud).unwrap().is_empty());
    assert!(!status().holds && !status().deleting);
    assert_eq!(phone.ids(), ["a"]);
    phone.catalog.set_chat_sync(true).unwrap();
    phone.round(&cloud);
    assert!(plain(&cloud, &key(1)).contains("hi"));
}

// --- The home network --------------------------------------------------------------

/// Delivers what `from` says to the others and their answers back, until
/// it is quiet. `lost` decides whether a message is lost.
fn deliver(devices: &[Device], from: usize, bodies: Vec<String>, lost: &mut impl FnMut() -> bool) {
    let mut queue: Vec<(usize, usize, String)> = Vec::new();
    for b in bodies {
        for to in (0..devices.len()).filter(|to| *to != from) {
            queue.push((from, to, b.clone()));
        }
    }
    let mut sent = 0;
    while let Some((from, to, body)) = queue.pop() {
        sent += 1;
        assert!(sent < 2000, "the devices do not stop talking");
        if lost() {
            continue;
        }
        for a in devices[to].catalog.chat_receive(&body).unwrap() {
            queue.push((to, from, a));
        }
    }
}

#[test]
fn news_reach_the_home_network_at_once() {
    let devices = [device("phone"), device("tv")];
    let t = now();
    devices[0].catalog.chat_news().unwrap();
    devices[0].say(&[
        line("a", "viewer_one", t, "@test_me hi"),
        line("b", "viewer_one", t, "crowd"),
    ]);
    let news = devices[0].catalog.chat_news().unwrap();
    assert_eq!(news.len(), 1);
    assert!(!news[0].contains("crowd"), "the crowd stays here");
    deliver(&devices, 0, news, &mut || false);
    assert_eq!(devices[1].ids(), ["a"]);
    // The TV does not write into the cloud what the phone is going to.
    let (_dir, cloud) = storage();
    devices[1].round(&cloud);
    assert!(!plain(&cloud, &key(1)).contains("@test_me hi"));

    devices[1].catalog.chat_forget(Forget::all(now())).unwrap();
    let news = devices[1].catalog.chat_news().unwrap();
    deliver(&devices, 1, news, &mut || false);
    assert!(devices[0].ids().is_empty());
    // Without consent nothing is said and nothing taken.
    devices[0].catalog.set_chat_sync(false).unwrap();
    assert!(devices[0].catalog.chat_hello().unwrap().is_empty());
}

/// What a device missed is found by comparing, not only whole lines: the
/// place in the recording, a deletion, the quote that went with it.
#[test]
fn what_was_missed_is_found_by_comparing() {
    let devices = [device("phone"), device("tv")];
    let t = now() - 60_000;
    let asked = line("q", "viewer_two", t, "bad words");
    let said = [
        line("a", "viewer_one", t, "@test_me hi"),
        line("b", "viewer_one", t + 1, "@test_me rude"),
        answer("r", &asked, t + 2, "fine"),
    ];
    for d in &devices {
        d.say(&said);
        d.catalog.chat_news().unwrap();
    }
    let r = devices[0].catalog.record_chat(me(), true).unwrap();
    r.replayed(Line {
        vod_id: "900".into(),
        vod_offset_ms: 7000,
        ..said[0].clone()
    });
    for id in ["b", "q"] {
        r.moderated(Moderation::Message {
            message_id: id.into(),
        });
    }
    r.finish();
    // The news gets lost.
    assert!(!devices[0].catalog.chat_news().unwrap().is_empty());
    let hello = devices[1].catalog.chat_hello().unwrap();
    deliver(&devices, 1, hello, &mut || false);
    let get = |d: &Device, q: &str| {
        let f = WordFilter::default();
        d.catalog.chat_search(q, &f, 9).unwrap().remove(0).line
    };
    let tv = &devices[1];
    assert_eq!(get(tv, "hi").vod_id, "900");
    assert_eq!(get(tv, "fine").reply_text, "");
    assert!(tv.found("rude").is_empty());
    // Now they are equal: a hello is not answered with a request.
    let hello = devices[1].catalog.chat_hello().unwrap();
    for body in hello {
        for a in devices[0].catalog.chat_receive(&body).unwrap() {
            assert!(!a.contains("\"want\""), "{a}");
        }
    }
}

/// The deletion comes over the home network before the message does.
#[test]
fn a_moderator_is_told_back_over_the_home_network() {
    let devices = [device("phone"), device("tv")];
    devices[0].say(&[line("a", "viewer_one", now(), "@test_me rude")]);
    let r = devices[1].catalog.record_chat(me(), true).unwrap();
    r.moderated(Moderation::Message {
        message_id: "a".into(),
    });
    r.finish();
    let news = devices[0].catalog.chat_news().unwrap();
    deliver(&devices, 0, news, &mut || false);
    let back = devices[1].catalog.chat_news().unwrap();
    deliver(&devices, 1, back, &mut || false);
    for d in &devices {
        assert!(d.found("rude").is_empty(), "{}", d.id);
        assert_eq!(d.ids(), ["a"]);
        assert!(d.catalog.chat_news().unwrap().is_empty(), "{}", d.id);
    }
}

#[test]
fn three_devices_come_to_the_same_history() {
    for seed in 1..=6u64 {
        converge(seed);
    }
}

fn converge(seed: u64) {
    let mut state = seed.wrapping_mul(0x9E37_79B9_7F4A_7C15);
    let mut rnd = move |n: u64| {
        state ^= state >> 12;
        state ^= state << 25;
        state ^= state >> 27;
        (state.wrapping_mul(0x2545_F491_4F6C_DD1D) >> 33) % n
    };
    let (_dir, cloud) = storage();
    let devices = [device("phone"), device("tv"), device("laptop")];
    let base = now() - 20 * DAY;
    let mut deleted: HashMap<String, i64> = HashMap::new();
    let mut said = 0;
    for step in 0..40 {
        let d = usize::try_from(rnd(3)).unwrap();
        let who = format!("viewer_{}", rnd(4));
        match rnd(10) {
            0..=4 => {
                let ts = base + i64::try_from(rnd(20)).unwrap() * DAY + step;
                devices[d].say(&[line(
                    &format!("s{step}"),
                    &who,
                    ts,
                    &format!("@test_me words of {who} {step}"),
                )]);
                said += 1;
            }
            5 => {
                let until = base + i64::try_from(rnd(10)).unwrap() * DAY;
                let f = Forget {
                    until_ms: until,
                    ..Forget::new(Scope::Person, &format!("id_{who}"), &who, now())
                };
                devices[d].catalog.chat_forget(f).unwrap();
                let e = deleted.entry(who).or_default();
                *e = until.max(*e);
                tick();
            }
            6 | 7 => {
                tick();
                devices[d].round(&cloud);
            }
            _ => {
                // A meeting where a third of the messages gets lost.
                let hello = devices[d].catalog.chat_hello().unwrap();
                deliver(&devices, d, hello, &mut || rnd(3) == 0);
            }
        }
    }
    assert!(said > 5);
    // Everybody is at home once.
    for d in 0..3 {
        let hello = devices[d].catalog.chat_hello().unwrap();
        deliver(&devices, d, hello, &mut || false);
    }
    let all: Vec<Vec<String>> = devices.iter().map(Device::ids).collect();
    assert_eq!(all[0], all[1], "seed {seed}");
    assert_eq!(all[0], all[2], "seed {seed}");
    for f in devices[0]
        .catalog
        .chat_search("words", &WordFilter::default(), 1000)
        .unwrap()
    {
        let until = deleted.get(&f.line.author).copied().unwrap_or(0);
        assert!(f.line.ts_ms > until, "seed {seed}: {:?}", f.line);
    }
    // And through the files alone, for a device that was never there.
    for _ in 0..3 {
        for d in &devices {
            tick();
            d.round(&cloud);
        }
    }
    let fresh = device("ka");
    fresh.round(&cloud);
    assert_eq!(fresh.ids(), all[0], "seed {seed}");
}
