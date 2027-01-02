// SPDX-License-Identifier: MPL-2.0
//! SRV-039: what the vault promises, tried from outside.

use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicI64, Ordering};

use ed25519_dalek::SigningKey;
use pa_vault::{AskState, Error, Lock, PIECE, Purpose, Role, Vault, proof, seal};

const MINUTE: i64 = 60_000;
const DAY: i64 = 24 * 60 * MINUTE;

struct Scene {
    vault: Vault,
    time: Arc<AtomicI64>,
    dir: PathBuf,
    _tmp: tempfile::TempDir,
}

impl Scene {
    fn new() -> Self {
        let tmp = tempfile::tempdir().unwrap();
        let time = Arc::new(AtomicI64::new(1_800_000_000_000));
        let dir = tmp.path().join("vault");
        let vault = open(&dir, &time).unwrap();
        Self {
            vault,
            time,
            dir,
            _tmp: tmp,
        }
    }

    fn later(&self, ms: i64) {
        self.time.fetch_add(ms, Ordering::Relaxed);
    }

    fn sealed(&self, purpose: Purpose, person: &str, secret: &str) -> pa_vault::Sealed {
        let c = self.vault.challenge(purpose).unwrap();
        seal(&self.vault.public_key(), purpose, c, person, secret).unwrap()
    }

    /// A new person with a PIN; the token and the recovery code.
    fn person(&self, name: &str, pin: &str) -> (String, String) {
        let (s, code) = self
            .vault
            .create(name, &self.sealed(Purpose::Create, name, pin))
            .unwrap();
        (s.token, code)
    }

    fn enter(&self, name: &str, pin: &str) -> Result<String, Error> {
        self.vault
            .open_with_lock(name, &self.sealed(Purpose::Open, name, pin))
            .map(|s| s.token)
    }

    /// A phone let in with its key.
    fn phone(&self, token: &str, id: &str) -> SigningKey {
        let mut seed = [7u8; 32];
        seed[..id.len()].copy_from_slice(id.as_bytes());
        let key = SigningKey::from_bytes(&seed);
        self.vault
            .add_device(token, id, "Phone", &key.verifying_key().to_bytes())
            .unwrap();
        key
    }

    fn file(&self, token: &str, folder: Option<i64>, name: &str, data: &[u8]) -> i64 {
        let size = data.len() as u64;
        let u = self.vault.upload(token, folder, name, size, name).unwrap();
        for (n, part) in data.chunks(PIECE as usize * 2).enumerate() {
            self.vault
                .put(token, u.id, n as u64 * PIECE * 2, part)
                .unwrap();
        }
        self.vault.finish(token, u.id).unwrap().id
    }
}

fn open(dir: &std::path::Path, time: &Arc<AtomicI64>) -> Result<Vault, Error> {
    let time = time.clone();
    Vault::open_at(dir, &dir.with_extension("key"), move || {
        time.load(Ordering::Relaxed)
    })
}

fn data(len: usize) -> Vec<u8> {
    (0..len).map(|i| (i * 31 % 251) as u8).collect()
}

#[test]
fn a_film_is_read_back_from_any_place_and_is_noise_on_the_disk() {
    let s = Scene::new();
    let (t, _) = s.person("ann", "2580");
    let film = data(PIECE as usize * 3 + 1234);
    let id = s.file(&t, None, "Campfire evening.mp4", &film);
    let whole = film.len() as u64;
    for (at, len) in [
        (0, whole),
        (0, 1),
        (PIECE - 1, 2),
        (PIECE, PIECE),
        (PIECE * 2 + 5, PIECE + 9),
        (whole - 1, 50),
        (whole, 10),
        (u64::MAX, u64::MAX),
    ] {
        let end = at.saturating_add(len).min(whole);
        let want = film.get(at as usize..end as usize).unwrap_or_default();
        assert_eq!(s.vault.read(&t, id, at, len).unwrap(), want, "{at}+{len}");
    }
    assert_eq!(s.vault.used(&t).unwrap(), whole);

    let empty = s.file(&t, None, "empty.txt", b"");
    assert!(s.vault.read(&t, empty, 0, 10).unwrap().is_empty());

    s.vault
        .set_tags(&t, id, &["holiday".into(), " family ".into()])
        .unwrap();
    for file in files_below(&s.dir) {
        let bytes = std::fs::read(&file).unwrap();
        for secret in [&b"Campfire"[..], b"holiday", &film[..64], b"2580"] {
            assert!(
                !bytes.windows(secret.len()).any(|w| w == secret),
                "{} says {secret:?}",
                file.display()
            );
        }
    }
    assert_eq!(
        s.vault.list(&t, None).unwrap()[0].tags,
        ["family", "holiday"]
    );
}

fn files_below(dir: &std::path::Path) -> Vec<PathBuf> {
    std::fs::read_dir(dir)
        .unwrap()
        .flat_map(|e| {
            let p = e.unwrap().path();
            if p.is_dir() { files_below(&p) } else { vec![p] }
        })
        .collect()
}

#[cfg(unix)]
#[test]
fn nobody_else_on_the_computer_gets_in() {
    use std::os::unix::fs::PermissionsExt as _;
    let s = Scene::new();
    let (t, _) = s.person("ann", "2580");
    s.file(&t, None, "a.txt", b"hello");
    let mode = |p: &std::path::Path| std::fs::metadata(p).unwrap().permissions().mode() & 0o777;
    assert_eq!(mode(&s.dir), 0o700);
    assert_eq!(mode(&s.dir.join("files")), 0o700);
    assert_eq!(mode(&s.dir.with_extension("key")), 0o600);
    for f in files_below(&s.dir) {
        assert_eq!(mode(&f) & 0o077, 0, "{}", f.display());
    }
}

#[test]
fn a_piece_changed_moved_or_cut_is_noticed() {
    let s = Scene::new();
    let (t, _) = s.person("ann", "2580");
    let id = s.file(&t, None, "a.bin", &data(PIECE as usize * 2));
    let blob = files_below(&s.dir.join("files")).pop().unwrap();
    let good = std::fs::read(&blob).unwrap();
    let half = good.len() / 2;

    let mut flipped = good.clone();
    flipped[100] ^= 1;
    let swapped = [&good[half..], &good[..half]].concat();
    for bad in [flipped, swapped, good[..half].to_vec()] {
        std::fs::write(&blob, bad).unwrap();
        let r = s.vault.read(&t, id, 0, PIECE * 2);
        assert!(matches!(r, Err(Error::Damaged)), "{r:?}");
    }
    std::fs::write(&blob, good).unwrap();
    assert!(s.vault.read(&t, id, 0, PIECE * 2).is_ok());
}

#[test]
fn a_wrong_lock_waits_longer_each_time_even_after_a_restart() {
    let s = Scene::new();
    s.person("ann", "2580");
    for _ in 0..5 {
        assert!(matches!(s.enter("ann", "0000"), Err(Error::Refused)));
    }
    // The right one waits too: nothing is told meanwhile.
    let r = s.enter("ann", "2580");
    assert!(matches!(r, Err(Error::Wait(30_000))), "{r:?}");
    let again = open(&s.dir, &s.time).unwrap();
    let c = again.challenge(Purpose::Open).unwrap();
    let sealed = seal(&again.public_key(), Purpose::Open, c, "ann", "2580").unwrap();
    assert!(matches!(
        again.open_with_lock("ann", &sealed),
        Err(Error::Wait(_))
    ));
    s.later(MINUTE);
    assert!(matches!(s.enter("ann", "0000"), Err(Error::Refused)));
    let r = s.enter("ann", "2580");
    assert!(matches!(r, Err(Error::Wait(60_000))), "{r:?}");
    s.later(MINUTE);
    s.enter("ann", "2580").unwrap();
    assert!(matches!(s.enter("ann", "0000"), Err(Error::Refused)));
    s.enter("ann", "2580").unwrap();
    assert!(matches!(s.enter("bob", "2580"), Err(Error::Refused)));
}

#[test]
fn a_hundred_guesses_at_once_are_a_hundred() {
    let s = Scene::new();
    s.person("ann", "2580");
    let waited = std::thread::scope(|scope| {
        let all: Vec<_> = (0..40)
            .map(|_| scope.spawn(|| matches!(s.enter("ann", "0000"), Err(Error::Wait(_)))))
            .collect();
        all.into_iter()
            .map(|h| h.join().unwrap())
            .filter(|w| *w)
            .count()
    });
    assert_eq!(waited, 35);
}

#[test]
fn what_passed_the_server_once_is_worth_nothing() {
    let s = Scene::new();
    let (t, _) = s.person("ann", "2580");
    let sealed = s.sealed(Purpose::Open, "ann", "2580");
    s.vault.open_with_lock("ann", &sealed).unwrap();
    assert!(matches!(
        s.vault.open_with_lock("ann", &sealed),
        Err(Error::Refused)
    ));
    // Nor with a new challenge put on it, nor for another purpose.
    let mut other = s.sealed(Purpose::Open, "ann", "2580");
    other.challenge = s.vault.challenge(Purpose::Open).unwrap();
    assert!(s.vault.open_with_lock("ann", &other).is_err());
    let change = s.sealed(Purpose::Open, "ann", "1111");
    assert!(s.vault.change_lock(&t, &change).is_err());

    let key = s.phone(&t, "phone");
    let c = s.vault.challenge(Purpose::Open).unwrap();
    let p = proof(&key, Purpose::Open, &c, "ann", "");
    s.vault.open_with_device("phone", &c, &p).unwrap();
    assert!(s.vault.open_with_device("phone", &c, &p).is_err());
    let c = s.vault.challenge(Purpose::Open).unwrap();
    assert!(s.vault.open_with_device("phone", &c, &p).is_err());

    let late = s.vault.challenge(Purpose::Open).unwrap();
    s.later(2 * MINUTE);
    let p = proof(&key, Purpose::Open, &late, "ann", "");
    assert!(s.vault.open_with_device("phone", &late, &p).is_err());
}

#[test]
fn a_phone_opens_the_television_and_it_manages_nothing() {
    let s = Scene::new();
    let (t, _) = s.person("ann", "2580");
    s.person("bob", "1234");
    assert!(matches!(s.vault.ask("ann", "TV"), Err(Error::Refused)));
    let key = s.phone(&t, "phone");
    let id = s.file(&t, None, "a.txt", b"hello");

    let asked = s.vault.ask("ann", "TV in the living room").unwrap();
    assert_eq!(s.vault.asked(&asked), AskState::Waiting);
    assert!(s.vault.pending("bob").is_none());
    let p = s.vault.pending("ann").unwrap();
    assert_eq!(p.asker, "TV in the living room");

    // Signed for another name than the one shown.
    let wrong = proof(&key, Purpose::OpenOther, &p.challenge, "ann", "TV");
    assert!(s.vault.answer(&p.id, "phone", &wrong).is_err());
    let right = proof(&key, Purpose::OpenOther, &p.challenge, "ann", &p.asker);
    s.vault.answer(&p.id, "phone", &right).unwrap();
    assert!(s.vault.pending("ann").is_none());

    let mut thief = asked.clone();
    thief.secret[0] ^= 1;
    assert_eq!(s.vault.asked(&thief), AskState::Gone);
    let AskState::Opened(tv) = s.vault.asked(&asked) else {
        panic!("not opened");
    };
    assert_eq!(s.vault.asked(&asked), AskState::Gone);
    assert_eq!(s.vault.read(&tv.token, id, 0, 9).unwrap(), b"hello");
    let key = key.verifying_key().to_bytes();
    assert!(s.vault.add_device(&tv.token, "tv", "TV", &key).is_err());
    assert!(
        s.vault
            .grant(&tv.token, None, "bob", Some(Role::Look))
            .is_err()
    );
    assert!(s.vault.delete(&tv.token, id).is_err());
}

#[test]
fn the_pin_on_the_television_takes_the_question_back() {
    let s = Scene::new();
    let (t, _) = s.person("ann", "2580");
    let key = s.phone(&t, "phone");
    let asked = s.vault.ask("ann", "TV").unwrap();
    let p = s.vault.pending("ann").unwrap();
    s.enter("ann", "2580").unwrap();
    assert!(s.vault.pending("ann").is_none(), "the notice goes");
    assert_eq!(s.vault.asked(&asked), AskState::Gone);
    let late = proof(&key, Purpose::OpenOther, &p.challenge, "ann", "TV");
    assert!(s.vault.answer(&p.id, "phone", &late).is_err());

    let asked = s.vault.ask("ann", "TV").unwrap();
    s.vault.refuse(&s.vault.pending("ann").unwrap().id);
    assert_eq!(s.vault.asked(&asked), AskState::Refused);

    let first = s.vault.ask("ann", "TV").unwrap();
    let last = s.vault.ask("ann", "Other TV").unwrap();
    assert_eq!(s.vault.asked(&first), AskState::Gone);
    assert_eq!(s.vault.pending("ann").unwrap().asker, "Other TV");
    s.later(2 * MINUTE);
    assert!(s.vault.pending("ann").is_none());
    assert_eq!(s.vault.asked(&last), AskState::Gone);
}

#[test]
fn nobody_sees_anything_until_the_owner_says_so() {
    let s = Scene::new();
    let (ann, _) = s.person("ann", "2580");
    let (bob, _) = s.person("bob", "1234");
    let trips = s.vault.make_folder(&ann, None, "Trips").unwrap().id;
    let sea = s.vault.make_folder(&ann, Some(trips), "Sea").unwrap().id;
    let photo = s.file(&ann, Some(sea), "bay.jpg", b"bay");
    let secret = s.file(&ann, None, "diary.txt", b"diary");

    let hidden = |id| {
        matches!(s.vault.read(&bob, id, 0, 9), Err(Error::NotFound))
            && matches!(s.vault.trash(&bob, id), Err(Error::NotFound))
            && matches!(s.vault.rename(&bob, id, "x"), Err(Error::NotFound))
            && matches!(s.vault.set_star(&bob, id, true), Err(Error::NotFound))
    };
    assert!(hidden(photo) && hidden(secret));
    assert!(s.vault.list(&bob, Some(trips)).is_err());
    assert!(s.vault.shared(&bob).unwrap().is_empty());
    assert!(
        s.vault
            .grant(&bob, Some(trips), "bob", Some(Role::Look))
            .is_err()
    );
    assert!(
        s.vault
            .grant(&ann, None, "nobody", Some(Role::Look))
            .is_err()
    );

    s.vault
        .grant(&ann, Some(trips), "bob", Some(Role::Look))
        .unwrap();
    assert_eq!(s.vault.shared(&bob).unwrap()[0].0.name, "Trips");
    assert_eq!(s.vault.read(&bob, photo, 0, 9).unwrap(), b"bay");
    assert!(hidden(secret));
    assert!(matches!(s.vault.trash(&bob, photo), Err(Error::ReadOnly)));
    assert!(s.vault.make_folder(&bob, Some(sea), "Mine").is_err());
    assert!(s.vault.upload(&bob, Some(sea), "x", 1, "x").is_err());
    assert!(
        s.vault
            .grant(&bob, Some(sea), "bob", Some(Role::Change))
            .is_err()
    );
    assert!(s.vault.find(&bob, "bay", None).unwrap().is_empty());

    // The nearer word counts: less inside more, and more inside less.
    s.vault
        .grant(&ann, Some(sea), "bob", Some(Role::Change))
        .unwrap();
    let his = s.file(&bob, Some(sea), "boat.jpg", b"boat");
    assert_eq!(s.vault.read(&ann, his, 0, 9).unwrap(), b"boat");
    assert!(
        matches!(s.vault.trash(&bob, sea), Err(Error::ReadOnly)),
        "not the folder itself"
    );
    assert!(s.vault.move_to(&bob, photo, None).is_err(), "not out of it");
    s.vault.trash(&bob, photo).unwrap();
    assert!(s.vault.trashed(&bob).unwrap().is_empty());
    assert_eq!(s.vault.trashed(&ann).unwrap()[0].name, "bay.jpg");

    s.vault.grant(&ann, Some(trips), "bob", None).unwrap();
    s.vault.grant(&ann, Some(sea), "bob", None).unwrap();
    assert!(hidden(his));
}

#[test]
fn rights_taken_away_end_an_upload_too() {
    let s = Scene::new();
    let (ann, _) = s.person("ann", "2580");
    let (bob, _) = s.person("bob", "1234");
    let f = s.vault.make_folder(&ann, None, "Both").unwrap().id;
    s.vault
        .grant(&ann, Some(f), "bob", Some(Role::Change))
        .unwrap();
    let u = s.vault.upload(&bob, Some(f), "a.bin", 4, "m").unwrap();
    assert!(s.vault.put(&ann, u.id, 0, b"ann!").is_err(), "not hers");
    s.vault
        .grant(&ann, Some(f), "bob", Some(Role::Look))
        .unwrap();
    assert!(s.vault.put(&bob, u.id, 0, b"1234").is_err());
    assert!(s.vault.finish(&bob, u.id).is_err());
}

#[test]
fn an_upload_goes_on_where_it_broke_off() {
    let s = Scene::new();
    let (t, _) = s.person("ann", "2580");
    let film = data(PIECE as usize * 2 + 10);
    let size = film.len() as u64;
    let u = s.vault.upload(&t, None, "a.mp4", size, "key").unwrap();
    let (a, b) = film.split_at(PIECE as usize);
    assert!(
        s.vault.put(&t, u.id, 0, &film[..100]).is_err(),
        "half a piece"
    );
    assert!(s.vault.put(&t, u.id, PIECE, b).is_err(), "a hole");
    assert_eq!(s.vault.put(&t, u.id, 0, a).unwrap(), PIECE);
    assert!(s.vault.finish(&t, u.id).is_err());
    assert!(s.vault.list(&t, None).unwrap().is_empty(), "no half films");

    let again = open(&s.dir, &s.time).unwrap();
    let c = again.challenge(Purpose::Open).unwrap();
    let lock = seal(&again.public_key(), Purpose::Open, c, "ann", "2580").unwrap();
    let t = again.open_with_lock("ann", &lock).unwrap().token;
    let u = again.upload(&t, None, "a.mp4", size, "key").unwrap();
    assert_eq!(u.got, PIECE);
    again.put(&t, u.id, PIECE, b).unwrap();
    let id = again.finish(&t, u.id).unwrap().id;
    assert_eq!(again.read(&t, id, 0, size).unwrap(), film);
}

#[test]
fn folders_move_and_the_trash_gives_back() {
    let s = Scene::new();
    let (t, _) = s.person("ann", "2580");
    let v = &s.vault;
    let a = v.make_folder(&t, None, "A").unwrap().id;
    let b = v.make_folder(&t, Some(a), "B").unwrap().id;
    let f = s.file(&t, Some(b), "note.txt", b"1");
    assert!(matches!(v.make_folder(&t, None, "A"), Err(Error::Exists)));
    for bad in ["", " ", ".", "..", "a/b", "a\\b", "a\0b", &"x".repeat(256)] {
        assert!(v.make_folder(&t, None, bad).is_err(), "{bad:?}");
    }
    assert!(v.move_to(&t, a, Some(b)).is_err(), "into itself");
    assert!(v.move_to(&t, a, Some(a)).is_err());
    assert!(v.move_to(&t, a, Some(f)).is_err(), "into a file");

    v.trash(&t, f).unwrap();
    s.file(&t, Some(b), "note.txt", b"2");
    assert_eq!(v.restore(&t, f).unwrap().name, "note (2).txt");

    v.trash(&t, f).unwrap();
    v.trash(&t, a).unwrap();
    assert!(v.list(&t, Some(b)).is_err(), "below the trash");
    assert!(v.find(&t, "note", None).unwrap().is_empty());
    assert_eq!(v.restore(&t, f).unwrap().name, "note (2).txt");
    assert!(
        v.list(&t, None).unwrap().iter().any(|i| i.id == f),
        "at the top"
    );

    assert!(v.delete(&t, f).is_err(), "only from the trash");
    s.later(29 * DAY);
    v.clean().unwrap();
    let t = s.enter("ann", "2580").unwrap();
    assert_eq!(v.trashed(&t).unwrap().len(), 1);
    s.later(2 * DAY);
    v.clean().unwrap();
    let t = s.enter("ann", "2580").unwrap();
    assert!(v.trashed(&t).unwrap().is_empty());
    assert_eq!(files_below(&s.dir.join("files")).len(), 1, "its pieces too");

    let mut deep = None;
    let made = (0..80)
        .take_while(|_| match v.make_folder(&t, deep, "d") {
            Ok(i) => {
                deep = Some(i.id);
                true
            }
            Err(_) => false,
        })
        .count();
    assert!(made < 64, "{made}");
}

#[test]
fn it_closes_by_itself_and_when_a_phone_is_lost() {
    let s = Scene::new();
    let (t, _) = s.person("ann", "2580");
    s.later(9 * MINUTE);
    s.vault.list(&t, None).unwrap();
    s.later(9 * MINUTE);
    s.vault.list(&t, None).unwrap();
    s.later(10 * MINUTE);
    assert!(matches!(s.vault.list(&t, None), Err(Error::Closed)));

    let t = s.enter("ann", "2580").unwrap();
    let key = s.phone(&t, "phone");
    let c = s.vault.challenge(Purpose::Open).unwrap();
    let p = proof(&key, Purpose::Open, &c, "ann", "");
    let phone = s.vault.open_with_device("phone", &c, &p).unwrap().token;
    s.vault.remove_device(&t, "phone").unwrap();
    assert!(matches!(s.vault.list(&phone, None), Err(Error::Closed)));
    let c = s.vault.challenge(Purpose::Open).unwrap();
    let p = proof(&key, Purpose::Open, &c, "ann", "");
    assert!(s.vault.open_with_device("phone", &c, &p).is_err());

    let (bob, _) = s.person("bob", "1234");
    s.phone(&t, "tablet");
    let k = key.verifying_key().to_bytes();
    assert!(s.vault.add_device(&bob, "tablet", "Mine", &k).is_err());
}

#[test]
fn a_forgotten_lock_is_replaced() {
    let s = Scene::new();
    let (t, code) = s.person("ann", "2580");
    assert_eq!(s.vault.lock_of("ann").unwrap(), Some(Lock::Pin));
    let id = s.file(&t, None, "a.txt", b"hello");
    let other = s.enter("ann", "2580").unwrap();
    let new = s.sealed(Purpose::Change, "ann", "a long password");
    s.vault.change_lock(&t, &new).unwrap();
    assert_eq!(s.vault.lock_of("ann").unwrap(), Some(Lock::Password));
    assert!(s.vault.list(&other, None).is_err(), "the others close");
    assert!(s.enter("ann", "2580").is_err());

    assert!(
        s.vault
            .recover("ann", &s.sealed(Purpose::Recover, "ann", "WRONG"))
            .is_err()
    );
    let typed = code.to_lowercase().replace('-', " ").replace('0', "o");
    let by_code = s.sealed(Purpose::Recover, "ann", &typed);
    let (r, next) = s.vault.recover("ann", &by_code).unwrap();
    assert_eq!(s.vault.read(&r.token, id, 0, 9).unwrap(), b"hello");
    assert_ne!(next, code);
    assert!(
        s.vault
            .recover("ann", &s.sealed(Purpose::Recover, "ann", &code))
            .is_err()
    );
}

#[test]
fn a_copy_without_its_key_does_not_open() {
    let s = Scene::new();
    s.person("ann", "2580");
    let key = s.dir.with_extension("key");
    let good = std::fs::read(&key).unwrap();
    std::fs::remove_file(&key).unwrap();
    assert!(matches!(open(&s.dir, &s.time), Err(Error::KeyNeeded)));
    assert!(!key.exists(), "no new key over old data");
    std::fs::write(&key, [1u8; 32]).unwrap();
    assert!(matches!(open(&s.dir, &s.time), Err(Error::KeyNeeded)));
    std::fs::write(&key, good).unwrap();
    open(&s.dir, &s.time).unwrap();
}
