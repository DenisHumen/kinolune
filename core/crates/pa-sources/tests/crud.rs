// SPDX-License-Identifier: MPL-2.0
//! CRUD of sources (NET-011 "done when": CRUD tests).

use std::sync::Arc;

use pa_secrets::{Backend, MemoryStore, SecretError, SecretKey, SecretStore, SecretString};
use pa_sources::{
    Error, NewSource, PasswordChange, SmbEncryption, SmbVersion, SourceKind, SourceManager,
    SourceOptions, SourceUpdate,
};

fn manager() -> (SourceManager, Arc<MemoryStore>) {
    let secrets = Arc::new(MemoryStore::new());
    let m = SourceManager::new(pa_library::open_in_memory().unwrap(), secrets.clone());
    (m, secrets)
}

fn secret(store: &MemoryStore, key: &SecretKey) -> Option<String> {
    store.get(key).unwrap().map(|s| s.expose().to_owned())
}

fn only_key(store: &MemoryStore) -> SecretKey {
    let keys = store.keys();
    assert_eq!(keys.len(), 1, "{keys:?}");
    keys[0].clone()
}

#[test]
fn create_get_list() {
    let (m, secrets) = manager();
    let local = m
        .create(NewSource::new(SourceKind::Local, "Films", "/mnt/My Films"))
        .unwrap();
    assert_eq!(local.kind, SourceKind::Local);
    assert_eq!(local.uri, "file:///mnt/My%20Films");
    assert!(!local.has_password && local.username.is_none());
    assert!(local.scan_into_library && local.auto_scan && local.enabled);
    assert_eq!(local.status, Default::default());

    let options = SourceOptions {
        smb_domain: Some("WORKGROUP".into()),
        smb_version: SmbVersion::Smb3,
        smb_signing_required: true,
        smb_encryption: SmbEncryption::Required,
        ..Default::default()
    };
    let mut new = NewSource::new(SourceKind::Smb, " NAS ", "smb://nas.local/media/Movies/")
        .with_login("anna", SecretString::new("hunter2-smb"))
        .with_options(options.clone());
    new.auto_scan = false;
    let smb = m.create(new).unwrap();
    assert_eq!(smb.name, "NAS");
    assert_eq!(smb.uri, "smb://nas.local/media/Movies");
    assert_eq!(smb.username.as_deref(), Some("anna"));
    assert!(smb.has_password);
    assert_eq!(smb.options, options);
    assert!(!smb.auto_scan && !smb.wants_auto_scan());
    assert_eq!(
        secret(&secrets, &only_key(&secrets)).as_deref(),
        Some("hunter2-smb")
    );

    let dav = m
        .create(NewSource::new(
            SourceKind::WebDav,
            "Cloud",
            "davs://cloud.example/dav/",
        ))
        .unwrap();
    assert_eq!(dav.uri, "https://cloud.example/dav/");

    assert_eq!(m.get(smb.id).unwrap(), smb);
    let list = m.list().unwrap();
    assert_eq!(
        list.iter().map(|s| s.id).collect::<Vec<_>>(),
        [local.id, smb.id, dav.id]
    );
    assert!(list[0].position < list[1].position && list[1].position < list[2].position);
    assert_eq!(
        m.auto_scan_sources()
            .unwrap()
            .iter()
            .map(|s| s.id)
            .collect::<Vec<_>>(),
        [local.id, dav.id]
    );
}

#[test]
fn update_settings_and_password() {
    let (m, secrets) = manager();
    let s = m
        .create(
            NewSource::new(SourceKind::WebDav, "Cloud", "https://cloud.example/dav/")
                .with_login("anna", SecretString::new("first-pass")),
        )
        .unwrap();
    let first_key = only_key(&secrets);

    // Settings only: the password stays.
    let s = m
        .update(
            s.id,
            SourceUpdate {
                name: Some("Home cloud".into()),
                address: Some("webdavs://cloud.example/remote.php/dav/".into()),
                scan_into_library: Some(false),
                options: Some(SourceOptions {
                    timeout_secs: Some(15),
                    ..Default::default()
                }),
                ..Default::default()
            },
        )
        .unwrap();
    assert_eq!(s.name, "Home cloud");
    assert_eq!(s.uri, "https://cloud.example/remote.php/dav/");
    assert!(!s.scan_into_library && s.has_password);
    assert_eq!(s.options.timeout_secs, Some(15));
    assert!(s.updated_at_ms.is_some());
    assert_eq!(only_key(&secrets), first_key);

    // New password: new key, the old secret is gone.
    let s = m
        .update(
            s.id,
            SourceUpdate {
                password: PasswordChange::Set(SecretString::new("second-pass")),
                ..Default::default()
            },
        )
        .unwrap();
    let second_key = only_key(&secrets);
    assert_ne!(second_key, first_key);
    assert_eq!(
        secret(&secrets, &second_key).as_deref(),
        Some("second-pass")
    );
    assert!(s.has_password);

    // Anonymous: user and password removed.
    let s = m
        .update(
            s.id,
            SourceUpdate {
                username: Some(None),
                password: PasswordChange::Clear,
                ..Default::default()
            },
        )
        .unwrap();
    assert!(!s.has_password && s.username.is_none());
    assert!(secrets.keys().is_empty());
}

#[test]
fn delete_removes_row_and_secret() {
    let (m, secrets) = manager();
    let s = m
        .create(
            NewSource::new(SourceKind::Smb, "NAS", "smb://nas/media")
                .with_login("anna", SecretString::new("hunter2-smb")),
        )
        .unwrap();
    m.delete(s.id).unwrap();
    assert!(matches!(m.get(s.id), Err(Error::NotFound(id)) if id == s.id));
    assert!(m.list().unwrap().is_empty());
    assert!(secrets.keys().is_empty());
    assert!(matches!(m.delete(s.id), Err(Error::NotFound(_))));
    assert!(matches!(
        m.update(s.id, SourceUpdate::default()),
        Err(Error::NotFound(_))
    ));
}

#[test]
fn invalid_input_is_refused() {
    let (m, secrets) = manager();
    let bad = [
        NewSource::new(SourceKind::Local, "", "/mnt"),
        NewSource::new(SourceKind::Local, "Rel", "relative/path"),
        NewSource::new(SourceKind::Local, "Login", "/mnt").with_login("a", "b".into()),
        NewSource::new(SourceKind::Smb, "No share", "smb://nas"),
        NewSource::new(SourceKind::WebDav, "Ftp", "ftp://nas/"),
        NewSource::new(SourceKind::WebDav, "Pin", "https://nas/").with_options(SourceOptions {
            tls_pin: Some("sha256:nope".into()),
            ..Default::default()
        }),
        NewSource::new(SourceKind::Sftp, "Scheme", "ftp://nas/"),
        NewSource::new(SourceKind::Ftp, "Scheme", "sftp://nas/"),
        NewSource::new(SourceKind::Nfs, "Scheme", "smb://nas/media"),
        NewSource::new(SourceKind::Nfs, "Name", "nfs://nas/media").with_login("anna", "".into()),
        NewSource::new(SourceKind::Nfs, "Password", "nfs://nas/media")
            .with_login("1000", "pw".into()),
        NewSource::new(SourceKind::Sftp, "Key", "sftp://nas/").with_options(SourceOptions {
            ssh_host_key: Some("not a key".into()),
            ..Default::default()
        }),
    ];
    for new in bad {
        let name = new.name.clone();
        assert!(
            matches!(m.create(new), Err(Error::Invalid(_))),
            "{name} accepted"
        );
    }
    assert!(m.list().unwrap().is_empty());
    assert!(secrets.keys().is_empty());

    let s = m
        .create(NewSource::new(SourceKind::Local, "Films", "/mnt"))
        .unwrap();
    assert!(matches!(
        m.update(
            s.id,
            SourceUpdate {
                password: PasswordChange::Set("x".into()),
                ..Default::default()
            }
        ),
        Err(Error::Invalid(_))
    ));
}

/// A keychain that refuses to store anything (locked, cancelled prompt).
#[derive(Debug)]
struct LockedStore;

impl SecretStore for LockedStore {
    fn get(&self, _: &SecretKey) -> pa_secrets::Result<Option<SecretString>> {
        Err(SecretError::Locked("test".into()))
    }
    fn set(&self, _: &SecretKey, _: &SecretString) -> pa_secrets::Result<()> {
        Err(SecretError::Locked("test".into()))
    }
    fn delete(&self, _: &SecretKey) -> pa_secrets::Result<bool> {
        Err(SecretError::Locked("test".into()))
    }
    fn backend(&self) -> Backend {
        Backend::Memory
    }
}

#[test]
fn failed_secret_store_adds_nothing() {
    let m = SourceManager::new(pa_library::open_in_memory().unwrap(), Arc::new(LockedStore));
    let result = m.create(
        NewSource::new(SourceKind::Smb, "NAS", "smb://nas/media")
            .with_login("anna", SecretString::new("hunter2-smb")),
    );
    assert!(matches!(result, Err(Error::Secrets(_))), "{result:?}");
    assert!(m.list().unwrap().is_empty());
    // Without a password the store is not needed.
    m.create(NewSource::new(SourceKind::Smb, "Guest", "smb://nas/public"))
        .unwrap();
}

#[test]
fn scan_status_is_recorded() {
    let (m, _) = manager();
    let s = m
        .create(NewSource::new(SourceKind::Local, "Films", "/mnt"))
        .unwrap();
    m.record_scan_started(s.id).unwrap();
    let status = m.get(s.id).unwrap().status;
    assert!(status.is_scanning() && status.last_scan_started_at_ms.is_some());
    m.record_scan_finished(s.id, Some("read failed: password=oops"))
        .unwrap();
    let status = m.get(s.id).unwrap().status;
    assert!(!status.is_scanning());
    assert_eq!(
        status.last_error.as_deref(),
        Some("read failed: password=***")
    );
    assert!(status.last_error_at_ms.is_some());
    assert!(matches!(
        m.record_scan_started(999),
        Err(Error::NotFound(999))
    ));
}

#[test]
fn sftp_host_key_is_kept_and_reset_with_the_address() {
    let (m, _) = manager();
    let key = "ssh-ed25519 SHA256:0123456789abcdefghijklmnopqrstuvwxyzABCDEFG";
    let s = m
        .create(
            NewSource::new(SourceKind::Sftp, "Box", "sftp://nas/srv").with_options(SourceOptions {
                ssh_host_key: Some(key.into()),
                ..Default::default()
            }),
        )
        .unwrap();
    assert_eq!(s.uri, "sftp://nas/srv");
    assert_eq!(s.options.ssh_host_key.as_deref(), Some(key));
    // Same server: the key stays.
    let renamed = m
        .update(
            s.id,
            SourceUpdate {
                name: Some("Box 2".into()),
                address: Some("sftp://nas/srv".into()),
                ..Default::default()
            },
        )
        .unwrap();
    assert_eq!(renamed.options.ssh_host_key.as_deref(), Some(key));
    // Another server: learned again on the next connect.
    let moved = m
        .update(
            s.id,
            SourceUpdate {
                address: Some("sftp://other-nas/srv".into()),
                ..Default::default()
            },
        )
        .unwrap();
    assert_eq!(moved.options.ssh_host_key, None);
}

/// BUG-363: the scan of a source leaves out a source inside its folder, so it
/// is owed a new one when the inner source goes, moves or is turned off.
#[test]
fn a_change_of_a_nested_source_owes_the_outer_one_a_scan() {
    let (m, _) = manager();
    let add = |path: &str| {
        let id = m
            .create(NewSource::new(SourceKind::Local, path, path))
            .unwrap()
            .id;
        m.record_scan_started(id).unwrap();
        m.record_scan_finished(id, None).unwrap();
        id
    };
    let outer = add("/mnt/app");
    let other = add("/mnt/ap");
    let inner = add("/mnt/app/My Films");
    let owed = |id: i64| {
        let status = m.get(id).unwrap().status;
        let owed = status.last_scan_finished_at_ms.is_none();
        m.record_scan_finished(id, None).unwrap();
        owed
    };
    let rename = SourceUpdate {
        name: Some("Films".into()),
        ..Default::default()
    };
    m.update(inner, rename).unwrap();
    assert!(!owed(outer), "a new name changes nothing");

    let browse = SourceUpdate {
        scan_into_library: Some(false),
        ..Default::default()
    };
    m.update(inner, browse).unwrap();
    assert!(owed(outer) && !owed(other));

    let away = SourceUpdate {
        address: Some("/mnt/else".into()),
        ..Default::default()
    };
    m.update(inner, away).unwrap();
    assert!(owed(outer) && !owed(other));

    m.delete(inner).unwrap();
    assert!(!owed(outer), "it was not in the folder any more");
    let inner = add("/mnt/app/Films");
    m.delete(inner).unwrap();
    assert!(owed(outer) && !owed(other));
}

/// BUG-474: "Add files to the library" turned off takes the files of the
/// source out of the library at once, and nobody else's.
#[test]
fn files_leave_the_library_with_the_setting() {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("library.db");
    let conn = pa_library::open(&db).unwrap();
    let m = SourceManager::new(pa_library::open(&db).unwrap(), Arc::new(MemoryStore::new()));
    let add = |uri: &str| {
        let s = m
            .create(NewSource::new(SourceKind::Local, "Films", uri))
            .unwrap();
        conn.execute(
            "INSERT INTO files (source_id, path, size_bytes, added_at_ms)
             VALUES (?1, 'a.mkv', 1, 0)",
            [s.id],
        )
        .unwrap();
        s.id
    };
    let (films, other) = (add("/mnt/films"), add("/mnt/other"));
    let shown = |id: i64| -> bool {
        conn.query_row(
            "SELECT missing_since_ms IS NULL FROM files WHERE source_id = ?1",
            [id],
            |r| r.get(0),
        )
        .unwrap()
    };

    let rename = SourceUpdate {
        name: Some("Cinema".into()),
        ..Default::default()
    };
    m.update(films, rename).unwrap();
    assert!(shown(films));

    let browse = SourceUpdate {
        scan_into_library: Some(false),
        ..Default::default()
    };
    m.update(films, browse).unwrap();
    assert!(!shown(films) && shown(other));
}
