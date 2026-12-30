// SPDX-License-Identifier: MPL-2.0
//! The computer under the server, for its owner (UI-086): the system, the
//! memory and the disks the libraries are on. The app shows it on the card
//! of the server. What the server does not know is left out; nothing of it
//! is a secret, yet it says much about a home, so only an administrator
//! gets it.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::time::Duration;

use axum::Extension;
use axum::extract::{ConnectInfo, State};
use axum::response::Json;
use pa_storage::{FsStats, Space, SystemFs};
use serde::Serialize;
use utoipa::ToSchema;

use crate::api::ApiError;
use crate::auth::{Auth, AuthError, Principal};
use crate::http::PeerAddr;
use crate::libraries::Libraries;

/// How the server was installed.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, ToSchema)]
#[serde(rename_all = "snake_case")]
pub enum MachineKind {
    /// Kinolune OS.
    KinoluneOs,
    /// A container.
    Container,
    /// A program of the system.
    Service,
}

/// Memory of the computer.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, ToSchema)]
pub struct MachineMemory {
    /// Bytes.
    pub total: u64,
    /// Bytes programs can still get.
    pub available: u64,
}

/// A disk with libraries on it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, ToSchema)]
pub struct MachineDisk {
    /// Where it is mounted.
    pub path: String,
    /// Bytes.
    pub total: u64,
    /// Free bytes.
    pub available: u64,
    /// Libraries on it, by id.
    pub libraries: Vec<i64>,
}

/// The computer under the server.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, ToSchema)]
pub struct Machine {
    /// Name of the server.
    pub name: String,
    /// Version of the server.
    pub version: String,
    /// How it was installed.
    pub kind: MachineKind,
    /// Name of the system (`Fedora Linux 43`); absent in a container, which
    /// does not see it.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub system: Option<String>,
    /// Absent when unknown.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub memory: Option<MachineMemory>,
    /// Processors the server may use.
    pub processors: u32,
    /// Seconds since the computer started; absent when unknown.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub uptime_secs: Option<u64>,
    /// How many devices are watching or listening right now: not who and not
    /// what, that is their own business.
    pub watching: u32,
    /// Disks with libraries, the fullest first. One that does not answer
    /// (a network folder that is off) is left out.
    pub disks: Vec<MachineDisk>,
}

/// A disk that does not answer by then is left out.
const DISK_WAIT: Duration = Duration::from_secs(2);

/// The value of `key` in the format of `/etc/os-release`.
fn os_release(text: &str, key: &str) -> Option<String> {
    let line = text
        .lines()
        .find_map(|l| l.strip_prefix(key)?.strip_prefix('='))?;
    let value = line.trim().trim_matches(['"', '\'']);
    (!value.is_empty()).then(|| value.to_owned())
}

/// Bytes of `key` in `/proc/meminfo`.
fn meminfo(text: &str, key: &str) -> Option<u64> {
    let line = text
        .lines()
        .find_map(|l| l.strip_prefix(key)?.strip_prefix(':'))?;
    let kib: u64 = line.trim().strip_suffix("kB")?.trim().parse().ok()?;
    kib.checked_mul(1024)
}

fn memory(text: &str) -> Option<MachineMemory> {
    Some(MachineMemory {
        total: meminfo(text, "MemTotal")?,
        available: meminfo(text, "MemAvailable")?,
    })
}

/// The mount point of each line of `/proc/self/mountinfo`.
fn mount_points(text: &str) -> Vec<PathBuf> {
    let plain = |s: &str| {
        s.replace("\\040", " ")
            .replace("\\011", "\t")
            .replace("\\134", "\\")
    };
    text.lines()
        .filter_map(|l| l.split(' ').nth(4))
        .map(|p| PathBuf::from(plain(p)))
        .collect()
}

/// The mount point `path` is below.
fn mount_of(points: &[PathBuf], path: &Path) -> PathBuf {
    points
        .iter()
        .filter(|p| path.starts_with(p))
        .max_by_key(|p| p.components().count())
        .cloned()
        .unwrap_or_else(|| PathBuf::from("/"))
}

/// The space of `path`, unless it takes too long: a dead network folder
/// never answers.
fn space(path: &Path) -> Option<Space> {
    let (tx, rx) = std::sync::mpsc::channel();
    let path = path.to_owned();
    std::thread::Builder::new()
        .name("disk-space".into())
        .spawn(move || tx.send(SystemFs.space(&path).ok()))
        .ok()?;
    rx.recv_timeout(DISK_WAIT).ok().flatten()
}

fn disks(folders: &[(i64, PathBuf)], points: &[PathBuf]) -> Vec<MachineDisk> {
    let mut by_mount: BTreeMap<PathBuf, Vec<i64>> = BTreeMap::new();
    for (id, folder) in folders {
        let mount = mount_of(points, folder);
        by_mount.entry(mount).or_default().push(*id);
    }
    let mut out: Vec<MachineDisk> = std::thread::scope(|s| {
        let asked: Vec<_> = by_mount
            .into_iter()
            .map(|(mount, libraries)| {
                (
                    s.spawn({
                        let m = mount.clone();
                        move || space(&m)
                    }),
                    mount,
                    libraries,
                )
            })
            .collect();
        asked
            .into_iter()
            .filter_map(|(space, mount, libraries)| {
                let space = space.join().ok().flatten().filter(|s| s.total > 0)?;
                Some(MachineDisk {
                    path: mount.to_string_lossy().into_owned(),
                    total: space.total,
                    available: space.available,
                    libraries,
                })
            })
            .collect()
    });
    // Folders of one disk mounted one by one into a container.
    out.sort_by(|a, b| (a.total, a.available, &a.path).cmp(&(b.total, b.available, &b.path)));
    out.dedup_by(|b, a| {
        let same = a.total == b.total && a.available == b.available;
        if same {
            a.libraries.append(&mut b.libraries);
        }
        same
    });
    let used = |d: &MachineDisk| {
        u128::from(d.total - d.available.min(d.total)) * 1000 / u128::from(d.total)
    };
    out.sort_by_key(|d| std::cmp::Reverse(used(d)));
    out
}

fn look(
    name: String,
    folders: &[(i64, PathBuf)],
    container: bool,
    kinolune_os: bool,
    watching: u32,
) -> Machine {
    let read = |p: &str| std::fs::read_to_string(p).unwrap_or_default();
    let kind = if kinolune_os {
        MachineKind::KinoluneOs
    } else if container {
        MachineKind::Container
    } else {
        MachineKind::Service
    };
    Machine {
        name,
        version: crate::VERSION.to_owned(),
        kind,
        system: (!container)
            .then(|| os_release(&read("/etc/os-release"), "PRETTY_NAME"))
            .flatten()
            .map(without_build),
        memory: memory(&read("/proc/meminfo")),
        processors: std::thread::available_parallelism()
            .map_or(1, |n| u32::try_from(n.get()).unwrap_or(u32::MAX)),
        uptime_secs: read("/proc/uptime")
            .split(['.', ' '])
            .next()
            .and_then(|s| s.parse().ok()),
        watching,
        disks: disks(folders, &mount_points(&read("/proc/self/mountinfo"))),
    }
}

/// Kinolune OS puts the build into its long name for the boot menu
/// (`Kinolune OS 0.1.0+45.20261230.1700`); here the version is enough.
fn without_build(name: String) -> String {
    match name.split_once('+') {
        Some((version, _)) if name.starts_with("Kinolune OS ") => version.to_owned(),
        _ => name,
    }
}

/// The computer under the server: system, memory, disks of the libraries.
///
/// For administrators.
#[utoipa::path(
    get,
    path = "/api/v1/system/machine",
    tag = "system",
    operation_id = "machine",
    security((), ("bearer" = [])),
    responses(
        (status = 200, description = "What is known", body = Machine),
        (status = 401, description = "Sign-in required", body = ApiError),
        (status = 403, description = "Not an administrator", body = ApiError),
    )
)]
#[allow(clippy::too_many_arguments)] // Each is a part of the state.
pub(crate) async fn machine(
    ConnectInfo(PeerAddr(peer)): ConnectInfo<PeerAddr>,
    State(auth): State<Auth>,
    State(libraries): State<Libraries>,
    State(os): State<crate::os_update::OsUpdater>,
    State(name): State<crate::name::ServerName>,
    State(activity): State<crate::activity::Activity>,
    State(hub): State<crate::sync::Hub>,
    who: Option<Extension<Principal>>,
) -> Result<Json<Machine>, AuthError> {
    auth.require_admin(who.map(|Extension(p)| p).as_ref(), peer.ip())?;
    let watching = crate::activity::Snapshot::new(&activity, hub.watching_now()).sessions;
    let machine = tokio::task::spawn_blocking(move || {
        look(
            name.get(),
            &libraries.folders(),
            libraries.in_container(),
            os.is_there(),
            watching,
        )
    })
    .await
    .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()));
    Ok(Json(machine))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_what_the_system_says() {
        let os = "NAME=\"Fedora Linux\"\nPRETTY_NAME=\"Fedora Linux 43 (Server)\"\nID=fedora\n";
        assert_eq!(
            os_release(os, "PRETTY_NAME").as_deref(),
            Some("Fedora Linux 43 (Server)")
        );
        assert_eq!(os_release(os, "ID").as_deref(), Some("fedora"));
        assert_eq!(os_release(os, "NOTHING"), None);
        for (name, shown) in [
            (
                "Kinolune OS 0.1.0-alpha.1+45.20261230.1700",
                "Kinolune OS 0.1.0-alpha.1",
            ),
            (
                "Kinolune OS 45.20261225.1644",
                "Kinolune OS 45.20261225.1644",
            ),
            ("Some Linux 1+2", "Some Linux 1+2"),
        ] {
            assert_eq!(without_build(name.to_owned()), shown);
        }
        let mem = "MemTotal:       16384000 kB\nMemFree: 1 kB\nMemAvailable:    8192000 kB\n";
        assert_eq!(
            memory(mem),
            Some(MachineMemory {
                total: 16_384_000 * 1024,
                available: 8_192_000 * 1024
            })
        );
        assert_eq!(memory("nothing here"), None);
    }

    #[test]
    fn a_folder_belongs_to_the_closest_disk() {
        let points = mount_points(
            "21 1 8:1 / / rw - ext4 /dev/sda1 rw\n\
             22 21 8:2 / /mnt/My\\040Films rw - ext4 /dev/sdb1 rw\n\
             23 21 8:3 / /mnt rw - ext4 /dev/sdc1 rw\n",
        );
        let of = |p: &str| mount_of(&points, Path::new(p));
        assert_eq!(of("/mnt/My Films/Dune"), Path::new("/mnt/My Films"));
        assert_eq!(of("/mnt/My Filmsx"), Path::new("/mnt"));
        assert_eq!(of("/home/anna"), Path::new("/"));
        assert_eq!(mount_of(&[], Path::new("/a")), Path::new("/"));
    }

    #[test]
    fn two_libraries_of_one_disk_are_one_disk() {
        let tmp = tempfile::tempdir().unwrap();
        let folders = [(1, tmp.path().join("a")), (2, tmp.path().join("b"))];
        let found = disks(&folders, &[PathBuf::from("/")]);
        assert_eq!(found.len(), 1, "{found:?}");
        assert_eq!(found[0].libraries, [1, 2]);
        assert!(found[0].total >= found[0].available);
        // Not there: left out, not an error.
        assert!(disks(&[(1, "/nowhere/x".into())], &["/nowhere".into()]).is_empty());
    }
}
