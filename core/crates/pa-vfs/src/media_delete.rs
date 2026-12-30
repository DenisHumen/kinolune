// SPDX-License-Identifier: MPL-2.0
//! Deleting media from the app (LIB-029): a media file goes together with
//! its satellites (subtitles, `.nfo`, covers, an unfinished `.part`, the
//! trickplay folder), and then every folder it leaves with nothing but
//! such files, upwards, never the floor folder (the source root) itself.
//!
//! [`plan`] only reads: the app shows what will go before it asks. [`apply`]
//! moves the planned entries to the trash of the source
//! ([`files::trash`], 30 days) or deletes them for good.

use std::collections::BTreeSet;
use std::time::Duration;

use crate::error::{ErrorKind, Result, VfsError};
use crate::files::{self, PART_SUFFIX, TRASH_DIR, Touched};
use crate::path::VfsPath;
use crate::vfs::Vfs;

/// Extensions of files that only accompany media: subtitles, info files and
/// pictures (lowercase, without the dot).
const ACCESSORY_EXT: &[&str] = &[
    // subtitles
    "srt", "ass", "ssa", "sub", "idx", "vtt", "sup", "smi", "ttml", "lrc",
    // info and playlists of a release
    "nfo", "xml", "bif", "sfv", "md5", "cue", "m3u", "m3u8", "url",
    // covers and artwork
    "jpg", "jpeg", "png", "webp", "gif", "bmp", "tbn",
    // an unfinished download or upload
    "part",
];

/// System leftovers that never keep a folder.
const JUNK_NAMES: &[&str] = &[".DS_Store", "Thumbs.db", "desktop.ini", ".directory"];

/// Folders that only hold artwork or trickplay of what is next to them.
const ACCESSORY_DIR_SUFFIX: &str = ".trickplay";

/// What [`plan`] will delete, outermost first: whole folders that keep
/// nothing else, then single files.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct DeletionPlan {
    pub entries: Vec<PlannedEntry>,
}

impl DeletionPlan {
    /// Bytes the whole plan frees (shown in the confirmation).
    #[must_use]
    pub fn size(&self) -> u64 {
        self.entries.iter().map(|e| e.size).sum()
    }
}

/// One entry of a [`DeletionPlan`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PlannedEntry {
    pub path: VfsPath,
    pub is_dir: bool,
    /// Why it goes.
    pub reason: Reason,
    /// Bytes it frees: a file's size, everything a folder holds.
    pub size: u64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Reason {
    /// One of the media files asked for.
    Media,
    /// A subtitle, cover or info file of one of them.
    Satellite,
    /// A folder left with nothing but satellites.
    EmptyFolder,
}

/// Whether `name` (a file) only accompanies media.
#[must_use]
pub fn is_accessory(name: &str) -> bool {
    if JUNK_NAMES.contains(&name) || name.starts_with("._") {
        return true;
    }
    name.rsplit_once('.').is_some_and(|(stem, ext)| {
        !stem.is_empty() && ACCESSORY_EXT.contains(&ext.to_ascii_lowercase().as_str())
    })
}

/// The stem `name` is known by: `Film (2020).mkv` → `Film (2020)`.
fn stem(name: &str) -> &str {
    name.rsplit_once('.').map_or(name, |(s, _)| s)
}

/// `entry` (a name in the folder of `media`) belongs to that media file:
/// `Film.srt`, `Film.en.forced.srt`, `Film-poster.jpg`, `Film.mkv.part`,
/// `Film.trickplay/`.
fn is_satellite_of(media: &str, entry: &str, is_dir: bool) -> bool {
    if entry == media {
        return false;
    }
    let stem = stem(media);
    let Some(rest) = entry.strip_prefix(stem) else {
        return false;
    };
    if !(rest.starts_with('.') || rest.starts_with('-') || rest.starts_with('_')) {
        return false;
    }
    if is_dir {
        return rest.eq_ignore_ascii_case(ACCESSORY_DIR_SUFFIX);
    }
    is_accessory(entry) || entry == format!("{media}{PART_SUFFIX}")
}

/// Plans deleting the media files `media` of one source: each with its
/// satellites, then the folders left with nothing but satellites, up to but
/// not including `floor` (the source root, or the folder the library
/// starts at). Every path must be a file below `floor`, outside the trash.
pub fn plan(vfs: &dyn Vfs, media: &[VfsPath], floor: &VfsPath) -> Result<DeletionPlan> {
    let mut gone: BTreeSet<VfsPath> = BTreeSet::new();
    let mut reasons: Vec<(VfsPath, bool, Reason)> = Vec::new();
    // Sizes of the files seen on the way (folders are summed at the end).
    let mut sizes: std::collections::BTreeMap<VfsPath, u64> = std::collections::BTreeMap::new();
    let mut dirs: BTreeSet<VfsPath> = BTreeSet::new();
    for path in media {
        if !below(path, floor) || files::in_trash(path) {
            return Err(VfsError::new(
                ErrorKind::InvalidPath,
                format!("{path}: not a file of this library"),
            ));
        }
        let meta = vfs.stat(path)?;
        if meta.is_dir() {
            return Err(VfsError::new(
                ErrorKind::InvalidPath,
                format!("{path}: a folder, not a media file"),
            ));
        }
        if gone.insert(path.clone()) {
            reasons.push((path.clone(), false, Reason::Media));
            sizes.insert(path.clone(), meta.size);
        }
        let dir = path.parent().unwrap_or_default();
        let name = path.file_name().unwrap_or_default();
        for e in vfs.list(&dir)? {
            if is_satellite_of(name, &e.name, e.metadata.is_dir()) && gone.insert(e.path.clone()) {
                if !e.metadata.is_dir() {
                    sizes.insert(e.path.clone(), e.metadata.size);
                }
                reasons.push((e.path, e.metadata.is_dir(), Reason::Satellite));
            }
        }
        dirs.insert(dir);
    }
    // Folders left with nothing but satellites, deepest first.
    // A disk mounted there stays, however empty: it cannot be removed.
    let disks = vfs.mounts();
    let mut pruned: BTreeSet<VfsPath> = BTreeSet::new();
    let mut queue: Vec<VfsPath> = dirs.into_iter().collect();
    while let Some(dir) = queue.pop() {
        if !below(&dir, floor)
            || pruned.contains(&dir)
            || disks.iter().any(|d| *d == dir || below(d, &dir))
        {
            continue;
        }
        if only_accessories(vfs, &dir, &gone, &pruned, 0)? {
            pruned.insert(dir.clone());
            reasons.push((dir.clone(), true, Reason::EmptyFolder));
            if let Some(parent) = dir.parent() {
                queue.push(parent);
            }
        }
    }
    // Keep only the outermost entries: a pruned folder takes what is in it.
    let inside_pruned = |p: &VfsPath| {
        let mut cur = p.parent();
        while let Some(c) = cur {
            if pruned.contains(&c) {
                return true;
            }
            cur = c.parent();
        }
        false
    };
    let mut entries = Vec::new();
    for (path, is_dir, reason) in reasons {
        if inside_pruned(&path) {
            continue;
        }
        let size = if is_dir {
            folder_size(vfs, &path, 0)?
        } else {
            sizes.get(&path).copied().unwrap_or(0)
        };
        entries.push(PlannedEntry {
            path,
            is_dir,
            reason,
            size,
        });
    }
    entries.sort_by(|a, b| {
        b.is_dir
            .cmp(&a.is_dir)
            .then_with(|| a.path.as_str().cmp(b.path.as_str()))
    });
    Ok(DeletionPlan { entries })
}

/// Whether `dir` keeps nothing once `gone` and `pruned` are deleted:
/// only accessories, junk and folders of the same.
fn only_accessories(
    vfs: &dyn Vfs,
    dir: &VfsPath,
    gone: &BTreeSet<VfsPath>,
    pruned: &BTreeSet<VfsPath>,
    depth: usize,
) -> Result<bool> {
    if depth > 8 {
        return Ok(false);
    }
    for e in vfs.list(dir)? {
        if gone.contains(&e.path) || pruned.contains(&e.path) {
            continue;
        }
        if e.name == TRASH_DIR {
            return Ok(false);
        }
        let keeps = if e.metadata.is_dir() {
            !only_accessories(vfs, &e.path, gone, pruned, depth + 1)?
        } else {
            !is_accessory(&e.name)
        };
        if keeps {
            return Ok(false);
        }
    }
    Ok(true)
}

/// Bytes of everything in `dir` (a folder the plan takes whole: satellites
/// and the media files in it, a trickplay folder).
fn folder_size(vfs: &dyn Vfs, dir: &VfsPath, depth: usize) -> Result<u64> {
    if depth > 8 {
        return Ok(0);
    }
    let mut total = 0u64;
    for e in vfs.list(dir)? {
        total = total.saturating_add(if e.metadata.is_dir() {
            folder_size(vfs, &e.path, depth + 1)?
        } else {
            e.metadata.size
        });
    }
    Ok(total)
}

/// `path` is strictly below `floor`.
fn below(path: &VfsPath, floor: &VfsPath) -> bool {
    let mut cur = path.parent();
    while let Some(c) = cur {
        if c == *floor {
            return true;
        }
        cur = c.parent();
    }
    false
}

/// Tries of one entry while it is [`ErrorKind::InUse`], and the pause
/// between them: a player or a scan that is closing the file needs a moment
/// (BUG-204).
const BUSY_TRIES: u32 = 4;
const BUSY_WAIT: Duration = Duration::from_secs(1);

/// Runs `op` again while the file is in use.
fn while_busy<T>(wait: Duration, mut op: impl FnMut() -> Result<T>) -> Result<T> {
    for _ in 1..BUSY_TRIES {
        match op() {
            Err(e) if e.kind() == ErrorKind::InUse => std::thread::sleep(wait),
            r => return r,
        }
    }
    op()
}

/// Deletes what [`plan`] found: to the trash of the source, or for good with
/// `permanent`. A file in use is tried again for a few seconds. Stops at the
/// first failure; what went before stays deleted. Returns the folders whose
/// listing changed.
pub fn apply(vfs: &dyn Vfs, plan: &DeletionPlan, permanent: bool) -> Result<Vec<Touched>> {
    let mut touched: Vec<Touched> = Vec::new();
    for e in &plan.entries {
        let outcome = while_busy(BUSY_WAIT, || {
            if permanent {
                files::delete_permanently(vfs, &e.path)
            } else {
                files::trash(vfs, &e.path)
            }
        })?;
        for t in outcome.touched {
            if !touched.iter().any(|x| x.dir == t.dir) {
                touched.push(t);
            }
        }
    }
    Ok(touched)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// BUG-204: a busy file is tried again, other errors and a file that
    /// stays busy are not hidden.
    #[test]
    fn a_busy_file_is_tried_again() {
        let run = |kind: ErrorKind, failures: u32| {
            let mut calls = 0;
            let r = while_busy(Duration::ZERO, || {
                calls += 1;
                if calls <= failures {
                    Err(VfsError::new(kind, "/a"))
                } else {
                    Ok(())
                }
            });
            (r.map_err(|e| e.kind()), calls)
        };
        assert_eq!(run(ErrorKind::InUse, 2), (Ok(()), 3));
        assert_eq!(
            run(ErrorKind::InUse, 99),
            (Err(ErrorKind::InUse), BUSY_TRIES)
        );
        assert_eq!(
            run(ErrorKind::Unavailable, 1),
            (Err(ErrorKind::Unavailable), 1)
        );
    }

    #[test]
    fn accessories() {
        for n in [
            "Film.srt",
            "Film.en.forced.ASS",
            "poster.jpg",
            "movie.nfo",
            ".DS_Store",
            "._Film.mkv",
            "Film.mkv.part",
        ] {
            assert!(is_accessory(n), "{n}");
        }
        for n in ["Film.mkv", "track.flac", "notes.txt", "jpg", "README"] {
            assert!(!is_accessory(n), "{n}");
        }
    }

    #[test]
    fn satellites() {
        let m = "Film (2020).mkv";
        for (n, dir) in [
            ("Film (2020).srt", false),
            ("Film (2020).ru.srt", false),
            ("Film (2020)-poster.jpg", false),
            ("Film (2020).nfo", false),
            ("Film (2020).mkv.part", false),
            ("Film (2020).trickplay", true),
        ] {
            assert!(is_satellite_of(m, n, dir), "{n}");
        }
        for (n, dir) in [
            ("Film (2020).mkv", false),
            ("Film (2020) - part 2.mkv", false),
            ("Film (2020)-sample.mkv", false),
            ("Film (2020)2.srt", false),
            ("Other.srt", false),
            ("Film (2020).extras", true),
        ] {
            assert!(!is_satellite_of(m, n, dir), "{n}");
        }
    }
}
