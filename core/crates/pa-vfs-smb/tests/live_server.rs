// SPDX-License-Identifier: MPL-2.0
//! The SMB add flow against any real server (UI-029): list the server's
//! shares, list a folder, read bytes, and the plain errors for a wrong
//! password and a missing share. CI runs it on a Windows runner against
//! the runner's own SMB server (`libsmb2.yml`, job `windows-smb`); it
//! works the same against Samba.
//!
//! Skipped (passes without checking anything) unless `PA_SMB2_LIB` and
//! `PA_SMB_LIVE_SERVERS` are set:
//!
//! - `PA_SMB_LIVE_SERVERS`: comma-separated addresses of the same server
//!   (`127.0.0.1,localhost,<hostname>`), each one is tried;
//! - `PA_SMB_LIVE_USER`, `PA_SMB_LIVE_PASS`: an account of that server;
//! - `PA_SMB_LIVE_SHARE`: a share whose root holds `hello.txt` with the
//!   text `kinolune-smb-ok` and a folder `Фильмы` with `sample.bin`, the
//!   bytes 0, 1, …, 255 repeated 4096 times (1 MiB);
//! - `PA_SMB_LIVE_WRITE_SHARE` (optional): a share the account may change:
//!   the whole write contract runs there (upload, move, trash, delete and
//!   «Удалить» of media, LIB-029), through one server address.

use std::time::Duration;

use pa_smb2::{LIB_ENV, Smb2Lib};
use pa_vfs::{ErrorKind, Vfs, VfsPath};
use pa_vfs_smb::{Credentials, SmbConfig, SmbFs, check_folder, list_shares};

const HELLO: &[u8] = b"kinolune-smb-ok";
const SAMPLE_LEN: u64 = 256 * 4096;

struct Live {
    lib: &'static Smb2Lib,
    servers: Vec<String>,
    user: String,
    pass: String,
    share: String,
}

fn live() -> Option<Live> {
    let var = |name: &str| std::env::var(name).ok().filter(|v| !v.is_empty());
    let (Some(_), Some(servers)) = (var(LIB_ENV), var("PA_SMB_LIVE_SERVERS")) else {
        eprintln!("{LIB_ENV} or PA_SMB_LIVE_SERVERS is not set: skipping");
        return None;
    };
    Some(Live {
        lib: Smb2Lib::shared().expect("load libsmb2"),
        servers: servers
            .split(',')
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_owned)
            .collect(),
        user: var("PA_SMB_LIVE_USER").expect("PA_SMB_LIVE_USER"),
        pass: var("PA_SMB_LIVE_PASS").expect("PA_SMB_LIVE_PASS"),
        share: var("PA_SMB_LIVE_SHARE").expect("PA_SMB_LIVE_SHARE"),
    })
}

impl Live {
    fn config(&self, server: &str, share: &str, pass: &str) -> SmbConfig {
        SmbConfig::new(server, share)
            .with_library(self.lib)
            .with_credentials(Credentials::new(&self.user, pass))
            .with_timeout(Duration::from_secs(20))
            .with_max_connections(2)
    }
}

fn path(p: &str) -> VfsPath {
    VfsPath::parse(p).expect("path")
}

#[test]
fn shares_folders_and_bytes() {
    let Some(live) = live() else { return };
    for server in &live.servers {
        eprintln!("server {server}");
        // Step 2 of the add flow: sign in and list the shares (IPC$).
        let shares = list_shares(&live.config(server, "IPC$", &live.pass))
            .unwrap_or_else(|e| panic!("{server}: list shares: {e}"));
        let names: Vec<_> = shares.iter().map(|s| s.name.as_str()).collect();
        eprintln!("  shares: {names:?}");
        assert!(
            names.iter().any(|n| n.eq_ignore_ascii_case(&live.share)),
            "{server}: {} not in {names:?}",
            live.share
        );
        assert!(
            !names.iter().any(|n| n.ends_with('$')),
            "{server}: administrative shares listed: {names:?}"
        );

        // Step 3: the folder browser.
        let config = live.config(server, &live.share, &live.pass);
        check_folder(&config.clone().with_root("Фильмы"))
            .unwrap_or_else(|e| panic!("{server}: check folder: {e}"));
        let fs = SmbFs::new(config).expect("SmbFs::new");
        let mut root: Vec<_> = fs
            .list(&VfsPath::root())
            .unwrap_or_else(|e| panic!("{server}: list root: {e}"))
            .into_iter()
            .map(|e| (e.name, e.metadata.is_dir()))
            .collect();
        root.sort();
        eprintln!("  root: {root:?}");
        assert!(root.contains(&("hello.txt".into(), false)), "{root:?}");
        assert!(root.contains(&("Фильмы".into(), true)), "{root:?}");

        // Playback and scanning: bytes at any offset.
        let hello = fs.open(&path("/hello.txt")).expect("open hello.txt");
        let mut buf = vec![0; HELLO.len()];
        hello.read_exact_at(0, &mut buf).expect("read hello.txt");
        assert_eq!(buf, HELLO);

        let sample = fs.open(&path("/Фильмы/sample.bin")).expect("open sample");
        assert_eq!(sample.size(), SAMPLE_LEN);
        for offset in [0, 1, 255, 65_536 + 7, SAMPLE_LEN - 300] {
            let mut buf = vec![0; 300.min(usize::try_from(SAMPLE_LEN - offset).unwrap())];
            sample.read_exact_at(offset, &mut buf).expect("read sample");
            for (i, b) in buf.iter().enumerate() {
                assert_eq!(
                    u64::from(*b),
                    (offset + i as u64) % 256,
                    "byte {offset}+{i}"
                );
            }
        }
        let mut whole = vec![0; usize::try_from(SAMPLE_LEN).unwrap()];
        sample.read_exact_at(0, &mut whole).expect("read 1 MiB");
        assert!(
            whole
                .iter()
                .enumerate()
                .all(|(i, b)| usize::from(*b) == i % 256)
        );
    }
}

#[test]
fn plain_errors() {
    let Some(live) = live() else { return };
    let server = &live.servers[0];
    let e =
        list_shares(&live.config(server, "IPC$", "wrong-password")).expect_err("wrong password");
    eprintln!("wrong password: {e}");
    assert_eq!(e.kind(), ErrorKind::AuthenticationFailed, "{e}");

    let e = SmbFs::new(live.config(server, "no_such_share", &live.pass))
        .and_then(|fs| fs.list(&VfsPath::root()))
        .expect_err("missing share");
    eprintln!("missing share: {e}");
    assert_eq!(e.kind(), ErrorKind::NotFound, "{e}");

    let e = check_folder(
        &live
            .config(server, &live.share, &live.pass)
            .with_root("nope"),
    )
    .expect_err("missing folder");
    eprintln!("missing folder: {e}");
    assert_eq!(e.kind(), ErrorKind::NotFound, "{e}");
}

/// Writes, the trash and deleting media as the app does them, on this
/// platform's build of libsmb2 (BUG-126: on Windows only reads were tested).
#[test]
fn writes_trash_and_delete() {
    let Some(live) = live() else { return };
    let Some(share) = std::env::var("PA_SMB_LIVE_WRITE_SHARE")
        .ok()
        .filter(|v| !v.is_empty())
    else {
        eprintln!("PA_SMB_LIVE_WRITE_SHARE is not set: skipping");
        return;
    };
    let server = &live.servers[0];
    let fs = SmbFs::new(live.config(server, &share, &live.pass)).expect("connect");
    assert!(pa_vfs::files::writability(&fs).expect("writability"));
    pa_vfs::write_contract::run_all(&fs, &VfsPath::root(), true);
}

/// BUG-204: a file that was read (streamed with read-ahead, so several
/// connections had it open) and closed is free for everybody: another
/// client deletes it. While it is open the refusal says "in use", not that
/// the server is away.
#[test]
fn a_closed_file_can_be_deleted_by_another_client() {
    let Some(live) = live() else { return };
    let Some(share) = std::env::var("PA_SMB_LIVE_WRITE_SHARE")
        .ok()
        .filter(|v| !v.is_empty())
    else {
        eprintln!("PA_SMB_LIVE_WRITE_SHARE is not set: skipping");
        return;
    };
    let server = &live.servers[0];
    let player = SmbFs::new(
        live.config(server, &share, &live.pass)
            .with_max_connections(4)
            .with_chunk_size(64 * 1024)
            .with_read_ahead(512 * 1024),
    )
    .expect("SmbFs::new");
    let other = SmbFs::new(live.config(server, &share, &live.pass)).expect("SmbFs::new");
    let file = path(&format!("/busy-{}.bin", std::process::id()));
    let data = vec![7u8; 2 * 1024 * 1024];
    let writer = other.as_write().expect("writable");
    writer
        .write_file(&file, 0, &mut data.as_slice(), data.len() as u64)
        .expect("upload");

    let source = player.open(&file).expect("open");
    let mut buf = vec![0; 100 * 1024];
    let mut offset = 0;
    while offset < source.size() {
        offset += source.read_at(offset, &mut buf).expect("read") as u64;
    }
    // A second reader of the same file goes away: the first one still has it.
    drop(player.open(&file).expect("open again"));
    std::thread::sleep(Duration::from_millis(300));
    let e = writer.remove_file(&file).expect_err("the file is open");
    eprintln!("open file: {e}");
    assert_eq!(e.kind(), ErrorKind::InUse, "{e}");

    drop(source);
    // The handles close in the background.
    let started = std::time::Instant::now();
    while let Err(e) = writer.remove_file(&file) {
        assert_eq!(e.kind(), ErrorKind::InUse, "{e}");
        assert!(
            started.elapsed() < Duration::from_secs(5),
            "still open {:?} after the close: {e}",
            started.elapsed()
        );
        std::thread::sleep(Duration::from_millis(50));
    }
    // The player's connections still work.
    let gone = player.stat(&file).expect_err("deleted");
    assert_eq!(gone.kind(), ErrorKind::NotFound, "{gone}");
}
