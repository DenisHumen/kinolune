// SPDX-License-Identifier: MPL-2.0

//! BUG-387: the tag of the channel points to a build older than the running
//! one, as after an install from an ISO newer than the last release.
//! BUG-392: a version that did not hold comes back every night.

use super::*;

const OCTOBER: Image = Image {
    digest: "sha256:oct",
    version: "45.20261001.1",
    built: "2026-10-01T00:00:00Z",
};
const NOVEMBER: Image = Image {
    digest: "sha256:nov",
    version: "45.20261101.9",
    built: "2026-11-01T09:14:20Z",
};
const DECEMBER: Image = Image {
    digest: "sha256:dec",
    version: "45.20261225.7",
    built: "2026-12-25T09:25:03.034584739Z",
};
const UNDATED: Image = Image {
    digest: "sha256:undated",
    version: "45.1",
    built: "",
};

#[tokio::test]
async fn an_older_build_is_never_installed_by_itself() {
    let mut e = Env::new().await; // automatic updates are on by default
    e.fb.publish(REF, NOVEMBER);
    e.nights(3).await;
    assert_eq!((e.fb.booted(), e.reboots()), (V1.digest, 0));
    assert!(!e.fb.called(DOWNLOAD) && !e.fb.called("upgrade"));
    let st = e.status().await.update;
    assert!(st.state == Phase::UpToDate && st.available.is_none());
    assert_eq!(
        st.older.unwrap().digest,
        NOVEMBER.digest,
        "the status must say it"
    );
    // «Update now» without saying more does not go back either.
    e.install_now().await;
    assert_eq!(e.fb.booted(), V1.digest);
    assert_eq!(
        e.last_error().await,
        (
            "apply".into(),
            "version-older".into(),
            NOVEMBER.version.into()
        )
    );
    // A real update comes: everything goes on as usual.
    e.fb.publish(REF, DECEMBER);
    e.nights(1).await;
    assert_eq!(e.fb.booted(), DECEMBER.digest);
    assert_eq!(e.status().await.update.older, None);
}

#[tokio::test]
async fn a_person_can_go_back_to_the_channel() {
    let mut e = Env::new().await;
    assert!(
        matches!(e.a.allow_older().await, Err(Error::NoUpdate)),
        "nothing is older"
    );
    e.fb.publish(REF, NOVEMBER);
    e.check().await;
    e.a.allow_older().await.unwrap();
    e.install_now().await;
    e.restart().await;
    assert_eq!(e.fb.booted(), NOVEMBER.digest);
    // The permission was for that build only.
    e.fb.publish(REF, OCTOBER);
    e.nights(1).await;
    assert_eq!(e.fb.booted(), NOVEMBER.digest);
}

/// The tag moves back after the check: what was agreed to is not what arrives.
#[tokio::test]
async fn the_tag_moves_back_before_the_download() {
    let mut e = Env::new().await;
    e.fb.publish(REF, DECEMBER);
    e.check().await;
    e.fb.publish(REF, NOVEMBER);
    e.install_now().await;
    assert_eq!(
        (e.last_error().await.1.as_str(), e.reboots()),
        ("version-older", 0)
    );
    // The person restarts the machine for another reason.
    e.fb.boot();
    e.restart().await;
    assert_eq!(
        e.fb.booted(),
        V1.digest,
        "a restart installed the older build"
    );
    e.nights(2).await;
    assert_eq!(e.fb.booted(), V1.digest);
    e.fb.publish(REF, DECEMBER);
    e.nights(1).await;
    assert_eq!(e.fb.booted(), DECEMBER.digest);
}

#[tokio::test]
async fn a_build_without_a_date_waits_for_the_person() {
    let mut e = Env::new().await;
    e.fb.publish(REF, UNDATED);
    e.nights(2).await;
    assert_eq!(e.fb.booted(), V1.digest);
    let st = e.status().await.update;
    assert!(st.state == Phase::Available && st.older.is_none());
    e.install_now().await;
    assert_eq!(e.fb.booted(), UNDATED.digest);
}

/// V2 fails its health checks: the machine starts it, greenboot goes back.
async fn broken(mut e: Env) -> Env {
    e.at_restart(Restart::ComesBack);
    e.fb.publish(REF, V2);
    e.nights(1).await;
    e
}

#[tokio::test]
async fn a_version_that_failed_is_not_installed_again_by_itself() {
    // With /var going back as well, the state of the agent goes back with it.
    for mut e in [
        broken(Env::new().await).await,
        broken(Env::with_var().await).await,
    ] {
        e.nights(2).await;
        assert_eq!(e.reboots(), 1, "attempts of the broken version");
        e.expect(Phase::Available, V2, "").await;
        let st = e.status().await;
        assert!(st.update.failed, "the person must see it");
        assert_eq!(st.last_apply.unwrap().result, Outcome::NotBooted);
        assert_eq!(
            e.a.lock().st.failed,
            [V2.digest],
            "named once, however often the agent starts"
        );
        // The next version is another matter.
        e.at_restart(Restart::Boots);
        e.fb.publish(REF, V3);
        e.nights(1).await;
        assert_eq!(e.fb.booted(), V3.digest);
    }
}

#[tokio::test]
async fn a_request_for_the_window_is_not_repeated_after_a_failure() {
    let mut e = Env::with_var().await;
    e.at_restart(Restart::ComesBack);
    e.fb.publish(REF, V2);
    e.set_auto("off").await;
    e.check().await;
    e.install_in_the_window().await;
    e.nights(3).await;
    assert_eq!(e.reboots(), 1);
    assert!(!e.status().await.update.pending_apply);
}

#[tokio::test]
async fn no_snapshot_leaves_the_request() {
    let mut e = Env::with_var().await;
    *e.var().fails.lock().unwrap() = Some(|| varsnap::Error::Failed("no space".into()));
    e.fb.publish(REF, V2);
    e.check().await;
    e.install_in_the_window().await;
    e.nights(1).await;
    let st = e.status().await;
    assert!(e.reboots() == 0 && st.update.pending_apply && st.last_apply.is_none());
}

#[tokio::test]
async fn a_person_can_try_the_failed_version_again() {
    let mut e = broken(Env::new().await).await;
    e.at_restart(Restart::Boots);
    e.install_now().await;
    e.restart().await;
    assert_eq!(e.fb.booted(), V2.digest);
    assert!(e.a.lock().st.failed.is_empty());
}

/// Rolled back by hand: the night does not undo what the person did.
#[tokio::test]
async fn a_rollback_by_hand_holds() {
    let mut e = Env::new().await;
    e.fb.publish(REF, V2);
    e.nights(1).await;
    assert_eq!(e.fb.booted(), V2.digest);
    e.a.rollback(true).unwrap();
    e.a.wait().await;
    e.restart().await;
    let result = async |e: &Env| e.status().await.last_apply.unwrap().result;
    assert_eq!(result(&e).await, Outcome::RolledBack, "it did start");
    e.nights(2).await;
    assert_eq!(e.fb.booted(), V1.digest);
    // state.json says the same at the next start.
    e.restart().await;
    assert_eq!(result(&e).await, Outcome::RolledBack);
}

/// A person left one version by hand before; now another one fails its checks.
/// That one did not work.
#[tokio::test]
async fn a_failure_after_a_rollback_by_hand_is_a_failure() {
    let mut e = Env::new().await;
    e.a.lock().st.left_by_hand = V3.digest.into();
    e.at_restart(Restart::ComesBack);
    e.fb.publish(REF, V2);
    e.nights(1).await;
    let last = e.status().await.last_apply.unwrap();
    assert_eq!(
        (last.digest.as_str(), last.result),
        (V2.digest, Outcome::NotBooted)
    );
    assert_eq!(e.a.lock().st.left_by_hand, "", "the note is over");
}

/// Left by hand once, offered again (after another channel, for example), and
/// then it does not start: a failure, not the button of last time (BUG-937).
#[tokio::test]
async fn the_same_version_fails_after_a_rollback_by_hand() {
    let mut e = Env::new().await;
    e.a.lock().st.left_by_hand = V2.digest.into();
    e.at_restart(Restart::ComesBack);
    e.fb.publish(REF, V2);
    e.nights(1).await;
    e.restart().await;
    assert_eq!(
        e.status().await.last_apply.unwrap().result,
        Outcome::NotBooted
    );
}

/// The power went away before the update was written: nothing failed, the next
/// night tries again.
#[tokio::test]
async fn a_power_cut_is_not_a_failure() {
    let mut e = Env::new().await;
    e.at_restart(Restart::PowerCut);
    e.fb.publish(REF, V2);
    e.install_now().await;
    e.at_restart(Restart::Boots);
    e.restart().await;
    assert_eq!(e.fb.booted(), V1.digest);
    assert!(e.a.lock().st.failed.is_empty());
    assert_eq!(
        e.status().await.last_apply.unwrap().result,
        Outcome::NotBooted
    );
    e.nights(1).await;
    assert_eq!(e.fb.booted(), V2.digest);
}
