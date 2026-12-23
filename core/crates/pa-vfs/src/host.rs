// SPDX-License-Identifier: MPL-2.0
//! Host (OS) paths of local sources (BUG-022).
//!
//! The library stores a local source root as a `file://` URI, which always
//! uses `/` (`file:///C:/Users/me/Movies`), and the files under it as a
//! [`VfsPath`](crate::VfsPath) (`/Films/Dune.mkv`). Neither is a Windows
//! path: `PathBuf::from("C:/Users/me/Movies").join("Films/Dune.mkv")` gives
//! `C:/Users/me/Movies\Films/Dune.mkv`. The OS opens it, but the user sees
//! three kinds of separators. These helpers turn the stored forms into one
//! native path (`C:\Users\me\Movies\Films\Dune.mkv` on Windows, unchanged
//! elsewhere). The stored forms stay as they are: nothing is migrated.
//!
//! The `*_for` functions take the platform as an argument, so the Windows
//! rules are tested on every OS.

use std::path::{Path, PathBuf};

/// Whether this build runs on Windows: the platform the host paths are for.
const WINDOWS: bool = cfg!(windows);

/// `path` with the separators of the platform: on Windows every `/` becomes
/// `\`; elsewhere `path` is returned as is (`\` is a valid name character
/// there).
#[must_use]
pub fn native_separators_for(path: &str, windows: bool) -> String {
    if windows {
        path.replace('/', "\\")
    } else {
        path.to_owned()
    }
}

/// [`native_separators_for`] this platform.
#[must_use]
pub fn native_separators(path: &str) -> String {
    native_separators_for(path, WINDOWS)
}

/// A host path from a stored string (a decoded `file://` URI, a folder
/// setting): with native separators, see [`native_separators`].
#[must_use]
pub fn host_path(stored: &str) -> PathBuf {
    PathBuf::from(native_separators(stored))
}

/// `path` with native separators (a no-op outside Windows and for a path
/// that has none to fix).
#[must_use]
pub fn native(path: PathBuf) -> PathBuf {
    if !WINDOWS {
        return path;
    }
    match path.to_str() {
        Some(s) if s.contains('/') => host_path(s),
        _ => path,
    }
}

/// `rel`, a `/`-separated path relative to a root (a `VfsPath` with or
/// without the leading `/`, an offline copy's folder), joined to the host
/// path `root` one name at a time, so every separator is native. Empty
/// names (`//`, a leading or trailing `/`) are skipped. Only `/` separates
/// names of `rel`: a backslash is a valid name character outside Windows.
#[must_use]
pub fn join_relative(root: &Path, rel: &str) -> PathBuf {
    let mut out = native(root.to_path_buf());
    for name in rel.split('/').filter(|n| !n.is_empty()) {
        out.push(name);
    }
    out
}

/// [`join_relative`] as a string for the given platform, for tests and
/// display: the root's separators are made native and the names of `rel`
/// are appended with the platform's separator.
#[must_use]
pub fn join_relative_for(root: &str, rel: &str, windows: bool) -> String {
    let sep = if windows { '\\' } else { '/' };
    let mut out = native_separators_for(root, windows);
    for name in rel.split('/').filter(|n| !n.is_empty()) {
        if !out.ends_with(sep) {
            out.push(sep);
        }
        out.push_str(name);
    }
    out
}

/// `rel`, a `/`-separated path of a source, with every name turned into
/// one that any disk takes (BUG-234): a Linux NAS or a cloud may hold
/// `Who Framed Roger Rabbit?`, which Windows, exFAT and FAT refuse. A
/// name that is fine stays as it is. In others the forbidden characters
/// become `_` and a hash of the real name is added, so two names never
/// meet in one file. The result is the same on every platform and must not
/// change between versions: offline copies are found by it.
#[must_use]
pub fn portable_relative(rel: &str) -> String {
    rel.split('/')
        .map(portable_name)
        .collect::<Vec<_>>()
        .join("/")
}

/// One name of [`portable_relative`].
fn portable_name(name: &str) -> String {
    let forbidden =
        |c: char| c.is_control() || matches!(c, '<' | '>' | ':' | '"' | '|' | '?' | '*' | '\\');
    // `CON`, `nul.txt`, `Com1.mkv`: devices of Windows, whatever follows
    // the first dot.
    let device = name.split('.').next().unwrap_or(name).trim_end();
    let device = device.to_ascii_uppercase();
    let reserved = matches!(device.as_str(), "CON" | "PRN" | "AUX" | "NUL")
        || ["COM", "LPT"].iter().any(|d| {
            device
                .strip_prefix(d)
                .is_some_and(|n| matches!(n.as_bytes(), [b'1'..=b'9']))
        });
    if !reserved && !name.ends_with(['.', ' ']) && !name.contains(forbidden) {
        return name.to_owned();
    }
    // FNV-1a, 32 bits.
    let hash = name.bytes().fold(0x811c_9dc5_u32, |h, b| {
        (h ^ u32::from(b)).wrapping_mul(0x0100_0193)
    });
    let clean = name.replace(forbidden, "_");
    let clean = clean.trim_end_matches(['.', ' ']);
    // The extension stays last.
    let (stem, ext) = match clean.rfind('.') {
        Some(i) if i > 0 && clean.len() - i <= 10 => clean.split_at(i),
        _ => (clean, ""),
    };
    // Room for the hash and `.part` within the 255 bytes of a name.
    let mut end = stem.len().min(220);
    while !stem.is_char_boundary(end) {
        end -= 1;
    }
    // Out of the devices for good, whatever a system makes of `CON~…`.
    let lead = if reserved { "_" } else { "" };
    format!("{lead}{}~{hash:08x}{ext}", &stem[..end])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn windows_root_gets_backslashes() {
        assert_eq!(
            native_separators_for("C:/Users/me/library", true),
            r"C:\Users\me\library"
        );
        assert_eq!(
            native_separators_for(r"C:\Users\me/Kinolune/downloads/offline", true),
            r"C:\Users\me\Kinolune\downloads\offline"
        );
        // UNC share mounted as a local folder.
        assert_eq!(
            native_separators_for("//nas/media/Films", true),
            r"\\nas\media\Films"
        );
    }

    #[test]
    fn posix_paths_are_untouched() {
        for p in ["/home/me/Фильмы", "/srv/a\\b", "/"] {
            assert_eq!(native_separators_for(p, false), p);
        }
    }

    #[test]
    fn file_of_a_windows_source_has_one_separator() {
        // The QA-017 path: root from `file:///C:/Users/me/library`, the
        // file's `VfsPath`.
        assert_eq!(
            join_relative_for(
                "C:/Users/me/library",
                "/Movies/Charge (2022)/Charge (2022) - part1.mkv",
                true
            ),
            r"C:\Users\me\library\Movies\Charge (2022)\Charge (2022) - part1.mkv"
        );
        assert_eq!(
            join_relative_for(r"C:\", "Movies/a.mkv", true),
            r"C:\Movies\a.mkv"
        );
        assert_eq!(join_relative_for("C:/lib", "", true), r"C:\lib");
    }

    #[test]
    fn file_of_a_posix_source() {
        assert_eq!(
            join_relative_for("/srv/media", "Movies//Dune (2021)/Dune.mkv", false),
            "/srv/media/Movies/Dune (2021)/Dune.mkv"
        );
        assert_eq!(join_relative_for("/", "/a.mkv", false), "/a.mkv");
        assert_eq!(
            join_relative(Path::new("/srv/media"), "/Movies/Dune.mkv"),
            if WINDOWS {
                PathBuf::from(r"\srv\media\Movies\Dune.mkv")
            } else {
                PathBuf::from("/srv/media/Movies/Dune.mkv")
            }
        );
    }

    #[test]
    fn portable_names() {
        // A name every disk takes is not touched.
        for p in [
            "/Movies/Dune (2021)/Дюна 100%.mkv",
            "Films #1/.hidden/a..b.srt",
            "/Console/COM10.mkv",
            "",
        ] {
            assert_eq!(portable_relative(p), p);
        }
        // Fixed for good: copies on users' disks have these names.
        assert_eq!(
            portable_relative("/Movies/Who Framed Roger Rabbit?/a: b.mkv"),
            "/Movies/Who Framed Roger Rabbit_~fb5a3678/a_ b~43d3a148.mkv"
        );
        let long = "ж?".repeat(80);
        let names = [
            "a?.srt", "a*.srt", "a_.srt", "a.", "a ", "a", "CON", "con.txt", "Lpt1.mkv", "a\\b",
            "???", &long,
        ];
        let mut seen = std::collections::HashSet::new();
        for n in names {
            let safe = portable_name(n);
            assert!(!safe.contains(['<', '>', ':', '"', '|', '?', '*', '\\']));
            assert!(!safe.ends_with(['.', ' ']), "{safe}");
            assert!(safe.len() <= 250, "{safe}");
            assert_eq!(portable_name(&safe), safe, "stable");
            assert!(seen.insert(safe.to_lowercase()), "{n} meets another");
        }
    }

    #[cfg(windows)]
    #[test]
    fn windows_host_paths() {
        let root = host_path("C:/Users/me/library");
        assert_eq!(root.to_str(), Some(r"C:\Users\me\library"));
        let file = join_relative(
            Path::new("C:/Users/me/library"),
            "/Movies/Charge (2022)/a.mkv",
        );
        assert_eq!(
            file.to_str(),
            Some(r"C:\Users\me\library\Movies\Charge (2022)\a.mkv")
        );
        // Same file as the mixed form the old code produced: an existing
        // library keeps matching its files.
        assert_eq!(
            file,
            PathBuf::from(r"C:/Users/me/library\Movies/Charge (2022)/a.mkv")
        );
        let downloads = join_relative(Path::new(r"C:\Users\me\Kinolune/downloads"), "offline");
        assert_eq!(
            downloads.to_str(),
            Some(r"C:\Users\me\Kinolune\downloads\offline")
        );
    }
}
