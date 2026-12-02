// SPDX-License-Identifier: MPL-2.0
//! Contract tests against a real Nextcloud (NET-025). Started by
//! `tests/nextcloud/run.sh`, which sets up the container and the
//! `PA_NC_*` variables; skipped without the `server-tests` feature.

#![cfg(feature = "server-tests")]

use std::io::{self, Read, Seek, SeekFrom};
use std::process::Command;
use std::time::{Duration, Instant};

use pa_nextcloud::{Account, LoginFlow, NextcloudFs, discover};
use pa_vfs::files::{self, Conflict};
use pa_vfs::{EntryKind, Vfs, VfsPath, VfsWrite};
use pa_vfs_webdav::{TlsTrust, WebDavFs};

fn env(name: &str) -> String {
    std::env::var(name).unwrap_or_else(|_| panic!("{name} is not set (run tests/nextcloud/run.sh)"))
}

fn account() -> Account {
    Account::connect(
        &env("PA_NC_URL"),
        &env("PA_NC_USER"),
        &env("PA_NC_PASS"),
        TlsTrust::System,
    )
    .unwrap()
}

fn source(a: &Account) -> NextcloudFs {
    a.fs(true).unwrap()
}

fn path(p: &str) -> VfsPath {
    VfsPath::parse(p).unwrap()
}

#[test]
fn discovers_the_server_from_a_browser_link() {
    let url = env("PA_NC_URL");
    let host = url.trim_start_matches("http://");
    // No scheme (https is tried first and fails), a link from the browser.
    let info = discover(
        &format!("{host}/index.php/apps/files/?dir=/"),
        TlsTrust::System,
    )
    .unwrap();
    assert_eq!(info.base_url, url);
    assert_eq!(info.product, "Nextcloud");
    assert!(info.major >= 26, "{info:?}");
    assert!(!info.maintenance);
    assert_eq!(
        info.dav_url("kinolune"),
        format!("{url}/remote.php/dav/files/kinolune/")
    );
    // Nothing listens there: a transient error, not "not Nextcloud".
    let e = discover("http://127.0.0.1:9/", TlsTrust::System).unwrap_err();
    assert!(e.kind().is_transient(), "{e}");
}

#[test]
fn login_flow_v2_gets_an_app_password() {
    let info = discover(&env("PA_NC_URL"), TlsTrust::System).unwrap();
    let flow = LoginFlow::start(&info, TlsTrust::System, "Kinolune (contract test)").unwrap();
    assert!(flow.login_url().starts_with(&info.base_url), "{flow:?}");
    // Nothing granted yet.
    assert!(flow.poll().unwrap().is_none());
    // The user's part in the browser.
    let ok = Command::new("python3")
        .arg("-I")
        .arg(env("PA_NC_CONFIRM"))
        .arg(flow.login_url())
        .arg(env("PA_NC_USER"))
        .arg(env("PA_NC_PASS"))
        .status()
        .unwrap();
    assert!(ok.success());
    let deadline = Instant::now() + Duration::from_secs(30);
    let grant = loop {
        if let Some(g) = flow.poll().unwrap() {
            break g;
        }
        assert!(Instant::now() < deadline, "no grant");
        std::thread::sleep(Duration::from_millis(500));
    };
    assert_eq!(grant.login_name, env("PA_NC_USER"));
    assert_ne!(grant.app_password, env("PA_NC_PASS"));
    // A grant is handed out once.
    assert!(flow.poll().unwrap().is_none());

    let account = Account::connect(
        &grant.server,
        &grant.login_name,
        &grant.app_password,
        TlsTrust::System,
    )
    .unwrap();
    assert_eq!(account.user_id, env("PA_NC_USER"));
    assert_eq!(account.dav_url, info.dav_url(&account.user_id));
    let fs = source(&account);
    fs.list(&VfsPath::root()).unwrap();

    // A wrong app password is "no access", not "unavailable".
    let e =
        Account::connect(&grant.server, &grant.login_name, "wrong", TlsTrust::System).unwrap_err();
    assert_eq!(e.kind(), pa_vfs::ErrorKind::AuthenticationFailed, "{e}");
}

#[test]
fn shared_folders_and_external_storages_are_visible() {
    let a = account();
    let shared = a.shared_with_me().unwrap();
    let movies = shared
        .iter()
        .find(|s| s.path.ends_with("Shared Movies"))
        .unwrap_or_else(|| panic!("{shared:?}"));
    assert!(movies.is_folder);
    assert_eq!(movies.owner, "bob");
    let fs = source(&a);
    let films = fs.list(&path(&movies.path)).unwrap();
    assert!(films.iter().any(|e| e.name == "film.mkv"), "{films:?}");

    let storages = a.external_storages().unwrap();
    assert!(storages.iter().any(|s| s.path == "/NAS"), "{storages:?}");
    let nas = fs.list(&path("/NAS")).unwrap();
    assert!(nas.iter().any(|e| e.name == "readme.txt"), "{nas:?}");
}

/// Lists `dir` and everything below it; returns the number of files.
fn walk(fs: &dyn Vfs, dir: &VfsPath) -> usize {
    let mut files = 0;
    for e in fs.list(dir).unwrap() {
        match e.metadata.kind {
            EntryKind::Dir => files += walk(fs, &e.path),
            _ => files += 1,
        }
    }
    files
}

#[test]
fn unchanged_rescan_does_not_reread_folders() {
    let a = account();
    let fs = source(&a);
    let root = path("/etag-tree");
    let _ = fs.remove_dir(&root);
    fs.create_dir(&root).unwrap();
    for d in ["a", "a/b", "a/b/c", "d", "d/e"] {
        fs.create_dir(&path(&format!("/etag-tree/{d}"))).unwrap();
        let mut data: &[u8] = b"x";
        fs.write_file(&path(&format!("/etag-tree/{d}/f.txt")), 0, &mut data, 1)
            .unwrap();
    }

    // First scan: one PROPFIND per folder (6).
    let before = fs.propfinds();
    assert_eq!(walk(&fs, &root), 5);
    let first = fs.propfinds() - before;
    assert_eq!(first, 6);

    // Nothing changed: one Depth 0 PROPFIND for the whole tree.
    let before = fs.propfinds();
    assert_eq!(walk(&fs, &root), 5);
    assert_eq!(
        fs.propfinds() - before,
        1,
        "an unchanged tree is checked once"
    );

    // A new file deep down, written by another client: only the folders on
    // its way are listed again (the check + /etag-tree, a, b, c).
    let other = a.files().unwrap();
    let mut data: &[u8] = b"new";
    other
        .write_file(&path("/etag-tree/a/b/c/new.txt"), 0, &mut data, 3)
        .unwrap();
    let before = fs.propfinds();
    assert_eq!(walk(&fs, &root), 6);
    assert_eq!(fs.propfinds() - before, 5);

    // A new connection to the same source shares the cache (the app makes
    // one per scan).
    let fs2 = source(&a);
    assert_eq!(walk(&fs2, &root), 6);
    assert_eq!(fs2.propfinds(), 1);
}

/// A 1×1 PNG.
const PNG: &[u8] = &[
    0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d, 0x49, 0x48, 0x44, 0x52,
    0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53,
    0xde, 0x00, 0x00, 0x00, 0x0c, 0x49, 0x44, 0x41, 0x54, 0x08, 0xd7, 0x63, 0xf8, 0xcf, 0xc0, 0x00,
    0x00, 0x03, 0x01, 0x01, 0x00, 0x18, 0xdd, 0x8d, 0xb0, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4e,
    0x44, 0xae, 0x42, 0x60, 0x82,
];

#[test]
fn previews_of_photos() {
    let a = account();
    let fs = source(&a);
    let mut data = PNG;
    fs.write_file(&path("/photo.png"), 0, &mut data, PNG.len() as u64)
        .unwrap();
    let img = a.preview("/photo.png", 64).unwrap().expect("a preview");
    assert!(
        img.starts_with(&[0x89, b'P', b'N', b'G']) || img.starts_with(&[0xff, 0xd8]),
        "not an image"
    );
    // A file of no known type has no preview.
    let mut data: &[u8] = &[0, 1, 2, 3];
    fs.write_file(&path("/blob.bin"), 0, &mut data, 4).unwrap();
    assert!(a.preview("/blob.bin", 64).unwrap().is_none());
    // Neither has a missing file.
    assert!(a.preview("/missing.png", 64).unwrap().is_none());
}

/// `len` pseudo-random bytes from a seed; fails after `fail_at` bytes
/// (a broken connection from the app's side).
struct Data {
    len: u64,
    at: u64,
    fail_at: Option<u64>,
}

fn byte_at(i: u64) -> u8 {
    let x = i.wrapping_mul(0x9e37_79b9_7f4a_7c15) ^ (i >> 7);
    (x >> 24) as u8
}

impl Read for Data {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        if let Some(f) = self.fail_at
            && self.at >= f
        {
            return Err(io::Error::new(io::ErrorKind::ConnectionReset, "cut"));
        }
        let end = self.fail_at.unwrap_or(self.len).min(self.len);
        let n = usize::try_from(end.saturating_sub(self.at))
            .unwrap_or(usize::MAX)
            .min(buf.len());
        for (k, b) in buf[..n].iter_mut().enumerate() {
            *b = byte_at(self.at + k as u64);
        }
        self.at += n as u64;
        Ok(n)
    }
}

impl Seek for Data {
    fn seek(&mut self, pos: SeekFrom) -> io::Result<u64> {
        self.at = match pos {
            SeekFrom::Start(p) => p,
            SeekFrom::End(d) => self.len.saturating_add_signed(d),
            SeekFrom::Current(d) => self.at.saturating_add_signed(d),
        };
        Ok(self.at)
    }
}

#[test]
fn one_gigabyte_upload_breaks_and_resumes() {
    const LEN: u64 = 1 << 30;
    let a = account();
    let fs = source(&a);
    let dir = path("/uploads");
    let _ = fs.create_dir(&dir);
    let target = path("/uploads/big.bin");
    let _ = fs.remove_file(&target);

    // The connection breaks at 40 %.
    let mut broken = Data {
        len: LEN,
        at: 0,
        fail_at: Some(LEN * 2 / 5),
    };
    let e = files::upload(
        &fs,
        &dir,
        "big.bin",
        &mut broken,
        Conflict::Replace,
        &mut |_, _| true,
    )
    .unwrap_err();
    assert!(e.to_string().contains("cut"), "{e}");
    let sent_first = fs.chunk_bytes_sent();
    assert!(sent_first > 0 && sent_first <= LEN * 2 / 5, "{sent_first}");
    assert!(fs.stat(&target).is_err(), "no half file in place");

    // Again: only the rest goes up.
    let mut whole = Data {
        len: LEN,
        at: 0,
        fail_at: None,
    };
    files::upload(
        &fs,
        &dir,
        "big.bin",
        &mut whole,
        Conflict::Replace,
        &mut |_, _| true,
    )
    .unwrap();
    let sent_second = fs.chunk_bytes_sent() - sent_first;
    assert_eq!(sent_first + sent_second, LEN, "every byte sent once");

    // The file is whole and right: size and samples at the start, around
    // the break and at the end.
    let src = fs.open(&target).unwrap();
    assert_eq!(src.size(), LEN);
    for at in [0, LEN * 2 / 5 - 4096, LEN * 2 / 5 + 1234, LEN - 4096] {
        let mut buf = vec![0u8; 4096];
        src.read_exact_at(at, &mut buf).unwrap();
        let want: Vec<u8> = (0..4096).map(|k| byte_at(at + k)).collect();
        assert_eq!(buf, want, "bytes at {at}");
    }
    // No `.part` leftovers in the folder.
    let names: Vec<_> = fs.list(&dir).unwrap().into_iter().map(|e| e.name).collect();
    assert_eq!(names, ["big.bin"]);
    fs.remove_file(&target).unwrap();
}

#[test]
fn plain_webdav_client_still_works() {
    let a = account();
    let dav: WebDavFs = a.files().unwrap();
    dav.list(&VfsPath::root()).unwrap();
}
