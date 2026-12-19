// SPDX-License-Identifier: MPL-2.0
//! LIB-030 (1): the settings the durability of writes rests on, as the
//! library connection has them (`Catalog::db_settings`). The same check
//! runs on Android, iOS and desktops in
//! `pa_core/example/integration_test/db_durability_test.dart`.

use pa_catalog::Catalog;
use pa_model::MediaKey;

#[test]
fn a_library_writes_through_a_log_with_checkpoints() {
    let dir = tempfile::tempdir().unwrap();
    let catalog = Catalog::open(dir.path().join("library.db")).unwrap();
    let s = catalog.db_settings().unwrap();
    assert_eq!(s.journal_mode, "wal");
    assert_eq!(s.synchronous, 1, "NORMAL outside durable writes");
    assert!(s.wal_autocheckpoint > 0, "{s:?}");
    assert!(
        s.checkpoint_fullfsync,
        "checkpoints use F_FULLFSYNC on Apple"
    );
    assert!(
        !s.fullfsync,
        "only durable writes pay F_FULLFSYNC per commit"
    );
    assert!(!s.sqlite_version.is_empty());

    // A progress save runs on FULL (`pa_library::durably`, tested there)
    // and leaves the connection on NORMAL.
    let vod = MediaKey::TwitchVod {
        video_id: "2001".to_owned(),
    };
    catalog
        .save_key_progress(&vod, 600_000, 3_600_000, 1_763_000_000_000, false)
        .unwrap();
    assert_eq!(catalog.db_settings().unwrap(), s);
}
