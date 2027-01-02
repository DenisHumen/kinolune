// SPDX-License-Identifier: MPL-2.0

//! The staged rollout (DIST-012).

use super::*;

async fn reason(e: &Env) -> Option<Reason> {
    e.status()
        .await
        .update
        .rollout
        .expect("no decision is shown")
        .reason
}

/// A device outside the released share neither downloads nor installs; once the
/// share reaches it, it does both.
#[tokio::test]
async fn outside_the_share() {
    let e = Env::with_rollout(false).await;
    e.rollout().set(V2, 50, false);
    e.fb.publish(REF, V2);
    e.tick().await;
    e.tick_at(next_day(3, 10)).await;
    assert!(!e.fb.called(DOWNLOAD) && e.reboots() == 0);
    assert_eq!(
        (e.phase().await, reason(&e).await),
        (Phase::Available, Some(Reason::Cohort))
    );
    e.rollout().set(V2, 100, false);
    e.tick().await;
    assert_eq!((e.reboots(), e.fb.booted()), (1, V2.digest));
}

/// Another digest in the registry than the manifest releases is not installed.
#[tokio::test]
async fn only_the_released_digest() {
    let e = Env::with_rollout(true).await;
    e.rollout().set(V2, 50, false);
    e.fb.publish(REF, V3); // the tag moved past the manifest
    e.tick().await;
    assert!(!e.fb.called(DOWNLOAD));
    assert_eq!(reason(&e).await, Some(Reason::NotReleased));
    e.fb.publish(REF, V2);
    e.tick_at(day(21, 0)).await;
    e.tick_at(next_day(3, 10)).await;
    assert_eq!((e.reboots(), e.fb.booted()), (1, V2.digest));
}

/// A downloaded update is not installed in the window under a halt, not even
/// by «install now»; lifted, it goes on.
#[tokio::test]
async fn a_halt_stops_everyone() {
    let e = Env::with_rollout(true).await;
    e.rollout().set(V2, 100, false);
    e.fb.publish(REF, V2);
    e.tick().await;
    assert_eq!(e.phase().await, Phase::Downloaded);
    e.rollout().set(V2, 100, true);
    e.tick_at(next_day(3, 10)).await;
    assert_eq!(e.reboots(), 0);
    assert!(matches!(e.a.apply("now").await, Err(Error::Halted)));
    e.a.wait().await;
    assert_eq!(e.reboots(), 0);
    e.rollout().set(V2, 100, false);
    e.tick().await;
    assert_eq!((e.reboots(), e.fb.booted()), (1, V2.digest));
}

/// What a person asked for does not wait for the share; a halt stops it.
#[tokio::test]
async fn a_request_skips_the_share_but_not_a_halt() {
    let e = Env::with_rollout(false).await;
    e.rollout().set(V2, 10, false);
    e.fb.publish(REF, V2);
    e.tick().await;
    assert!(!e.fb.called(DOWNLOAD));
    e.install_in_the_window().await;
    e.tick_at(day(15, 0)).await;
    assert_eq!(e.phase().await, Phase::Downloaded);
    e.rollout().set(V2, 10, true);
    e.tick_at(next_day(3, 10)).await;
    assert_eq!(e.reboots(), 0);
    e.rollout().set(V2, 10, false);
    e.tick().await;
    assert_eq!(e.reboots(), 1);
}

/// Without a manifest automatic updates wait; the person can still update.
#[tokio::test]
async fn no_manifest() {
    let e = Env::with_rollout(true).await;
    e.fb.publish(REF, V2);
    e.tick().await;
    assert!(!e.fb.called(DOWNLOAD));
    assert_eq!(reason(&e).await, Some(Reason::NoManifest));
    e.install_now().await;
    assert_eq!(e.reboots(), 1);
}
