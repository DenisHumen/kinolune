// SPDX-License-Identifier: MPL-2.0

use std::cell::Cell;
use std::collections::BTreeSet;
use std::os::unix::fs::symlink;
use std::sync::{Arc, Mutex as StdMutex};

use jiff::SignedDuration;
use tempfile::TempDir;

use super::*;
use crate::log::Format;
use crate::log::tests::Buffer;

/// btrfs made of plain folders: the "top level" is already there at the mount
/// point, a snapshot is a copy.
#[derive(Clone, Default)]
struct Folders(Arc<StdMutex<Fs>>);

#[derive(Default)]
struct Fs {
    read_only: BTreeSet<PathBuf>,
    mounted: i32,
    full: bool,
    /// btrfs refuses to delete it.
    stuck: Option<PathBuf>,
}

fn copy(from: &Path, to: &Path) {
    fs::create_dir(to).unwrap();
    for entry in fs::read_dir(from).unwrap() {
        let entry = entry.unwrap();
        let to = to.join(entry.file_name());
        if entry.file_type().unwrap().is_dir() {
            copy(&entry.path(), &to);
        } else {
            fs::copy(entry.path(), to).unwrap();
        }
    }
}

#[async_trait]
impl Btrfs for Folders {
    async fn mount_top(&self, _: &CancellationToken, dev: &str, _: &Path) -> Result<(), String> {
        assert_eq!(dev, "/dev/vda3");
        self.0.lock().unwrap().mounted += 1;
        Ok(())
    }
    async fn unmount(&self, _: &Path) -> Result<(), String> {
        self.0.lock().unwrap().mounted -= 1;
        Ok(())
    }
    async fn snapshot(
        &self,
        _: &CancellationToken,
        from: &Path,
        to: &Path,
        ro: bool,
    ) -> Result<(), String> {
        let mut f = self.0.lock().unwrap();
        if f.full {
            return Err("no space left on device".into());
        }
        copy(from, to);
        if ro {
            f.read_only.insert(to.into());
        }
        Ok(())
    }
    async fn set_read_only(&self, _: &CancellationToken, path: &Path) -> Result<(), String> {
        self.0.lock().unwrap().read_only.insert(path.into());
        Ok(())
    }
    async fn delete(&self, _: &CancellationToken, path: &Path) -> Result<(), String> {
        let mut f = self.0.lock().unwrap();
        if f.stuck.as_deref() == Some(path) {
            return Err("in use".into());
        }
        f.read_only.remove(path);
        fs::remove_dir_all(path).map_err(|e| e.to_string())
    }
}

thread_local!(static HOUR: Cell<i64> = const { Cell::new(0) });

struct Env {
    dir: TempDir,
    fs: Folders,
    m: Manager,
    never: CancellationToken,
}

impl Env {
    fn new() -> Env {
        let dir = tempfile::tempdir().unwrap();
        let at = |name: &str| dir.path().join(name);
        fs::create_dir_all(at("top/@var/lib/alpha-media")).unwrap();
        fs::write(
            at("fstab"),
            "# test\nUUID=abc / btrfs defaults 0 0\nUUID=abc /var btrfs subvol=/@var,compress=zstd:1 0 0\n",
        )
        .unwrap();
        fs::write(
            at("mountinfo"),
            "22 1 0:20 / / rw - overlay overlay rw\n\
             30 22 0:31 / /sysroot ro,relatime shared:4 - btrfs /dev/vda3 ro,compress=zstd:1\n",
        )
        .unwrap();
        HOUR.set(0);
        let fs = Folders::default();
        let m = Manager {
            fstab: at("fstab"),
            mountinfo: at("mountinfo"),
            mount_dir: at("top"),
            tools: Box::new(fs.clone()),
            now: || {
                "2026-11-26T03:00:00Z".parse::<Timestamp>().unwrap()
                    + SignedDuration::from_hours(HOUR.get())
            },
            ..Manager::new(3, Buffer::default().log(Format::Text))
        };
        let env = Env {
            dir,
            fs,
            m,
            never: CancellationToken::new(),
        };
        env.write_db("schema=1");
        env
    }

    fn top(&self, name: &str) -> PathBuf {
        self.dir.path().join("top").join(name)
    }
    fn write_db(&self, text: &str) {
        fs::write(self.top("@var/lib/alpha-media/library.db"), text).unwrap();
    }
    fn read_db(&self, var: &str) -> String {
        fs::read_to_string(self.top(var).join("lib/alpha-media/library.db")).unwrap()
    }
    fn read_only(&self, name: &str) -> bool {
        self.fs
            .0
            .lock()
            .unwrap()
            .read_only
            .contains(&self.top(name))
    }
    fn mounted(&self) -> i32 {
        self.fs.0.lock().unwrap().mounted
    }
    fn full(&self, full: bool) {
        self.fs.0.lock().unwrap().full = full;
    }

    async fn prepare(&self) -> Result<String, Error> {
        let update = Update {
            from_checksum: "old".into(),
            from_version: "1".into(),
            to_checksum: "new".into(),
            to_digest: "sha256:2".into(),
            to_version: "2".into(),
        };
        let name = self.m.prepare(&self.never, update).await?;
        HOUR.set(HOUR.get() + 1);
        Ok(name)
    }
    async fn boot(&self, booted: &str) -> BootAction {
        self.m.boot(&self.never, booted).await.unwrap()
    }
    async fn state(&self) -> State {
        self.m.state(&self.never).await.unwrap()
    }
    async fn names(&self) -> Vec<String> {
        let list = self.state().await.snapshots.into_iter();
        list.map(|s| s.name).collect()
    }
    /// An update that is healthy; returns its snapshot.
    async fn update(&self) -> String {
        let name = self.prepare().await.unwrap();
        self.m.confirm(&self.never).await.unwrap();
        name
    }
    /// An update that did not hold; returns the /var it left.
    async fn failed_update(&self) -> String {
        self.prepare().await.unwrap();
        self.boot("new").await;
        self.boot("old").await;
        HOUR.set(HOUR.get() + 1);
        self.state().await.last_restore.unwrap().replaced
    }
}

#[tokio::test]
async fn a_failed_update_restores_var() {
    let e = Env::new();
    let name = e.prepare().await.unwrap();
    assert_eq!(name, "20261126T030000Z");
    assert!(e.read_only("@var-snapshots/20261126T030000Z"));
    // The restart into the update; its media server migrates the database.
    assert_eq!(e.boot("new").await, BootAction::ToBooted);
    e.write_db("schema=2");
    assert_eq!(e.boot("new").await, BootAction::Unchanged);
    // greenboot rolls the OS back: /var comes back before it is mounted.
    assert_eq!(e.boot("old").await, BootAction::Restored);
    assert_eq!(e.read_db("@var"), "schema=1");
    let st = e.state().await;
    assert_eq!(st.pending, None);
    let last = st.last_restore.unwrap();
    assert_eq!((last.snapshot, last.version.as_str()), (name, "2"));
    // The replaced /var is kept read-only: nothing is lost.
    let replaced = format!("@var-snapshots/{}", last.replaced);
    assert_eq!(e.read_db(&replaced), "schema=2");
    assert!(e.read_only(&replaced));
    assert_eq!(st.snapshots.len(), 2);
    assert_eq!(st.snapshots[1].kind, SnapshotKind::Replaced);
    // The restored @var can be written; the next boot does nothing.
    assert!(!e.read_only("@var"));
    assert_eq!(e.boot("old").await, BootAction::Nothing);
    assert_eq!(e.mounted(), 0);
}

#[tokio::test]
async fn a_confirmed_update_keeps_var() {
    let e = Env::new();
    e.prepare().await.unwrap();
    e.boot("new").await;
    e.write_db("schema=2");
    e.m.confirm(&e.never).await.unwrap();
    e.m.confirm(&e.never).await.unwrap(); // no marker is no error
    // A rollback by hand later keeps the state (expand→contract, LIB-002).
    assert_eq!(e.boot("old").await, BootAction::Nothing);
    assert_eq!(e.read_db("@var"), "schema=2");
}

#[tokio::test]
async fn an_update_that_never_booted_drops_the_marker() {
    let e = Env::new();
    e.prepare().await.unwrap();
    e.write_db("schema=1, new rows"); // the old version kept working
    assert_eq!(e.boot("old").await, BootAction::Dropped);
    assert_eq!(e.read_db("@var"), "schema=1, new rows");
    let st = e.state().await;
    assert!(st.pending.is_none() && st.last_restore.is_none());
}

#[tokio::test]
async fn an_unknown_deployment_keeps_the_marker() {
    let e = Env::new();
    e.prepare().await.unwrap();
    assert_eq!(e.boot("").await, BootAction::Unchanged);
    assert!(e.state().await.pending.is_some());
}

#[tokio::test]
async fn three_snapshots_stay() {
    let e = Env::new();
    for _ in 0..5 {
        e.prepare().await.unwrap();
    }
    assert_eq!(
        e.names().await,
        ["20261126T050000Z", "20261126T060000Z", "20261126T070000Z"]
    );
    assert!(
        !e.top("@var-snapshots/20261126T030000Z.json").exists(),
        "its description stays"
    );
}

/// BUG-870: a snapshot holds the images of programs that were removed since, so
/// a healthy update leaves only its own one.
#[tokio::test]
async fn a_healthy_update_leaves_one_snapshot() {
    let e = Env::new();
    let first = e.prepare().await.unwrap();
    let own = e.update().await;
    assert_eq!(e.names().await, [own.as_str()]);
    let about = format!("@var-snapshots/{first}.json");
    assert!(!e.top(&about).exists(), "its description stays");
    // Without an update being tried nothing is deleted.
    e.m.confirm(&e.never).await.unwrap();
    assert_eq!(e.names().await, [own]);

    // An update that did not hold: what was in /var then stays for a month.
    let replaced = e.failed_update().await;
    let own = e.update().await;
    assert_eq!(e.names().await, [replaced, own]);
    HOUR.set(HOUR.get() + 31 * 24);
    let own = e.update().await;
    assert_eq!(e.names().await, [own]);
}

/// To the hour: what a failed update left stays for thirty days, not less.
#[tokio::test]
async fn a_replaced_var_stays_for_thirty_days() {
    for (hours, stays) in [(30 * 24 - 1, true), (30 * 24, false)] {
        let e = Env::new();
        let replaced = e.failed_update().await; // an hour ago
        HOUR.set(HOUR.get() - 1 + hours);
        // The update is prepared an hour before it is confirmed.
        HOUR.set(HOUR.get() - 1);
        e.update().await;
        let there = e.names().await.contains(&replaced);
        assert_eq!(there, stays, "after {hours} hours");
    }
}

/// One that cannot be deleted stays with its description. The update is
/// confirmed all the same, and the others go.
#[tokio::test]
async fn a_snapshot_that_cannot_be_deleted_stops_nothing() {
    let e = Env::new();
    let stuck = e.prepare().await.unwrap();
    e.prepare().await.unwrap();
    e.fs.0.lock().unwrap().stuck = Some(e.top(&format!("@var-snapshots/{stuck}")));
    let own = e.update().await;
    assert_eq!(e.names().await, [stuck.as_str(), own.as_str()]);
    assert!(e.top(&format!("@var-snapshots/{stuck}.json")).exists());
    assert!(e.state().await.pending.is_none());
    assert_eq!(e.mounted(), 0);
}

/// Without its description nobody knows how old it is: it is not deleted.
#[tokio::test]
async fn a_replaced_var_without_a_description_stays() {
    let e = Env::new();
    let replaced = e.failed_update().await;
    fs::remove_file(e.top(&format!("@var-snapshots/{replaced}.json"))).unwrap();
    HOUR.set(HOUR.get() + 31 * 24);
    let own = e.update().await;
    assert_eq!(e.names().await, [replaced, own]);
}

/// A marker that cannot be read goes, and nothing with it.
#[tokio::test]
async fn a_broken_marker_deletes_no_snapshots() {
    let e = Env::new();
    for _ in 0..2 {
        e.prepare().await.unwrap();
    }
    fs::write(e.top("@var-snapshots/pending.json"), "{broken").unwrap();
    e.m.confirm(&e.never).await.unwrap();
    assert_eq!(e.names().await.len(), 2);
    assert!(e.state().await.pending.is_none());
}

#[tokio::test]
async fn no_marker_without_a_snapshot() {
    let e = Env::new();
    e.full(true);
    assert!(e.prepare().await.is_err());
    assert_eq!(e.mounted(), 0);
    assert!(e.state().await.pending.is_none());
}

#[tokio::test]
async fn a_failed_restore_puts_var_back() {
    let e = Env::new();
    e.prepare().await.unwrap();
    e.boot("new").await;
    e.write_db("schema=2");
    e.full(true);
    assert!(e.m.boot(&e.never, "old").await.is_err());
    assert_eq!(e.read_db("@var"), "schema=2");
    assert_eq!(e.mounted(), 0);
}

#[tokio::test]
async fn no_layout() {
    let e = Env::new();
    for fstab in [
        "UUID=abc / xfs defaults 0 0\n",
        "UUID=abc /var xfs defaults 0 0\n",
        "UUID=abc /var btrfs defaults 0 0\n",
        "UUID=abc /var btrfs subvol=/a/b 0 0\n",
        "#UUID=abc /var btrfs subvol=@var 0 0\n",
    ] {
        fs::write(&e.m.fstab, fstab).unwrap();
        assert!(
            matches!(e.m.boot(&e.never, "old").await, Err(Error::NoLayout(_))),
            "{fstab}"
        );
    }
    // The subvolume of fstab is not there.
    fs::write(&e.m.fstab, "UUID=abc /var btrfs subvol=@other 0 0\n").unwrap();
    assert!(matches!(e.prepare().await, Err(Error::NoLayout(_))));
    assert_eq!(e.mounted(), 0);
}

/// The files as the agent in Go wrote them, and the other way round.
#[tokio::test]
async fn files_keep_their_form() {
    let e = Env::new();
    e.prepare().await.unwrap();
    assert_eq!(
        fs::read_to_string(e.top("@var-snapshots/pending.json")).unwrap(),
        r#"{
  "snapshot": "20261126T030000Z",
  "created": "2026-11-26T03:00:00Z",
  "from_checksum": "old",
  "from_version": "1",
  "to_checksum": "new",
  "to_digest": "sha256:2",
  "to_version": "2",
  "to_booted": false
}
"#
    );
    assert_eq!(
        serde_json::json!(State::default()),
        serde_json::json!({"snapshots": null})
    );
}

#[test]
fn mount_source_escapes() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("mountinfo");
    fs::write(
        &path,
        "30 22 0:31 / /sys\\040root ro - btrfs /dev/disk\\040x ro\n",
    )
    .unwrap();
    assert_eq!(
        mount_source(&path, Path::new("/sys root"), "btrfs").unwrap(),
        "/dev/disk x"
    );
    assert!(matches!(
        mount_source(&path, Path::new("/sys root"), "xfs"),
        Err(Error::NoLayout(_))
    ));
    assert!(matches!(
        mount_source(&path, Path::new("/other"), "btrfs"),
        Err(Error::NoLayout(_))
    ));
}

#[test]
fn checksum_of_the_booted_deployment() {
    let dir = tempfile::tempdir().unwrap();
    let ostree = dir.path().join("sysroot/ostree");
    fs::create_dir_all(ostree.join("deploy/default/deploy/a1b2c3.0")).unwrap();
    fs::create_dir_all(ostree.join("boot.1.1/default/ffee")).unwrap();
    symlink("boot.1.1", ostree.join("boot.1")).unwrap();
    symlink(
        "../../../deploy/default/deploy/a1b2c3.0",
        ostree.join("boot.1.1/default/ffee/0"),
    )
    .unwrap();
    let cmdline = dir.path().join("cmdline");
    fs::write(
        &cmdline,
        "BOOT_IMAGE=(hd0,gpt2)/boot/vmlinuz root=UUID=abc rw ostree=/ostree/boot.1/default/ffee/0\n",
    )
    .unwrap();
    assert_eq!(
        booted_checksum(&cmdline, &dir.path().join("sysroot")).unwrap(),
        "a1b2c3"
    );
    fs::write(&cmdline, "root=UUID=abc\n").unwrap();
    assert!(booted_checksum(&cmdline, dir.path()).is_err());
}
