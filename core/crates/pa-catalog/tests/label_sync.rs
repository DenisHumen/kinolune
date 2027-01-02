// SPDX-License-Identifier: MPL-2.0
//! SYNC-013 done-when: two replicas — each its own catalog over its own
//! copy of the same files — edit categories, tags and ratings offline on
//! both sides; after they exchange their ops both have the same labels.
//! A category made on both with the same name merges, the newest write of
//! each label wins, deletes and removals stay, and nothing of a personal
//! library (UI-025) leaves the device.

use std::collections::BTreeMap;
use std::path::Path;

use pa_catalog::{Catalog, ItemKind, ItemRef, Lock};
use pa_scanner::CancelToken;
use pa_sync::{Op, OpBody};

fn media(root: &Path, rel: &str, seed: u8) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..150_000u32)
        .map(|i| (i as u8).wrapping_mul(31).wrapping_add(seed))
        .collect();
    std::fs::write(path, data).unwrap();
}

const FILES: [&str; 6] = [
    "Movies/Toy Story (1995)/Toy.Story.1995.1080p.mkv",
    "Movies/Arrival (2016)/Arrival.2016.1080p.mkv",
    "Movies/Dune (2021)/Dune.2021.2160p.mkv",
    "Shows/Bluey/Season 1/Bluey.S01E01.1080p.mkv",
    "Shows/Dark/Season 1/Dark.S01E01.1080p.mkv",
    "Home/Birthday/clip_0042.mkv",
];

/// TMDB ids of the shows: their work refs (`tmdb:tv:…`) name them across
/// devices.
const SHOW_IDS: [(&str, &str); 2] = [("Bluey", "82728"), ("Dark", "70523")];

struct Device {
    _dir: tempfile::TempDir,
    cat: Catalog,
}

impl Device {
    /// A device with its own library of the same files. `tmdb_dune`: this
    /// one also knows Dune's TMDB id (the other knows it by its file key).
    fn new(name: &str, tmdb_dune: bool) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join("media");
        for (i, rel) in FILES.iter().enumerate() {
            media(&root, rel, u8::try_from(i).unwrap() + 1);
        }
        let cat = Catalog::open(dir.path().join("library.db")).unwrap();
        cat.add_source(None, "local", "Media", root.to_str().unwrap(), None)
            .unwrap();
        cat.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
        let dev = Self { _dir: dir, cat };
        let conn = pa_library::open(dev.cat.path()).unwrap();
        conn.execute(
            "DELETE FROM matches WHERE file_id = (SELECT id FROM files WHERE path = ?1)",
            [format!("/{}", FILES[5])],
        )
        .unwrap();
        for (title, id) in SHOW_IDS {
            let ItemRef::Show(w) = dev.item(ItemKind::Show, title) else {
                unreachable!()
            };
            conn.execute(
                "INSERT INTO external_ids (work_id, provider, ext_kind, ext_id)
                 VALUES (?1, 'tmdb', 'tv', ?2)",
                pa_library::rusqlite::params![w, id],
            )
            .unwrap();
        }
        if tmdb_dune {
            let ItemRef::Movie(w) = dev.item(ItemKind::Movie, "Dune") else {
                unreachable!()
            };
            conn.execute(
                "INSERT INTO external_ids (work_id, provider, ext_kind, ext_id)
                 VALUES (?1, 'tmdb', 'movie', '438631')",
                [w],
            )
            .unwrap();
        }
        dev.cat.enable_sync(name).unwrap();
        dev
    }

    fn item(&self, kind: ItemKind, title: &str) -> ItemRef {
        let items = match kind {
            ItemKind::Movie => self.cat.movies().unwrap(),
            _ => self.cat.shows().unwrap(),
        };
        items
            .into_iter()
            .find(|m| m.title == title)
            .unwrap_or_else(|| panic!("no {title}"))
            .id
    }

    fn movie(&self, title: &str) -> ItemRef {
        self.item(ItemKind::Movie, title)
    }

    fn show(&self, title: &str) -> ItemRef {
        self.item(ItemKind::Show, title)
    }

    fn category(&self, name: &str) -> i64 {
        self.cat
            .labels()
            .categories()
            .unwrap()
            .into_iter()
            .find(|c| c.name.to_lowercase() == name.to_lowercase())
            .unwrap_or_else(|| panic!("no category {name}"))
            .id
    }

    /// Every label of the main library: categories with their items (by
    /// lower-case name), tags with their items, ratings.
    fn labels(&self) -> Labels {
        let labels = self.cat.labels();
        let titles = |items: Vec<pa_catalog::Item>| -> Vec<String> {
            let mut t: Vec<String> = items.into_iter().map(|i| i.title).collect();
            t.sort();
            t
        };
        let categories = labels
            .categories()
            .unwrap()
            .into_iter()
            .map(|c| {
                (
                    c.name.to_lowercase(),
                    titles(labels.category_items(c.id).unwrap()),
                )
            })
            .collect();
        let tags = labels
            .tags()
            .unwrap()
            .into_iter()
            .map(|t| {
                (
                    t.name.to_lowercase(),
                    titles(labels.tag_items(&t.name).unwrap()),
                )
            })
            .collect();
        let ratings = labels
            .rated_items(1)
            .unwrap()
            .into_iter()
            .map(|r| (r.item.title, r.stars))
            .collect();
        Labels {
            categories,
            tags,
            ratings,
        }
    }
}

#[derive(Debug, PartialEq, Eq)]
struct Labels {
    categories: BTreeMap<String, Vec<String>>,
    tags: BTreeMap<String, Vec<String>>,
    ratings: BTreeMap<String, u8>,
}

fn names(v: &[&str]) -> Vec<String> {
    v.iter().map(|s| (*s).to_owned()).collect()
}

/// Sends what each side has queued to the other until both are quiet, as
/// the LAN transport does. Returns every op that went over.
fn exchange(a: &Device, b: &Device) -> Vec<Op> {
    let mut sent = Vec::new();
    for _ in 0..10 {
        // A label change or sync start reconciles; here, every round.
        a.cat.sync_labels().unwrap();
        b.cat.sync_labels().unwrap();
        let from_a = a.cat.pending_ops(10_000).unwrap();
        let from_b = b.cat.pending_ops(10_000).unwrap();
        if from_a.is_empty() && from_b.is_empty() {
            return sent;
        }
        for (from, to, ops) in [(a, b, &from_a), (b, a, &from_b)] {
            for op in ops {
                to.cat.apply_remote(op).unwrap();
                from.cat.ack_op(op.op_id).unwrap();
            }
        }
        sent.extend(from_a);
        sent.extend(from_b);
    }
    panic!("the replicas never went quiet");
}

#[test]
fn categories_tags_and_ratings_converge_after_offline_edits_on_both() {
    let phone = Device::new("phone", true);
    let tv = Device::new("tv", false);

    // Offline, phone: two categories, tags, ratings.
    let p = phone.cat.labels();
    let watch = p.create_category("To watch").unwrap().id;
    p.set_in_category(watch, phone.movie("Dune"), true).unwrap();
    p.set_in_category(watch, phone.movie("Arrival"), true)
        .unwrap();
    let family = p.create_category("Family").unwrap().id;
    p.set_in_category(family, phone.movie("Toy Story"), true)
        .unwrap();
    p.add_tag(phone.movie("Dune"), "Sci-Fi").unwrap();
    p.add_tag(phone.show("Dark"), "Thriller").unwrap();
    p.set_rating(phone.movie("Dune"), Some(5)).unwrap();
    p.set_rating(phone.movie("Arrival"), Some(3)).unwrap();

    // Offline, TV: the same category under another case, its own ones, the
    // same tag spelled otherwise, a conflicting rating made later.
    let t = tv.cat.labels();
    let watch_tv = t.create_category("to watch").unwrap().id;
    t.set_in_category(watch_tv, tv.movie("Toy Story"), true)
        .unwrap();
    let kids = t.create_category("Kids").unwrap().id;
    t.set_in_category(kids, tv.show("Bluey"), true).unwrap();
    t.add_tag(tv.movie("Dune"), "sci-fi").unwrap();
    t.add_tag(tv.movie("Arrival"), "Aliens").unwrap();
    t.set_rating(tv.movie("Dune"), Some(4)).unwrap();
    t.set_rating(tv.movie("Toy Story"), Some(2)).unwrap();

    let ops = exchange(&phone, &tv);
    assert!(
        ops.iter().any(|o| matches!(
            &o.body,
            OpBody::CategoryItem { target, .. } if target == "tmdb:movie:438631"
        )),
        "Dune goes by its TMDB key from the phone"
    );
    assert!(
        ops.iter().any(|o| matches!(
            &o.body,
            OpBody::TagSet { target, .. } if target == "tmdb:tv:70523"
        )),
        "a show goes by its work ref"
    );
    assert!(
        ops.iter().any(|o| matches!(
            o.body,
            OpBody::Rating {
                rating: Some(10),
                ..
            }
        )),
        "five stars are rating 10"
    );

    let first = phone.labels();
    assert_eq!(first, tv.labels());
    assert_eq!(
        first.categories,
        BTreeMap::from([
            ("family".into(), names(&["Toy Story"])),
            ("kids".into(), names(&["Bluey"])),
            ("to watch".into(), names(&["Arrival", "Dune", "Toy Story"])),
        ])
    );
    assert_eq!(
        first.tags,
        BTreeMap::from([
            ("aliens".into(), names(&["Arrival"])),
            ("sci-fi".into(), names(&["Dune"])),
            ("thriller".into(), names(&["Dark"])),
        ])
    );
    assert_eq!(
        first.ratings,
        BTreeMap::from([
            ("Arrival".into(), 3),
            ("Dune".into(), 4),
            ("Toy Story".into(), 2),
        ])
    );
    // One category id on both sides after the merge.
    assert_eq!(
        phone.cat.labels().categories().unwrap().len(),
        tv.cat.labels().categories().unwrap().len()
    );

    // Offline again, both sides change the same things.
    let p = phone.cat.labels();
    p.rename_category(phone.category("Family"), "Family night")
        .unwrap();
    p.set_in_category(phone.category("To watch"), phone.movie("Arrival"), false)
        .unwrap();
    p.remove_tag(phone.movie("Dune"), "SCI-FI").unwrap();
    p.set_rating(phone.movie("Arrival"), None).unwrap();
    let t = tv.cat.labels();
    t.delete_category(tv.category("Kids")).unwrap();
    t.set_in_category(tv.category("To watch"), tv.show("Dark"), true)
        .unwrap();
    t.add_tag(tv.movie("Toy Story"), "Pixar").unwrap();
    t.set_rating(tv.movie("Arrival"), Some(5)).unwrap();

    exchange(&phone, &tv);
    let second = phone.labels();
    assert_eq!(second, tv.labels());
    assert_eq!(
        second.categories,
        BTreeMap::from([
            ("family night".into(), names(&["Toy Story"])),
            ("to watch".into(), names(&["Dark", "Dune", "Toy Story"])),
        ])
    );
    assert_eq!(
        second.tags,
        BTreeMap::from([
            ("aliens".into(), names(&["Arrival"])),
            ("pixar".into(), names(&["Toy Story"])),
            ("thriller".into(), names(&["Dark"])),
        ])
    );
    assert_eq!(
        second.ratings,
        BTreeMap::from([
            ("Arrival".into(), 5),
            ("Dune".into(), 4),
            ("Toy Story".into(), 2),
        ])
    );

    // Nothing echoes: quiet on both sides.
    assert_eq!(phone.cat.sync_labels().unwrap(), 0);
    assert_eq!(tv.cat.sync_labels().unwrap(), 0);

    // Replayed old ops (a journal pulled again) change nothing.
    for op in &ops {
        tv.cat.apply_remote(op).unwrap();
        phone.cat.apply_remote(op).unwrap();
    }
    assert_eq!(phone.labels(), second);
    assert_eq!(tv.labels(), second);
}

#[test]
fn labels_of_items_a_device_lacks_wait_for_them() {
    let phone = Device::new("phone", true);
    let tv = Device::new("tv", false);
    // The TV has no Dune yet (another source, not scanned).
    {
        let conn = pa_library::open(tv.cat.path()).unwrap();
        conn.execute("DELETE FROM works WHERE title = 'Dune'", [])
            .unwrap();
        conn.execute(
            "DELETE FROM files WHERE path = ?1",
            [format!("/{}", FILES[2])],
        )
        .unwrap();
    }
    let p = phone.cat.labels();
    let c = p.create_category("Epic").unwrap().id;
    p.set_in_category(c, phone.movie("Dune"), true).unwrap();
    p.add_tag(phone.movie("Dune"), "Desert").unwrap();
    p.set_rating(phone.movie("Dune"), Some(5)).unwrap();
    exchange(&phone, &tv);
    let on_tv = tv.labels();
    assert_eq!(on_tv.categories["epic"], Vec::<String>::new());
    assert!(on_tv.tags.is_empty());
    assert!(on_tv.ratings.is_empty());

    // Dune shows up on the TV: the labels that waited for it apply at the
    // next sync, and nothing goes back.
    let dir = tempfile::tempdir().unwrap();
    media(dir.path(), FILES[2], 3);
    let src = tv
        .cat
        .add_source(None, "local", "More", dir.path().to_str().unwrap(), None)
        .unwrap()
        .id;
    tv.cat
        .scan(Some(src), &CancelToken::new(), &mut |_| {})
        .unwrap();
    assert_eq!(tv.cat.sync_labels().unwrap(), 0);
    let on_tv = tv.labels();
    assert_eq!(on_tv.categories["epic"], names(&["Dune"]));
    assert_eq!(on_tv.tags["desert"], names(&["Dune"]));
    assert_eq!(on_tv.ratings["Dune"], 5);
    assert_eq!(phone.labels(), on_tv);
}

#[test]
fn personal_libraries_never_sync() {
    let phone = Device::new("phone", true);
    let tv = Device::new("tv", false);
    let source = phone.cat.sources().unwrap()[0].id;
    let vault = phone
        .cat
        .create_personal_library("Семья", &Lock::None)
        .unwrap()
        .id;
    phone
        .cat
        .add_personal_folder(vault, source, "Home")
        .unwrap();
    let clip = phone
        .cat
        .personal_items(vault, &Default::default(), Default::default())
        .unwrap()
        .into_iter()
        .find_map(|i| i.key)
        .expect("the clip is fingerprinted");
    let personal = phone.cat.personal_labels(vault);
    let c = personal.create_category("Секретное").unwrap().id;
    personal.set_in_category(c, clip.clone(), true).unwrap();
    personal.add_tag(clip.clone(), "Birthday").unwrap();
    personal.set_rating(clip.clone(), Some(5)).unwrap();
    // A main-library label still goes.
    phone
        .cat
        .labels()
        .add_tag(phone.movie("Arrival"), "Aliens")
        .unwrap();

    let ops = exchange(&phone, &tv);
    let clip_key = clip.to_string();
    assert!(!ops.is_empty());
    for op in &ops {
        let text = pa_sync::outbox::encode(op).unwrap();
        assert!(!text.contains("Секретное"), "{text}");
        assert!(!text.contains("Birthday"), "{text}");
        assert!(!text.contains(&clip_key), "{text}");
    }
    assert_eq!(
        tv.labels().tags,
        BTreeMap::from([("aliens".into(), names(&["Arrival"]))])
    );
    assert!(tv.labels().categories.is_empty());
}

/// BUG-656: favorites go to the other devices, whichever id each knows the
/// item by; the newest write wins and a removal stays removed.
#[test]
fn favorites_converge() {
    let favorites = |d: &Device| -> Vec<String> {
        let mut t: Vec<String> = d
            .cat
            .favorites(false)
            .unwrap()
            .into_iter()
            .map(|i| i.title)
            .collect();
        t.sort();
        t
    };
    let phone = Device::new("phone", true);
    let tv = Device::new("tv", false);
    phone.cat.set_favorite(phone.movie("Dune"), true).unwrap();
    phone.cat.set_favorite(phone.show("Bluey"), true).unwrap();
    tv.cat.set_favorite(tv.movie("Arrival"), true).unwrap();
    exchange(&phone, &tv);
    assert_eq!(favorites(&phone), names(&["Arrival", "Bluey", "Dune"]));
    assert_eq!(favorites(&tv), favorites(&phone));

    // Nothing is sent back under another key of the same item.
    assert_eq!(phone.cat.sync_labels().unwrap(), 0);
    assert_eq!(tv.cat.sync_labels().unwrap(), 0);

    tv.cat.set_favorite(tv.movie("Dune"), false).unwrap();
    exchange(&phone, &tv);
    assert_eq!(favorites(&phone), names(&["Arrival", "Bluey"]));
    assert_eq!(favorites(&tv), favorites(&phone));

    // Hidden from Home here only.
    phone
        .cat
        .set_favorite_pinned(phone.movie("Arrival"), false)
        .unwrap();
    exchange(&phone, &tv);
    assert_eq!(tv.cat.favorites(true).unwrap().len(), 2);
    assert_eq!(phone.cat.favorites(true).unwrap().len(), 1);
}

/// BUG-711: a device that has just joined hears of the hearts before it has
/// the films; they are there once the scan found them.
#[test]
fn a_favorite_waits_for_the_scan() {
    let pc = Device::new("pc", false);
    pc.cat.set_favorite(pc.movie("Dune"), true).unwrap();

    let dir = tempfile::tempdir().unwrap();
    let phone = Catalog::open(dir.path().join("library.db")).unwrap();
    phone.enable_sync("phone").unwrap();
    for op in pc.cat.pending_ops(10_000).unwrap() {
        phone.apply_remote(&op).unwrap();
    }
    assert!(phone.favorites(false).unwrap().is_empty());

    let root = pc._dir.path().join("media");
    phone
        .add_source(None, "local", "Media", root.to_str().unwrap(), None)
        .unwrap();
    phone.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
    let favorites = phone.favorites(false).unwrap();
    assert_eq!(favorites.len(), 1);
    assert_eq!(favorites[0].title, "Dune");
}

/// Name and titles, in order, of the playlists here.
fn playlists(d: &Device) -> Vec<(String, Vec<String>)> {
    let mut all: Vec<_> = d
        .cat
        .playlists()
        .unwrap()
        .into_iter()
        .map(|p| {
            let items = d.cat.playlist_items(p.id).unwrap();
            (p.name, items.into_iter().map(|i| i.title).collect())
        })
        .collect();
    all.sort();
    all
}

fn playlist(d: &Device, name: &str) -> i64 {
    let all = d.cat.playlists().unwrap();
    all.into_iter().find(|p| p.name == name).unwrap().id
}

/// SYNC-029: a playlist travels with its name, items and order, whichever id
/// each device knows an item by; the newest change wins.
#[test]
fn playlists_converge() {
    let phone = Device::new("phone", true);
    let tv = Device::new("tv", false);
    let id = phone.cat.create_playlist("Friday").unwrap().id;
    for title in ["Dune", "Arrival"] {
        phone.cat.add_to_playlist(id, phone.movie(title)).unwrap();
    }
    exchange(&phone, &tv);
    let want = |name: &str, items: &[&str]| vec![(name.to_owned(), names(items))];
    assert_eq!(playlists(&tv), want("Friday", &["Dune", "Arrival"]));
    // Nothing is sent back under another key of the same item.
    assert_eq!(phone.cat.sync_labels().unwrap(), 0);
    assert_eq!(tv.cat.sync_labels().unwrap(), 0);

    // The TV knows Dune by its file: still one Dune on both.
    let on_tv = playlist(&tv, "Friday");
    assert_eq!(tv.cat.add_to_playlist(on_tv, tv.movie("Dune")).unwrap(), 0);
    tv.cat
        .add_to_playlist(on_tv, tv.movie("Toy Story"))
        .unwrap();
    let order = [tv.movie("Toy Story"), tv.movie("Dune"), tv.movie("Arrival")];
    tv.cat.reorder_playlist(on_tv, &order).unwrap();
    tv.cat.rename_playlist(on_tv, "Saturday").unwrap();
    exchange(&phone, &tv);
    let all = ["Toy Story", "Dune", "Arrival"];
    assert_eq!(playlists(&phone), want("Saturday", &all));
    assert_eq!(playlists(&tv), playlists(&phone));

    phone
        .cat
        .remove_from_playlist(id, phone.movie("Dune"))
        .unwrap();
    exchange(&phone, &tv);
    assert_eq!(playlists(&tv), want("Saturday", &["Toy Story", "Arrival"]));

    tv.cat.delete_playlist(on_tv).unwrap();
    exchange(&phone, &tv);
    assert!(playlists(&phone).is_empty());
    assert!(playlists(&tv).is_empty());
}

/// Edited on both without a connection: both end the same, and playlists
/// with one name made on both stay two.
#[test]
fn playlists_edited_offline_end_the_same() {
    let phone = Device::new("phone", true);
    let tv = Device::new("tv", false);
    let id = phone.cat.create_playlist("Films").unwrap().id;
    phone.cat.add_to_playlist(id, phone.movie("Dune")).unwrap();
    let other = tv.cat.create_playlist("Films").unwrap().id;
    tv.cat.add_to_playlist(other, tv.movie("Arrival")).unwrap();
    exchange(&phone, &tv);
    assert_eq!(playlists(&phone).len(), 2);
    assert_eq!(playlists(&tv), playlists(&phone));

    phone.cat.rename_playlist(id, "Mine").unwrap();
    phone
        .cat
        .add_to_playlist(id, phone.movie("Toy Story"))
        .unwrap();
    exchange(&phone, &tv);
    phone
        .cat
        .add_to_playlist(id, phone.movie("Arrival"))
        .unwrap();
    let mine = playlist(&tv, "Mine");
    tv.cat
        .remove_from_playlist(mine, tv.movie("Toy Story"))
        .unwrap();
    exchange(&phone, &tv);
    assert_eq!(playlists(&tv), playlists(&phone));
    assert_eq!(phone.cat.sync_labels().unwrap(), 0);
    assert_eq!(tv.cat.sync_labels().unwrap(), 0);
}

/// A new device gets the playlist before it has the films, adds one of its
/// own, and loses none of the others.
#[test]
fn a_playlist_keeps_items_a_device_lacks() {
    let pc = Device::new("pc", true);
    let id = pc.cat.create_playlist("Friday").unwrap().id;
    for title in ["Dune", "Arrival"] {
        pc.cat.add_to_playlist(id, pc.movie(title)).unwrap();
    }
    let phone = Device::new("phone", false);
    // The phone has no Arrival.
    std::fs::remove_dir_all(phone._dir.path().join("media/Movies/Arrival (2016)")).unwrap();
    phone
        .cat
        .scan(None, &CancelToken::new(), &mut |_| {})
        .unwrap();
    exchange(&pc, &phone);
    let here = playlist(&phone, "Friday");
    phone
        .cat
        .add_to_playlist(here, phone.movie("Toy Story"))
        .unwrap();
    exchange(&pc, &phone);
    assert_eq!(
        playlists(&pc),
        vec![(
            "Friday".to_owned(),
            names(&["Dune", "Arrival", "Toy Story"])
        )]
    );
}

fn add(d: &Device, playlist: i64, title: &str) {
    d.cat.add_to_playlist(playlist, d.movie(title)).unwrap();
}

fn titles(d: &Device, name: &str) -> Vec<String> {
    d.cat
        .playlist_items(playlist(d, name))
        .unwrap()
        .into_iter()
        .map(|i| i.title)
        .collect()
}

/// A device that lacks a film passes the list on: one that knows the film
/// only by its file still has it.
#[test]
fn a_list_passed_on_keeps_both_names_of_an_item() {
    let pc = Device::new("pc", true);
    let tv = Device::new("tv", false);
    let phone = Device::new("phone", false);
    std::fs::remove_dir_all(phone._dir.path().join("media/Movies/Dune (2021)")).unwrap();
    phone
        .cat
        .scan(None, &CancelToken::new(), &mut |_| {})
        .unwrap();
    let id = pc.cat.create_playlist("Friday").unwrap().id;
    add(&pc, id, "Dune");
    for op in exchange(&pc, &phone) {
        tv.cat.apply_remote(&op).unwrap();
    }
    assert_eq!(titles(&tv, "Friday"), names(&["Dune"]));
    add(&phone, playlist(&phone, "Friday"), "Arrival");
    exchange(&phone, &tv);
    assert_eq!(titles(&tv, "Friday"), names(&["Dune", "Arrival"]));
}

/// A new device hears of the list before its scan: the film is there after
/// it, and the scan alone is no change of the list.
#[test]
fn a_playlist_that_came_before_the_scan() {
    let pc = Device::new("pc", true);
    let id = pc.cat.create_playlist("Friday").unwrap().id;
    add(&pc, id, "Dune");
    let dir = tempfile::tempdir().unwrap();
    let phone = Catalog::open(dir.path().join("library.db")).unwrap();
    phone.enable_sync("phone").unwrap();
    for op in pc.cat.pending_ops(10_000).unwrap() {
        phone.apply_remote(&op).unwrap();
    }
    let root = pc._dir.path().join("media");
    phone
        .add_source(None, "local", "Media", root.to_str().unwrap(), None)
        .unwrap();
    phone.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
    assert_eq!(phone.sync_labels().unwrap(), 0);
    let here = phone.playlists().unwrap()[0].id;
    assert_eq!(phone.playlist_items(here).unwrap()[0].title, "Dune");
}

/// Personal on one device only: it stays in the list of the others. What is
/// added from a personal library never leaves.
#[test]
fn personal_items_of_a_playlist() {
    let pc = Device::new("pc", false);
    let phone = Device::new("phone", false);
    let id = pc.cat.create_playlist("Friday").unwrap().id;
    add(&pc, id, "Dune");
    add(&pc, id, "Arrival");
    let source = phone.cat.sources().unwrap()[0].id;
    let vault = phone
        .cat
        .create_personal_library("Семья", &Lock::None)
        .unwrap()
        .id;
    phone
        .cat
        .add_personal_folder(vault, source, "Movies/Dune (2021)")
        .unwrap();
    exchange(&pc, &phone);
    add(&phone, playlist(&phone, "Friday"), "Toy Story");
    exchange(&pc, &phone);
    let all = ["Dune", "Arrival", "Toy Story"];
    assert_eq!(titles(&pc, "Friday"), names(&all));
}

/// Back in the family after a while: what the others did meanwhile stays.
#[test]
fn a_device_that_comes_back_does_not_undo_the_others() {
    let pc = Device::new("pc", true);
    let phone = Device::new("phone", true);
    for name in ["Friday", "Old"] {
        let id = pc.cat.create_playlist(name).unwrap().id;
        add(&pc, id, "Dune");
    }
    exchange(&pc, &phone);
    phone.cat.leave_sync(None).unwrap();
    std::thread::sleep(std::time::Duration::from_millis(20));
    let id = playlist(&pc, "Friday");
    add(&pc, id, "Arrival");
    pc.cat.rename_playlist(id, "Saturday").unwrap();
    pc.cat.delete_playlist(playlist(&pc, "Old")).unwrap();
    let missed = pc.cat.pending_ops(10_000).unwrap();
    phone.cat.enable_sync("phone").unwrap();
    for op in phone.cat.pending_ops(10_000).unwrap() {
        pc.cat.apply_remote(&op).unwrap();
        phone.cat.ack_op(op.op_id).unwrap();
    }
    for op in missed {
        phone.cat.apply_remote(&op).unwrap();
        pc.cat.ack_op(op.op_id).unwrap();
    }
    exchange(&pc, &phone);
    let want = vec![("Saturday".to_owned(), names(&["Dune", "Arrival"]))];
    assert_eq!(playlists(&pc), want);
    assert_eq!(playlists(&phone), want);
}

/// A name no op can carry holds nothing else back.
#[test]
fn an_endless_name_stays_here_alone() {
    let pc = Device::new("pc", true);
    let phone = Device::new("phone", true);
    let id = pc.cat.create_playlist("Friday").unwrap().id;
    exchange(&pc, &phone);
    pc.cat.rename_playlist(id, &"Ы".repeat(300)).unwrap();
    pc.cat.set_favorite(pc.movie("Dune"), true).unwrap();
    exchange(&pc, &phone);
    assert_eq!(phone.cat.favorites(false).unwrap().len(), 1);
    assert_eq!(playlists(&phone).len(), 1);
}

/// The name of a playlist came, its list did not yet, and something else
/// changes here: the empty list of this device wins over nothing.
#[test]
fn a_list_still_on_its_way_is_not_emptied() {
    let pc = Device::new("pc", true);
    let phone = Device::new("phone", true);
    let id = pc.cat.create_playlist("Friday").unwrap().id;
    add(&pc, id, "Dune");
    let ops = pc.cat.pending_ops(10_000).unwrap();
    let (list, rest): (Vec<Op>, Vec<Op>) = ops
        .into_iter()
        .partition(|o| matches!(o.body, OpBody::PlaylistItems { .. }));
    assert!(!list.is_empty());
    for op in &rest {
        phone.cat.apply_remote(op).unwrap();
    }
    std::thread::sleep(std::time::Duration::from_millis(5));
    phone
        .cat
        .set_favorite(phone.movie("Arrival"), true)
        .unwrap();
    for op in phone.cat.pending_ops(10_000).unwrap() {
        assert!(!matches!(op.body, OpBody::PlaylistItems { .. }));
        pc.cat.apply_remote(&op).unwrap();
    }
    for op in &list {
        phone.cat.apply_remote(op).unwrap();
    }
    assert_eq!(titles(&pc, "Friday"), names(&["Dune"]));
    assert_eq!(titles(&phone, "Friday"), names(&["Dune"]));
}

/// What the library cannot tell from a private film any more stays here; a
/// film of the family that is private here tells them nothing new.
#[test]
fn a_private_film_tells_nothing() {
    let phone = Device::new("phone", true);
    let conn = pa_library::open(phone.cat.path()).unwrap();
    let id = phone.cat.create_playlist("Mine").unwrap().id;
    conn.execute(
        "INSERT INTO playlist_items (playlist_id, position, media_key, added_at_ms)
         VALUES (?1, 0, 'tmdb:movie:777', 1)",
        [id],
    )
    .unwrap();
    add(&phone, id, "Arrival");
    for op in phone.cat.pending_ops(10_000).unwrap() {
        assert!(!format!("{op:?}").contains("777"), "{op:?}");
    }

    let pc = Device::new("pc", false);
    let on_pc = pc.cat.create_playlist("Friday").unwrap().id;
    add(&pc, on_pc, "Dune");
    let source = phone.cat.sources().unwrap()[0].id;
    let vault = phone
        .cat
        .create_personal_library("Семья", &Lock::None)
        .unwrap()
        .id;
    phone
        .cat
        .add_personal_folder(vault, source, "Movies/Dune (2021)")
        .unwrap();
    for op in pc.cat.pending_ops(10_000).unwrap() {
        phone.cat.apply_remote(&op).unwrap();
    }
    add(&phone, playlist(&phone, "Friday"), "Toy Story");
    let sent = phone.cat.pending_ops(10_000).unwrap();
    assert!(!sent.is_empty());
    for op in sent {
        assert!(!format!("{op:?}").contains("438631"), "{op:?}");
        pc.cat.apply_remote(&op).unwrap();
    }
    assert_eq!(titles(&pc, "Friday"), names(&["Dune", "Toy Story"]));
}

/// A new order from a device that lacks films moves only what it shows.
#[test]
fn a_new_order_leaves_unseen_films_in_place() {
    let pc = Device::new("pc", true);
    let tv = Device::new("tv", false);
    std::fs::remove_dir_all(tv._dir.path().join("media/Movies/Dune (2021)")).unwrap();
    tv.cat.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
    let id = pc.cat.create_playlist("Friday").unwrap().id;
    for t in ["Dune", "Arrival", "Toy Story"] {
        add(&pc, id, t);
    }
    exchange(&pc, &tv);
    let order = [tv.movie("Toy Story"), tv.movie("Arrival")];
    tv.cat
        .reorder_playlist(playlist(&tv, "Friday"), &order)
        .unwrap();
    exchange(&pc, &tv);
    assert_eq!(titles(&tv, "Friday"), names(&["Toy Story", "Arrival"]));
    assert_eq!(
        titles(&pc, "Friday"),
        names(&["Dune", "Toy Story", "Arrival"])
    );
}

/// «Undo» brings the whole playlist back to every device, with the film
/// this one does not have (BUG-809).
#[test]
fn a_deleted_playlist_comes_back_whole() {
    let pc = Device::new("pc", true);
    let tv = Device::new("tv", false);
    std::fs::remove_dir_all(tv._dir.path().join("media/Movies/Dune (2021)")).unwrap();
    tv.cat.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
    let id = pc.cat.create_playlist("Friday").unwrap().id;
    add(&pc, id, "Dune");
    add(&pc, id, "Arrival");
    exchange(&pc, &tv);
    let here = playlist(&tv, "Friday");
    tv.cat.delete_playlist(here).unwrap();
    exchange(&pc, &tv);
    assert!(playlists(&pc).is_empty());
    assert_eq!(tv.cat.restore_playlist(here).unwrap(), Some(here));
    assert_eq!(tv.cat.restore_playlist(here).unwrap(), None);
    exchange(&pc, &tv);
    assert_eq!(titles(&tv, "Friday"), names(&["Arrival"]));
    assert_eq!(titles(&pc, "Friday"), names(&["Dune", "Arrival"]));
}

/// Two episodes of one file share its key and stay two items.
#[test]
fn two_episodes_of_one_file() {
    let pc = Device::new("pc", true);
    let root = pc._dir.path().join("media");
    media(&root, "Shows/Dark/Season 1/Dark.S01E02-E03.1080p.mkv", 77);
    pc.cat.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
    let episodes: Vec<ItemRef> = pc
        .cat
        .episodes(pc.show("Dark"))
        .unwrap()
        .into_iter()
        .map(|e| e.id)
        .collect();
    assert_eq!(episodes.len(), 3);
    let id = pc.cat.create_playlist("Friday").unwrap().id;
    let now = || -> Vec<ItemRef> {
        let items = pc.cat.playlist_items(id).unwrap();
        items.into_iter().map(|i| i.id).collect()
    };
    assert_eq!(pc.cat.add_to_playlist(id, episodes[1]).unwrap(), 1);
    assert_eq!(pc.cat.add_to_playlist(id, episodes[2]).unwrap(), 1);
    assert_eq!(now(), [episodes[1], episodes[2]]);
    pc.cat
        .reorder_playlist(id, &[episodes[2], episodes[1]])
        .unwrap();
    assert_eq!(now(), [episodes[2], episodes[1]]);
    assert_eq!(pc.cat.remove_from_playlist(id, episodes[2]).unwrap(), 1);
    assert_eq!(now(), [episodes[1]]);
}
