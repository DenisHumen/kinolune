// SPDX-License-Identifier: MPL-2.0

//! What the agent does by itself.

use super::*;

#[tokio::test]
async fn downloads_then_installs_in_the_window() {
    let e = Env::new().await;
    e.fb.publish(REF, V2);
    e.tick().await; // 14:00: check and download, no restart
    assert!(e.fb.called(CHECK) && e.fb.called(DOWNLOAD) && e.reboots() == 0);
    assert_eq!(e.phase().await, Phase::Downloaded);
    assert_eq!(e.status().await.next_window, Some(next_day(3, 0)));
    e.tick_at(day(18, 0)).await;
    assert_eq!(
        (e.reboots(), e.fb.count(CHECK)),
        (0, 1),
        "restarted or checked too early"
    );
    e.tick_at(next_day(3, 10)).await;
    assert_eq!((e.reboots(), e.fb.booted()), (1, V2.digest));
}

/// The clock ran ahead and was set back: the last check lies in the future,
/// and waiting for it would leave the machine without updates.
#[tokio::test]
async fn checks_after_the_clock_was_set_back() {
    let e = Env::new().await;
    e.tick_at(next_day(14, 0)).await;
    assert_eq!(e.fb.count(CHECK), 1);
    e.tick_at(day(14, 0)).await;
    assert_eq!(e.fb.count(CHECK), 2);
    e.tick_at(day(14, 1)).await; // and then as usual
    assert_eq!(e.fb.count(CHECK), 2);
}

#[tokio::test]
async fn never_restarts_while_someone_watches() {
    let e = Env::new().await;
    e.fb.publish(REF, V2);
    e.veto.set(&[WATCHING]);
    for m in (0..120).step_by(5) {
        e.tick_at(day(3, 0) + minutes(m)).await; // the whole window
    }
    assert_eq!((e.reboots(), e.phase().await), (0, Phase::Downloaded));
    let told = e
        .log
        .text()
        .matches("update postponed: the machine is in use")
        .count();
    assert_eq!(told, 8, "said once in a quarter of an hour");
    // The media server does not answer: still no restart.
    e.veto.set(&[Err("timeout")]);
    e.tick_at(next_day(3, 0)).await;
    assert_eq!(e.reboots(), 0);
    e.veto.set(&[FREE]);
    e.tick_at(next_day(3, 30)).await;
    assert_eq!(e.reboots(), 1);
}

#[tokio::test]
async fn a_film_starts_while_the_update_is_prepared() {
    let e = Env::new().await;
    e.fb.publish(REF, V2);
    e.tick().await;
    // Free at first, busy right before the snapshot.
    e.veto.set(&[FREE, WATCHING]);
    e.tick_at(next_day(3, 0)).await;
    assert!(e.reboots() == 0 && !e.fb.called(UNLOCK));
    // Locked: a restart does not install it.
    assert_eq!(e.phase().await, Phase::Downloaded);
    e.veto.set(&[FREE]);
    e.tick_at(next_day(3, 5)).await;
    assert_eq!((e.reboots(), e.fb.count(UNLOCK)), (1, 1));
}

#[tokio::test]
async fn automatic_mode_off() {
    let e = Env::new().await;
    e.set_auto("off").await;
    e.fb.publish(REF, V2);
    e.tick_at(day(3, 30)).await;
    assert!(e.fb.called(CHECK) && !e.fb.called(DOWNLOAD) && e.reboots() == 0);
    assert_eq!(e.phase().await, Phase::Available);
}

#[tokio::test]
async fn automatic_mode_download() {
    let mut e = Env::new().await;
    e.set_auto("download").await;
    e.fb.publish(REF, V2);
    e.tick_at(day(3, 30)).await;
    assert!(e.fb.called(DOWNLOAD) && e.reboots() == 0);
    assert_eq!(e.status().await.next_window, None);

    // «Install in the window» works here too.
    e.install_in_the_window().await;
    assert!(e.status().await.next_window.is_some());
    e.restart().await; // the request survives a restart
    e.tick_at(day(12, 0)).await;
    assert_eq!(e.reboots(), 0, "restarted outside the window");
    e.tick_at(next_day(4, 0)).await;
    assert_eq!(e.reboots(), 1);
    e.restart().await;
    assert!(!e.status().await.update.pending_apply);
}

#[tokio::test]
async fn a_cancelled_request_is_not_installed() {
    let e = Env::new().await;
    e.set_auto("download").await;
    e.fb.publish(REF, V2);
    e.install_in_the_window().await;
    e.a.cancel_pending();
    e.tick_at(day(3, 30)).await;
    assert_eq!(e.reboots(), 0);
}

#[tokio::test]
async fn waits_after_errors() {
    let e = Env::new().await;
    e.fb.set_fail(CHECK, "error: Pulling manifest: connection refused");
    e.tick().await;
    assert_eq!(e.last_error().await.0, "check");
    e.tick_at(day(14, 1)).await;
    assert_eq!(e.fb.count(CHECK), 1, "tried again after a minute");
    e.fb.set_fail(CHECK, "");
    e.tick_at(day(14, 31)).await;
    assert_eq!(e.fb.count(CHECK), 2, "not tried again after half an hour");
    assert!(e.status().await.update.last_error.is_none());
    // The next one only after the interval.
    e.tick_at(day(20, 0)).await;
    assert_eq!(e.fb.count(CHECK), 2);
    e.tick_at(day(20, 31)).await;
    assert_eq!(e.fb.count(CHECK), 3);

    // A failing download waits as well.
    e.fb.publish(REF, V2);
    e.fb.set_fail(DOWNLOAD, "error: No space left on device");
    NOW.set(day(23, 0));
    for _ in 0..2 {
        e.check().await; // by hand, the periodic one is not due
        e.tick().await;
    }
    assert_eq!(e.fb.count(DOWNLOAD), 1);
    e.tick_at(day(23, 10)).await;
    assert_eq!(e.fb.count(DOWNLOAD), 1);
}

/// The clock of the device was wrong (years ahead) and is set right.
#[tokio::test]
async fn a_clock_that_was_ahead_does_not_stop_the_checks() {
    let e = Env::new().await;
    e.tick_at(day(14, 0) + SignedDuration::from_hours(3000 * 24))
        .await;
    e.tick_at(day(14, 0)).await;
    assert_eq!(e.fb.count(CHECK), 2);
    e.tick_at(day(14, 1)).await;
    assert_eq!(e.fb.count(CHECK), 2);
}

/// Kinolune OS Desktop (DIST-042): the night does not restart the machine
/// unless the person asked for it.
#[tokio::test]
async fn default_mode_download_waits_for_the_person() {
    let mut e = Env::new().await;
    e.default_auto = AutoMode::Download;
    e.restart().await;
    e.fb.publish(REF, V2);
    for h in [22, 3, 4] {
        NOW.set(day(h, 30));
        e.a.tick(next_day(h, 30)).await;
    }
    assert_eq!((e.phase().await, e.reboots()), (Phase::Downloaded, 0));
    e.install_in_the_window().await;
    e.veto.set(&[WATCHING]);
    e.tick().await;
    assert_eq!(e.reboots(), 0);
    e.veto.set(&[FREE]);
    e.tick().await;
    assert_eq!(e.reboots(), 1);
}

/// The loop steps after the delay, and ends with the agent.
#[tokio::test]
async fn the_loop() {
    let e = Env::new().await;
    let agent = e.a.clone();
    let run = tokio::spawn(async move {
        agent
            .run(Duration::from_millis(5), Duration::from_millis(5))
            .await
    });
    while e.fb.count(CHECK) == 0 {
        tokio::time::sleep(Duration::from_millis(5)).await;
    }
    e.a.cfg.cancel.cancel();
    run.await.unwrap();
}
