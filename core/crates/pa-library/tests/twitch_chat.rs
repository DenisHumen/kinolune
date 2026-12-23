// SPDX-License-Identifier: MPL-2.0
//! TWI-053: the history of Twitch chat in the library. All people and
//! messages here are invented.

use std::path::Path;

use pa_library::rusqlite::Connection;
use pa_library::twitch_chat::{
    self as chat, Dest, FOREVER_MS, Forget, Line, Me, Moderation, Origin, Prefs, Scope, WordFilter,
    recent,
};
use pa_library::{backups, open, open_in_memory, profiles, repair};

const NOW: i64 = 1_790_000_000_000;
const HOUR: i64 = 60 * 60 * 1000;

fn me() -> Me {
    Me {
        id: "1001".into(),
        login: "test_me".into(),
    }
}

/// A line of `login` (Twitch id `u-<login>`, `1001` for `test_me`).
fn line(id: &str, login: &str, ts_ms: i64, text: &str) -> Line {
    Line {
        message_id: id.into(),
        account: "1001".into(),
        channel_id: "c-1".into(),
        channel: "test_channel".into(),
        author_id: if login == "test_me" {
            "1001".into()
        } else {
            format!("u-{login}")
        },
        author: login.into(),
        author_name: login.into(),
        ts_ms,
        text: text.into(),
        ..Line::default()
    }
}

fn answer(mut l: Line, to: &Line) -> Line {
    l.reply_id.clone_from(&to.message_id);
    l.reply_thread.clone_from(&to.message_id);
    l.reply_user_id.clone_from(&to.author_id);
    l.reply_user.clone_from(&to.author);
    l.reply_name.clone_from(&to.author_name);
    l.reply_text.clone_from(&to.text);
    l
}

fn ids(found: &[chat::Found]) -> Vec<&str> {
    found.iter().map(|f| f.line.message_id.as_str()).collect()
}

fn search(conn: &Connection, query: &str) -> Vec<String> {
    chat::search(conn, 1, query, &WordFilter::default(), 50)
        .unwrap()
        .into_iter()
        .map(|f| f.line.message_id)
        .collect()
}

/// Whether any file of the database at `db` has `text` in it.
fn on_disk(db: &Path, text: &str) -> bool {
    ["", "-wal"].iter().any(|ext| {
        let mut p = db.as_os_str().to_owned();
        p.push(ext);
        std::fs::read(p).is_ok_and(|b| b.windows(text.len()).any(|w| w == text.as_bytes()))
    })
}

#[test]
fn what_is_a_conversation() {
    let me = me();
    let other = line("a", "viewer_one", NOW, "hello there");
    let own_threads = |id: &str| id == "mine";
    assert!(!other.concerns(&me, own_threads));
    assert!(line("b", "test_me", NOW, "hi").concerns(&me, own_threads));
    for text in ["@Test_Me hi", "well, @test_me!", "(@test_me)"] {
        assert!(
            line("c", "viewer_one", NOW, text).concerns(&me, own_threads),
            "{text}"
        );
    }
    for text in ["test_me", "@test_me2 hi", "mail@test_me"] {
        assert!(
            !line("d", "viewer_one", NOW, text).concerns(&me, own_threads),
            "{text}"
        );
    }
    let mine = line("mine", "test_me", NOW, "question");
    assert!(answer(other.clone(), &mine).concerns(&me, |_| false));
    let mut deeper = answer(other.clone(), &line("x", "viewer_two", NOW, "yes"));
    assert!(!deeper.concerns(&me, own_threads));
    deeper.reply_thread = "mine".into();
    assert!(deeper.concerns(&me, own_threads), "a thread I started");
    // Signed out nothing is mine.
    assert!(!line("b", "test_me", NOW, "@test_me").concerns(&Me::default(), own_threads));
}

#[test]
fn a_message_is_there_once_and_people_are_found() {
    let conn = open_in_memory().unwrap();
    let one = line("a", "viewer_one", NOW, "@test_me привет, ёжик");
    let mine = answer(line("b", "test_me", NOW + 1, "и тебе @viewer_two"), &one);
    let done = chat::add(&conn, 1, &[one.clone(), mine.clone(), one.clone()]).unwrap();
    assert_eq!(done.added, ["a", "b"]);
    assert!(!chat::add(&conn, 1, &[mine, one]).unwrap().any());
    assert_eq!(chat::size(&conn, 1).unwrap().lines, 2);

    let people = chat::people(&conn, 1, "", 10).unwrap();
    let mut logins: Vec<_> = people.iter().map(|p| (p.login.as_str(), p.lines)).collect();
    logins.sort_unstable();
    assert_eq!(logins, [("viewer_one", 2), ("viewer_two", 1)]);
    // With and without `@`, by the beginning, by id.
    for query in ["viewer_o", "@Viewer_One"] {
        let found = chat::people(&conn, 1, query, 10).unwrap();
        assert_eq!(found.len(), 1, "{query}");
        assert_eq!(found[0].login, "viewer_one");
    }
    let person = chat::person(&conn, 1, "u-viewer_one", "").unwrap().unwrap();
    assert_eq!(person.last_ms, NOW + 1);
    let talk = chat::talk(&conn, 1, person.id, None, 10).unwrap();
    assert_eq!(ids(&talk), ["b", "a"], "both sides, newest first");
    let older = chat::talk(&conn, 1, person.id, Some(talk[0].id), 10).unwrap();
    assert_eq!(ids(&older), ["a"]);
}

#[test]
fn a_mentioned_person_becomes_known_and_may_change_the_login() {
    let conn = open_in_memory().unwrap();
    chat::add(&conn, 1, &[line("a", "test_me", NOW, "@viewer_one hi")]).unwrap();
    assert_eq!(chat::people(&conn, 1, "", 10).unwrap()[0].user_id, "");
    let mut reply = line("b", "viewer_one", NOW + 1, "@test_me hi");
    chat::add(&conn, 1, std::slice::from_ref(&reply)).unwrap();
    // The same person under a new login, mentioned by it first.
    chat::add(
        &conn,
        1,
        &[line("c", "test_me", NOW + 2, "@viewer_new nice")],
    )
    .unwrap();
    reply.message_id = "d".into();
    reply.ts_ms = NOW + 3;
    reply.author = "viewer_new".into();
    chat::add(&conn, 1, &[reply]).unwrap();
    let people = chat::people(&conn, 1, "", 10).unwrap();
    assert_eq!(people.len(), 1, "{people:?}");
    assert_eq!(
        (people[0].login.as_str(), people[0].lines),
        ("viewer_new", 4)
    );
}

#[test]
fn search_by_word_and_nick() {
    let conn = open_in_memory().unwrap();
    let mut named = line("d", "viewer_four", NOW + 3, "@test_me ok");
    named.author_name = "Зритель".into();
    let mut elsewhere = line("e", "viewer_one", NOW + 4, "@test_me Ёлка");
    elsewhere.channel = "other_channel".into();
    chat::add(
        &conn,
        1,
        &[
            line(
                "a",
                "viewer_one",
                NOW,
                "@test_me Привет, Ёлка! chan_Hype café",
            ),
            line("b", "test_me", NOW + 1, "@viewer_one елка красивая"),
            line(
                "c",
                "viewer_two",
                NOW + 2,
                "@test_me it's \"quoted\" OR not",
            ),
            named,
            elsewhere,
        ],
    )
    .unwrap();
    assert_eq!(search(&conn, "ёлка"), ["e", "b", "a"], "ё and case");
    assert_eq!(search(&conn, "прив"), ["a"], "the beginning of a word");
    assert_eq!(search(&conn, "елка крас"), ["b"], "every word");
    assert_eq!(search(&conn, "CAFE"), ["a"]);
    assert_eq!(search(&conn, "chan_hype"), ["a"], "`_` is a part of a word");
    assert_eq!(search(&conn, "hype"), Vec::<String>::new());
    assert_eq!(
        search(&conn, "@viewer_one"),
        ["e", "b", "a"],
        "nick: author and mention"
    );
    assert_eq!(search(&conn, "зритель"), ["d"], "the shown name");
    assert_eq!(
        search(&conn, "\"quoted\" OR"),
        ["c"],
        "no FTS syntax for the user"
    );
    for nothing in ["", "  ", "!!!", "\"", "*", "'"] {
        assert!(search(&conn, nothing).is_empty(), "{nothing:?}");
    }

    let person = chat::person(&conn, 1, "", "@viewer_one").unwrap().unwrap();
    let by = |filter: WordFilter| {
        let found = chat::search(&conn, 1, "елка", &filter, 50).unwrap();
        found
            .into_iter()
            .map(|f| f.line.message_id)
            .collect::<Vec<_>>()
    };
    let all = WordFilter::default();
    assert_eq!(
        by(WordFilter {
            person: Some(person.id),
            channel: Some("#Test_Channel".into()),
            ..all.clone()
        }),
        ["b", "a"]
    );
    assert_eq!(
        by(WordFilter {
            since_ms: Some(NOW + 1),
            until_ms: Some(NOW + 4),
            ..all.clone()
        }),
        ["b"]
    );
    let first = chat::search(&conn, 1, "елка", &all, 1).unwrap();
    assert_eq!(
        by(WordFilter {
            before: Some(first[0].id),
            ..all
        }),
        ["b", "a"]
    );
}

#[test]
fn another_profile_sees_nothing() {
    let conn = open_in_memory().unwrap();
    let kid = profiles::create(&conn, &settings("Second"), NOW)
        .unwrap()
        .id;
    let l = line("a", "viewer_one", NOW, "@test_me secret");
    chat::add(&conn, 1, std::slice::from_ref(&l)).unwrap();
    assert!(
        chat::search(&conn, kid, "secret", &WordFilter::default(), 9)
            .unwrap()
            .is_empty()
    );
    assert!(chat::people(&conn, kid, "", 9).unwrap().is_empty());
    assert_eq!(chat::get(&conn, kid, "a").unwrap(), None);
    let person = chat::people(&conn, 1, "", 9).unwrap()[0].id;
    assert!(
        chat::talk(&conn, kid, person, None, 9).unwrap().is_empty(),
        "not by a guessed number either"
    );
    // The same message in both; deleting a profile takes only its own.
    chat::add(&conn, kid, &[l]).unwrap();
    profiles::delete(&conn, kid).unwrap();
    assert_eq!(search(&conn, "secret"), ["a"]);
    integrity(&conn);
}

fn settings(name: &str) -> profiles::ProfileSettings {
    profiles::ProfileSettings {
        name: name.into(),
        ..profiles::ProfileSettings::default()
    }
}

/// The index agrees with the lines: a contentless index is only as right as
/// what it is told.
fn integrity(conn: &Connection) {
    let docs: i64 = conn
        .query_row("SELECT count(*) FROM twitch_chat_search_docsize", [], |r| {
            r.get(0)
        })
        .unwrap();
    let lines: i64 = conn
        .query_row("SELECT count(*) FROM twitch_chat_lines", [], |r| r.get(0))
        .unwrap();
    assert_eq!(docs, lines);
    conn.execute_batch(
        "INSERT INTO twitch_chat_search (twitch_chat_search) VALUES ('integrity-check')",
    )
    .unwrap();
    assert!(repair::quick_check(conn).is_empty());
}

#[test]
fn a_moderator_deletes() {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.db");
    let conn = open(&db).unwrap();
    let bad = line("bad", "viewer_one", NOW, "@test_me unspeakable zebra");
    let old = line("old", "viewer_one", NOW - 30 * HOUR, "@test_me long ago");
    let fine = line("fine", "viewer_two", NOW + 1, "@test_me fine");
    let reply = answer(line("r", "test_me", NOW + 2, "calm down"), &bad);
    chat::add(
        &conn,
        1,
        &[bad.clone(), old.clone(), fine.clone(), reply.clone()],
    )
    .unwrap();
    assert!(on_disk(&db, "zebra"));
    let one = Moderation::Message {
        message_id: "bad".into(),
    };
    assert_eq!(chat::moderate(&conn, 1, &one, NOW + 5).unwrap(), ["bad"]);
    let left = chat::get(&conn, 1, "bad").unwrap().unwrap();
    assert!(left.deleted);
    assert_eq!(
        (left.author.as_str(), left.text.as_str(), left.ts_ms),
        ("viewer_one", "", NOW)
    );
    let quote = chat::get(&conn, 1, "r").unwrap().unwrap();
    assert_eq!(
        (quote.text.as_str(), quote.reply_text.as_str()),
        ("calm down", "")
    );
    assert!(search(&conn, "zebra").is_empty());
    assert!(
        !on_disk(&db, "zebra"),
        "gone from the file, not only hidden"
    );
    // Another copy of it does not bring the text back, in either order.
    assert!(!chat::add(&conn, 1, &[bad, reply]).unwrap().any());
    assert_eq!(chat::get(&conn, 1, "bad").unwrap().unwrap().text, "");
    // A ban reaches a day back in this channel.
    let ban = Moderation::Person {
        channel: "Test_Channel".into(),
        login: "Viewer_One".into(),
    };
    assert!(chat::moderate(&conn, 1, &ban, NOW + 5).unwrap().is_empty());
    assert_eq!(
        chat::get(&conn, 1, "old").unwrap().unwrap().text,
        "@test_me long ago"
    );
    let clear = Moderation::Channel {
        channel: "test_channel".into(),
    };
    let mut gone = chat::moderate(&conn, 1, &clear, NOW + 5).unwrap();
    gone.sort();
    assert_eq!(gone, ["fine", "r"]);
    integrity(&conn);
}

#[test]
fn merging_does_not_depend_on_the_order() {
    let a = line("a", "viewer_one", NOW, "@test_me first");
    let mut a_deleted = a.clone();
    a_deleted.deleted = true;
    a_deleted.text.clear();
    let mut a_vod = a.clone();
    a_vod.vod_id = "900".into();
    a_vod.vod_offset_ms = 5000;
    let b = answer(line("b", "test_me", NOW + 1, "second"), &a);
    let c = line("c", "viewer_two", NOW + 2, "@test_me third");
    type Step<'a> = Box<dyn Fn(&Connection) + 'a>;
    let steps: Vec<Step<'_>> = vec![
        Box::new(|x| drop(chat::add(x, 1, std::slice::from_ref(&a)).unwrap())),
        Box::new(|x| drop(chat::add(x, 1, std::slice::from_ref(&a_deleted)).unwrap())),
        Box::new(|x| drop(chat::add(x, 1, std::slice::from_ref(&a_vod)).unwrap())),
        Box::new(|x| drop(chat::add(x, 1, std::slice::from_ref(&b)).unwrap())),
        Box::new(|x| drop(chat::add(x, 1, std::slice::from_ref(&c)).unwrap())),
        Box::new(|x| {
            let f = Forget::new(Scope::Person, "u-viewer_two", "viewer_two", NOW + 9);
            drop(chat::forget(x, 1, &[f]).unwrap());
        }),
    ];
    let state = |conn: &Connection| ["a", "b", "c"].map(|id| chat::get(conn, 1, id).unwrap());
    let mut want = None;
    let mut order: Vec<usize> = (0..steps.len()).collect();
    // One database for all orders: making one costs more than the steps.
    let conn = open_in_memory().unwrap();
    permutations(&mut order, 0, &mut |order| {
        conn.execute_batch("BEGIN").unwrap();
        for i in order {
            steps[*i](&conn);
        }
        integrity(&conn);
        let got = state(&conn);
        let want = want.get_or_insert_with(|| got.clone());
        assert_eq!(&got, want, "{order:?}");
        conn.execute_batch("ROLLBACK").unwrap();
    });
    let [a, b, c] = want.unwrap();
    let a = a.unwrap();
    assert!(a.deleted && a.text.is_empty() && a.vod_id == "900");
    assert_eq!(b.unwrap().reply_text, "");
    assert_eq!(c, None);
}

fn permutations(items: &mut Vec<usize>, from: usize, f: &mut impl FnMut(&[usize])) {
    if from == items.len() {
        return f(items);
    }
    for i in from..items.len() {
        items.swap(from, i);
        permutations(items, from + 1, f);
        items.swap(from, i);
    }
}

#[test]
fn a_replay_finds_the_live_line() {
    let conn = open_in_memory().unwrap();
    // «+1» twice at once stays two lines.
    let one = line("live-1", "test_me", NOW, "+1");
    let two = line("live-2", "test_me", NOW + 900, "+1");
    chat::add(&conn, 1, &[one, two]).unwrap();
    let replayed = |id: &str, ts: i64, offset: i64| {
        let mut l = line(id, "test_me", ts, "+1");
        l.vod_id = "900".into();
        l.vod_offset_ms = offset;
        l
    };
    let batch = [
        replayed("vod-1", NOW + 100, 7000),
        replayed("vod-2", NOW + 1000, 8000),
    ];
    for _ in 0..2 {
        assert!(chat::add(&conn, 1, &batch).unwrap().added.is_empty());
    }
    let offsets = ["live-1", "live-2"]
        .map(|id| chat::get(&conn, 1, id).unwrap().unwrap())
        .map(|l| (l.vod_id, l.vod_offset_ms));
    assert_eq!(offsets, [("900".into(), 7000), ("900".into(), 8000)]);
    // Another moment of the recording is another line.
    let later = [replayed("vod-3", NOW + 60_000, 67_000)];
    assert_eq!(chat::add(&conn, 1, &later).unwrap().added, ["vod-3"]);
}

#[test]
fn what_the_user_deletes_stays_deleted() {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.db");
    let conn = open(&db).unwrap();
    let theirs = line("a", "viewer_one", NOW, "@test_me about giraffes");
    let mine = answer(line("b", "test_me", NOW + 1, "giraffes indeed"), &theirs);
    let third = answer(
        line("c", "viewer_two", NOW + 2, "@test_me what about zebras"),
        &theirs,
    );
    let all = [theirs, mine, third];
    chat::add(&conn, 1, &all).unwrap();
    backups::make_copy(&conn, &db, backups::CopyKind::Daily).unwrap();
    let copy = backups::list(&db)[0].path.clone();
    assert!(on_disk(&copy, "giraffes"));

    let f = Forget::new(Scope::Person, "u-viewer_one", "viewer_one", NOW + 10);
    assert_eq!(
        chat::forget(&conn, 1, std::slice::from_ref(&f))
            .unwrap()
            .len(),
        1
    );
    assert_eq!(
        chat::forget_everywhere(&conn, &db).unwrap(),
        chat::Wiped {
            cleaned: 1,
            unreadable: 0
        }
    );
    // Both sides of the conversation and the quote in somebody else's line.
    assert_eq!(search(&conn, "about"), ["c"]);
    assert_eq!(chat::get(&conn, 1, "c").unwrap().unwrap().reply_text, "");
    let people = chat::people(&conn, 1, "", 9).unwrap();
    assert_eq!(people.len(), 1);
    assert!(!on_disk(&db, "giraffes"));
    assert!(!on_disk(&copy, "giraffes"));
    assert!(backups::is_intact(&copy));
    integrity(&conn);
    // Neither another device nor a second delete changes that.
    let again = chat::add(&conn, 1, &all).unwrap();
    assert!(again.added.is_empty() && again.refused);
    assert!(chat::forget(&conn, 1, &[f]).unwrap().is_empty());
    // What they write later is kept, until «do not keep this person».
    let later = line("d", "viewer_one", NOW + 20, "@test_me back again");
    assert_eq!(
        chat::add(&conn, 1, std::slice::from_ref(&later))
            .unwrap()
            .added,
        ["d"]
    );
    let never = Forget::new(Scope::Person, "u-viewer_one", "viewer_one", NOW + 30).forever();
    chat::forget(&conn, 1, &[never]).unwrap();
    let mut much_later = later;
    much_later.ts_ms += 1000 * HOUR;
    much_later.message_id = "e".into();
    assert!(
        !chat::add(&conn, 1, std::slice::from_ref(&much_later))
            .unwrap()
            .any()
    );
    // Taken back: new lines are kept again, the old ones stay gone.
    let undo = Forget::new(
        Scope::Person,
        "u-viewer_one",
        "viewer_one",
        NOW + 900 * HOUR,
    );
    chat::forget(&conn, 1, &[undo]).unwrap();
    assert_eq!(chat::add(&conn, 1, &[much_later]).unwrap().added, ["e"]);
    assert!(!chat::add(&conn, 1, &all).unwrap().any());
}

#[test]
fn every_scope_of_a_forget() {
    let cases: [(Forget, &[&str]); 6] = [
        (Forget::all(NOW + 1), &["late"]),
        (
            Forget::new(Scope::Account, "1001", "", NOW + 1),
            &["late", "other_account"],
        ),
        (
            Forget::new(Scope::Channel, "c-1", "test_channel", NOW + 1),
            &["elsewhere", "late"],
        ),
        (
            Forget::new(Scope::Person, "", "@Viewer_One", NOW + 1),
            &["elsewhere", "late"],
        ),
        (
            Forget::new(Scope::Message, "elsewhere", "", NOW + 1),
            &["late", "one", "other_account"],
        ),
        // Without a name nothing is meant, not everything.
        (
            Forget::new(Scope::Person, "", "", NOW + 1),
            &["elsewhere", "late", "one", "other_account"],
        ),
    ];
    for (f, want) in cases {
        let conn = open_in_memory().unwrap();
        let mut other_account = line("other_account", "viewer_one", NOW, "@else hi");
        other_account.account = "2002".into();
        let mut elsewhere = line("elsewhere", "viewer_two", NOW, "@test_me hi");
        elsewhere.channel_id = "c-2".into();
        elsewhere.channel = "second".into();
        let one = line("one", "viewer_one", NOW, "@test_me hi");
        let late = line("late", "viewer_one", NOW + 2, "@test_me hi");
        chat::add(&conn, 1, &[one, late, elsewhere, other_account]).unwrap();
        chat::forget(&conn, 1, std::slice::from_ref(&f)).unwrap();
        let mut left = search(&conn, "hi");
        left.sort();
        assert_eq!(left, want, "{f:?}");
        integrity(&conn);
    }
}

#[test]
fn deleting_everything_makes_the_list_short() {
    let conn = open_in_memory().unwrap();
    let old = Forget::new(Scope::Message, "a", "", NOW);
    let never = Forget::new(Scope::Person, "u-x", "x", NOW).forever();
    chat::forget(&conn, 1, &[old.clone(), never.clone()]).unwrap();
    chat::forget(&conn, 1, &[Forget::all(NOW + 5), old]).unwrap();
    let left = chat::forgets(&conn, 1).unwrap();
    assert_eq!(left, [Forget::all(NOW + 5), never]);
    assert_eq!(left[1].until_ms, FOREVER_MS);
}

#[test]
fn a_restart_and_a_rollback() {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.db");
    let conn = open(&db).unwrap();
    let kept = line("a", "viewer_one", NOW, "@test_me kept forever");
    let doomed = line("b", "viewer_two", NOW, "@test_me doomed walrus");
    chat::add(&conn, 1, &[kept, doomed]).unwrap();
    drop(conn);
    // A restart.
    let conn = open(&db).unwrap();
    assert_eq!(search(&conn, "forever"), ["a"]);
    let copy = backups::make_copy(&conn, &db, backups::CopyKind::Daily).unwrap();
    let pristine = std::fs::read(&copy).unwrap();
    let f = Forget::new(Scope::Person, "u-viewer_two", "viewer_two", NOW + 1);
    chat::forget(&conn, 1, &[f]).unwrap();
    chat::forget_everywhere(&conn, &db).unwrap();
    drop(conn);
    // The worst case: a copy that the cleaning did not reach.
    std::fs::write(&copy, pristine).unwrap();
    std::fs::write(&db, b"damaged").unwrap();
    let (conn, report) = repair::open_repairing(&db).unwrap();
    assert!(report.unwrap().restored.is_some());
    assert_eq!(search(&conn, "forever"), ["a"], "the copy brought it back");
    assert!(
        search(&conn, "walrus").is_empty(),
        "but not what was deleted"
    );
    assert_eq!(chat::forgets(&conn, 1).unwrap().len(), 1);
    assert!(!on_disk(&db, "walrus"));
    integrity(&conn);
}

/// Damaged pages: the lines come back by the ids their index lists, and the
/// words are searchable again.
#[test]
fn a_repair_keeps_the_conversations() {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.db");
    let conn = open(&db).unwrap();
    let lines: Vec<Line> = (0..2000)
        .map(|i| {
            line(
                &format!("m{i:04}"),
                "viewer_one",
                NOW + i * 1000,
                &format!("@test_me number{i} with some words to fill a page"),
            )
        })
        .collect();
    chat::add(&conn, 1, &lines).unwrap();
    conn.query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |_| Ok(()))
        .unwrap();
    drop(conn);
    // Break one leaf in the middle of the table.
    let mut bytes = std::fs::read(&db).unwrap();
    let at = bytes
        .windows(12)
        .position(|w| w == b"number1000 w")
        .expect("the text is in the file");
    let page = at / 4096 * 4096;
    bytes[page..page + 4096].fill(0xA5);
    std::fs::write(&db, bytes).unwrap();
    let (conn, report) = repair::open_repairing(&db).unwrap();
    assert!(report.is_some());
    let left = chat::size(&conn, 1).unwrap().lines;
    assert!((1900..2000).contains(&left), "{left} lines");
    assert_eq!(search(&conn, "number1999"), ["m1999"]);
    assert_eq!(chat::people(&conn, 1, "viewer", 9).unwrap()[0].lines, left);
    integrity(&conn);
}

#[test]
fn preferences_merge_by_time() {
    let conn = open_in_memory().unwrap();
    assert_eq!(chat::prefs(&conn, 1).unwrap(), Prefs::default());
    assert!(
        chat::synced_profiles(&conn).unwrap().is_empty(),
        "not asked"
    );
    chat::set_prefs(
        &conn,
        1,
        Prefs {
            sync: Some(true),
            recent_mb: Some(0),
            ..Prefs::default()
        },
    )
    .unwrap();
    assert!(chat::merge_keep(&conn, 1, false, 5).unwrap());
    assert!(!chat::merge_keep(&conn, 1, true, 4).unwrap());
    assert!(!chat::merge_keep(&conn, 1, true, 5).unwrap());
    let p = chat::prefs(&conn, 1).unwrap();
    assert_eq!((p.keep, p.sync, p.recent_mb), (false, Some(true), Some(0)));
    assert_eq!(
        chat::synced_profiles(&conn).unwrap(),
        [(1, "default".into())]
    );
}

#[test]
fn whose_file_has_a_line() {
    let conn = open_in_memory().unwrap();
    let a = line("a", "viewer_one", NOW, "@test_me hi");
    let b = line("b", "viewer_one", NOW + 1, "@test_me hi");
    chat::add(&conn, 1, std::slice::from_ref(&a)).unwrap();
    let from = |device| Origin::File {
        dest: Dest::Cloud,
        device,
    };
    let pending = |dest| {
        chat::lines_to_write(&conn, dest, "dev-b", 1, 0, false, 100)
            .unwrap()
            .into_iter()
            .map(|(_, l)| l.message_id)
            .collect::<Vec<_>>()
    };
    chat::merge(&conn, 1, &[a.clone(), b.clone()], from("dev-c")).unwrap();
    assert!(pending(Dest::Cloud).is_empty());
    assert_eq!(pending(Dest::Folder), ["b", "a"]);
    // Two files with one line: the lower id counts.
    chat::merge(&conn, 1, std::slice::from_ref(&a), from("dev-a")).unwrap();
    assert_eq!(chat::release(&conn, Dest::Cloud, "dev-c").unwrap(), 1);
    assert_eq!(pending(Dest::Cloud), ["b"]);
    // A deleted line is news for every file, and its holder has to write
    // its own anew.
    let gone = Moderation::Message {
        message_id: "a".into(),
    };
    chat::moderate(&conn, 1, &gone, NOW + 5).unwrap();
    assert_eq!(pending(Dest::Cloud), ["b", "a"]);
    let state = chat::sync_state(&conn, Dest::Cloud).unwrap();
    assert!(state.contains("\"dev-a\":1"), "{state}");
    // The caller's state and this mark do not touch each other.
    chat::set_sync_state(&conn, Dest::Cloud, r#"{"mine":1,"erased":{"x":1}}"#).unwrap();
    assert_eq!(chat::erased(&conn, Dest::Cloud).unwrap(), ["dev-a"]);
    chat::set_erased(&conn, Dest::Cloud, "dev-a", false).unwrap();
    assert!(chat::erased(&conn, Dest::Cloud).unwrap().is_empty());
    let state = chat::sync_state(&conn, Dest::Cloud).unwrap();
    assert!(state.contains("\"mine\":1"), "{state}");
    // An old file with the text does not count as having the line.
    let merged = chat::merge(&conn, 1, &[a], from("dev-a")).unwrap();
    assert!(merged.refused);
    assert_eq!(pending(Dest::Cloud), ["b", "a"]);
}

#[test]
fn equal_digests_mean_equal_lines() {
    let (x, y) = (open_in_memory().unwrap(), open_in_memory().unwrap());
    let day = chat::DAY_MS;
    let a = line("a", "viewer_one", NOW, "@test_me hi");
    let b = line("b", "viewer_one", NOW + day, "@test_me hi");
    chat::add(&x, 1, &[a.clone(), b.clone()]).unwrap();
    chat::add(&y, 1, std::slice::from_ref(&b)).unwrap();
    let (dx, dy) = (chat::digest(&x, 1).unwrap(), chat::digest(&y, 1).unwrap());
    assert_eq!((dx.len(), dy.len()), (2, 1));
    assert_eq!(dx[1], dy[0]);
    assert_eq!(
        chat::day_lines(&x, 1, dx[0].0).unwrap(),
        std::slice::from_ref(&a)
    );
    chat::add(&y, 1, &[a]).unwrap();
    assert_eq!(dx, chat::digest(&y, 1).unwrap());
    let gone = Moderation::Message {
        message_id: "a".into(),
    };
    chat::moderate(&y, 1, &gone, NOW + 5).unwrap();
    assert_ne!(dx, chat::digest(&y, 1).unwrap());
}

// --- The recent chat --------------------------------------------------------

fn crowd(n: i64, ts_ms: i64) -> Vec<Line> {
    (0..n)
        .map(|i| {
            line(
                &format!("r{ts_ms}-{i}"),
                &format!("viewer_{}", i % 50),
                ts_ms + i,
                &format!("message {i} Привет"),
            )
        })
        .collect()
}

#[test]
fn the_recent_chat_lives_a_day() {
    let dir = tempfile::tempdir().unwrap();
    let dir = dir.path().join("recent");
    let mut w = recent::Writer::new(dir.clone(), 100 << 20);
    for h in 0..30 {
        assert_eq!(
            w.add(&crowd(20, NOW + h * HOUR), NOW + h * HOUR).unwrap(),
            20
        );
    }
    let now = NOW + 29 * HOUR + 1000;
    let found = recent::search(&dir, "@Viewer_7", &WordFilter::default(), now, 1000).unwrap();
    let oldest = found.last().unwrap().line.ts_ms;
    assert!(now - oldest <= recent::KEEP_MS, "nothing older than a day");
    assert!(now - oldest >= 20 * HOUR, "but nearly a day");
    assert!(found.windows(2).all(|w| w[0].id > w[1].id));
    let two = recent::search(&dir, "привет", &WordFilter::default(), now, 2).unwrap();
    assert_eq!(two.len(), 2);
    // Without a writer (the chat is closed) the files still go in time.
    drop(w);
    recent::Writer::new(dir.clone(), 100 << 20).expire(now + 25 * HOUR);
    assert_eq!(recent::size(&dir), 0);
}

#[test]
fn the_recent_chat_keeps_its_limit() {
    let dir = tempfile::tempdir().unwrap();
    let limit = 1 << 20;
    let mut w = recent::Writer::new(dir.path().to_path_buf(), limit);
    let mut most = 0;
    for i in 0..80 {
        let now = NOW + i * 10_000;
        w.add(&crowd(256, now), now).unwrap();
        most = most.max(recent::size(dir.path()));
    }
    assert!(most <= limit * 5 / 4, "{most} bytes at the most");
    let now = NOW + 800_000;
    let newest = recent::search(dir.path(), "message", &WordFilter::default(), now, 1).unwrap();
    assert_eq!(
        newest[0].line.ts_ms,
        NOW + 790_000 + 255,
        "the old goes first"
    );
    drop(w);
    recent::clear(dir.path()).unwrap();
}

#[test]
fn the_recent_chat_obeys_deletes_and_shows_around() {
    let dir = tempfile::tempdir().unwrap();
    let dir = dir.path();
    let mut w = recent::Writer::new(dir.to_path_buf(), 100 << 20);
    let lines = crowd(100, NOW);
    w.add(&lines, NOW).unwrap();
    assert_eq!(w.add(&lines, NOW).unwrap(), 0, "once");
    let around = recent::around(dir, "test_channel", NOW + 50, NOW, 3).unwrap();
    let ts: Vec<i64> = around.iter().map(|f| f.line.ts_ms - NOW).collect();
    assert_eq!(ts, [47, 48, 49, 50, 51, 52]);
    let id = &lines[5].message_id;
    assert_eq!(recent::get(dir, id).unwrap().as_ref(), Some(&lines[5]));
    let one = Moderation::Message {
        message_id: id.clone(),
    };
    assert_eq!(recent::moderate(dir, &one, NOW).unwrap(), 1);
    let ban = Moderation::Person {
        channel: "test_channel".into(),
        login: "viewer_6".into(),
    };
    assert_eq!(recent::moderate(dir, &ban, NOW).unwrap(), 2);
    let f = Forget::new(Scope::Person, "u-viewer_7", "viewer_7", NOW + 1000);
    assert_eq!(recent::forget(dir, &[f]).unwrap(), 2);
    let left = recent::search(dir, "message", &WordFilter::default(), NOW, 1000).unwrap();
    assert_eq!(left.len(), 95);
    assert_eq!(recent::forget(dir, &[Forget::all(NOW + 1000)]).unwrap(), 95);
    // The writer goes on in the same file.
    assert_eq!(w.add(&crowd(5, NOW + 5000), NOW + 5000).unwrap(), 5);
}

#[test]
fn a_damaged_recent_file_is_dropped() {
    let dir = tempfile::tempdir().unwrap();
    let dir = dir.path();
    let mut w = recent::Writer::new(dir.to_path_buf(), 100 << 20);
    w.add(&crowd(10, NOW), NOW).unwrap();
    drop(w);
    std::fs::write(
        dir.join(format!("{}.db", NOW + 1)),
        b"not a database at all",
    )
    .unwrap();
    std::fs::write(dir.join(format!("{}.db", NOW + 2)), b"").unwrap();
    let all = WordFilter::default();
    assert_eq!(
        recent::search(dir, "message", &all, NOW, 99).unwrap().len(),
        10
    );
    std::fs::write(dir.join(format!("{}.db", NOW + 3)), [7; 9000]).unwrap();
    let mut w = recent::Writer::new(dir.to_path_buf(), 100 << 20);
    assert_eq!(w.add(&crowd(10, NOW + 500), NOW + 500).unwrap(), 10);
    assert_eq!(
        recent::search(dir, "message", &all, NOW, 99).unwrap().len(),
        20
    );
}

/// The estimate shown to the user against a real file.
#[test]
fn the_size_is_honest() {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.db");
    let conn = open(&db).unwrap();
    conn.query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |_| Ok(()))
        .unwrap();
    let empty = std::fs::metadata(&db).unwrap().len();
    let words = [
        "stream",
        "game",
        "сегодня",
        "классно",
        "why",
        "когда",
        "boss",
    ];
    let lines: Vec<Line> = (0..20_000usize)
        .map(|i| {
            let text: Vec<&str> = (0..6).map(|k| words[(i * 7 + k * k + i / 5) % 7]).collect();
            line(
                &format!("{i:08x}-1111-4222-8333-0123456789ab"),
                &format!("viewer_{}", i % 40),
                NOW + i64::try_from(i).unwrap() * 60_000,
                &format!("@test_me {} {i}", text.join(" ")),
            )
        })
        .collect();
    for part in lines.chunks(50) {
        chat::add(&conn, 1, part).unwrap();
    }
    conn.query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |_| Ok(()))
        .unwrap();
    let real = std::fs::metadata(&db).unwrap().len() - empty;
    let said = chat::size(&conn, 1).unwrap().bytes;
    eprintln!("{} bytes a line, {said} said, {real} real", real / 20_000);
    #[allow(clippy::cast_precision_loss)]
    let ratio = said as f64 / real as f64;
    assert!((0.7..1.4).contains(&ratio), "said {said}, real {real}");
}
