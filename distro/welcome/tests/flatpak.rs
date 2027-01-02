// SPDX-License-Identifier: MPL-2.0
//! The real Flatpak backend against a small repository on this disk. It needs Flatpak and a
//! folder from tests/flatpak-test.sh, which also runs it:
//!   WELCOME_TEST=FOLDER cargo test --test flatpak -- --ignored
#![cfg(feature = "flatpak")]

use std::cell::RefCell;
use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::rc::Rc;
use std::time::Duration;

use kinolune_welcome::backend::{Backend, Failure};
use kinolune_welcome::flatpak::{Flatpak, user_folder};

const APP: &str = "org.kinolune.Test";

/// One test, because all of it is about one folder of one user.
#[test]
#[ignore = "needs tests/flatpak-test.sh"]
fn installs_for_the_user_without_a_password() {
    let folder = PathBuf::from(std::env::var_os("WELCOME_TEST").expect("WELCOME_TEST"));
    assert!(
        user_folder().unwrap().starts_with(&folder),
        "not the folder of the test"
    );

    let mut off = Flatpak::new("testhub").with_folder(folder.join("nothing"));
    assert!(!off.has_source());
    assert_eq!(off.install(APP, Rc::new(|_| ())), Err(Failure::Missing));

    let mut on = Flatpak::new("testhub").with_folder(folder.join("remotes.d"));
    assert!(on.has_source());
    assert!(on.installed().is_empty());

    // The server is away: a failure that is worth another try.
    let broken = Flatpak::new("gone")
        .with_folder(folder.join("remotes.d"))
        .install(APP, Rc::new(|_| ()));
    assert_eq!(broken, Err(Failure::Network));

    // What is not signed with the key of the source is not installed.
    let nokey = Flatpak::new("nokey")
        .with_folder(folder.join("remotes.d"))
        .install(APP, Rc::new(|_| ()));
    assert_eq!(nokey, Err(Failure::Other));
    assert!(on.installed().is_empty());

    let trouble = folder.join("trouble");
    std::fs::write(&trouble, "index").unwrap();
    assert_eq!(
        on.install(APP, Rc::new(|_| ())),
        Err(Failure::Network),
        "the list broke off"
    );
    std::fs::remove_file(&trouble).unwrap();

    assert_eq!(
        on.install("org.kinolune.Nowhere", Rc::new(|_| ())),
        Err(Failure::Missing)
    );

    // The connection breaks in the middle of a file: also worth another try.
    for kind in ["cut", "reset", "busy"] {
        std::fs::write(&trouble, kind).unwrap();
        assert_eq!(
            on.install(APP, Rc::new(|_| ())),
            Err(Failure::Network),
            "{kind}"
        );
        assert!(on.installed().is_empty());
    }

    // The power goes out in the middle of a file: another process, killed without a word.
    std::fs::write(&trouble, "hang").unwrap();
    let mut other = Command::new(std::env::current_exe().unwrap())
        .args(["--exact", "only_installs", "--ignored"])
        .stdout(Stdio::null())
        .spawn()
        .unwrap();
    std::thread::sleep(Duration::from_secs(2));
    assert!(
        other.try_wait().unwrap().is_none(),
        "it was to hang in the download"
    );
    other.kill().unwrap();
    other.wait().unwrap();
    std::fs::remove_file(&trouble).unwrap();
    assert!(on.installed().is_empty());

    let parts = Rc::new(RefCell::new(Vec::new()));
    let report = {
        let parts = parts.clone();
        Rc::new(move |p| parts.borrow_mut().push(p))
    };
    assert_eq!(on.install(APP, report), Ok(()));
    let parts = parts.borrow();
    assert!(!parts.is_empty(), "no progress was told");
    assert!(parts.iter().all(|p| (0.0..=1.0).contains(p)), "{parts:?}");
    assert!(
        parts.windows(2).all(|w| w[0] <= w[1]),
        "progress went back: {parts:?}"
    );

    assert!(on.installed().contains(APP));
    assert_eq!(
        on.install(APP, Rc::new(|_| ())),
        Ok(()),
        "a second time is no failure"
    );
}

/// The part of the test above that is killed.
#[test]
#[ignore = "started by the test above"]
fn only_installs() {
    let folder = PathBuf::from(std::env::var_os("WELCOME_TEST").expect("WELCOME_TEST"));
    let _ = Flatpak::new("testhub")
        .with_folder(folder.join("remotes.d"))
        .install(APP, Rc::new(|_| ()));
}
