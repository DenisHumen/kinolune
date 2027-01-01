// SPDX-License-Identifier: MPL-2.0
//! TV-008: a phone sets up the Apple TV through the calls of the tvOS app:
//! the TV shows its code, the phone takes it, the TV has the phone's source
//! with its password and the phone's profiles, and fills its library.

use std::net::SocketAddr;
use std::path::Path;
use std::sync::Mutex;
use std::time::Instant;

use pa_secrets::{EncryptedFileStore, SecretStore, SecretString};
use pa_sources::device_key;
use pa_sources::setup::SetupBundle;
use pa_sources::{NewSource, SourceKind, SourceManager, SourceSync};
use pa_sync::setup::Zeroizing;

use c::Catalog;

use super::*;
use crate::cloud_fake::{FakeCloud, TOKEN};
use crate::{FillListener, FillProgress, FillStage, LibrarySource};

const PASSWORD: &str = "made-up-Pa55";

fn store(dir: &Path) -> Arc<dyn SecretStore> {
    Arc::new(EncryptedFileStore::open(dir.join("secrets")).unwrap())
}

fn offline(dir: &Path, name: &str, class: DeviceClass) -> ServiceConfig {
    ServiceConfig {
        bind_ip: IpAddr::V4(Ipv4Addr::LOCALHOST),
        mdns: None,
        flush_interval: Duration::from_millis(200),
        ..ServiceConfig::new(dir.join("sync"), name, class)
    }
}

/// A library of the tvOS app with the secret store of its own folder.
fn tv(dir: &Path) -> (Arc<CoreLibraryBrowser>, Arc<FamilySync>) {
    let path = dir.join("kinolune-core.db");
    let lib = CoreLibraryBrowser::open(path.to_string_lossy().into_owned()).unwrap();
    // One store, as in the app: two would not see each other's writes.
    let secrets = store(dir);
    lib.connect_with(Arc::clone(&secrets)).unwrap();
    let config = offline(dir, "Living room", DeviceClass::Tv);
    let family = FamilySync::with_config(Arc::clone(&lib), config, secrets).unwrap();
    (lib, family)
}

fn wait(what: &str, ok: impl FnMut() -> bool) {
    wait_for(20, what, ok);
}

fn wait_for(seconds: u64, what: &str, mut ok: impl FnMut() -> bool) {
    let start = Instant::now();
    while !ok() {
        assert!(start.elapsed() < Duration::from_secs(seconds), "{what}");
        std::thread::sleep(Duration::from_millis(50));
    }
}

#[derive(Default)]
struct Seen(Mutex<Vec<FillProgress>>);

impl FillListener for Seen {
    fn on_progress(&self, progress: FillProgress) {
        self.0.lock().unwrap().push(progress);
    }
}

#[derive(Default)]
struct Heard(
    Mutex<Vec<(String, String)>>,
    Mutex<Vec<FamilyRemoteCommand>>,
    Mutex<Vec<FamilyPlayback>>,
    Mutex<Vec<FamilyChange>>,
);

impl FamilyListener for Heard {
    fn on_change(&self, change: FamilyChange) {
        self.3.lock().unwrap().push(change);
    }
    fn on_playing_elsewhere(&self, device: String, item_id: String) {
        self.0.lock().unwrap().push((device, item_id));
    }
    fn on_remote(&self, command: FamilyRemoteCommand) {
        self.1.lock().unwrap().push(command);
    }
    fn on_playback(&self, playback: FamilyPlayback) {
        self.2.lock().unwrap().push(playback);
    }
}

fn progress_of(catalog: &Catalog, item: c::ItemRef) -> i64 {
    let progress = catalog.progress(item).unwrap();
    progress.map_or(0, |p| p.position_ms)
}

#[test]
fn a_phone_sets_up_the_tv() {
    let (phone_dir, tv_dir) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
    let db = phone_dir.path().join("library.db");
    let catalog = Arc::new(c::Catalog::open(&db).unwrap());
    let secrets = store(phone_dir.path());
    catalog.set_source_secrets(Arc::clone(&secrets));
    let sources = SourceManager::open(&db, Arc::clone(&secrets)).unwrap();
    let nas = NewSource::new(SourceKind::Smb, "Sample NAS", "smb://nas.invalid/Movies")
        .with_login("viewer", SecretString::new(PASSWORD));
    sources.create(nas).unwrap();
    catalog
        .create_profile(
            &c::ProfileSettings {
                name: "Kids".into(),
                ..Default::default()
            },
            None,
        )
        .unwrap();
    let phone = SyncService::open(
        offline(phone_dir.path(), "Phone", DeviceClass::Mobile),
        Arc::clone(&secrets),
        Arc::new(Library(Arc::clone(&catalog))),
    )
    .unwrap();
    let phone = Arc::new(phone);
    let phone_store = secrets;

    let (lib, family) = tv(tv_dir.path());
    assert!(!family.is_paired());
    assert!(!family.start().unwrap());
    assert_eq!(family.setup_wait(10), Err(FamilyError::NoOffer));
    let offer = family.setup_offer().unwrap();
    assert_eq!(offer.code.len(), 6);
    assert!(offer.qr.starts_with("kinolune://setup?"), "{}", offer.qr);

    let bundle = SetupBundle::new(sources.export_setup().unwrap(), Default::default());
    let invite = phone
        .invite_setup(&offer.qr, Zeroizing::new(bundle.to_json().unwrap()))
        .unwrap();
    let addr: SocketAddr = invite.addr;
    // The TV's Bonjour connects once just to learn the address.
    let told = phone.subscribe();
    drop(std::net::TcpStream::connect(addr).unwrap());
    let got = family.wait(5_000, Some(addr)).unwrap().expect("the phone");
    assert_eq!(got.device_name, "Phone");
    let failed = told
        .try_iter()
        .any(|e| matches!(e, ServiceEvent::PairingFailed { .. }));
    assert!(!failed, "a look at the address is no failed pairing");
    assert!(got.complete);
    assert_eq!(got.sources, 1);
    assert!(family.is_paired());
    assert_eq!(family.setup_offer(), Err(FamilyError::AlreadyPaired));

    // The source is here with its password, and nothing asks for it.
    let here: Vec<LibrarySource> = lib.sources().unwrap();
    assert_eq!(here[0].name, "Sample NAS");
    assert_eq!(here[0].username.as_deref(), Some("viewer"));
    assert!(!here[0].password_missing);
    // Profiles come over the sync.
    // Each device hears of the other from Bonjour; the TV is the hub and the
    // phone connects to it.
    // The phone restarts its node after the TV is done: no address until then.
    wait("both nodes are up", || {
        family.service.sync_addr().is_some() && phone.sync_addr().is_some()
    });
    let (a, b) = (family.service.sync_addr(), phone.sync_addr());
    phone.peer_up(family.service.device_id(), DeviceClass::Tv, a.unwrap());
    family
        .service
        .peer_up(phone.device_id(), DeviceClass::Mobile, b.unwrap());
    wait("the profile of the phone", || {
        lib.profiles().unwrap().iter().any(|p| p.name == "Kids")
    });
    // The phone starts a title of this library: the TV hears of it, with
    // the name of the phone (TV-014).
    let movie = tv_dir
        .path()
        .join("media/Amber Road (2001)/Amber Road (2001).mkv");
    std::fs::create_dir_all(movie.parent().unwrap()).unwrap();
    std::fs::write(&movie, vec![7u8; 150_000]).unwrap();
    let root = tv_dir.path().join("media");
    let added = lib
        .catalog
        .add_source(None, "local", "Media", root.to_str().unwrap(), None)
        .unwrap();
    lib.catalog
        .scan(Some(added.id), &c::CancelToken::new(), &mut |_| {})
        .unwrap();
    let item = lib.movies().unwrap().remove(0).id;
    let keys = lib
        .catalog
        .sync_keys(item.parse().unwrap())
        .unwrap()
        .unwrap();
    let heard = Arc::new(Heard::default());
    family.listen(heard.clone());
    let profile = lib.catalog.sync_profile().unwrap();
    wait("the TV hears what the phone plays", || {
        phone.start_playing_keys(&profile, &keys).unwrap();
        !heard.0.lock().unwrap().is_empty()
    });
    assert_eq!(
        heard.0.lock().unwrap()[0],
        ("Phone".to_owned(), item.clone())
    );
    // SYNC-023: the position of the phone moves on the TV while it plays,
    // and the other way round.
    phone
        .heartbeat_keys(&profile, &keys, 61_000, Some(5_400_000), PlayState::Playing)
        .unwrap();
    wait("the TV sees where the phone is", || {
        heard.2.lock().unwrap().iter().any(|p| {
            *p == FamilyPlayback {
                item_id: item.clone(),
                position_ms: 61_000,
                duration_ms: Some(5_400_000),
                playing: true,
            }
        })
    });
    let positions = phone.subscribe();
    assert!(
        family
            .heartbeat(item.clone(), 62_000, Some(5_400_000), true)
            .unwrap()
    );
    wait("the phone sees where the TV is", || {
        positions.try_iter().any(|e| {
            matches!(e, ServiceEvent::Playback(u)
                if u.position_ms == 62_000 && u.state == PlayState::Playing)
        })
    });
    assert!(
        !family
            .heartbeat("m999999".into(), 1, None, true)
            .unwrap_or(false),
        "an item without a synced key tells nobody"
    );
    // The phone as a remote (UI-050): it sees what plays here, and its keys
    // come back, but not those of another profile.
    let events = phone.subscribe();
    family
        .tell_playing(Some(FamilyPlaying {
            title: "Amber Road".into(),
            subtitle: None,
            poster_url: Some("file:///cache/amber.jpg".into()),
            position_ms: 61_000,
            duration_ms: 5_400_000,
            playing: true,
            rate: 1.0,
            volume: 100.0,
            next: true,
        }))
        .unwrap();
    let mut told = None;
    wait("the phone sees what plays", || {
        told = events.try_iter().find_map(|e| match e {
            ServiceEvent::Remote(r) => Some(r),
            _ => None,
        });
        told.is_some()
    });
    let told = told.unwrap();
    assert_eq!(told.action, RemoteAction::State);
    let state: serde_json::Value = serde_json::from_str(&told.body).unwrap();
    assert_eq!(state["title"], "Amber Road");
    assert_eq!(state["profile"], profile.as_str());
    assert_eq!(state["pos"], 61_000);
    assert_eq!(state["next"], true);
    assert!(state["poster"].is_null(), "a file of the TV stays here");
    let press = |profile: &str, key: &str| {
        let body =
            serde_json::json!({"v": 1, "profile": profile, "do": key, "ms": -10_000, "id": key});
        let to = Some(family.service.device_id());
        phone
            .remote_send(RemoteAction::Command, to, &body.to_string())
            .unwrap();
    };
    press("somebody-else", "pause");
    press(&profile, "eject");
    press(&profile, "skip");
    press(&profile, "skip");
    press(&profile, "next");
    press(&profile, "ok");
    wait("the key reaches the TV", || {
        heard.1.lock().unwrap().len() >= 3
    });
    assert_eq!(
        *heard.1.lock().unwrap(),
        [
            FamilyRemoteCommand::Skip { by_ms: -10_000 },
            FamilyRemoteCommand::Next,
            FamilyRemoteCommand::Ok
        ],
        "a key sent twice is done once"
    );
    // «Play it there» (EXT-002): the TV finds what the phone plays by the
    // family's key; of a device that plays nothing it has no item.
    let take = |from: &str, id: &str| {
        let body = serde_json::json!({
            "v": 1, "profile": profile, "do": "take", "from": from, "id": id
        });
        let to = Some(family.service.device_id());
        phone
            .remote_send(RemoteAction::Command, to, &body.to_string())
            .unwrap();
        wait("the TV is asked to play it", || {
            matches!(
                heard.1.lock().unwrap().last(),
                Some(FamilyRemoteCommand::Take { .. })
            )
        });
        let Some(FamilyRemoteCommand::Take {
            item_id,
            position_ms,
        }) = heard.1.lock().unwrap().pop()
        else {
            unreachable!()
        };
        (item_id, position_ms)
    };
    assert_eq!(take("nobody", "t1"), (None, 0));
    phone
        .heartbeat_keys(&profile, &keys, 70_000, Some(5_400_000), PlayState::Playing)
        .unwrap();
    let phone_id = phone.device_id().to_owned();
    assert_eq!(take(&phone_id, "t2"), (Some(item.clone()), 70_000));
    // «Open this title» (EXT-005): the TV finds it by the family's key and
    // answers the device that asked.
    let answers = phone.subscribe();
    let open = |profile: &str, id: &str, key: &str| {
        let body = serde_json::json!({
            "v": 1, "profile": profile, "id": id, "do": "open", "key": key
        });
        let to = Some(family.service.device_id());
        phone
            .remote_send(RemoteAction::Command, to, &body.to_string())
            .unwrap();
    };
    let ask = |id: &str| FamilyAsk {
        device: phone_id.clone(),
        id: id.into(),
    };
    let asked = |id: &str, profile_ok: bool, item_id: Option<String>| FamilyRemoteCommand::Open {
        ask: ask(id),
        profile_ok,
        item_id,
    };
    let key = keys.key.to_string();
    heard.1.lock().unwrap().clear();
    open(&profile, "", &key);
    open(&profile, "o1", &key);
    open(&profile, "o1", &key);
    open("somebody-else", "o2", &key);
    open(&profile, "o3", "tmdb:movie:1");
    open(&profile, "o4", "no key");
    wait("the TV is asked to open titles", || {
        heard.1.lock().unwrap().len() >= 4
    });
    assert_eq!(
        *heard.1.lock().unwrap(),
        [
            asked("o1", true, Some(item.clone())),
            asked("o2", false, None),
            asked("o3", true, None),
            asked("o4", true, None),
        ],
        "a question comes once, one without an id never"
    );
    let answered = || {
        let mut got: Option<serde_json::Value> = None;
        wait("the phone hears the answer", || {
            got = answers.try_iter().find_map(|e| match e {
                ServiceEvent::Remote(r) if r.action == RemoteAction::Command => {
                    Some(serde_json::from_str(&r.body).unwrap())
                }
                _ => None,
            });
            got.is_some()
        });
        got.unwrap()
    };
    let other = FamilyAsk {
        device: "someone-else".into(),
        id: "o9".into(),
    };
    family.answer(other, FamilyOpenAnswer::Playing).unwrap();
    family.answer(ask("o1"), FamilyOpenAnswer::Opening).unwrap();
    // The first answer the phone hears is its own.
    let first = answered();
    assert_eq!(first["v"], 1);
    assert_eq!(first["do"], "answer");
    assert_eq!(first["re"], "o1");
    assert_eq!(first["at"], "opening");
    assert!(first.get("why").is_none() && first.get("profile").is_none());
    // The answer was lost: the question comes again and gets the last one.
    open(&profile, "o1", &key);
    let again = answered();
    assert_eq!((&again["re"], &again["at"]), (&first["re"], &first["at"]));
    assert_ne!(again["id"], first["id"]);
    family.answer(ask("o1"), FamilyOpenAnswer::Playing).unwrap();
    assert_eq!(answered()["at"], "playing");
    open(&profile, "o1", &key);
    assert_eq!(answered()["at"], "playing");
    let why = "not_found".to_owned();
    family
        .answer(ask("o3"), FamilyOpenAnswer::No { why })
        .unwrap();
    let no = answered();
    assert_eq!(no["re"], "o3");
    assert_eq!(no["at"], "no");
    assert_eq!(no["why"], "not_found");
    assert_eq!(heard.1.lock().unwrap().len(), 4, "repeats open nothing");
    // A source the phone adds later comes over the sync with its password,
    // and waits to be read here.
    lib.catalog
        .scan(None, &c::CancelToken::new(), &mut |_| {})
        .unwrap();
    let to_fill = || -> Vec<String> {
        let ids = lib.sources_to_fill().unwrap();
        let mut all = lib.sources().unwrap();
        all.retain(|s| ids.contains(&s.id));
        all.into_iter().map(|s| s.name).collect()
    };
    // The first source is still to be read: its server does not answer
    // (BUG-266).
    assert_eq!(to_fill(), ["Sample NAS"]);
    let mut later = NewSource::new(SourceKind::Smb, "Second NAS", "smb://nas2.invalid/Shows")
        .with_login("viewer", SecretString::new(PASSWORD));
    later.sync = SourceSync::WithPassword;
    sources.create(later).unwrap();
    catalog.sync_sources().unwrap();
    phone.flush();
    wait("the later source of the phone", || {
        to_fill().iter().any(|name| name == "Second NAS")
    });
    let mut rows = lib.sources().unwrap().into_iter();
    let row = rows.find(|s| s.name == "Second NAS");
    let row = row.expect("the source is listed");
    assert!(!row.password_missing);
    let names: Vec<_> = family.devices().into_iter().map(|d| d.name).collect();
    assert_eq!(names, ["Living room", "Phone"]);

    // SYNC-023: without the home network the progress goes through a folder
    // both reach, within seconds, on the loop of the app itself.
    family.stop();
    phone.stop();
    let shared = tempfile::tempdir().unwrap();
    let folder = |catalog: &Catalog, device: &str| {
        let at = shared.path().to_str().unwrap();
        let added = catalog
            .add_source(None, "local", "Shared", at, None)
            .unwrap();
        catalog.set_folder_sync(Some(added.id), device).unwrap();
    };
    folder(&lib.catalog, family.service.device_id());
    folder(&catalog, phone.device_id());
    assert!(family.folder_sync().unwrap().source_id.is_some());
    let media = catalog
        .add_source(None, "local", "Media", root.to_str().unwrap(), None)
        .unwrap();
    catalog
        .scan(Some(media.id), &c::CancelToken::new(), &mut |_| {})
        .unwrap();
    let there = catalog.item_for_keys(&keys.key, &[]).unwrap().unwrap();
    let _loop = FolderSyncer::start(&catalog, &phone);
    let start = Instant::now();
    let mut at = 600_000;
    wait_for(20, "the progress of the TV through the folder", || {
        at += 1_000;
        lib.save_progress(item.clone(), at, 5_400_000, false)
            .unwrap();
        family
            .heartbeat(item.clone(), at, Some(5_400_000), true)
            .unwrap();
        std::thread::sleep(Duration::from_millis(500));
        progress_of(&catalog, there) >= 600_000
    });
    eprintln!("through the folder after {:?}", start.elapsed());
    let status = family.folder_sync().unwrap();
    assert_eq!(status.last_error, None);
    assert!(status.last_sync_ms.is_some());

    // SYNC-023: and through our cloud, when they share neither a network nor
    // a folder. Requests are signed by each device's own key.
    lib.catalog
        .set_folder_sync(None, family.service.device_id())
        .unwrap();
    catalog.set_folder_sync(None, phone.device_id()).unwrap();
    const ACCOUNT: &str = "made-up-account";
    let cloud = FakeCloud::start();
    let round = |token: &str| {
        family
            .cloud_sync_now(cloud.base.clone(), ACCOUNT.into(), token.into())
            .unwrap()
    };
    assert!(!round(TOKEN).enabled, "off until the user turns it on");
    assert!(family.set_cloud_sync(true).unwrap().enabled);
    let key = device_key::ensure(family.store.as_ref(), ACCOUNT).unwrap();
    assert_eq!(
        round(TOKEN).last_error.as_deref(),
        Some("denied"),
        "a device the account does not know"
    );
    cloud.register(key.thumbprint);
    assert_eq!(round("another-token").last_error.as_deref(), Some("denied"));
    let sent = round(TOKEN);
    assert_eq!((sent.last_error, sent.pending), (None, 0));

    let phone_key = device_key::ensure(phone_store.as_ref(), ACCOUNT).unwrap();
    cloud.register(phone_key.thumbprint);
    catalog.set_cloud_sync(true, phone.device_id()).unwrap();
    let phone_cloud = CloudRounds::start(&catalog, &phone);
    let phone_round = || {
        let access = CloudAccess {
            base_url: cloud.base.clone(),
            account_id: ACCOUNT.into(),
            service_token: TOKEN.into(),
            store: Arc::clone(&phone_store),
            heard: None,
            changed: None,
        };
        phone_cloud.round(&catalog, &*phone, access).unwrap()
    };
    phone_round();
    heard.3.lock().unwrap().clear();
    lib.save_progress(item.clone(), 1_800_000, 5_400_000, false)
        .unwrap();
    wait("a change for the cloud is announced", || {
        heard
            .3
            .lock()
            .unwrap()
            .contains(&FamilyChange::CloudPending)
    });
    assert!(family.cloud_sync().unwrap().pending > 0);
    assert_eq!(round(TOKEN).pending, 0);
    assert_eq!(phone_round().last_error, None);
    assert_eq!(progress_of(&catalog, there), 1_800_000);
    // Back from the phone; the app is told to read its library again.
    std::thread::sleep(Duration::from_millis(5));
    let now = device_key::now_ms();
    catalog
        .save_progress(there, 2_400_000, 5_400_000, now, false)
        .unwrap();
    phone_round();
    heard.3.lock().unwrap().clear();
    assert_eq!(round(TOKEN).devices, 1);
    assert_eq!(progress_of(&lib.catalog, item.parse().unwrap()), 2_400_000);
    wait("the library changed", || {
        heard.3.lock().unwrap().contains(&FamilyChange::Library)
    });
    let kept = cloud.kept();
    assert!(!kept.is_empty());
    assert!(!kept.contains("Amber") && !kept.contains("Kids") && !kept.contains(PASSWORD));
    assert!(!family.set_cloud_sync(false).unwrap().enabled);
    let plain = family.cloud_sync_now("http://cloud.invalid".into(), ACCOUNT.into(), "t".into());
    assert!(matches!(plain, Err(FamilyError::Failed { .. })));

    family.leave().unwrap();
    assert!(!family.is_paired());
    assert_eq!(lib.sources().unwrap().len(), 4);
}

/// A film both devices can have: the same bytes in a folder of each.
fn a_film(catalog: &Catalog, media: &Path) {
    let film = media.join("Amber Road (2001)/Amber Road (2001).mkv");
    std::fs::create_dir_all(film.parent().unwrap()).unwrap();
    std::fs::write(&film, vec![7u8; 150_000]).unwrap();
    let at = media.to_str().unwrap();
    let source = catalog
        .add_source(None, "local", "Media", at, None)
        .unwrap();
    catalog
        .scan(Some(source.id), &c::CancelToken::new(), &mut |_| {})
        .unwrap();
}

/// The Apple TV of the rollback test: the app can be closed, its library
/// broken and the app opened again.
struct Tv {
    dir: tempfile::TempDir,
    app: Option<(Arc<CoreLibraryBrowser>, Arc<FamilySync>)>,
}

impl Tv {
    fn lib(&self) -> &CoreLibraryBrowser {
        &self.app.as_ref().unwrap().0
    }

    fn family(&self) -> &FamilySync {
        &self.app.as_ref().unwrap().1
    }

    fn film(&self) -> String {
        self.lib().movies().unwrap().remove(0).id
    }

    fn at(&self) -> i64 {
        progress_of(&self.lib().catalog, self.film().parse().unwrap())
    }

    fn watch(&self, position: u64) {
        // Two places of one millisecond have no order.
        std::thread::sleep(Duration::from_millis(5));
        let saved = self
            .lib()
            .save_progress(self.film(), position, 5_400_000, false);
        saved.unwrap();
        // The player stops here: the folder gets it at once, as in the app.
        let told = self
            .family()
            .heartbeat(self.film(), position, Some(5_400_000), false);
        told.unwrap();
    }

    fn copy(&self) {
        let db = self.dir.path().join("kinolune-core.db");
        let conn = pa_library::open(&db).unwrap();
        let kind = pa_library::backups::CopyKind::Daily;
        pa_library::backups::make_copy(&conn, &db, kind).unwrap();
    }

    /// The app ends, the header of the library is destroyed, the app starts
    /// and finds the copy in its place.
    fn roll_back(&mut self) {
        self.family().stop();
        let library = Arc::downgrade(&self.lib().catalog);
        self.app = None;
        // Its threads let go of the library when their round is over.
        wait("the app has ended", || library.strong_count() == 0);
        let db = self.dir.path().join("kinolune-core.db");
        // The count is zero before the last connection is closed, and closing
        // it writes the header again: SQLite takes the -wal away when done.
        let wal = self.dir.path().join("kinolune-core.db-wal");
        wait("the library is closed", || !wal.exists());
        for suffix in ["-wal", "-shm"] {
            let _ = std::fs::remove_file(format!("{}{suffix}", db.display()));
        }
        let mut bytes = std::fs::read(&db).unwrap();
        bytes[..100].fill(0);
        std::fs::write(&db, bytes).unwrap();
        self.app = Some(tv(self.dir.path()));
        let repair = self.lib().take_repair().expect("repaired");
        assert!(repair.restored_from_ms.is_some(), "{repair:?}");
        // As the app does at launch: the family's keys come with it.
        assert!(self.family().start().unwrap());
    }
}

/// SYNC-023: what an Apple TV watched after its last copy comes back after a
/// rollback, each time by one way only: from a device at home, from the
/// shared folder, from the cloud. The own server is a device of the family
/// like the first (`server/tests/live_sync.rs`).
#[test]
fn a_tv_gets_back_what_a_rollback_lost() {
    let phone_dir = tempfile::tempdir().unwrap();
    let catalog = Arc::new(Catalog::open(phone_dir.path().join("library.db")).unwrap());
    let phone = SyncService::open(
        offline(phone_dir.path(), "Phone", DeviceClass::Mobile),
        store(phone_dir.path()),
        Arc::new(Library(Arc::clone(&catalog))),
    )
    .unwrap();
    a_film(&catalog, &phone_dir.path().join("media"));
    let on_phone = || progress_of(&catalog, catalog.movies().unwrap()[0].id);

    let dir = tempfile::tempdir().unwrap();
    let app = Some(tv(dir.path()));
    let mut tv = Tv { dir, app };
    a_film(&tv.lib().catalog, &tv.dir.path().join("media"));
    tv.lib().catalog.adopt_family_profiles().unwrap();
    let code = phone.invite().unwrap().qr;
    tv.family().service.join(&code).unwrap();
    // Each hears of the other from Bonjour.
    let link = |tv: &Tv| {
        let service = &tv.family().service;
        if let (Some(a), Some(b)) = (service.sync_addr(), phone.sync_addr()) {
            phone.peer_up(service.device_id(), DeviceClass::Tv, a);
            service.peer_up(phone.device_id(), DeviceClass::Mobile, b);
        }
    };

    // At home.
    tv.watch(1_000_000);
    wait("the first place reaches the phone", || {
        link(&tv);
        on_phone() == 1_000_000
    });
    tv.copy();
    tv.watch(2_000_000);
    wait("the second place reaches the phone", || {
        link(&tv);
        on_phone() == 2_000_000
    });
    tv.roll_back();
    assert_eq!(tv.at(), 1_000_000, "home: the copy is older");
    wait("home: the second place comes back", || {
        link(&tv);
        tv.at() == 2_000_000
    });

    // The phone is gone: only the folder knows.
    phone.stop();
    tv.family().stop();
    let shared = tempfile::tempdir().unwrap();
    let at = shared.path().to_str().unwrap();
    let catalog = &tv.lib().catalog;
    let source = catalog
        .add_source(None, "local", "Shared", at, None)
        .unwrap();
    let me = tv.family().service.device_id().to_owned();
    catalog.set_folder_sync(Some(source.id), &me).unwrap();
    let written = |tv: &Tv| {
        let s = tv.lib().catalog.folder_sync_status().unwrap();
        s.last_error.is_none() && s.last_sync_ms.is_some() && s.pending == 0
    };
    wait("the folder has everything", || written(&tv));
    tv.copy();
    tv.watch(3_000_000);
    wait("the folder has the third place", || written(&tv));
    tv.roll_back();
    wait("folder: the third place comes back", || {
        tv.at() == 3_000_000
    });

    // And only the cloud.
    let catalog = &tv.lib().catalog;
    catalog.set_folder_sync(None, &me).unwrap();
    const ACCOUNT: &str = "made-up-account";
    let cloud = FakeCloud::start();
    let key = device_key::ensure(tv.family().store.as_ref(), ACCOUNT).unwrap();
    cloud.register(key.thumbprint);
    let round = |tv: &Tv| {
        let s = tv
            .family()
            .cloud_sync_now(cloud.base.clone(), ACCOUNT.into(), TOKEN.into())
            .unwrap();
        assert_eq!((s.last_error, s.pending), (None, 0));
    };
    assert!(tv.family().set_cloud_sync(true).unwrap().enabled);
    round(&tv);
    tv.copy();
    tv.watch(4_000_000);
    round(&tv);
    tv.roll_back();
    assert_eq!(tv.at(), 3_000_000, "cloud: the copy is older");
    round(&tv);
    assert_eq!(tv.at(), 4_000_000, "cloud: the fourth place comes back");
}

/// BUG-266: a scan that found no server does not count as one.
#[test]
fn a_source_whose_scan_failed_is_read_again() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("media");
    std::fs::create_dir_all(&root).unwrap();
    let (lib, _family) = tv(dir.path());
    let added = lib
        .catalog
        .add_source(None, "local", "Media", root.to_str().unwrap(), None)
        .unwrap();
    let fill = || {
        let seen = Arc::new(Seen::default());
        lib.fill_library(Some(added.id), String::new(), "en-US".into(), seen)
            .unwrap()
    };
    std::fs::remove_dir(&root).unwrap();
    assert_eq!(fill().errors.len(), 1);
    assert_eq!(lib.sources_to_fill().unwrap(), [added.id]);

    let folder = root.join("Amber Road (2001)");
    std::fs::create_dir_all(&folder).unwrap();
    std::fs::write(folder.join("Amber Road (2001).mkv"), vec![7u8; 150_000]).unwrap();
    // The times of the two scans are in milliseconds.
    std::thread::sleep(Duration::from_millis(5));
    let report = fill();
    assert_eq!((report.files, report.errors), (1, Vec::new()));
    assert_eq!(lib.sources_to_fill().unwrap(), Vec::<i64>::new());
}

#[test]
fn the_last_answers_are_kept_for_each_device() {
    let ask = |device: &str, id: usize| FamilyAsk {
        device: device.into(),
        id: id.to_string(),
    };
    let mut answers = Answers::default();
    answers.keep(ask("phone", 0), FamilyOpenAnswer::Opening);
    answers.keep(ask("phone", 0), FamilyOpenAnswer::Playing);
    assert_eq!(
        answers.of(&ask("phone", 0)),
        Some(&FamilyOpenAnswer::Playing)
    );
    assert_eq!(answers.of(&ask("tablet", 0)), None, "its own question");
    for id in 1..=ASKS_KEPT {
        answers.keep(ask("phone", id), FamilyOpenAnswer::Opening);
    }
    assert_eq!(answers.of(&ask("phone", 0)), None);
    assert!(answers.of(&ask("phone", 1)).is_some());
    assert_eq!(answers.0.len(), ASKS_KEPT);
}

#[test]
fn a_folder_fills_the_library_with_progress() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().join("media");
    for (i, name) in ["Amber Road (2001)", "Birch Lane (2002)"]
        .iter()
        .enumerate()
    {
        let data: Vec<u8> = (0..150_000u32)
            .map(|b| (b as u8).wrapping_add(i as u8))
            .collect();
        let folder = root.join("Movies").join(name);
        std::fs::create_dir_all(&folder).unwrap();
        std::fs::write(folder.join(format!("{name}.mkv")), data).unwrap();
    }
    let (lib, _family) = tv(dir.path());
    lib.catalog
        .add_source(None, "local", "Media", root.to_str().unwrap(), None)
        .unwrap();
    let seen = Arc::new(Seen::default());
    let report = lib
        .fill_library(None, String::new(), "en-US".into(), seen.clone())
        .unwrap();
    assert_eq!(report.files, 2);
    assert_eq!(report.errors, Vec::<String>::new());
    assert!(!report.cancelled);
    assert_eq!(lib.movies().unwrap().len(), 2);
    let seen = seen.0.lock().unwrap();
    assert!(
        seen.iter()
            .any(|p| p.stage == FillStage::Reading && p.total > 0)
    );
    assert!(seen.iter().all(|p| p.stage != FillStage::Details));
}

#[test]
fn a_source_that_does_not_open_is_not_kept() {
    let dir = tempfile::tempdir().unwrap();
    let (lib, _family) = tv(dir.path());
    // A port nobody listens on.
    let port = std::net::TcpListener::bind("127.0.0.1:0")
        .unwrap()
        .local_addr()
        .unwrap()
        .port();
    let added = lib
        .add_source(crate::NewSourceForm {
            kind: crate::NewSourceKind::WebDav,
            address: format!("http://127.0.0.1:{port}/dav"),
            username: "viewer".into(),
            password: PASSWORD.into(),
        })
        .unwrap();
    assert_eq!(added.source_id, None);
    assert!(!format!("{added:?}").contains(PASSWORD));
    assert_ne!(added.check, crate::PlayCheck::Ready);
    assert!(lib.sources().unwrap().is_empty());
    // BUG-793: the others keep the same share of theirs.
    let conn = pa_library::open(dir.path().join("kinolune-core.db")).unwrap();
    assert!(!pa_sources::sync_leave::has_pending(&conn).unwrap());
}

/// A WebDAV server with one empty folder; its address.
fn dav_server() -> String {
    use std::io::{BufRead as _, BufReader, Read as _, Write as _};
    const XML: &str = "<?xml version=\"1.0\" encoding=\"utf-8\"?>\
        <D:multistatus xmlns:D=\"DAV:\"><D:response><D:href>/dav/</D:href><D:propstat>\
        <D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop>\
        <D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response></D:multistatus>";
    let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let address = format!("http://{}/dav", listener.local_addr().unwrap());
    std::thread::spawn(move || {
        for mut stream in listener.incoming().flatten() {
            let mut reader = BufReader::new(stream.try_clone().unwrap());
            let (mut line, mut length) = (String::new(), 0);
            while reader.read_line(&mut line).unwrap_or(0) > 2 {
                let header = line.to_ascii_lowercase();
                if let Some(n) = header.strip_prefix("content-length:") {
                    length = n.trim().parse().unwrap();
                }
                line.clear();
            }
            let _ = std::io::copy(&mut reader.take(length), &mut std::io::sink());
            let _ = write!(
                stream,
                "HTTP/1.1 207 Multi-Status\r\nContent-Type: application/xml\r\n\
                 Content-Length: {}\r\nConnection: close\r\n\r\n{XML}",
                XML.len()
            );
        }
    });
    address
}

/// BUG-793: a source typed in on the TV after it joined stayed on the TV.
#[test]
fn a_source_added_on_the_tv_reaches_the_phone() {
    let (phone_dir, tv_dir) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
    let db = phone_dir.path().join("library.db");
    let catalog = Arc::new(Catalog::open(&db).unwrap());
    let secrets = store(phone_dir.path());
    catalog.set_source_secrets(Arc::clone(&secrets));
    let sources = SourceManager::open(&db, Arc::clone(&secrets)).unwrap();
    let phone = SyncService::open(
        offline(phone_dir.path(), "Phone", DeviceClass::Mobile),
        secrets,
        Arc::new(Library(Arc::clone(&catalog))),
    )
    .unwrap();
    let (lib, family) = tv(tv_dir.path());
    let code = phone.invite().unwrap().qr;
    family.service.join(&code).unwrap();

    let added = lib
        .add_source(crate::NewSourceForm {
            kind: crate::NewSourceKind::WebDav,
            address: dav_server(),
            username: "viewer".into(),
            password: PASSWORD.into(),
        })
        .unwrap();
    assert_eq!(added.check, crate::PlayCheck::Ready);
    let id = added.source_id.unwrap();
    let here = lib.manager().unwrap().get(id).unwrap();
    assert_eq!(here.sync, SourceSync::WithPassword);
    wait("the source and its password reach the phone", || {
        // Each hears of the other from Bonjour.
        if let (Some(a), Some(b)) = (family.service.sync_addr(), phone.sync_addr()) {
            phone.peer_up(family.service.device_id(), DeviceClass::Tv, a);
            family
                .service
                .peer_up(phone.device_id(), DeviceClass::Mobile, b);
        }
        let there = sources.list().unwrap();
        there.iter().any(|s| s.uri == here.uri && s.has_password)
    });
}

/// A made-up phone on the real network, for a look at the app in the
/// simulator (`docs/checks/tvos/TV-008.md`): takes the code the TV shows and
/// hands over one SMB source and a profile.
///
/// `PA_SETUP_CODE=123456 PA_SETUP_SMB=smb://… PA_SETUP_PASSWORD=… cargo test
/// -p pa-ffi live_phone -- --ignored --nocapture`
#[test]
#[ignore = "needs a TV on the local network that shows its code"]
fn live_phone() {
    let env = |name: &str| std::env::var(name).unwrap_or_else(|_| panic!("set {name}"));
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.db");
    let catalog = Arc::new(c::Catalog::open(&db).unwrap());
    let secrets = store(dir.path());
    catalog.set_source_secrets(Arc::clone(&secrets));
    let sources = SourceManager::open(&db, Arc::clone(&secrets)).unwrap();
    let share = NewSource::new(SourceKind::Smb, "Sample NAS", env("PA_SETUP_SMB"))
        .with_login("viewer", SecretString::new(env("PA_SETUP_PASSWORD")));
    sources.create(share).unwrap();
    let kids = c::ProfileSettings {
        name: "Kids".into(),
        ..Default::default()
    };
    catalog.create_profile(&kids, None).unwrap();
    let phone = SyncService::open(
        ServiceConfig::new(dir.path().join("sync"), "Sample Phone", DeviceClass::Mobile),
        secrets,
        Arc::new(Library(Arc::clone(&catalog))),
    )
    .unwrap();
    let bundle = SetupBundle::new(sources.export_setup().unwrap(), Default::default());
    let parcel = Zeroizing::new(bundle.to_json().unwrap());
    let events = phone.subscribe();
    let started = Instant::now();
    std::thread::spawn(move || {
        while let Ok(event) = events.recv() {
            println!("{:?} {event:?}", started.elapsed());
        }
    });
    phone.invite_setup(&env("PA_SETUP_CODE"), parcel).unwrap();
    wait_for(60, "the TV takes the invitation", || phone.is_paired());
    println!("paired: {:?}", phone.devices());
    wait_for(40, "the TV is online", || {
        phone.devices().iter().any(|d| !d.this_device && d.online)
    });
    println!("online");
    std::thread::sleep(Duration::from_secs(10));
}
