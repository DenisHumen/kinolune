// SPDX-License-Identifier: MPL-2.0

//! BUG-380: a newer version comes out while another one is downloaded and
//! waits for the restart.

use super::*;

/// The maintenance window of the day after the test starts.
fn night() -> Timestamp {
    next_day(3, 10)
}

/// Seven hours after the start: time for the next check, no window yet.
fn evening() -> Timestamp {
    day(21, 0)
}

/// The scheduler downloaded V2, and then V3 came out.
async fn waiting(auto: &str) -> Env {
    let e = Env::new().await;
    e.set_auto("download").await;
    e.fb.publish(REF, V2);
    e.tick().await;
    assert_eq!(e.phase().await, Phase::Downloaded);
    e.set_auto(auto).await;
    e.fb.publish(REF, V3);
    e
}

#[tokio::test]
async fn takes_the_place_of_the_downloaded_one() {
    let e = waiting("off").await;
    e.check().await;
    e.expect(Phase::Available, V3, V2.digest).await; // V3 is out, V2 is here
    e.download().await;
    e.expect(Phase::Downloaded, V3, V3.digest).await;
    assert!(
        e.status().await.staged.unwrap().download_only,
        "it must wait like the old one did"
    );
    assert_eq!(e.reboots(), 0);
    // Once more: V4 after V3.
    e.fb.publish(REF, V4);
    e.check().await;
    e.expect(Phase::Available, V4, V3.digest).await;
    e.install_now().await;
    assert_eq!((e.fb.booted(), e.reboots()), (V4.digest, 1));
}

#[tokio::test]
async fn the_night_installs_the_newest() {
    let e = waiting("install").await;
    e.tick_at(evening()).await;
    e.expect(Phase::Downloaded, V3, V3.digest).await;
    e.tick_at(night()).await;
    assert_eq!((e.fb.booted(), e.reboots()), (V3.digest, 1));
}

#[tokio::test]
async fn old_bootc_takes_it_too() {
    let e = waiting("install").await;
    e.fb.be_old();
    e.tick_at(evening()).await;
    e.expect(Phase::Downloaded, V3, V3.digest).await;
}

/// The version the person asked to install in the window is the one that is
/// installed; the newer one is offered after it.
#[tokio::test]
async fn the_chosen_version_stays() {
    let mut e = waiting("download").await;
    e.install_in_the_window().await;
    e.tick_at(evening()).await;
    e.expect(Phase::Downloaded, V2, V2.digest).await;
    e.restart().await; // the choice survives a restart of the agent
    e.tick_at(night()).await;
    assert_eq!((e.fb.booted(), e.reboots()), (V2.digest, 1));
    e.restart().await;
    e.check().await;
    e.expect(Phase::Available, V3, "").await;
}

/// Asked once more when the newer one is known: the newer one is meant.
#[tokio::test]
async fn asking_again_chooses_the_newer_one() {
    let e = waiting("download").await;
    e.install_in_the_window().await;
    e.check().await;
    e.expect(Phase::Downloaded, V2, V2.digest).await;
    e.install_in_the_window().await;
    e.expect(Phase::Available, V3, V2.digest).await;
    e.tick_at(night()).await;
    assert_eq!((e.fb.booted(), e.reboots()), (V3.digest, 1));
}

#[tokio::test]
async fn a_cancelled_choice_gives_way() {
    let e = waiting("download").await;
    e.install_in_the_window().await;
    e.tick_at(evening()).await;
    e.a.cancel_pending();
    e.expect(Phase::Available, V3, V2.digest).await;
    e.tick().await;
    e.expect(Phase::Downloaded, V3, V3.digest).await;
}

/// Asked for V2 before it was downloaded, and the tag moved to V3 meanwhile:
/// V3 is not installed in the name of V2, and the person is told.
#[tokio::test]
async fn a_request_is_not_filled_with_another_version() {
    let e = Env::new().await;
    e.set_auto("off").await;
    e.fb.publish(REF, V2);
    e.check().await;
    e.install_in_the_window().await;
    e.fb.publish(REF, V3);
    e.tick().await;
    e.tick_at(night()).await;
    assert_eq!(e.reboots(), 0);
    assert!(!e.status().await.update.pending_apply);
    // The screens say it in the language of the person by this code.
    assert_eq!(
        e.last_error().await,
        ("apply".into(), "version-replaced".into(), V3.version.into())
    );
}

/// An update that is on its way (unlocked: any restart installs it) stays.
#[tokio::test]
async fn a_staged_version_is_not_replaced() {
    let e = waiting("install").await;
    // As an agent before this one left it.
    e.a.bootc.unlock(&CancellationToken::new()).await.unwrap();
    e.a.lock().st.downloaded.clear();
    e.fb.publish(REF, V2); // nothing new yet
    e.tick().await;
    assert_eq!(e.phase().await, Phase::Staged);
    e.fb.publish(REF, V3);
    e.check().await;
    e.expect(Phase::Staged, V2, V2.digest).await;
    // The night installs it. It is unlocked already: bootc refuses to do that
    // twice, and then the machine would never restart.
    e.tick_at(next_day(3, 0)).await;
    assert_eq!((e.reboots(), e.fb.booted()), (1, V2.digest));
}

/// The other channel is staged: what the old one offers is not newer.
#[tokio::test]
async fn the_old_channel_does_not_replace_the_new_one() {
    let e = waiting("download").await;
    e.fb.publish(BETA, V4);
    e.check().await;
    e.set(Patch {
        channel: Some("beta".into()),
        ..Patch::default()
    })
    .await;
    e.expect(Phase::Staged, V4, V4.digest).await;
    e.tick().await;
    e.expect(Phase::Staged, V4, V4.digest).await;
}

/// The newer version was found and then withdrawn: it is asked for once, not
/// every minute, and the downloaded one is offered again.
#[tokio::test]
async fn a_withdrawn_version_is_forgotten() {
    let e = waiting("download").await;
    e.check().await;
    e.fb.publish(REF, V2);
    let before = e.fb.count(DOWNLOAD);
    for _ in 0..3 {
        e.tick().await;
    }
    assert_eq!(e.fb.count(DOWNLOAD) - before, 1);
    e.expect(Phase::Downloaded, V2, V2.digest).await;

    // «Install now» on a withdrawn version does not install the older one, not
    // at the next restart either: nobody agreed to it.
    e.check().await;
    e.expect(Phase::Available, V3, V2.digest).await;
    e.install_now().await;
    assert_eq!(e.reboots(), 0);
    assert_eq!(
        e.last_error().await,
        (
            "apply".into(),
            "version-withdrawn".into(),
            V3.version.into()
        )
    );
    e.expect(Phase::Downloaded, V2, V2.digest).await;
    assert!(
        e.status().await.staged.unwrap().download_only,
        "the older version is unlocked"
    );
    e.fb.boot(); // the power went off
    assert_eq!(e.fb.booted(), V1.digest);
}

/// Asked for V3 in the window, and it was withdrawn: V2 is not installed in
/// its name, and the person is told which version is gone.
#[tokio::test]
async fn a_withdrawn_request_is_told() {
    let e = waiting("off").await;
    e.check().await;
    e.install_in_the_window().await;
    e.fb.publish(REF, V2);
    e.tick_at(night()).await;
    e.expect(Phase::Downloaded, V2, V2.digest).await;
    assert!(e.reboots() == 0 && !e.status().await.update.pending_apply);
    assert_eq!(
        e.last_error().await,
        (
            "apply".into(),
            "version-withdrawn".into(),
            V3.version.into()
        )
    );
}

/// The tag moved on once more between the check and «install now»: V4 is not
/// installed in the name of V3. It waits here, the next press installs it.
#[tokio::test]
async fn install_now_does_not_install_another_version() {
    let e = waiting("off").await;
    e.check().await;
    e.fb.publish(REF, V4);
    e.install_now().await;
    assert_eq!(e.reboots(), 0);
    assert_eq!(
        e.last_error().await,
        ("apply".into(), "version-replaced".into(), V4.version.into())
    );
    e.expect(Phase::Downloaded, V4, V4.digest).await;
    assert!(
        e.status().await.staged.unwrap().download_only,
        "V4 is unlocked"
    );
    e.install_now().await;
    assert_eq!((e.fb.booted(), e.reboots()), (V4.digest, 1));
}

/// No network or no space: «install now» on V3 fails, and the next press
/// installs V2, which is here. Also when V3 had been asked for in the window.
#[tokio::test]
async fn install_now_falls_back_to_the_downloaded_version() {
    for asked in [false, true] {
        let e = waiting("off").await;
        e.check().await;
        if asked {
            e.install_in_the_window().await;
        }
        for cmd in [CHECK, DOWNLOAD] {
            e.fb.set_fail(cmd, "error: network is unreachable");
        }
        e.install_now().await;
        assert_eq!(
            e.last_error().await,
            ("apply".into(), "offline".into(), "".into())
        );
        e.expect(Phase::Downloaded, V2, V2.digest).await;
        e.tick().await;
        assert_eq!(
            e.reboots(),
            0,
            "asked {asked}: V2 was installed without a word"
        );
        e.install_now().await;
        assert_eq!(
            (e.fb.booted(), e.reboots()),
            (V2.digest, 1),
            "asked {asked}"
        );
    }
}

/// Asked for V3 in the window, and it cannot be downloaded: V2 is not
/// installed in its name, the request stays and is tried again.
#[tokio::test]
async fn a_requested_version_is_waited_for() {
    let e = waiting("off").await;
    e.check().await;
    e.install_in_the_window().await;
    e.fb.set_fail(DOWNLOAD, "error: No space left on device");
    e.tick_at(night()).await;
    e.expect(Phase::Available, V3, V2.digest).await;
    assert!(e.status().await.update.pending_apply && e.reboots() == 0);
    e.fb.set_fail(DOWNLOAD, "");
    e.tick_at(night() + minutes(31)).await;
    assert_eq!((e.fb.booted(), e.reboots()), (V3.digest, 1));
}

/// The newer version cannot be downloaded (no space): the one that is here is
/// still installed at night, the machine is not stuck on the old system.
#[tokio::test]
async fn a_failed_download_keeps_the_downloaded_version() {
    let e = waiting("install").await;
    e.fb.set_fail(DOWNLOAD, "error: No space left on device");
    e.tick_at(evening()).await;
    e.expect(Phase::Downloaded, V2, V2.digest).await;
    assert_eq!(e.last_error().await.0, "download");
    e.tick_at(night()).await; // tries the newer one again
    e.tick_at(night() + minutes(1)).await;
    assert_eq!(e.fb.booted(), V2.digest, "{:?}", e.fb.calls());
}

/// A halted version does not stand in the way of the fixed one, also when the
/// person had asked for the halted one.
#[tokio::test]
async fn a_halted_version_gives_way() {
    for asked in [false, true] {
        let e = Env::with_rollout(true).await;
        e.rollout().set(V2, 100, false);
        e.fb.publish(REF, V2);
        e.tick().await;
        if asked {
            e.install_in_the_window().await;
        }
        e.rollout().set(V2, 100, true);
        e.tick_at(night()).await;
        assert_eq!(e.reboots(), 0, "installed a halted version");
        e.fb.publish(REF, V3);
        e.rollout().set(V3, 100, false);
        NOW.set(night() + minutes(20));
        e.check().await;
        e.tick().await;
        assert_eq!(
            (e.fb.booted(), e.reboots()),
            (V3.digest, 1),
            "asked {asked}: {:?}",
            e.fb.calls()
        );
    }
}

/// The share of the newer version has not reached this device: it stays as it
/// is, nothing newer is downloaded.
#[tokio::test]
async fn a_newer_version_waits_for_its_share() {
    let e = Env::with_rollout(true).await;
    e.rollout().set(V2, 100, false);
    e.fb.publish(REF, V2);
    e.tick().await;
    e.fb.publish(REF, V3);
    e.tick_at(evening()).await;
    e.expect(Phase::Available, V3, V2.digest).await;
    assert_eq!(e.fb.count(DOWNLOAD), 1);
}
