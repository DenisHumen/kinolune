// SPDX-License-Identifier: MPL-2.0
//! TV-011: profiles, the parent PIN and the library status through
//! `CoreLibraryBrowser`, with the core's rules (LIB-012, ADR-0055
//! amendment, BUG-082): a kid profile is entered without its own PIN,
//! leaving it needs the parent PIN, a missing PIN is not counted as a try,
//! and the wrong-PIN backoff locks every pad.

use pa_catalog::{Catalog, ProfileSettings};
use pa_ffi::{CoreLibraryBrowser, LibraryProfile, ProfileError};

const PARENT_PIN: &str = "2468";
const KID_PIN: &str = "1111";

struct Household {
    _dir: tempfile::TempDir,
    path: String,
    media: std::path::PathBuf,
}

/// The default profile with the parent PIN, an adult without a PIN ("Sam")
/// and a kid profile with its own PIN and a folder white list; one local
/// source. Set up with the catalog, as the phone app does; the TV only
/// reads.
fn household() -> Household {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("kinolune-core.db");
    let media = dir.path().join("media");
    std::fs::create_dir_all(&media).unwrap();
    let cat = Catalog::open(&path).unwrap();
    let default = cat.profiles().unwrap()[0].id;
    cat.set_profile_pin(default, Some(PARENT_PIN), None)
        .unwrap();
    cat.create_profile(
        &ProfileSettings {
            name: "Sam".into(),
            avatar: Some("3".into()),
            ..ProfileSettings::default()
        },
        None,
    )
    .unwrap();
    let kid = cat
        .create_profile(
            &ProfileSettings {
                name: "Kid".into(),
                avatar: Some("5".into()),
                is_kid: true,
                max_age: Some(12),
                hide_unrated: true,
                restrict_folders: true,
                ..ProfileSettings::default()
            },
            None,
        )
        .unwrap();
    cat.set_profile_pin(kid.id, Some(KID_PIN), None).unwrap();
    cat.add_source(None, "local", "Media", &media.to_string_lossy(), None)
        .unwrap();
    drop(cat);
    Household {
        _dir: dir,
        path: path.to_string_lossy().into_owned(),
        media,
    }
}

fn browser(h: &Household) -> std::sync::Arc<CoreLibraryBrowser> {
    CoreLibraryBrowser::open(h.path.clone()).unwrap()
}

fn named<'a>(profiles: &'a [LibraryProfile], name: &str) -> &'a LibraryProfile {
    profiles.iter().find(|p| p.name == name).unwrap()
}

#[test]
fn profiles_are_listed_with_their_roles() {
    let h = household();
    let lib = browser(&h);
    let profiles = lib.profiles().unwrap();
    assert_eq!(profiles.len(), 3);
    let parent = &profiles[0];
    assert!(parent.parent && parent.has_pin && !parent.supervised);
    let sam = named(&profiles, "Sam");
    assert!(!sam.parent && !sam.has_pin && !sam.supervised);
    assert_eq!(sam.avatar.as_deref(), Some("3"));
    let kid = named(&profiles, "Kid");
    assert!(kid.is_kid && kid.supervised && kid.has_pin && !kid.parent);
    assert_eq!(kid.max_age, Some(12));
    assert!(lib.has_parent_pin().unwrap());
    assert_eq!(lib.active_profile().unwrap().id, parent.id);
}

#[test]
fn a_kid_profile_is_entered_without_its_pin_and_left_only_with_the_parent_pin() {
    let h = household();
    let lib = browser(&h);
    let profiles = lib.profiles().unwrap();
    let kid = named(&profiles, "Kid").id;
    let sam = named(&profiles, "Sam").id;

    // BUG-082: in without the kid's own PIN.
    assert_eq!(lib.switch_profile(kid, None, None).unwrap().id, kid);

    // Out only with the parent PIN; asking is not a wrong try.
    assert!(matches!(
        lib.switch_profile(sam, None, None),
        Err(ProfileError::ParentPinNeeded)
    ));
    assert!(matches!(
        lib.switch_profile(sam, None, Some("forged".into())),
        Err(ProfileError::ParentPinNeeded)
    ));
    assert_eq!(lib.pin_attempts().unwrap().failures, 0);
    assert!(!lib.parent_authorized(None).unwrap());

    let wrong = lib.verify_parent_pin("0000".into()).unwrap();
    assert!(!wrong.ok && wrong.parent_token.is_none());
    assert_eq!(wrong.failures, 1);
    // The kid's own PIN is not a parent PIN.
    assert!(!lib.verify_parent_pin(KID_PIN.into()).unwrap().ok);

    let right = lib.verify_parent_pin(PARENT_PIN.into()).unwrap();
    assert!(right.ok);
    let token = right.parent_token.unwrap();
    assert!(lib.parent_authorized(Some(token.clone())).unwrap());
    assert_eq!(
        lib.switch_profile(sam, None, Some(token.clone()))
            .unwrap()
            .id,
        sam
    );
    // Switching ended the parent session.
    assert_eq!(lib.active_profile().unwrap().id, sam);
    assert!(
        lib.parent_authorized(None).unwrap(),
        "an adult needs no token"
    );
}

#[test]
fn the_parent_profile_asks_its_own_pin_and_a_missing_pin_is_not_a_try() {
    let h = household();
    let lib = browser(&h);
    let profiles = lib.profiles().unwrap();
    let parent = profiles[0].id;
    let kid = named(&profiles, "Kid").id;
    lib.switch_profile(kid, None, None).unwrap();

    // The parent's own profile: no token needed, its PIN is.
    assert!(matches!(
        lib.switch_profile(parent, None, None),
        Err(ProfileError::WrongPin)
    ));
    assert_eq!(lib.pin_attempts().unwrap().failures, 0);
    assert!(matches!(
        lib.switch_profile(parent, Some("9999".into()), None),
        Err(ProfileError::WrongPin)
    ));
    assert_eq!(lib.pin_attempts().unwrap().failures, 1);
    let back = lib
        .switch_profile(parent, Some(PARENT_PIN.into()), None)
        .unwrap();
    assert!(back.parent);
    assert_eq!(lib.pin_attempts().unwrap().failures, 0);
}

#[test]
fn wrong_pins_lock_every_pad() {
    let h = household();
    let lib = browser(&h);
    let parent = lib.profiles().unwrap()[0].id;
    let sam = named(&lib.profiles().unwrap(), "Sam").id;
    lib.switch_profile(sam, None, None).unwrap();
    for _ in 0..5 {
        assert!(!lib.verify_parent_pin("0000".into()).unwrap().ok);
    }
    let state = lib.pin_attempts().unwrap();
    assert!(state.locked, "{state:?}");
    let until = state.locked_until_ms.unwrap();
    // While locked even the right PIN is not checked, on any pad.
    let check = lib.verify_parent_pin(PARENT_PIN.into()).unwrap();
    assert!(check.locked && !check.ok);
    assert!(matches!(
        lib.switch_profile(parent, Some(PARENT_PIN.into()), None),
        Err(ProfileError::Locked { until_ms }) if until_ms == until
    ));
    // The backoff lives in the database: a new browser sees it.
    drop(lib);
    assert!(browser(&h).pin_attempts().unwrap().locked);
}

#[test]
fn app_lock_takes_the_profile_pin_or_a_parent_pin() {
    let h = household();
    let lib = browser(&h);
    let kid = named(&lib.profiles().unwrap(), "Kid").id;
    lib.switch_profile(kid, None, None).unwrap();
    assert!(
        lib.verify_profile_pin(kid, KID_PIN.into(), true)
            .unwrap()
            .ok
    );
    let parent = lib
        .verify_profile_pin(kid, PARENT_PIN.into(), true)
        .unwrap();
    assert!(parent.ok && parent.parent_token.is_some());
    assert!(!lib.verify_profile_pin(kid, "5555".into(), true).unwrap().ok);
    lib.end_parent_session();
    assert!(!lib.parent_authorized(parent.parent_token).unwrap());
}

#[test]
fn status_shows_the_database_and_the_sources_the_profile_sees() {
    let h = household();
    let lib = browser(&h);
    let status = lib.status().unwrap();
    assert_eq!(status.database_path, h.path);
    assert_eq!((status.movies, status.shows), (0, 0));
    assert_eq!(status.sources.len(), 1);
    let source = &status.sources[0];
    assert_eq!(source.name, "Media");
    assert_eq!(source.kind, "local");
    assert!(source.uri.starts_with("file://"), "{}", source.uri);
    assert!(source.uri.ends_with("/media") || source.uri.ends_with("/media/"));
    assert!(h.media.exists());
    assert_eq!(source.last_scan_started_at_ms, None);
    assert_eq!(source.last_error, None);

    // The kid's folder white list is empty: no source for it.
    let kid = named(&lib.profiles().unwrap(), "Kid").id;
    lib.switch_profile(kid, None, None).unwrap();
    assert!(lib.status().unwrap().sources.is_empty());
}

#[test]
fn unknown_profiles_are_not_found() {
    let h = household();
    let lib = browser(&h);
    assert!(matches!(
        lib.switch_profile(9999, None, None),
        Err(ProfileError::NotFound)
    ));
}
