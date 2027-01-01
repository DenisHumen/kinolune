// SPDX-License-Identifier: MPL-2.0
//! BUG-412: what the user changes while a scan, a sync or the server writes
//! to the library waits for its turn. Such an action reads before it writes;
//! in a deferred transaction SQLite refuses it at once («database is
//! locked») when another connection wrote in between.

use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use pa_catalog::pa_sync::seal::SealKey;
use pa_catalog::{Catalog, ItemRef};
use pa_library::personal::Lock;
use pa_library::rusqlite::Connection;
use pa_scanner::{CancelToken, MusicOptions, ScanOptions};
use pa_secrets::{Backend, MemoryStore, SecretError, SecretKey, SecretStore, SecretString};
use pa_sources::{NewSource, SourceKind, SourceManager, SourceSync, SourceUpdate};
use pa_vfs::{ByteSource, DirEntry, LocalFs, Metadata, Vfs, VfsPath};

const ROUNDS: usize = 100;

fn media(root: &Path, rel: &str, seed: u8) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..150_000u32)
        .map(|i| (i as u8).wrapping_mul(31).wrapping_add(seed))
        .collect();
    std::fs::write(path, data).unwrap();
}

struct Lib {
    dir: tempfile::TempDir,
    cat: Catalog,
    source: i64,
    show: ItemRef,
    movie: ItemRef,
    movie_file: i64,
}

fn library() -> Lib {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("media");
    for n in 5..8 {
        let name = format!("Anime/Frieren/[Grp] Sousou no Frieren - {n:02} (1080p).mkv");
        media(&root, &name, n);
    }
    media(&root, "Movies/Dune (2021)/Dune.2021.2160p.WEB-DL.mkv", 1);
    media(&root, "Home/Birthday/VID_20240101_120000.mp4", 2);
    let cat = Catalog::open(dir.path().join("library.db")).unwrap();
    let source = cat
        .add_source(None, "local", "Media", root.to_str().unwrap(), None)
        .unwrap()
        .id;
    cat.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
    let db = Connection::open(cat.path()).unwrap();
    let of = |path: &str| -> (i64, i64) {
        db.query_row(
            "SELECT f.id, m.work_id FROM files f JOIN matches m ON m.file_id = f.id
             WHERE f.path LIKE ?1 AND m.state <> 'rejected' ORDER BY f.id LIMIT 1",
            [path],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .unwrap()
    };
    let show = ItemRef::Show(of("/Anime/%").1);
    let (movie_file, movie) = of("/Movies/%");
    Lib {
        cat,
        source,
        show,
        movie: ItemRef::Movie(movie),
        movie_file,
        dir,
    }
}

/// Runs `act` [`ROUNDS`] times while three connections write to the library
/// and returns what failed.
fn among_writers(lib: &Lib, mut act: impl FnMut(usize) -> Result<(), String>) -> Vec<String> {
    let stop = AtomicBool::new(false);
    std::thread::scope(|s| {
        for _ in 0..3 {
            s.spawn(|| {
                let c = pa_library::open(lib.cat.path()).unwrap();
                while !stop.load(Ordering::Relaxed) {
                    let _ = c.execute("UPDATE profiles SET name = name", []);
                    std::thread::sleep(Duration::from_micros(200));
                }
            });
        }
        let failed = (0..ROUNDS)
            .filter_map(|i| act(i).err().map(|e| format!("{i}: {e}")))
            .collect();
        stop.store(true, Ordering::Relaxed);
        failed
    })
}

fn text(e: impl std::fmt::Display) -> String {
    e.to_string()
}

#[test]
fn a_title_is_edited_among_writers() {
    let lib = library();
    let failed = among_writers(&lib, |i| {
        let year = 1990 + i64::try_from(i).unwrap();
        lib.cat
            .fix_match(lib.movie, Some(&format!("Dune {i}")), Some(year), None)
            .map_err(text)
    });
    assert!(failed.is_empty(), "{failed:?}");
    let movies = lib.cat.movies().unwrap();
    assert_eq!(movies[0].title, format!("Dune {}", ROUNDS - 1));
}

#[test]
fn folder_rules_are_changed_among_writers() {
    let lib = library();
    let failed = among_writers(&lib, |i| {
        let offset = if i % 2 == 0 { -4 } else { 0 };
        lib.cat
            .set_numbering(lib.show, Some(2), offset, false)
            .map_err(text)?;
        let kind = if i % 2 == 0 { "show" } else { "anime" };
        lib.cat.set_work_kind(lib.show, kind).map_err(text)?;
        lib.cat.forget_folder_rules(lib.show).map_err(text)?;
        Ok(())
    });
    assert!(failed.is_empty(), "{failed:?}");
    assert_eq!(lib.cat.folder_rules(lib.show).unwrap(), vec![]);
}

#[test]
fn a_personal_library_is_changed_among_writers() {
    let lib = library();
    let home = lib
        .cat
        .create_personal_library("Home", &Lock::None)
        .unwrap()
        .id;
    let failed = among_writers(&lib, |_| {
        let cat = &lib.cat;
        cat.add_personal_folder(home, lib.source, "Home")
            .map_err(text)?;
        cat.move_to_personal(lib.movie, home).map_err(text)?;
        cat.move_to_main(home, lib.movie_file).map_err(text)?;
        cat.remove_personal_folder(home, lib.source, "Home")
            .map_err(text)?;
        let other = cat
            .create_personal_library("Other", &Lock::None)
            .map_err(text)?;
        cat.delete_personal_library(other.id).map_err(text)
    });
    assert!(failed.is_empty(), "{failed:?}");
    assert_eq!(lib.cat.movies().unwrap().len(), 1);
}

#[test]
fn a_source_is_changed_among_writers() {
    let lib = library();
    let manager = SourceManager::open(lib.cat.path(), Arc::new(MemoryStore::new())).unwrap();
    let failed = among_writers(&lib, |i| {
        let root = lib.dir.path().join(format!("extra{i}"));
        std::fs::create_dir_all(&root).unwrap();
        let new = NewSource::new(SourceKind::Local, "Extra", root.to_string_lossy());
        let source = manager.create(new).map_err(text)?;
        let update = SourceUpdate {
            enabled: Some(false),
            ..SourceUpdate::default()
        };
        manager.update(source.id, update).map_err(text)?;
        if i % 2 == 0 {
            manager.delete(source.id).map_err(text)
        } else {
            lib.cat.remove_source(source.id).map_err(text)
        }
    });
    assert!(failed.is_empty(), "{failed:?}");
    assert_eq!(lib.cat.sources().unwrap().len(), 1);
}

/// A viewer watches while the library is written to.
#[test]
fn progress_is_saved_among_writers() {
    let lib = library();
    let failed = among_writers(&lib, |i| {
        let at = 1_800_000_000_000 + i64::try_from(i).unwrap() * 1000;
        lib.cat
            .save_progress(lib.movie, 600_000, 7_200_000, at, false)
            .map_err(text)?;
        lib.cat.mark_unwatched(lib.movie, at + 1).map_err(text)?;
        Ok(())
    });
    assert!(failed.is_empty(), "{failed:?}");
}

/// Another connection that writes the moment it is asked to, and does not
/// wait: it notes when the library was held.
#[derive(Debug)]
struct Other {
    conn: Mutex<Connection>,
    asked: AtomicBool,
    held: AtomicBool,
}

impl Other {
    fn new(db: &Path) -> Arc<Self> {
        let conn = pa_library::open(db).unwrap();
        conn.busy_timeout(Duration::ZERO).unwrap();
        Arc::new(Self {
            conn: Mutex::new(conn),
            asked: AtomicBool::new(false),
            held: AtomicBool::new(false),
        })
    }

    fn write(&self) {
        self.asked.store(true, Ordering::Relaxed);
        let conn = self.conn.lock().unwrap();
        if conn.execute("UPDATE profiles SET name = name", []).is_err() {
            self.held.store(true, Ordering::Relaxed);
        }
    }

    /// It was asked and never found the library held.
    fn was_free(&self) -> bool {
        self.asked.load(Ordering::Relaxed) && !self.held.load(Ordering::Relaxed)
    }
}

/// A slow share: others write to the library while a folder is listed.
#[derive(Debug)]
struct Share {
    fs: LocalFs,
    other: Arc<Other>,
}

impl Vfs for Share {
    fn list(&self, dir: &VfsPath) -> pa_vfs::Result<Vec<DirEntry>> {
        self.other.write();
        self.fs.list(dir)
    }
    fn stat(&self, path: &VfsPath) -> pa_vfs::Result<Metadata> {
        self.fs.stat(path)
    }
    fn open(&self, path: &VfsPath) -> pa_vfs::Result<Box<dyn ByteSource>> {
        self.fs.open(path)
    }
}

/// The covers of albums are looked for in their folders without holding up
/// other writers.
#[test]
fn listing_album_folders_holds_nobody_up() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("media");
    media(&root, "Artist/One/01 - Song.mp3", 1);
    media(&root, "Artist/One/cover.jpg", 2);
    media(&root, "Artist/Two/01 - Song.mp3", 3);
    let db = dir.path().join("library.db");
    let mut conn = pa_library::open(&db).unwrap();
    conn.execute(
        "INSERT INTO sources (id, kind, name, uri, created_at_ms)
         VALUES (1, 'local', 'Music', 'file:///music', 0)",
        [],
    )
    .unwrap();
    let cancel = CancelToken::new();
    let fs = LocalFs::new(&root).unwrap();
    pa_scanner::scan(
        &mut conn,
        1,
        &fs,
        &ScanOptions::default(),
        &cancel,
        &mut |_| {},
    )
    .unwrap();
    let share = Share {
        fs,
        other: Other::new(&db),
    };
    let report = pa_scanner::index_music(
        &mut conn,
        1,
        &share,
        &MusicOptions::default(),
        &cancel,
        &mut |_| {},
    )
    .unwrap();
    assert_eq!(report.albums_refreshed, 2);
    assert!(share.other.was_free());
    let covers: i64 = conn
        .query_row(
            "SELECT count(*) FROM music_albums WHERE art_path = '/Artist/One/cover.jpg'",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(covers, 1);
}

/// A slow keychain: others write to the library while a password is read.
#[derive(Debug)]
struct Keychain {
    store: MemoryStore,
    other: Arc<Other>,
}

impl SecretStore for Keychain {
    fn get(&self, key: &SecretKey) -> Result<Option<SecretString>, SecretError> {
        self.other.write();
        self.store.get(key)
    }
    fn set(&self, key: &SecretKey, value: &SecretString) -> Result<(), SecretError> {
        self.store.set(key, value)
    }
    fn delete(&self, key: &SecretKey) -> Result<bool, SecretError> {
        self.store.delete(key)
    }
    fn backend(&self) -> Backend {
        self.store.backend()
    }
}

/// Sends two sources to the family over a slow keychain. Returns whether the
/// library was free while it was asked, and how many passwords went along.
fn send_sources(with_passwords: bool) -> (bool, usize) {
    let dir = tempfile::tempdir().unwrap();
    let cat = Catalog::open(dir.path().join("library.db")).unwrap();
    let keychain = Arc::new(Keychain {
        store: MemoryStore::new(),
        other: Other::new(cat.path()),
    });
    let secrets = Arc::clone(&keychain) as Arc<dyn SecretStore>;
    cat.set_source_secrets(Arc::clone(&secrets));
    cat.set_seal_key(Some(SealKey::new("fam", 1, &[7; 32])))
        .unwrap();
    cat.enable_sync("tv").unwrap();
    let manager = SourceManager::open(cat.path(), secrets).unwrap();
    let db = Connection::open(cat.path()).unwrap();
    for host in ["one", "two"] {
        let mut new = NewSource::new(SourceKind::Smb, host, format!("smb://{host}.local/media"))
            .with_login("anna", SecretString::new("not-a-real-password"));
        new.sync = SourceSync::WithPassword;
        let source = manager.create(new).unwrap();
        if !with_passwords {
            let of = "SELECT credential_ref FROM sources WHERE id = ?1";
            let key: String = db.query_row(of, [source.id], |r| r.get(0)).unwrap();
            let key = SecretKey::new(key).unwrap();
            assert!(keychain.store.delete(&key).unwrap());
        }
    }
    keychain.other.asked.store(false, Ordering::Relaxed);
    assert_eq!(cat.sync_sources().unwrap(), 2);
    let ops = cat.pending_ops(10).unwrap();
    let sealed = ops.iter().filter(|op| {
        matches!(
            &op.body,
            pa_catalog::pa_sync::OpBody::SourceUpsert { secret, .. } if secret.is_some()
        )
    });
    (keychain.other.was_free(), sealed.count())
}

/// Sending a source to the family reads its password before it takes the
/// library, and the password goes along.
#[test]
fn reading_a_password_holds_nobody_up() {
    assert_eq!(send_sources(true), (true, 2));
}

/// A password that is gone from the keychain is not asked for again while
/// the library is held.
#[test]
fn a_missing_password_holds_nobody_up() {
    assert_eq!(send_sources(false), (true, 0));
}

/// The keychain of a phone: it answers on the interface thread, and that
/// thread asks the library something first (BUG-735).
#[derive(Debug, Default)]
struct Phone {
    store: MemoryStore,
    cat: std::sync::OnceLock<std::sync::Weak<Catalog>>,
    stuck: AtomicBool,
}

impl Phone {
    fn interface(&self) {
        // Time for a second device of the family to come with the same change.
        std::thread::sleep(Duration::from_millis(20));
        let Some(cat) = self.cat.get().and_then(std::sync::Weak::upgrade) else {
            return;
        };
        let (tx, rx) = std::sync::mpsc::channel();
        std::thread::spawn(move || {
            cat.push_key();
            cat.outbox_len().unwrap();
            // Another part of the app writes, too.
            let db = pa_library::open(cat.path()).unwrap();
            db.execute("UPDATE profiles SET name = name", []).unwrap();
            let _ = tx.send(());
        });
        if rx.recv_timeout(Duration::from_secs(5)).is_err() {
            self.stuck.store(true, Ordering::Relaxed);
        }
    }
}

impl SecretStore for Phone {
    fn get(&self, key: &SecretKey) -> Result<Option<SecretString>, SecretError> {
        self.interface();
        self.store.get(key)
    }
    fn set(&self, key: &SecretKey, value: &SecretString) -> Result<(), SecretError> {
        self.interface();
        self.store.set(key, value)
    }
    fn delete(&self, key: &SecretKey) -> Result<bool, SecretError> {
        self.interface();
        self.store.delete(key)
    }
    fn backend(&self) -> Backend {
        self.store.backend()
    }
}

/// A source with a password arrives, gets another password and leaves: the
/// keychain is never asked while the library is held.
#[test]
fn the_keychain_and_the_interface_do_not_wait_for_each_other() {
    let dir = tempfile::tempdir().unwrap();
    let device = |name: &str| {
        let phone = Arc::new(Phone::default());
        let cat = Arc::new(Catalog::open(dir.path().join(name)).unwrap());
        cat.set_source_secrets(Arc::clone(&phone) as Arc<dyn SecretStore>);
        cat.set_seal_key(Some(SealKey::new("fam", 1, &[7; 32])))
            .unwrap();
        cat.enable_sync(name).unwrap();
        let manager =
            SourceManager::open(cat.path(), Arc::clone(&phone) as Arc<dyn SecretStore>).unwrap();
        phone.cat.set(Arc::downgrade(&cat)).unwrap();
        (cat, phone, manager)
    };
    let (from, sends, ours) = device("from");
    let (to, takes, theirs) = device("to");
    let pass = || {
        from.sync_sources().unwrap();
        for op in from.pending_ops(10).unwrap() {
            // Over the LAN and through the cloud at once.
            std::thread::scope(|s| {
                for _ in 0..2 {
                    s.spawn(|| to.apply_remote(&op).unwrap());
                }
            });
            from.ack_op(op.op_id).unwrap();
        }
    };
    let password = || {
        let db = Connection::open(to.path()).unwrap();
        let key: String = db
            .query_row("SELECT credential_ref FROM sources", [], |r| r.get(0))
            .unwrap();
        let key = SecretKey::new(key).unwrap();
        let value = takes.store.get(&key).unwrap().unwrap();
        (key, value.expose().to_owned())
    };

    let mut new = NewSource::new(SourceKind::Smb, "nas", "smb://nas.local/media")
        .with_login("anna", SecretString::new("first"));
    new.sync = SourceSync::WithPassword;
    let source = ours.create(new).unwrap();
    pass();
    let (old, value) = password();
    assert_eq!(value, "first");

    let update = SourceUpdate {
        password: pa_sources::PasswordChange::Set(SecretString::new("second")),
        ..SourceUpdate::default()
    };
    ours.update(source.id, update).unwrap();
    pass();
    let (key, value) = password();
    assert_eq!(value, "second");
    assert_eq!(takes.store.get(&old).unwrap(), None, "the old one is gone");

    ours.delete(source.id).unwrap();
    pass();
    assert!(theirs.list().unwrap().is_empty());
    assert_eq!(takes.store.get(&key).unwrap(), None);
    assert!(!sends.stuck.load(Ordering::Relaxed), "sending");
    assert!(!takes.stuck.load(Ordering::Relaxed), "taking");
}
