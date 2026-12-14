// SPDX-License-Identifier: MPL-2.0
//! SYNC-021 done-when (core): interface settings of a profile written as
//! `setting.set` on two replicas converge to the last edit after the
//! replicas exchange their ops in any order; a setting outside the
//! whitelist is neither recorded nor applied; profiles keep their own
//! values.

use std::time::Duration;

use pa_catalog::Catalog;
use pa_sync::{Op, OpBody, ui_settings};

const DIM: &str = "library_dim_watched";

struct Device {
    _dir: tempfile::TempDir,
    cat: Catalog,
}

fn device(id: &str) -> Device {
    let dir = tempfile::tempdir().unwrap();
    let cat = Catalog::open(dir.path().join("library.db")).unwrap();
    cat.enable_sync(id).unwrap();
    Device { _dir: dir, cat }
}

/// The device's queued `setting.set` ops (enabling sync also queues its
/// profile), acknowledged.
fn outbox(d: &Device) -> Vec<Op> {
    let ops = d.cat.pending_ops(100).unwrap();
    for op in &ops {
        d.cat.ack_op(op.op_id).unwrap();
    }
    ops.into_iter()
        .filter(|op| matches!(op.body, OpBody::Setting { .. }))
        .collect()
}

fn value(d: &Device, profile: &str, name: &str) -> Option<Option<String>> {
    d.cat
        .ui_settings(profile)
        .unwrap()
        .into_iter()
        .find(|(n, _)| n == name)
        .map(|(_, v)| v)
}

fn tick() {
    // Distinct wall clocks: "last" is the later edit, not a tie-break.
    std::thread::sleep(Duration::from_millis(5));
}

#[test]
fn two_replicas_converge_to_the_last_edit() {
    let phone = device("phone");
    let tv = device("tv");
    outbox(&phone);
    outbox(&tv);

    // Offline on both: the phone turns dimming off, later the TV on again
    // and the phone turns "hide spoilers" on.
    assert!(
        phone
            .cat
            .record_ui_setting("default", DIM, Some("false"))
            .unwrap()
    );
    tick();
    assert!(tv.cat.record_ui_setting("default", DIM, None).unwrap());
    tick();
    phone
        .cat
        .record_ui_setting("default", "library_hide_spoilers", Some("true"))
        .unwrap();

    let from_phone = outbox(&phone);
    let from_tv = outbox(&tv);
    assert_eq!(from_phone.len(), 2);
    assert_eq!(from_tv.len(), 1);
    // The TV hears the phone's older dimming edit after its own newer one:
    // it keeps its own. The phone takes the TV's newer edit.
    for op in &from_phone {
        tv.cat.apply_remote(op).unwrap();
    }
    for op in from_tv.iter().rev() {
        assert!(phone.cat.apply_remote(op).unwrap());
    }
    // Duplicates change nothing.
    for op in &from_tv {
        assert!(!phone.cat.apply_remote(op).unwrap());
    }

    for d in [&phone, &tv] {
        assert_eq!(value(d, "default", DIM), Some(None), "the default wins");
        assert_eq!(
            value(d, "default", "library_hide_spoilers"),
            Some(Some("true".into()))
        );
    }
    assert_eq!(
        phone.cat.ui_settings("default").unwrap(),
        tv.cat.ui_settings("default").unwrap()
    );

    // Later the TV changes dimming again: the phone follows.
    tick();
    tv.cat
        .record_ui_setting("default", DIM, Some("false"))
        .unwrap();
    for op in outbox(&tv) {
        assert!(phone.cat.apply_remote(&op).unwrap());
    }
    assert_eq!(value(&phone, "default", DIM), Some(Some("false".into())));
}

#[test]
fn settings_are_per_profile() {
    let phone = device("phone");
    let tv = device("tv");
    phone
        .cat
        .record_ui_setting("kid", DIM, Some("false"))
        .unwrap();
    phone
        .cat
        .record_ui_setting("default", "ui_locale", Some("uk"))
        .unwrap();
    for op in outbox(&phone) {
        tv.cat.apply_remote(&op).unwrap();
    }
    assert_eq!(value(&tv, "kid", DIM), Some(Some("false".into())));
    assert_eq!(value(&tv, "default", DIM), None);
    assert_eq!(value(&tv, "default", "ui_locale"), Some(Some("uk".into())));
    assert_eq!(value(&tv, "kid", "ui_locale"), None);
}

#[test]
fn a_setting_outside_the_whitelist_is_rejected() {
    let phone = device("phone");
    let tv = device("tv");
    // Not recorded: no op leaves the device.
    assert!(
        phone
            .cat
            .record_ui_setting("default", "player_engine", Some("mpv"))
            .is_err()
    );
    assert!(
        phone
            .cat
            .record_ui_setting("default", "window_size", Some("1280x720"))
            .is_err()
    );
    assert!(outbox(&phone).is_empty());

    // Received (a forged or newer peer): valid on the wire, not applied.
    let mut clock = pa_sync::Replica::new("forged").unwrap();
    let conn = pa_library::open_in_memory().unwrap();
    for key in ["ui/default/player_engine", "ui/default/library_folders"] {
        let op = clock
            .record(
                &conn,
                OpBody::Setting {
                    key: key.into(),
                    value: Some("\"x\"".into()),
                },
                1_765_000_000_000,
            )
            .unwrap();
        assert!(!tv.cat.apply_remote(&op).unwrap(), "{key}");
    }
    assert!(tv.cat.ui_settings("default").unwrap().is_empty());
    // A whitelisted one from the same peer is applied.
    let ok = clock
        .record(
            &conn,
            ui_settings::set_op("default", DIM, Some("false")).unwrap(),
            1_765_000_000_001,
        )
        .unwrap();
    assert!(tv.cat.apply_remote(&ok).unwrap());
    assert_eq!(value(&tv, "default", DIM), Some(Some("false".into())));
}

#[test]
fn nothing_is_recorded_without_a_family() {
    let dir = tempfile::tempdir().unwrap();
    let cat = Catalog::open(dir.path().join("library.db")).unwrap();
    assert!(
        !cat.record_ui_setting("default", DIM, Some("false"))
            .unwrap()
    );
    assert!(cat.ui_settings("default").unwrap().is_empty());
    assert!(
        cat.record_ui_setting("default", "player_engine", None)
            .is_err()
    );
}
