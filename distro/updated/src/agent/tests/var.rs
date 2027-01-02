// SPDX-License-Identifier: MPL-2.0

//! The snapshots of /var around an update (DIST-010).

use super::*;
use crate::testing::fakebootc::checksum;

#[tokio::test]
async fn a_snapshot_before_the_restart_and_the_marker_after_it() {
    let mut e = Env::with_var().await;
    e.fb.publish(REF, V2);
    e.install_now().await;
    assert_eq!(e.reboots(), 1);
    let update = varsnap::Update {
        from_checksum: checksum(V1),
        from_version: V1.version.into(),
        to_checksum: checksum(V2),
        to_digest: V2.digest.into(),
        to_version: V2.version.into(),
    };
    assert_eq!(*e.var().prepared.lock().unwrap(), [update]);
    e.restart().await; // booted into V2
    let st = e.status().await;
    assert_eq!(st.last_apply.unwrap().var_snapshot, "snap-1");
    assert!(st.var_snapshots.unwrap().pending.is_some());
    // greenboot still checks: the marker stays.
    e.a.tick(day(14, 5)).await;
    assert_eq!(e.var().confirms.load(SeqCst), 0);
    e.machine.healthy.store(true, SeqCst);
    e.a.tick(day(14, 6)).await;
    assert_eq!(e.var().confirms.load(SeqCst), 1);
    assert!(e.status().await.var_snapshots.unwrap().pending.is_none());
}

/// The old version runs again: the restore early in boot owns the marker.
#[tokio::test]
async fn the_old_deployment_does_not_drop_the_marker() {
    let mut e = Env::with_var().await;
    e.machine.healthy.store(true, SeqCst);
    e.at_restart(Restart::PowerCut);
    e.fb.publish(REF, V2);
    e.install_now().await;
    e.restart().await;
    e.a.tick(day(14, 5)).await;
    assert_eq!(e.var().confirms.load(SeqCst), 0);
}

#[tokio::test]
async fn no_restart_without_the_snapshot() {
    let e = Env::with_var().await;
    *e.var().fails.lock().unwrap() =
        Some(|| varsnap::Error::Failed("no space left on device".into()));
    e.fb.publish(REF, V2);
    e.install_now().await;
    let st = e.status().await.update;
    assert_eq!((e.reboots(), st.state), (0, Phase::Staged));
    let text = st.last_error.unwrap().message;
    assert_eq!(
        text,
        "snapshot of /var before the update: no space left on device"
    );
}

#[tokio::test]
async fn a_disk_without_the_layout_still_updates() {
    let mut e = Env::with_var().await;
    *e.var().fails.lock().unwrap() = Some(|| varsnap::Error::NoLayout(": test".into()));
    e.restart().await;
    e.fb.publish(REF, V2);
    e.install_now().await;
    let st = e.status().await;
    assert!(e.reboots() == 1 && st.var_snapshots.is_none());
    assert_eq!(st.last_apply.unwrap().var_snapshot, "");
}
