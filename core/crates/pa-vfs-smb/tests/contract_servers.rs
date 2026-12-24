// SPDX-License-Identifier: MPL-2.0
//! The pa-vfs contract suite against Samba in Docker (NET-003 "done
//! when"): SMB 3.1.1, forced SMB 2.0.2, mandatory signing, SMB3
//! encryption, direct reads and read-ahead, plus logon failures and the
//! "Wi-Fi" netem throughput check. Run with `tests/servers/run.sh`, which
//! starts the servers, seeds the fixture and sets the variables read here.
#![cfg(feature = "server-tests")]

use std::time::{Duration, Instant};

use pa_vfs::contract::Harness;
use pa_vfs::{ByteSource, ErrorKind, Vfs, VfsPath};
use pa_vfs_smb::{Credentials, Encryption, Signing, SmbConfig, SmbFs, Version};

/// Fixture location on every share (next to unrelated data).
const BASE: &str = "/media/контракт";

fn var(name: &str) -> String {
    std::env::var(name).unwrap_or_else(|_| panic!("{name} is not set: use tests/servers/run.sh"))
}

fn creds() -> Credentials {
    Credentials::new(var("PA_SMB_USER"), var("PA_SMB_PASS"))
}

fn config(server_var: &str, share: &str) -> SmbConfig {
    SmbConfig::new(var(server_var), share)
        .with_credentials(creds())
        .with_timeout(Duration::from_secs(20))
}

fn share(config: SmbConfig) -> Harness {
    let fs = SmbFs::new(config).expect("SmbFs::new");
    Harness::new(fs, VfsPath::parse(BASE).expect("base"))
}

/// Small blocks so the 300 KB sample spans many of them and the cache,
/// prefetch and eviction paths all run.
fn small_blocks(c: SmbConfig) -> SmbConfig {
    c.with_chunk_size(16 * 1024).with_read_ahead(128 * 1024)
}

mod smb3 {
    use super::*;
    pa_vfs::vfs_contract_tests!(|| share(small_blocks(config("PA_SMB_SERVER", "media"))));

    #[test]
    fn negotiates_smb3() {
        let fs = SmbFs::new(config("PA_SMB_SERVER", "media")).unwrap();
        let dialect = fs.check().expect("check");
        assert!(dialect >= 0x0300, "dialect 0x{dialect:04x}");
    }
}

mod direct_reads {
    use super::*;
    pa_vfs::vfs_contract_tests!(|| share(config("PA_SMB_SERVER", "media").with_read_ahead(0)));
}

mod smb2_02 {
    use super::*;
    pa_vfs::vfs_contract_tests!(|| share(small_blocks(
        config("PA_SMB_SERVER", "media").with_version(Version::V2_02)
    )));

    #[test]
    fn negotiates_smb2_02() {
        let fs = SmbFs::new(config("PA_SMB_SERVER", "media").with_version(Version::V2_02)).unwrap();
        assert_eq!(fs.check().expect("check"), 0x0202);
    }
}

mod encrypted {
    use super::*;
    pa_vfs::vfs_contract_tests!(|| share(small_blocks(
        config("PA_SMB_SERVER", "sealed")
            .with_version(Version::Any3)
            .with_encryption(Encryption::Required)
    )));

    /// The share mandates encryption; the default policy follows it.
    #[test]
    fn default_policy_reads_sealed_share() {
        let fs = SmbFs::new(config("PA_SMB_SERVER", "sealed")).unwrap();
        let m = fs.stat(&VfsPath::parse(BASE).unwrap()).expect("stat");
        assert!(m.is_dir());
    }

    #[test]
    fn encryption_off_is_refused_by_sealed_share() {
        let fs =
            SmbFs::new(config("PA_SMB_SERVER", "sealed").with_encryption(Encryption::Off)).unwrap();
        let e = fs.stat(&VfsPath::root()).expect_err("unencrypted access");
        assert!(
            matches!(
                e.kind(),
                ErrorKind::PermissionDenied | ErrorKind::Unsupported
            ),
            "{e}"
        );
    }
}

mod signed {
    use super::*;
    pa_vfs::vfs_contract_tests!(|| share(small_blocks(
        config("PA_SMB_SIGNED_SERVER", "media").with_signing(Signing::Required)
    )));
}

#[test]
fn anonymous_logon_is_refused() {
    let fs = SmbFs::new(SmbConfig::new(var("PA_SMB_SERVER"), "media")).unwrap();
    let e = fs.stat(&VfsPath::root()).expect_err("anonymous");
    assert!(
        matches!(
            e.kind(),
            ErrorKind::AuthenticationFailed | ErrorKind::PermissionDenied
        ),
        "{e}"
    );
}

#[test]
fn wrong_password_is_authentication_failed() {
    let fs = SmbFs::new(
        SmbConfig::new(var("PA_SMB_SERVER"), "media")
            .with_credentials(Credentials::new(var("PA_SMB_USER"), "wrong-password")),
    )
    .unwrap();
    let e = fs.stat(&VfsPath::root()).expect_err("wrong password");
    assert_eq!(e.kind(), ErrorKind::AuthenticationFailed, "{e}");
    assert!(!e.to_string().contains("wrong-password"), "{e}");
}

/// BUG-060: a refused logon dropped its libsmb2 context while other
/// threads opened and read through their own connections, and the process
/// crashed in `smb2_destroy_context` (libsmb2's global context list has no
/// lock). Every reader opens a fresh `SmbFs` per round, so contexts are
/// created and destroyed on all threads at once.
#[test]
fn refused_logons_during_parallel_reads() {
    const ROUNDS: usize = 25;
    let sample = VfsPath::parse(&format!("{BASE}/sample.bin")).unwrap();
    std::thread::scope(|s| {
        for _ in 0..4 {
            s.spawn(|| {
                let mut buf = vec![0u8; 64 * 1024];
                for _ in 0..ROUNDS {
                    let fs = SmbFs::new(config("PA_SMB_SERVER", "media").with_read_ahead(0))
                        .expect("SmbFs::new");
                    let src = fs.open(&sample).expect("open sample.bin");
                    let n = src.read_at(0, &mut buf).expect("read");
                    assert!(n > 0, "empty read");
                }
            });
        }
        for anonymous in [true, false] {
            for _ in 0..2 {
                s.spawn(move || {
                    for _ in 0..ROUNDS {
                        let mut c = SmbConfig::new(var("PA_SMB_SERVER"), "media")
                            .with_timeout(Duration::from_secs(20));
                        if !anonymous {
                            c = c.with_credentials(Credentials::new(
                                var("PA_SMB_USER"),
                                "wrong-password",
                            ));
                        }
                        let e = SmbFs::new(c)
                            .expect("SmbFs::new")
                            .stat(&VfsPath::root())
                            .expect_err("logon must be refused");
                        assert!(
                            matches!(
                                e.kind(),
                                ErrorKind::AuthenticationFailed | ErrorKind::PermissionDenied
                            ),
                            "{e}"
                        );
                    }
                });
            }
        }
    });
}

#[test]
fn missing_share_is_not_found() {
    let fs = SmbFs::new(config("PA_SMB_SERVER", "no-such-share")).unwrap();
    let e = fs.stat(&VfsPath::root()).expect_err("missing share");
    assert_eq!(e.kind(), ErrorKind::NotFound, "{e}");
}

#[test]
fn root_folder_inside_share() {
    let fs = SmbFs::new(config("PA_SMB_SERVER", "media").with_root(BASE)).unwrap();
    let names: Vec<String> = fs
        .list(&VfsPath::root())
        .expect("list")
        .into_iter()
        .map(|e| e.name)
        .collect();
    assert!(names.iter().any(|n| n == "sample.bin"), "{names:?}");
}

/// Reads the whole stream file sequentially in 256 KiB reads, as a player
/// does, and checks its SHA-256. With `PA_SMB_NETEM_SERVER` (Samba behind
/// `tc netem delay 30ms loss 1%`) it also asserts the NET-003 target of
/// 80 Mbit/s.
fn stream(server_var: &str, min_mbit: Option<f64>) {
    use std::fmt::Write as _;
    let Ok(server) = std::env::var(server_var) else {
        eprintln!("{server_var} is not set: skipping");
        return;
    };
    let mut config = SmbConfig::new(server, "media")
        .with_credentials(creds())
        .with_timeout(Duration::from_secs(30));
    // Tuning experiments: PA_SMB_PREFETCH=<fixed parallel blocks>,
    // PA_SMB_CHUNK=<block bytes>; adaptive defaults otherwise.
    if let Some(n) = std::env::var("PA_SMB_PREFETCH")
        .ok()
        .and_then(|v| v.parse().ok())
    {
        config = config
            .with_prefetch_parallel(n)
            .with_max_prefetch_parallel(n)
            .with_max_connections(n + 2);
    }
    if let Some(n) = std::env::var("PA_SMB_CHUNK")
        .ok()
        .and_then(|v| v.parse().ok())
    {
        config = config.with_chunk_size(n);
    }
    let fs = SmbFs::new(config).unwrap();
    let src = fs
        .open(&VfsPath::parse("/stream/stream.bin").unwrap())
        .expect("open stream.bin");
    let mut hasher = Sha256::new();
    let mut buf = vec![0u8; 256 * 1024];
    let mut off = 0u64;
    let started = Instant::now();
    let (mut tick, mut tick_off) = (started, 0u64);
    while off < src.size() {
        let n = src.read_at(off, &mut buf).expect("read");
        assert!(n > 0, "short file at {off}");
        hasher.update(&buf[..n]);
        off += n as u64;
        if tick.elapsed() >= Duration::from_secs(1) {
            // Progress of the tuning (NET-021), shown with --nocapture.
            eprintln!(
                "{:5.1} s {:7.1} Mbit/s, {} parallel, window {} MiB",
                started.elapsed().as_secs_f64(),
                (off - tick_off) as f64 * 8.0 / tick.elapsed().as_secs_f64() / 1e6,
                fs.prefetch_parallel(),
                fs.read_ahead_window() >> 20
            );
            (tick, tick_off) = (Instant::now(), off);
        }
    }
    let secs = started.elapsed().as_secs_f64();
    let mbit = off as f64 * 8.0 / secs / 1e6;
    eprintln!("{server_var}: {off} bytes in {secs:.2} s = {mbit:.1} Mbit/s");
    eprintln!(
        "adaptive: {} parallel blocks, window {} MiB",
        fs.prefetch_parallel(),
        fs.read_ahead_window() >> 20
    );
    let mut hex = String::new();
    for b in hasher.finalize() {
        let _ = write!(hex, "{b:02x}");
    }
    assert_eq!(hex, var("PA_SMB_STREAM_SHA256"), "content mismatch");
    if let Some(min) = min_mbit {
        assert!(mbit >= min, "{mbit:.1} Mbit/s < {min} Mbit/s");
    }
}

use sha2::{Digest, Sha256};

#[test]
fn stream_lan() {
    stream("PA_SMB_SERVER", None);
}

/// NET-003/NET-021 target with the defaults: 80 Mbit/s at 30 ms and 1 %
/// loss. One TCP flow gets a few Mbit/s there; the tuning raises the
/// parallel blocks (connections) while the reader waits and the path does
/// not queue (ADR-0033: about 170 Mbit/s in release on the build server,
/// 23 before NET-021).
#[test]
fn stream_wifi_netem_80_mbit() {
    stream("PA_SMB_NETEM_SERVER", Some(80.0));
}

/// One network profile of `tests/servers/bench.sh` (NET-021): Samba in a
/// container whose egress the script shapes with netem. Asserts
/// `PA_SMB_BENCH_MIN_MBIT` when set.
#[test]
fn stream_bench() {
    let min = std::env::var("PA_SMB_BENCH_MIN_MBIT")
        .ok()
        .and_then(|v| v.parse().ok());
    stream("PA_SMB_BENCH_SERVER", min);
}

/// The NAS goes silent while a file is open (powered off, cable pulled):
/// closing the file and dropping the context give up within seconds. The
/// synchronous close waited forever: the app froze on quit.
mod server_goes_silent {
    use std::io::{Read, Write};
    use std::net::{Shutdown, TcpListener, TcpStream};
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::{Arc, Mutex};

    use pa_smb2::{Context, Smb2Lib};

    use super::*;

    /// A TCP relay to `upstream` that stops passing bytes (but keeps the
    /// connection open) once `silent` is set. Every accepted connection is
    /// also put in `clients`.
    pub(super) fn relay(
        upstream: String,
        silent: Arc<AtomicBool>,
        clients: Arc<Mutex<Vec<TcpStream>>>,
    ) -> String {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap().to_string();
        std::thread::spawn(move || {
            for client in listener.incoming().flatten() {
                clients.lock().unwrap().push(client.try_clone().unwrap());
                let server = TcpStream::connect(&upstream).unwrap();
                for (mut from, mut to) in [
                    (client.try_clone().unwrap(), server.try_clone().unwrap()),
                    (server.try_clone().unwrap(), client.try_clone().unwrap()),
                ] {
                    let silent = Arc::clone(&silent);
                    std::thread::spawn(move || {
                        let mut buf = [0u8; 64 * 1024];
                        while let Ok(n) = from.read(&mut buf) {
                            if n == 0 {
                                break;
                            }
                            if !silent.load(Ordering::SeqCst) && to.write_all(&buf[..n]).is_err() {
                                break;
                            }
                        }
                        let _ = to.shutdown(Shutdown::Write);
                    });
                }
            }
        });
        addr
    }

    fn opened(silent: &Arc<AtomicBool>) -> (Context, pa_smb2::FileId) {
        let lib = Smb2Lib::shared().expect("libsmb2");
        let server = relay(var("PA_SMB_SERVER"), Arc::clone(silent), Arc::default());
        let mut ctx = Context::new(lib).unwrap();
        ctx.set_timeout(20);
        ctx.set_credentials(&var("PA_SMB_USER"), &var("PA_SMB_PASS"), None)
            .unwrap();
        ctx.connect(&server, "media", None)
            .expect("connect through the relay");
        let file = ctx.open("media/other.txt").expect("open");
        let mut buf = [0u8; 4096];
        ctx.pread(file, 0, &mut buf)
            .expect("read before the server goes silent");
        silent.store(true, Ordering::SeqCst);
        (ctx, file)
    }

    #[test]
    fn dropping_a_context_with_an_open_file_does_not_hang() {
        let silent = Arc::new(AtomicBool::new(false));
        let (ctx, _file) = opened(&silent);
        let started = Instant::now();
        drop(ctx);
        assert!(
            started.elapsed() < Duration::from_secs(10),
            "drop took {:?}",
            started.elapsed()
        );
    }

    #[test]
    fn closing_a_file_gives_up() {
        let silent = Arc::new(AtomicBool::new(false));
        let (mut ctx, file) = opened(&silent);
        let started = Instant::now();
        assert!(ctx.close(file).is_err(), "no answer: an error");
        drop(ctx);
        assert!(
            started.elapsed() < Duration::from_secs(12),
            "close + drop took {:?}",
            started.elapsed()
        );
    }
}

/// BUG-266: after a sleep or a restart of the NAS every idle connection is
/// closed at once. The next request works, it does not try them in turn.
#[test]
fn a_server_that_dropped_every_connection_is_asked_again() {
    use std::net::{Shutdown, TcpStream};
    use std::sync::{Arc, Mutex};

    const CONNECTIONS: usize = 4;
    let clients: Arc<Mutex<Vec<TcpStream>>> = Arc::default();
    let server =
        server_goes_silent::relay(var("PA_SMB_SERVER"), Arc::default(), Arc::clone(&clients));
    let fs = SmbFs::new(
        SmbConfig::new(server, "media")
            .with_credentials(creds())
            .with_timeout(Duration::from_secs(20))
            .with_read_ahead(0)
            .with_max_connections(CONNECTIONS),
    )
    .unwrap();
    let sample = VfsPath::parse(&format!("{BASE}/sample.bin")).unwrap();
    // Requests at the same time, until the pool has all its connections.
    let fill_pool = || {
        for _ in 0..50 {
            std::thread::scope(|s| {
                for _ in 0..CONNECTIONS * 2 {
                    s.spawn(|| fs.stat(&sample).expect("stat"));
                }
            });
            if clients.lock().unwrap().len() >= CONNECTIONS {
                return;
            }
        }
        panic!("the pool stays below {CONNECTIONS} connections");
    };
    let cut = || {
        for c in clients.lock().unwrap().drain(..) {
            let _ = c.shutdown(Shutdown::Both);
        }
    };
    let file = fs.open(&sample).expect("open");
    let mut buf = [0u8; 4096];
    // More rounds than connections: a place lost in one of them would leave
    // the pool without any.
    for round in 0..=CONNECTIONS {
        fill_pool();
        cut();
        fs.stat(&sample)
            .unwrap_or_else(|e| panic!("stat, round {round}: {e}"));
        fill_pool();
        cut();
        let n = file
            .read_at(0, &mut buf)
            .unwrap_or_else(|e| panic!("read, round {round}: {e}"));
        assert!(n > 0, "empty read");
        cut();
        fs.list(&VfsPath::parse(BASE).unwrap())
            .unwrap_or_else(|e| panic!("list, round {round}: {e}"));
    }
}
