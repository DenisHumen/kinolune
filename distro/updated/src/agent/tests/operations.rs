// SPDX-License-Identifier: MPL-2.0

//! What a person asks for.

use super::*;

fn channel(name: &str) -> Patch {
    Patch {
        channel: Some(name.into()),
        ..Patch::default()
    }
}

#[tokio::test]
async fn check_finds_an_update() {
    let e = Env::new().await;
    assert_eq!(e.phase().await, Phase::UpToDate);
    e.fb.publish(REF, V2);
    e.check().await;
    e.expect(Phase::Available, V2, "").await;
    let st = e.status().await;
    assert_eq!(st.update.last_check, Some(day(14, 0)));
    assert_eq!(
        (st.update.current_version.as_str(), st.tracking.as_str()),
        (V1.version, REF)
    );
    assert_eq!(st.booted.unwrap().version, V1.version);
}

#[tokio::test]
async fn download_then_install() {
    let mut e = Env::new().await;
    e.fb.publish(REF, V2);
    e.download().await;
    e.expect(Phase::Downloaded, V2, V2.digest).await;
    assert!(e.status().await.staged.unwrap().download_only);
    assert!(e.fb.called(DOWNLOAD) && e.reboots() == 0);
    // A restart for another reason does not install it.
    e.fb.boot();
    assert_eq!(e.fb.booted(), V1.digest);

    e.install_now().await;
    assert!(
        e.fb.called(UNLOCK) && e.reboots() == 1,
        "{:?}",
        e.fb.calls()
    );
    assert_eq!(e.fb.booted(), V2.digest);
    e.restart().await;
    let st = e.status().await;
    let last = st.last_apply.unwrap();
    assert_eq!(
        (last.result, last.version.as_str(), last.from.as_str()),
        (Outcome::Booted, V2.version, V1.digest)
    );
    assert_eq!(
        (st.update.state, st.rollback.unwrap().digest.as_str()),
        (Phase::UpToDate, V1.digest)
    );
}

#[tokio::test]
async fn old_bootc_does_not_say_what_is_only_downloaded() {
    let mut e = Env::new().await;
    e.fb.be_old();
    e.fb.publish(REF, V2);
    e.download().await;
    assert_eq!(e.phase().await, Phase::Downloaded);
    e.restart().await; // the note survives a restart of the agent
    assert_eq!(e.phase().await, Phase::Downloaded);
    e.install_now().await;
    assert_eq!(e.fb.booted(), V2.digest, "{:?}", e.fb.calls());
}

#[tokio::test]
async fn install_without_a_check_before() {
    let e = Env::new().await;
    e.fb.publish(REF, V2);
    e.install_now().await;
    // Behind the lock first: a plain `bootc upgrade` installs whatever is there.
    let changes: Vec<String> =
        e.fb.calls()
            .into_iter()
            .filter(|c| !c.starts_with("status"))
            .collect();
    assert_eq!(changes, [CHECK, DOWNLOAD, UNLOCK]);
    assert_eq!((e.reboots(), e.fb.booted()), (1, V2.digest));
}

#[tokio::test]
async fn nothing_to_install() {
    let e = Env::new().await;
    e.install_now().await;
    let error = e.status().await.update.last_error.unwrap();
    assert_eq!(
        (error.op.as_str(), error.message.as_str()),
        ("apply", "no update to apply")
    );
    assert_eq!(e.reboots(), 0);
    let bad = e.a.apply("tomorrow").await.unwrap_err();
    assert_eq!(
        bad.to_string(),
        r#"invalid request: when must be "now" or "maintenance""#
    );
}

#[tokio::test]
async fn errors_of_bootc_are_shown() {
    let e = Env::new().await;
    e.fb.publish(REF, V2);
    e.fb.set_fail(DOWNLOAD, "error: writing objects: No space left on device");
    e.download().await;
    let st = e.status().await.update;
    let error = st.last_error.unwrap();
    assert!(error.message.contains("No space left"), "{error:?}");
    assert_eq!(
        (error.code.as_str(), st.state),
        ("no-space", Phase::Available)
    );
    // Success of the same operation clears the error.
    e.fb.set_fail(DOWNLOAD, "");
    e.download().await;
    assert!(e.status().await.update.last_error.is_none());

    e.fb.set_fail(
        "status --format=json",
        "error: Opening sysroot: permission denied",
    );
    assert!(e.status().await.bootc_error.contains("permission denied"));
}

#[tokio::test]
async fn rollback() {
    let mut e = Env::new().await;
    e.a.rollback(true).unwrap();
    e.a.wait().await;
    let error = e.status().await.update.last_error.unwrap();
    assert_eq!(error.message, "no previous deployment to roll back to");

    e.fb.publish(REF, V2);
    e.install_now().await;
    e.restart().await;
    assert_eq!(e.fb.booted(), V2.digest);
    // Only queued: the person restarts later.
    e.a.rollback(false).unwrap();
    e.a.wait().await;
    assert_eq!((e.phase().await, e.reboots()), (Phase::RollbackQueued, 1));
    let error = e.a.apply("now").await;
    e.a.wait().await;
    assert!(error.is_ok());
    let error = e.status().await.update.last_error.unwrap();
    assert_eq!(
        error.message,
        "invalid request: update state is rollback-queued"
    );
    // Once more with a restart: it is queued already, so only the restart.
    e.a.rollback(true).unwrap();
    e.a.wait().await;
    assert_eq!(
        (e.fb.count("rollback"), e.reboots(), e.fb.booted()),
        (1, 2, V1.digest)
    );
}

#[tokio::test]
async fn one_operation_at_a_time() {
    let e = Env::new().await;
    e.fb.publish(BETA, V3);
    let block = e.fb.block();
    e.a.check().unwrap();
    assert!(matches!(e.a.download(), Err(Error::Busy(op)) if op.kind == Kind::Check));
    assert!(matches!(
        e.a.set_settings(&channel("beta")),
        Err(Error::Busy(_))
    ));
    assert_eq!(e.a.settings().channel, "stable");
    // The status does not ask bootc during an operation and shows it.
    let asked = e.fb.calls().len();
    assert_eq!(e.status().await.update.operation.unwrap().kind, Kind::Check);
    assert_eq!(e.fb.calls().len(), asked);
    // Settings without another channel are fine meanwhile.
    e.a.set_settings(&Patch {
        window: Some("02:00-04:00".into()),
        ..Patch::default()
    })
    .unwrap();
    block.cancel();
    e.a.wait().await;
    assert!(e.status().await.update.operation.is_none());
}

#[tokio::test]
async fn settings_and_another_channel() {
    let mut e = Env::new().await;
    e.fb.publish(BETA, V3);
    let bad = e.a.set_settings(&channel("nightly")).unwrap_err();
    assert!(matches!(bad, Error::Invalid(_)));
    assert!(
        !e.dir.path().join("settings.json").exists(),
        "invalid settings were written"
    );

    let patch = Patch {
        auto: Some("download".into()),
        window: Some("01:00-02:30".into()),
        ..channel("beta")
    };
    let (_, op) = e.a.set_settings(&patch).unwrap();
    assert_eq!(op.unwrap().kind, Kind::Switch);
    e.a.wait().await;
    let switch = format!("switch {BETA}");
    assert!(e.fb.called(&switch));
    let st = e.status().await;
    assert_eq!(
        (st.update.state, st.tracking.as_str()),
        (Phase::Staged, BETA)
    );
    e.restart().await;
    let want = Settings {
        channel: "beta".into(),
        auto: AutoMode::Download,
        window: "01:00-02:30".into(),
    };
    assert_eq!(e.a.settings(), want);
    // The same channel again: no second switch.
    e.set(channel("beta")).await;
    assert_eq!(e.fb.count(&switch), 1);
}

/// BUG-776: the settings say what the system follows, and an empty channel has
/// a name.
#[tokio::test]
async fn a_channel_that_cannot_be_reached_is_taken_back() {
    let mut e = Env::new().await;
    e.set(Patch {
        window: Some("01:00-02:30".into()),
        ..channel("beta")
    })
    .await;
    assert_eq!(
        e.last_error().await,
        ("switch".into(), "channel-empty".into(), "beta".into())
    );
    let s = e.a.settings();
    assert_eq!(
        (s.channel.as_str(), s.window.as_str()),
        ("stable", "01:00-02:30")
    );
    e.fb.publish(BETA, V3);
    e.fb.set_fail(&format!("switch {BETA}"), "connection refused");
    e.set(channel("beta")).await;
    assert_eq!(e.last_error().await.1, "offline");
    e.restart().await;
    assert_eq!(e.a.settings().channel, "stable");
}

#[tokio::test]
async fn a_fresh_device_follows_the_installed_channel() {
    assert_eq!(Env::booted_into(BETA).await.a.settings().channel, "beta");
    assert_eq!(
        Env::booted_into("localhost:5000/alpha-os:dev")
            .await
            .a
            .settings()
            .channel,
        "stable"
    );
}

#[tokio::test]
async fn broken_files_do_not_stop_the_agent() {
    let mut e = Env::new().await;
    fs::write(e.dir.path().join("state.json"), "{").unwrap();
    fs::write(e.dir.path().join("settings.json"), "nope").unwrap();
    e.restart().await;
    assert_eq!(e.a.settings(), Settings::default());
    assert_eq!(e.phase().await, Phase::UpToDate);
}

/// state.json of the agent in Go, with all its fields, is read and written
/// back the same: an update of the OS and a rollback read each other's file.
#[tokio::test]
async fn the_state_keeps_its_form() {
    let mut e = Env::new().await;
    let file = e.dir.path().join("state.json");
    let text = r#"{
  "last_check": "2026-11-25T03:00:00.123456789Z",
  "last_attempt": "2026-11-25T03:00:00+02:00",
  "pending_apply": true,
  "pending_digest": "sha256:v9",
  "halted": "sha256:h",
  "failed": [
    "sha256:f"
  ],
  "older_asked": "sha256:o",
  "left_by_hand": "sha256:l",
  "last_apply": {
    "digest": "sha256:v9",
    "version": "45.9",
    "at": "2026-11-25T03:00:00Z",
    "from": "sha256:v8",
    "result": "not-booted",
    "var_snapshot": "20261125T030000Z"
  },
  "last_error": {
    "op": "apply",
    "message": "m",
    "code": "offline",
    "version": "45.9",
    "at": "2026-11-25T03:00:00Z"
  }
}
"#;
    fs::write(&file, text).unwrap();
    e.restart().await;
    e.a.lock().save();
    let instants = |text: &str| {
        let mut v: serde_json::Value = serde_json::from_str(text).unwrap();
        for at in [
            "/last_check",
            "/last_attempt",
            "/last_apply/at",
            "/last_error/at",
        ] {
            let t = v.pointer_mut(at).unwrap();
            let read: Timestamp = t.as_str().unwrap().parse().unwrap();
            *t = read.to_string().into();
        }
        v
    };
    assert_eq!(
        instants(&fs::read_to_string(&file).unwrap()),
        instants(text)
    );
}

/// A field that is missing, or that only a later version knows, does not cost
/// the memory of a version that failed.
#[tokio::test]
async fn a_state_with_other_fields_is_kept() {
    let mut e = Env::new().await;
    let text = r#"{"failed": ["sha256:f"], "later": {"a": 1}, "last_error": {"op": "check"},
        "last_apply": {"digest": "sha256:v9", "version": null, "result": "a word of later"}}"#;
    fs::write(e.dir.path().join("state.json"), text).unwrap();
    e.restart().await;
    assert_eq!(e.a.lock().st.failed, ["sha256:f"]);
    let st = e.status().await;
    assert_eq!(st.last_apply.unwrap().result, Outcome::NotBooted);
    assert_eq!(st.update.last_error.unwrap().op, "check");
}
