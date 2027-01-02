// SPDX-License-Identifier: MPL-2.0

//! Read-only btrfs snapshots of the @var subvolume, and putting /var back to
//! the one from before an update that did not hold (DIST-010, ADR-0164,
//! research 05 §4.2 p.6).
//!
//! bootc rolls back /usr and merges /etc, but /var (the database of the media
//! server, the state of apps) stays as the new version left it. So right
//! before the restart into an update the agent takes a snapshot of @var and
//! writes a marker (pending.json). Early in every boot, before var.mount,
//! `alpha-updated var-restore` looks at the marker:
//!
//! - the new deployment booted: remember that (to_booted);
//! - the old one booted after the new one ran (greenboot, or a rollback within
//!   the confirmation window): rename the current @var aside (kept as a
//!   read-only "replaced" snapshot, nothing is lost) and make @var a writable
//!   snapshot of the one from before the update;
//! - the old one booted and the new one never ran: drop the marker, the new
//!   version has not touched /var.
//!
//! The agent drops the marker once the new deployment is healthy
//! (boot-complete.target, reached after the required checks of greenboot), so
//! a later rollback by hand never throws away weeks of state: the old version
//! opens the database then thanks to expand→contract migrations (LIB-002).
//! The older snapshots go with the marker.
//!
//! On the root btrfs (top level, subvolid=5):
//!
//! ```text
//! @var                      mounted at /var (fstab: subvol=/@var)
//! @var-snapshots/           snapshots of @var and the markers
//!   20261126T030000Z        read-only, before an update
//!   20261126T030000Z.json   what it is
//!   pending.json            marker of the update being tried
//!   last-restore.json       what the last restore did
//! ```

use std::ffi::OsString;
use std::fs;
use std::io;
use std::os::unix::ffi::OsStringExt;
use std::path::{Path, PathBuf};

use async_trait::async_trait;
use jiff::{SignedDuration, Timestamp};
use serde::{Deserialize, Serialize, Serializer};
use tokio::sync::Mutex;
use tokio_util::sync::CancellationToken;

use crate::json;
use crate::log;
use crate::log::Log;
use crate::process;

#[derive(Debug, thiserror::Error)]
pub enum Error {
    /// A development disk without the layout of the installer: snapshots are
    /// skipped.
    #[error("/var is not a btrfs subvolume of the root filesystem{0}")]
    NoLayout(String),
    #[error("{0}")]
    Failed(String),
}

impl From<io::Error> for Error {
    fn from(e: io::Error) -> Self {
        Error::Failed(e.to_string())
    }
}

fn no_layout(why: impl std::fmt::Display) -> Error {
    Error::NoLayout(format!(": {why}"))
}

/// What the agent needs from the snapshots.
#[async_trait]
pub trait VarSnap: Send + Sync {
    /// Takes a snapshot of /var and marks `update` as being tried; returns the
    /// name of the snapshot.
    async fn prepare(&self, cancel: &CancellationToken, update: Update) -> Result<String, Error>;
    /// Drops the marker: the update is healthy, /var stays as it is. The older
    /// snapshots go: each holds the space of everything removed from /var
    /// since, images of programs too (BUG-870). Without a marker nothing
    /// changes.
    async fn confirm(&self, cancel: &CancellationToken) -> Result<(), Error>;
    async fn state(&self, cancel: &CancellationToken) -> Result<State, Error>;
}

/// The update a snapshot is taken for.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct Update {
    pub from_checksum: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub from_version: String,
    pub to_checksum: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub to_digest: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub to_version: String,
}

/// The marker of an update being tried (pending.json).
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct Pending {
    pub snapshot: String,
    pub created: Timestamp,
    #[serde(flatten)]
    pub update: Update,
    /// The new deployment has booted at least once since the snapshot.
    pub to_booted: bool,
}

impl std::ops::Deref for Pending {
    type Target = Update;
    fn deref(&self) -> &Update {
        &self.update
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum SnapshotKind {
    #[default]
    PreUpdate,
    /// @var as it was before a restore.
    Replaced,
}

/// One snapshot of @var.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct Snapshot {
    pub name: String,
    pub kind: SnapshotKind,
    pub created: Timestamp,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub from_version: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub to_version: String,
}

/// What the last restore did (last-restore.json).
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct Restore {
    pub at: Timestamp,
    pub snapshot: String,
    pub replaced: String,
    /// The version that did not hold.
    #[serde(skip_serializing_if = "String::is_empty")]
    pub version: String,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize)]
pub struct State {
    #[serde(serialize_with = "null_when_empty")]
    pub snapshots: Vec<Snapshot>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub pending: Option<Pending>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub last_restore: Option<Restore>,
}

/// The API has always said `null` for "no snapshots yet".
fn null_when_empty<S: Serializer>(list: &[Snapshot], s: S) -> Result<S::Ok, S::Error> {
    if list.is_empty() {
        s.serialize_none()
    } else {
        list.serialize(s)
    }
}

/// What `boot` did.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "kebab-case")]
pub enum BootAction {
    /// There is no marker.
    Nothing,
    /// The new deployment boots for the first time.
    ToBooted,
    /// The marker is dropped, /var is untouched.
    Dropped,
    /// /var is put back to the snapshot.
    Restored,
    /// The marker is kept as it is.
    Unchanged,
}

/// The work on the filesystem; tests use plain folders.
#[async_trait]
pub trait Btrfs: Send + Sync {
    /// Mounts the top level (subvolid=5) of the filesystem on `dev` at `dir`.
    async fn mount_top(
        &self,
        cancel: &CancellationToken,
        dev: &str,
        dir: &Path,
    ) -> Result<(), String>;
    /// Also when the agent is stopping: nothing may stay mounted.
    async fn unmount(&self, dir: &Path) -> Result<(), String>;
    async fn snapshot(
        &self,
        cancel: &CancellationToken,
        from: &Path,
        to: &Path,
        read_only: bool,
    ) -> Result<(), String>;
    async fn set_read_only(&self, cancel: &CancellationToken, path: &Path) -> Result<(), String>;
    async fn delete(&self, cancel: &CancellationToken, path: &Path) -> Result<(), String>;
}

/// The real tools.
pub struct Tools;

/// The paths are made here of ASCII names and the subvolume of fstab.
fn arg(path: &Path) -> Result<&str, String> {
    path.to_str()
        .ok_or_else(|| format!("{}: not UTF-8", path.display()))
}

#[async_trait]
impl Btrfs for Tools {
    async fn mount_top(
        &self,
        cancel: &CancellationToken,
        dev: &str,
        dir: &Path,
    ) -> Result<(), String> {
        process::run(
            "mount",
            &["-t", "btrfs", "-o", "subvolid=5,noatime", dev, arg(dir)?],
            cancel,
        )
        .await
    }

    async fn unmount(&self, dir: &Path) -> Result<(), String> {
        process::run("umount", &[arg(dir)?], &CancellationToken::new()).await
    }

    async fn snapshot(
        &self,
        cancel: &CancellationToken,
        from: &Path,
        to: &Path,
        read_only: bool,
    ) -> Result<(), String> {
        let mut args = vec!["subvolume", "snapshot"];
        if read_only {
            args.push("-r");
        }
        args.extend([arg(from)?, arg(to)?]);
        process::run("btrfs", &args, cancel).await
    }

    async fn set_read_only(&self, cancel: &CancellationToken, path: &Path) -> Result<(), String> {
        process::run(
            "btrfs",
            &["property", "set", "-ts", arg(path)?, "ro", "true"],
            cancel,
        )
        .await
    }

    async fn delete(&self, cancel: &CancellationToken, path: &Path) -> Result<(), String> {
        process::run("btrfs", &["subvolume", "delete", arg(path)?], cancel).await
    }
}

/// /var as a failed update left it is the only copy of what was written then; a
/// person has this long to take something out of it.
const REPLACED_STAYS: SignedDuration = SignedDuration::from_hours(30 * 24);

/// Works on the root btrfs; every call mounts the top level for its time.
pub struct Manager {
    /// Names the @var subvolume.
    pub fstab: PathBuf,
    /// Names the root device: the filesystem mounted at `sysroot`.
    pub mountinfo: PathBuf,
    pub sysroot: PathBuf,
    /// Where the top level is mounted.
    pub mount_dir: PathBuf,
    /// How many snapshots stay.
    pub keep: usize,
    pub tools: Box<dyn Btrfs>,
    pub now: fn() -> Timestamp,
    pub log: Log,
    /// One call at a time: there is one folder to mount at.
    pub busy: Mutex<()>,
}

/// The top level while it is mounted.
struct Top {
    var: PathBuf,
    snapshots: PathBuf,
}

impl Top {
    fn pending(&self) -> PathBuf {
        self.snapshots.join("pending.json")
    }

    fn last_restore(&self) -> PathBuf {
        self.snapshots.join("last-restore.json")
    }

    fn snapshot(&self, name: &str) -> PathBuf {
        self.snapshots.join(name)
    }

    fn about(&self, name: &str) -> PathBuf {
        self.snapshots.join(format!("{name}.json"))
    }

    /// `base`, or `base-2` and so on when there is one already.
    fn free_name(&self, base: String) -> String {
        let free = |name: &String| {
            self.snapshot(name)
                .symlink_metadata()
                .is_err_and(|e| e.kind() == io::ErrorKind::NotFound)
        };
        if free(&base) {
            return base;
        }
        (2..)
            .map(|n: u32| format!("{base}-{n}"))
            .find(free)
            .unwrap_or(base)
    }

    /// The snapshots, the oldest first: their names are their times.
    fn list(&self) -> io::Result<Vec<Snapshot>> {
        let entries = match fs::read_dir(&self.snapshots) {
            Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(Vec::new()),
            entries => entries?,
        };
        let mut list = Vec::new();
        for entry in entries {
            let entry = entry?;
            let Ok(name) = entry.file_name().into_string() else {
                continue;
            };
            if name.starts_with('.') || !entry.file_type()?.is_dir() {
                continue;
            }
            let about = json::read::<Snapshot>(&self.about(&name)).ok();
            list.push(match about {
                Some(about) => Snapshot { name, ..about },
                // It lost its description: listed all the same.
                None => Snapshot {
                    name,
                    kind: SnapshotKind::PreUpdate,
                    created: Timestamp::UNIX_EPOCH,
                    from_version: String::new(),
                    to_version: String::new(),
                },
            });
        }
        list.sort_by(|a, b| a.name.cmp(&b.name));
        Ok(list)
    }

    fn state(&self) -> io::Result<State> {
        Ok(State {
            snapshots: self.list()?,
            pending: exists(json::read(&self.pending()))?,
            last_restore: json::read(&self.last_restore()).ok(),
        })
    }
}

/// A missing file is `None`.
fn exists<T>(read: io::Result<T>) -> io::Result<Option<T>> {
    match read {
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(None),
        read => read.map(Some),
    }
}

fn stamp(t: Timestamp) -> String {
    t.strftime("%Y%m%dT%H%M%SZ").to_string()
}

impl Manager {
    pub fn new(keep: usize, log: Log) -> Manager {
        Manager {
            fstab: "/etc/fstab".into(),
            mountinfo: "/proc/self/mountinfo".into(),
            sysroot: "/sysroot".into(),
            mount_dir: "/run/alpha-varsnap".into(),
            keep,
            tools: Box::new(Tools),
            now: Timestamp::now,
            log,
            busy: Mutex::new(()),
        }
    }

    /// Mounts the top level, does `work` there and unmounts it.
    async fn with_top<T>(
        &self,
        cancel: &CancellationToken,
        work: impl AsyncFnOnce(&Top) -> Result<T, Error>,
    ) -> Result<T, Error> {
        let _alone = self.busy.lock().await;
        let subvol = var_subvol(&self.fstab)?;
        let dev = mount_source(&self.mountinfo, &self.sysroot, "btrfs")?;
        json::create_private_dir(&self.mount_dir)?;
        self.tools
            .mount_top(cancel, &dev, &self.mount_dir)
            .await
            .map_err(Error::Failed)?;
        let top = Top {
            var: self.mount_dir.join(&subvol),
            snapshots: self.mount_dir.join(format!("{subvol}-snapshots")),
        };
        let done = match fs::metadata(&top.var) {
            Ok(_) => work(&top).await,
            Err(e) => Err(no_layout(format_args!("{}: {e}", top.var.display()))),
        };
        let unmounted = self
            .tools
            .unmount(&self.mount_dir)
            .await
            .map_err(Error::Failed);
        let done = done?;
        unmounted?;
        Ok(done)
    }

    /// Runs early in boot, before /var is mounted, with the ostree checksum of
    /// the booted deployment ("" when it is not known).
    pub async fn boot(
        &self,
        cancel: &CancellationToken,
        booted: &str,
    ) -> Result<BootAction, Error> {
        self.with_top(cancel, async |top| {
            let Some(mut p) = exists(json::read::<Pending>(&top.pending()))? else {
                return Ok(BootAction::Nothing);
            };
            if booted.is_empty() {
                return Ok(BootAction::Unchanged);
            }
            if booted == p.to_checksum {
                if p.to_booted {
                    return Ok(BootAction::Unchanged);
                }
                p.to_booted = true;
                json::write_atomic(&top.pending(), &p)?;
                return Ok(BootAction::ToBooted);
            }
            if booted == p.from_checksum && p.to_booted {
                self.restore(cancel, top, &p).await?;
                return Ok(BootAction::Restored);
            }
            // The update never ran (or another deployment booted): /var is as
            // the running version knows it.
            log!(
                self.log,
                Info,
                "update did not boot, /var snapshot marker dropped",
                "snapshot" = p.snapshot
            );
            fs::remove_file(top.pending())?;
            Ok(BootAction::Dropped)
        })
        .await
    }

    async fn restore(
        &self,
        cancel: &CancellationToken,
        top: &Top,
        p: &Pending,
    ) -> Result<(), Error> {
        let from = top.snapshot(&p.snapshot);
        fs::metadata(&from).map_err(|e| Error::Failed(format!("snapshot {}: {e}", p.snapshot)))?;
        let now = (self.now)();
        let replaced = top.free_name(format!("{}-replaced", stamp(now)));
        let aside = top.snapshot(&replaced);
        // The current @var moves aside (a rename keeps it intact), then a
        // writable @var is made from the snapshot. If that fails, it goes back.
        fs::rename(&top.var, &aside)?;
        if let Err(e) = self.tools.snapshot(cancel, &from, &top.var, false).await {
            return Err(Error::Failed(match fs::rename(&aside, &top.var) {
                Ok(()) => e,
                Err(back) => format!("{e}; and could not put @var back: {back}"),
            }));
        }
        if let Err(e) = self.tools.set_read_only(cancel, &aside).await {
            log!(
                self.log,
                Warn,
                "cannot make the replaced /var read-only",
                "path" = replaced,
                "err" = e
            );
        }
        let about = Snapshot {
            name: replaced.clone(),
            kind: SnapshotKind::Replaced,
            created: now,
            from_version: p.to_version.clone(),
            to_version: p.from_version.clone(),
        };
        if let Err(e) = json::write_atomic(&top.about(&replaced), &about) {
            log!(
                self.log,
                Warn,
                "cannot write snapshot metadata",
                "err" = e.to_string()
            );
        }
        let record = Restore {
            at: now,
            snapshot: p.snapshot.clone(),
            replaced: replaced.clone(),
            version: p.to_version.clone(),
        };
        if let Err(e) = json::write_atomic(&top.last_restore(), &record) {
            log!(
                self.log,
                Warn,
                "cannot write restore record",
                "err" = e.to_string()
            );
        }
        fs::remove_file(top.pending())?;
        log!(
            self.log,
            Warn,
            "/var restored to the pre-update snapshot",
            "snapshot" = p.snapshot,
            "replaced" = replaced,
            "version" = p.to_version
        );
        self.prune(cancel, top, &p.snapshot).await;
        Ok(())
    }

    /// The snapshots, the oldest first; none when they cannot be listed.
    fn listed(&self, top: &Top) -> Vec<Snapshot> {
        top.list().unwrap_or_else(|e| {
            log!(
                self.log,
                Warn,
                "cannot list /var snapshots",
                "err" = e.to_string()
            );
            Vec::new()
        })
    }

    /// Deletes the oldest snapshots beyond `keep`, never `needed`.
    async fn prune(&self, cancel: &CancellationToken, top: &Top, needed: &str) {
        let list = self.listed(top);
        let mut extra = list.len().saturating_sub(self.keep);
        for s in list.iter().filter(|s| s.name != needed) {
            if extra == 0 {
                break;
            }
            if self.delete(cancel, top, &s.name).await {
                extra -= 1;
            }
        }
    }

    /// Deletes every snapshot but `needed` and the recent replaced ones.
    async fn drop_old(&self, cancel: &CancellationToken, top: &Top, needed: &str) {
        let now = (self.now)();
        for s in self.listed(top) {
            // By its name as well: the description may not have been written.
            let replaced = s.kind == SnapshotKind::Replaced || s.name.contains("-replaced");
            // Without a date its age is not known: `prune` counts it.
            let recent = s.created <= Timestamp::UNIX_EPOCH
                || now.duration_since(s.created) < REPLACED_STAYS;
            if s.name != needed && !(replaced && recent) {
                self.delete(cancel, top, &s.name).await;
            }
        }
    }

    /// Deletes one snapshot with its description; whether it is gone.
    async fn delete(&self, cancel: &CancellationToken, top: &Top, name: &str) -> bool {
        if let Err(e) = self.tools.delete(cancel, &top.snapshot(name)).await {
            log!(
                self.log,
                Warn,
                "cannot delete old /var snapshot",
                "snapshot" = name,
                "err" = e
            );
            return false;
        }
        let _ = fs::remove_file(top.about(name));
        log!(
            self.log,
            Info,
            "old /var snapshot deleted",
            "snapshot" = name
        );
        true
    }
}

#[async_trait]
impl VarSnap for Manager {
    async fn prepare(&self, cancel: &CancellationToken, update: Update) -> Result<String, Error> {
        self.with_top(cancel, async |top| {
            json::create_private_dir(&top.snapshots)?;
            let now = (self.now)();
            let name = top.free_name(stamp(now));
            self.tools
                .snapshot(cancel, &top.var, &top.snapshot(&name), true)
                .await
                .map_err(Error::Failed)?;
            let about = Snapshot {
                name: name.clone(),
                kind: SnapshotKind::PreUpdate,
                created: now,
                from_version: update.from_version.clone(),
                to_version: update.to_version.clone(),
            };
            json::write_atomic(&top.about(&name), &about)?;
            let pending = Pending {
                snapshot: name.clone(),
                created: now,
                update,
                to_booted: false,
            };
            json::write_atomic(&top.pending(), &pending)?;
            log!(
                self.log,
                Info,
                "/var snapshot taken",
                "snapshot" = name,
                "from" = about.from_version,
                "to" = about.to_version
            );
            self.prune(cancel, top, &name).await;
            Ok(name)
        })
        .await
    }

    async fn confirm(&self, cancel: &CancellationToken) -> Result<(), Error> {
        self.with_top(cancel, async |top| {
            let marker = exists(json::read::<Pending>(&top.pending()));
            if matches!(marker, Ok(None)) {
                return Ok(());
            }
            fs::remove_file(top.pending())?;
            if let Ok(Some(p)) = marker
                && !p.snapshot.is_empty()
            {
                self.drop_old(cancel, top, &p.snapshot).await;
            }
            Ok(())
        })
        .await
    }

    async fn state(&self, cancel: &CancellationToken) -> Result<State, Error> {
        self.with_top(cancel, async |top| Ok(top.state()?)).await
    }
}

/// The subvolume of the btrfs line for /var in fstab ("@var").
fn var_subvol(fstab: &Path) -> Result<String, Error> {
    let text = fs::read(fstab).map_err(|e| no_layout(format_args!("{}: {e}", fstab.display())))?;
    for line in String::from_utf8_lossy(&text).lines() {
        let fields: Vec<&str> = line.split_whitespace().collect();
        let [dev, "/var", kind, options, ..] = fields[..] else {
            continue;
        };
        if dev.starts_with('#') {
            continue;
        }
        if kind != "btrfs" {
            break;
        }
        let name = options
            .split(',')
            .find_map(|o| o.strip_prefix("subvol="))
            .ok_or_else(|| no_layout("no subvol= for /var"))?
            .trim_matches('/');
        if name.is_empty() || name.contains('/') || name.starts_with('.') {
            return Err(no_layout(format_args!("unsupported subvol={name}")));
        }
        return Ok(name.to_owned());
    }
    Err(Error::NoLayout(String::new()))
}

/// The device of the filesystem of type `kind` mounted at `target`, from a
/// mountinfo file.
fn mount_source(mountinfo: &Path, target: &Path, kind: &str) -> Result<String, Error> {
    let text = fs::read(mountinfo)?;
    for (mount, filesystem) in String::from_utf8_lossy(&text)
        .lines()
        .filter_map(|l| l.split_once(" - "))
    {
        let (Some(at), mut fields) = (
            mount.split_whitespace().nth(4),
            filesystem.split_whitespace(),
        ) else {
            continue;
        };
        let (Some(found), Some(source)) = (fields.next(), fields.next()) else {
            continue;
        };
        if Path::new(&unescape(at)) != target {
            continue;
        }
        if found != kind {
            return Err(no_layout(format_args!("{} is {found}", target.display())));
        }
        return unescape(source)
            .into_string()
            .map_err(|s| Error::Failed(format!("{}: not UTF-8", s.display())));
    }
    Err(no_layout(format_args!(
        "{} is not mounted",
        target.display()
    )))
}

/// `\040` is a space in mountinfo.
fn unescape(s: &str) -> OsString {
    let (mut rest, mut out) = (s.as_bytes(), Vec::with_capacity(s.len()));
    while let [first, tail @ ..] = rest {
        if let [
            b'\\',
            a @ b'0'..=b'3',
            b @ b'0'..=b'7',
            c @ b'0'..=b'7',
            tail @ ..,
        ] = rest
        {
            out.push((a - b'0') << 6 | (b - b'0') << 3 | (c - b'0'));
            rest = tail;
        } else {
            out.push(*first);
            rest = tail;
        }
    }
    OsString::from_vec(out)
}

/// The ostree checksum of the booted deployment from the kernel command line:
/// `ostree=/ostree/boot.N/<stateroot>/<bootcsum>/<i>` is a chain of links into
/// `<sysroot>/ostree/deploy/<stateroot>/deploy/<checksum>.<serial>`.
pub fn booted_checksum(cmdline: &Path, sysroot: &Path) -> io::Result<String> {
    let about =
        |path: &Path, e: io::Error| io::Error::new(e.kind(), format!("{}: {e}", path.display()));
    let text = fs::read(cmdline).map_err(|e| about(cmdline, e))?;
    let text = String::from_utf8_lossy(&text);
    let link = text
        .split_whitespace()
        .find_map(|f| f.strip_prefix("ostree="))
        .ok_or_else(|| io::Error::other("no ostree= on the kernel command line"))?;
    let link = sysroot.join(link.trim_start_matches('/'));
    let path = fs::canonicalize(&link).map_err(|e| about(&link, e))?;
    match path
        .file_name()
        .and_then(|n| n.to_str())
        .and_then(|n| n.rsplit_once('.'))
    {
        Some((checksum, _)) if !checksum.is_empty() => Ok(checksum.to_owned()),
        _ => Err(io::Error::other(format!(
            "unexpected deployment path {}",
            path.display()
        ))),
    }
}

#[cfg(test)]
mod tests;
