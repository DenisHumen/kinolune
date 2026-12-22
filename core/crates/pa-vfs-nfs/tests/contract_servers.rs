// SPDX-License-Identifier: MPL-2.0
//! The pa-vfs contract suite against real NFS servers in Docker (NET-005
//! "done when"): NFS-Ganesha and the Linux kernel server, NFSv3 and NFSv4.
//! Run with `tests/servers/run.sh`, which starts the servers, seeds the
//! exports and sets the variables read here.
#![cfg(feature = "server-tests")]

use pa_vfs::contract::{self, Harness};
use pa_vfs::{EntryKind, ErrorKind, Vfs, VfsPath};
use pa_vfs_nfs::{NfsConfig, NfsFs, Version};

const EXPORT: &str = "/srv/media";
const GANESHA: &str = "PA_NFS_GANESHA";
const KERNEL: &str = "PA_NFS_KERNEL_SERVER";

/// The ports of a server on this machine: `nfs:MOUNT` for Ganesha (its
/// container has no port mapper), `nfs:port mapper` for the kernel server.
fn config(var: &str, version: Version) -> NfsConfig {
    let ports =
        std::env::var(var).unwrap_or_else(|_| panic!("{var} is not set: use tests/servers/run.sh"));
    let (nfs, other) = ports.split_once(':').expect("two ports");
    let other = other.parse().expect("port");
    let c = NfsConfig::new("127.0.0.1")
        .with_port(nfs.parse().expect("port"))
        .with_version(version)
        .with_root(EXPORT);
    if var == GANESHA {
        c.with_mount_port(other)
    } else {
        c.with_portmap_port(other)
    }
}

fn fs(var: &str, version: Version) -> NfsFs {
    NfsFs::new(config(var, version)).expect("NfsFs::new")
}

fn path(p: &str) -> VfsPath {
    VfsPath::parse(p).expect("path")
}

fn server(var: &str, version: Version) -> Harness {
    Harness::new(fs(var, version), path("/контракт"))
}

mod ganesha_v3 {
    use super::*;
    pa_vfs::vfs_contract_tests!(|| server(GANESHA, Version::V3));
}

mod ganesha_v4 {
    use super::*;
    pa_vfs::vfs_contract_tests!(|| server(GANESHA, Version::V4));
}

mod kernel_v3 {
    use super::*;
    pa_vfs::vfs_contract_tests!(|| server(KERNEL, Version::V3));
}

mod kernel_v4 {
    use super::*;
    pa_vfs::vfs_contract_tests!(|| server(KERNEL, Version::V4));
}

fn links(var: &str) {
    for version in [Version::V3, Version::V4] {
        let fs = fs(var, version);
        let mut got: Vec<_> = fs
            .list(&path("/links"))
            .unwrap()
            .into_iter()
            .map(|e| (e.name, e.metadata.kind, e.metadata.size))
            .collect();
        got.sort();
        let nested = contract::NESTED_CONTENT.len() as u64;
        let sample = contract::SAMPLE_SIZE as u64;
        let want = [
            ("absolute", EntryKind::File, nested),
            ("dangling", EntryKind::Other, 0),
            ("to-dir", EntryKind::Dir, 0),
            ("to-file", EntryKind::File, sample),
        ]
        .map(|(n, k, s)| (n.to_owned(), k, s));
        assert_eq!(got, want, "{version:?}");
        let f = fs.open(&path("/links/to-dir/nested.txt")).unwrap();
        let mut buf = vec![0; f.size() as usize];
        f.read_exact_at(0, &mut buf).unwrap();
        assert_eq!(buf, contract::NESTED_CONTENT);
    }
}

/// Folders of other users: closed to nobody, open to their owner's number.
fn users(var: &str) {
    for version in [Version::V3, Version::V4] {
        let nobody = fs(var, version);
        for dir in ["/private", "/owned"] {
            let e = nobody.list(&path(dir)).unwrap_err();
            assert_eq!(
                e.kind(),
                ErrorKind::PermissionDenied,
                "{version:?} {dir}: {e}"
            );
        }
        let owner = NfsFs::new(config(var, version).with_user(1234, 1234)).unwrap();
        assert_eq!(owner.list(&path("/owned")).unwrap().len(), 1, "{version:?}");
    }
}

fn big_folder(var: &str) {
    for version in [Version::V3, Version::V4] {
        let mut names: Vec<_> = fs(var, version)
            .list(&path("/many"))
            .unwrap()
            .into_iter()
            .map(|e| e.name)
            .collect();
        names.sort();
        names.dedup();
        assert_eq!(names.len(), 3000, "{version:?}");
    }
}

/// The export itself, a folder in it, the server root and a wrong path.
fn roots(var: &str) {
    for version in [Version::Auto, Version::V3, Version::V4] {
        let at = |root: &str| NfsFs::new(config(var, version).with_root(root)).unwrap();
        let fs = at("/srv/media/контракт/dir");
        assert_eq!(fs.list(&VfsPath::root()).unwrap().len(), 2, "{version:?}");
        let e = at("/srv/media/no-such-dir")
            .stat(&VfsPath::root())
            .unwrap_err();
        assert_eq!(e.kind(), ErrorKind::NotFound, "{version:?}: {e}");
        let e = at("/volume1").stat(&VfsPath::root()).unwrap_err();
        assert!(
            matches!(e.kind(), ErrorKind::NotFound | ErrorKind::PermissionDenied),
            "{version:?}: {e}"
        );
        if version != Version::V4 {
            assert!(e.message().contains(EXPORT), "{version:?}: {e}");
        }
    }
    let top = NfsFs::new(config(var, Version::V4).with_root("")).unwrap();
    let names: Vec<_> = top.list(&VfsPath::root()).unwrap();
    assert_eq!(names[0].name, "srv");
    assert!(top.stat(&path("/srv/media/other.txt")).unwrap().is_file());
}

/// 1 MiB from the start, the middle and the end, with small and big reads.
fn reads(var: &str) {
    for version in [Version::V3, Version::V4] {
        let fs = fs(var, version);
        let f = fs.open(&path("/big.bin")).unwrap();
        let g = fs.open(&path("/big.bin")).unwrap();
        g.hint_random_access();
        let (mut a, mut b) = (vec![0; 1 << 20], vec![0; 1 << 20]);
        for offset in [0, f.size() / 2 + 12_345, f.size() - (1 << 20)] {
            for (i, part) in a.chunks_mut(48 * 1024).enumerate() {
                f.read_exact_at(offset + (i * 48 * 1024) as u64, part)
                    .unwrap();
            }
            g.read_exact_at(offset, &mut b).unwrap();
            assert!(a == b, "{version:?} at {offset}");
        }
    }
}

macro_rules! server_tests {
    ($($name:ident: $check:ident($var:ident);)*) => {
        $(#[test] fn $name() { $check($var); })*
    };
}

server_tests! {
    ganesha_links: links(GANESHA);
    ganesha_users: users(GANESHA);
    ganesha_big_folder: big_folder(GANESHA);
    ganesha_roots: roots(GANESHA);
    ganesha_reads: reads(GANESHA);
    kernel_links: links(KERNEL);
    kernel_users: users(KERNEL);
    kernel_big_folder: big_folder(KERNEL);
    kernel_roots: roots(KERNEL);
    kernel_reads: reads(KERNEL);
}

#[test]
fn ganesha_kerberos_export_is_refused_with_a_reason() {
    for version in [Version::V3, Version::V4] {
        let c = config(GANESHA, version).with_root("/srv/krb");
        let e = NfsFs::new(c).unwrap().stat(&VfsPath::root()).unwrap_err();
        assert_eq!(e.kind(), ErrorKind::PermissionDenied, "{version:?}: {e}");
    }
}

/// Reads 64 MiB in order and prints the speed; run by hand with
/// `run.sh -- --ignored --nocapture stream`.
#[test]
#[ignore = "a measurement, not a check"]
fn stream_speed() {
    for var in [GANESHA, KERNEL] {
        if std::env::var_os(var).is_none() {
            continue;
        }
        for version in [Version::V3, Version::V4] {
            let f = fs(var, version).open(&path("/big.bin")).unwrap();
            let start = std::time::Instant::now();
            let mut buf = vec![0; 64 * 1024];
            let mut at = 0;
            while let n @ 1.. = f.read_at(at, &mut buf).unwrap() {
                at += n as u64;
            }
            assert_eq!(at, f.size());
            let mbit = at as f64 * 8.0 / 1e6 / start.elapsed().as_secs_f64();
            println!("{var} {version:?}: {mbit:.0} Mbit/s");
        }
    }
}
