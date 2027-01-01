// SPDX-License-Identifier: MPL-2.0
//! SUB-002 lint: only the modules of the ADR-0136 §2 table ask
//! `Entitlements`. Everything from the "free forever" list (playback, the
//! local library, scanning, LAN sync, sources, the own server…) must not
//! depend on it, so a missing or ended subscription can never switch a free
//! feature off.
//!
//! A new seam (SUB-003…SUB-007) that needs to ask adds its crate to
//! [`ALLOWED`] together with the ADR row that names it.

use std::fs;
use std::path::{Path, PathBuf};

/// Crates that may ask, with the seam that justifies it (ADR-0136 §2).
const ALLOWED: &[(&str, &str)] = &[
    ("pa-ai", "AiProvider (ai, SUB-007)"),
    (
        "pa-away",
        "our relay for both facades (remote_relay, SUB-053)",
    ),
    ("pa-runtime", "Entitlements itself, Notifier"),
    ("pa-ffi", "facade: exposes Entitlements to the UI"),
    ("pa-frb", "facade: exposes Entitlements to the UI"),
    (
        "pa-sync",
        "SyncBackend (cloud_sync), the remote away from home (remote_control, SUB-039): \
         lan/service/away.rs only, the remote at home never asks",
    ),
    ("pa-remote", "RemoteAccess (remote_relay, SUB-006)"),
    ("pa-metadata", "ApiKeySource (provider_quota)"),
    ("pa-update", "beta_channel"),
    (
        "pa-plus-token",
        "offline check of the Kinolune+ entitlement token (SUB-024)",
    ),
    (
        "pa-server-notice",
        "push relay behind Notifier (SRV-023, push)",
    ),
];

/// Tests outside those crates that play the app and its subscription. The
/// code they test does not ask: the crate itself stays checked.
const TESTS_THAT_PLAY_THE_APP: &[(&str, &str)] = &[
    (
        "server/tests/remote_switch.rs",
        "SRV-029: the app with and without Kinolune+ comes to a real server",
    ),
    (
        "core/crates/pa-catalog/tests/own_devices.rs",
        "SUB-043: devices of one person; at home the subscription is not asked",
    ),
];

/// Crates from the "free forever" list, named so that the test fails
/// loudly if someone adds them to [`ALLOWED`].
const FREE_FOREVER: &[&str] = &[
    "pa-library",
    "pa-playback",
    "pa-scanner",
    "pa-recognition",
    "pa-sources",
    "pa-vfs",
    "pa-storage",
    "pa-offline",
    "pa-twitch",
    "pa-trakt",
];

/// Tokens that mean "asks Entitlements".
const TOKENS: &[&str] = &[
    "Entitlements",
    "EntitlementService",
    "LocalFree",
    "pa_runtime::Feature",
    "entitlements::",
];

fn repo_root() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR"))
        .ancestors()
        .nth(3)
        .expect("core/crates/pa-runtime is three levels deep")
        .to_path_buf()
}

fn rust_files(dir: &Path, out: &mut Vec<PathBuf>) {
    let Ok(entries) = fs::read_dir(dir) else {
        return;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        let name = entry.file_name();
        if name == "target" || name.to_string_lossy().starts_with('.') {
            continue;
        }
        if path.is_dir() {
            rust_files(&path, out);
        } else if path.extension().is_some_and(|e| e == "rs") {
            out.push(path);
        }
    }
}

/// Every crate dir of the workspace with its package name.
fn crates(root: &Path) -> Vec<(String, PathBuf)> {
    let mut out = Vec::new();
    for parent in ["core/crates", "tools/crates"] {
        if let Ok(entries) = fs::read_dir(root.join(parent)) {
            for entry in entries.flatten() {
                if entry.path().join("Cargo.toml").is_file() {
                    out.push((
                        entry.file_name().to_string_lossy().into_owned(),
                        entry.path(),
                    ));
                }
            }
        }
    }
    for single in ["server", "tools/recognition-eval"] {
        let dir = root.join(single);
        if dir.join("Cargo.toml").is_file() {
            out.push((single.to_string(), dir));
        }
    }
    out.sort();
    out
}

#[test]
fn only_the_adr_0136_seams_ask_entitlements() {
    let root = repo_root();
    let all = crates(&root);
    assert!(
        all.iter().any(|(name, _)| name == "pa-runtime"),
        "workspace not found from {}",
        root.display()
    );
    let mut offenders = Vec::new();
    for (name, dir) in &all {
        if ALLOWED.iter().any(|(allowed, _)| allowed == name) {
            continue;
        }
        let mut files = Vec::new();
        rust_files(dir, &mut files);
        for file in files {
            let Ok(text) = fs::read_to_string(&file) else {
                continue;
            };
            if let Some(token) = TOKENS.iter().find(|t| text.contains(*t)) {
                let rel = file.strip_prefix(&root).unwrap_or(&file);
                let slashed = rel.to_string_lossy().replace('\\', "/");
                if TESTS_THAT_PLAY_THE_APP.iter().any(|(t, _)| *t == slashed) {
                    continue;
                }
                offenders.push(format!("{} ({token})", rel.display()));
            }
        }
    }
    assert!(
        offenders.is_empty(),
        "only the ADR-0136 §2 seams may ask Entitlements; free features never do:\n{}",
        offenders.join("\n")
    );
}

#[test]
fn free_forever_crates_are_not_allowed() {
    for free in FREE_FOREVER {
        assert!(
            !ALLOWED.iter().any(|(allowed, _)| allowed == free),
            "{free} is free forever and must not ask Entitlements"
        );
    }
}
