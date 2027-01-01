// SPDX-License-Identifier: MPL-2.0
//! The disc in a drive of this computer (PLAY-020, ADR-0139, ADR-0140).
//!
//! [`DiscShelf`] holds the discs that are in the drives right now and reads
//! each once, when it is put in: what it plays
//! ([`pa_scanner::disc::plan`], the same as for disc folders and images),
//! whether it is protected, and an id of its own ([`disc_id`]). Nothing of it
//! goes to the library: taken out, the disc is gone everywhere.
//!
//! Its files are read by [`DiscShelf::open`] only: the files its titles play,
//! and none at all of a protected disc. There is no way here to read a disc as
//! a whole, and nothing gets around a protection.
//!
//! A disc with ordinary video files (MKV, MP4) plays them: each file is a title
//! whose id is its path on the disc.
//!
//! The position is the progress of the key `file:<disc id>`
//! ([`Catalog::save_disc_progress`]), so it is kept per profile, goes to the
//! user's other devices with the rest, and is there when the disc comes back.

use std::collections::BTreeSet;
use std::fmt;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, PoisonError, RwLock};
use std::time::Duration;

use pa_disc_drive::{Content, DiscDrives, Loaded, Watch};
use pa_model::{MediaKey, MediaKind, PlaybackItem};
use pa_scanner::disc::{DiscKind, DiscPlan, Protection};
use pa_sources::pa_remote;
use pa_vfs::{ByteSource, EntryKind, ErrorKind, Vfs, VfsError, VfsPath};
use sha2::{Digest, Sha256};

use crate::disc::{DiscFile, DiscPlayback, DiscStream, DiscTitleFiles, StreamKind, playback};
use crate::{Catalog, Error};

/// The source id under which the stream proxy serves the discs in the drives:
/// `<DRIVE_SOURCE>/<disc id>/BDMV/STREAM/00010.m2ts`. Real sources count
/// from 1.
pub const DRIVE_SOURCE: i64 = -1;

/// What a disc is, as people call it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DriveDiscKind {
    BluRay,
    Dvd,
    AudioCd,
    /// Ordinary video files. What they play is unknown until they play: no
    /// length, no tracks.
    Files,
}

impl DriveDiscKind {
    /// Stable code for clients.
    #[must_use]
    pub fn code(self) -> &'static str {
        match self {
            Self::BluRay => "bluray",
            Self::Dvd => "dvd",
            Self::AudioCd => "audio_cd",
            Self::Files => "files",
        }
    }
}

/// A disc in a drive.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DriveDisc {
    /// [`disc_id`]: the same every time the disc is put in.
    pub id: String,
    /// `MY_MOVIE`; may be empty.
    pub name: String,
    /// `D:`, `/dev/sr0`.
    pub drive: String,
    pub kind: DriveDiscKind,
    /// The disc is protected and is not played (ADR-0139).
    pub protection: Option<Protection>,
    /// What it plays; the paths start with [`id`](Self::id). `None` for an
    /// audio CD and a protected disc.
    pub playback: Option<DiscPlayback>,
}

impl DriveDisc {
    /// Whether it can be watched here.
    #[must_use]
    pub fn playable(&self) -> bool {
        self.playback.as_ref().is_some_and(|p| p.main.is_some())
    }

    /// The files its titles play.
    fn files(&self) -> impl Iterator<Item = &DiscFile> {
        self.playback
            .iter()
            .flat_map(|p| p.main.iter().chain(&p.extras))
            .flat_map(|t| t.angles.iter().flatten())
    }

    /// The name [`DiscShelf::open_clip`] knows `file` by. The clips of a film
    /// are in one folder and keep theirs; ordinary files may have one name in
    /// two folders, so they are numbered.
    #[must_use]
    pub fn clip_name(&self, file: &DiscFile) -> String {
        let name = file.rel_path.rsplit('/').next().unwrap_or_default();
        if self.kind != DriveDiscKind::Files {
            return name.to_owned();
        }
        let number = self
            .files()
            .position(|f| f.rel_path == file.rel_path)
            .unwrap_or_default();
        let ext = name.rsplit_once('.').map_or("", |(_, ext)| ext);
        format!("{number}.{ext}")
    }
}

/// A disc with the way to its files.
struct Held {
    loaded: Loaded,
    /// `None`: nothing for us on it (files, a blank or unreadable disc).
    disc: Option<(DriveDisc, Option<Arc<dyn Vfs>>)>,
    /// Set when it is taken out.
    out: Arc<AtomicBool>,
}

impl Drop for Held {
    fn drop(&mut self) {
        self.out.store(true, Ordering::Release);
    }
}

/// A clip of a disc that ends with the disc: an open device goes on with
/// whatever lies in the drive, and that would be another film.
#[derive(Debug)]
struct OfDisc {
    file: Box<dyn ByteSource>,
    out: Arc<AtomicBool>,
}

impl ByteSource for OfDisc {
    fn size(&self) -> u64 {
        self.file.size()
    }

    fn read_at(&self, offset: u64, buf: &mut [u8]) -> pa_vfs::Result<usize> {
        let n = self.file.read_at(offset, buf)?;
        // After the read: it may have waited for the next disc to spin up.
        if self.out.load(Ordering::Acquire) {
            return Err(gone());
        }
        Ok(n)
    }

    fn hint_random_access(&self) {
        self.file.hint_random_access();
    }
}

fn gone() -> VfsError {
    VfsError::new(ErrorKind::NotFound, "no such file on a disc in the drive")
}

/// The discs in the drives now.
pub struct DiscShelf {
    drives: Arc<dyn DiscDrives>,
    held: RwLock<Vec<Held>>,
    watch: Mutex<Option<Watch>>,
}

impl fmt::Debug for DiscShelf {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("DiscShelf")
            .field("discs", &self.discs())
            .finish_non_exhaustive()
    }
}

impl DiscShelf {
    /// A shelf over `drives`; empty until [`start`](Self::start) or
    /// [`refresh`](Self::refresh).
    #[must_use]
    pub fn new(drives: Arc<dyn DiscDrives>) -> Self {
        Self {
            drives,
            held: RwLock::default(),
            watch: Mutex::default(),
        }
    }

    /// Follows the drives, asking them every `step`, and calls `changed` at
    /// once and after every disc put in or taken out. A second call replaces the
    /// first. Ends when the shelf is dropped.
    ///
    /// # Errors
    ///
    /// No thread can be started.
    pub fn start(
        self: &Arc<Self>,
        step: Duration,
        changed: impl Fn(&[DriveDisc]) + Send + 'static,
    ) -> Result<(), Error> {
        let shelf = Arc::downgrade(self);
        let watch = Watch::start(Arc::clone(&self.drives), step, move |now| {
            if let Some(shelf) = shelf.upgrade() {
                shelf.take(now);
                changed(&shelf.discs());
            }
        })
        .map_err(|e| Error::Io(e.to_string()))?;
        *self.watch.lock().unwrap_or_else(PoisonError::into_inner) = Some(watch);
        Ok(())
    }

    /// Stops following the drives.
    pub fn stop(&self) {
        let old = self
            .watch
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .take();
        drop(old);
    }

    /// Looks at the drives once.
    pub fn refresh(&self) {
        self.take(self.drives.loaded());
    }

    /// The discs in the drives.
    #[must_use]
    pub fn discs(&self) -> Vec<DriveDisc> {
        self.held
            .read()
            .unwrap_or_else(PoisonError::into_inner)
            .iter()
            .filter_map(|h| h.disc.as_ref().map(|(d, _)| d.clone()))
            .collect()
    }

    fn take(&self, now: Vec<Loaded>) {
        let fresh: Vec<Loaded> = {
            let mut held = self.held.write().unwrap_or_else(PoisonError::into_inner);
            held.retain(|h| now.contains(&h.loaded));
            now.into_iter()
                .filter(|l| !held.iter().any(|h| h.loaded == *l))
                .collect()
        };
        // Not under the lock: a disc takes its time to spin up.
        for loaded in fresh {
            let disc = self.read(&loaded);
            self.held
                .write()
                .unwrap_or_else(PoisonError::into_inner)
                .push(Held {
                    loaded,
                    disc,
                    out: Arc::default(),
                });
        }
    }

    fn read(&self, loaded: &Loaded) -> Option<(DriveDisc, Option<Arc<dyn Vfs>>)> {
        let volume = match self.drives.open(loaded) {
            Ok(v) => v,
            Err(e) => {
                tracing::info!(target: "pa_catalog::drive", error = %e, "a disc cannot be read");
                return None;
            }
        };
        let vfs = match volume.content {
            Content::Files(vfs) => vfs,
            Content::Audio => {
                let disc = DriveDisc {
                    id: hex(&Sha256::digest(format!("audio {loaded:?}"))),
                    name: volume.name,
                    drive: loaded.drive.clone(),
                    kind: DriveDiscKind::AudioCd,
                    protection: None,
                    playback: None,
                };
                return Some((disc, None));
            }
        };
        let root = VfsPath::root();
        let Some(plan) = pa_scanner::disc::plan(vfs.as_ref(), &root).ok()? else {
            let disc = video_files(vfs.as_ref(), volume.name, loaded)?;
            return Some((disc, Some(vfs)));
        };
        let protection = plan
            .protection
            .or_else(|| sealed(vfs.as_ref(), &plan).then_some(Protection::Css));
        let id = disc_id(vfs.as_ref(), &volume.name);
        let kind = match plan.kind {
            DiscKind::BluRay => DriveDiscKind::BluRay,
            DiscKind::Dvd => DriveDiscKind::Dvd,
        };
        let playback = protection.is_none().then(|| {
            let rel = |p: &VfsPath| format!("{id}{}", p.as_str());
            playback(plan, volume.name.clone(), &rel, &|_| None)
        });
        let disc = DriveDisc {
            id,
            name: volume.name,
            drive: loaded.drive.clone(),
            kind,
            protection,
            playback,
        };
        Some((disc, Some(vfs)))
    }

    /// The disc `id` if it is in a drive.
    #[must_use]
    pub fn disc(&self, id: &str) -> Option<DriveDisc> {
        self.find(id).map(|(d, _)| d)
    }

    pub(crate) fn find(&self, id: &str) -> Option<(DriveDisc, Option<Arc<dyn Vfs>>)> {
        self.held
            .read()
            .unwrap_or_else(PoisonError::into_inner)
            .iter()
            .filter_map(|h| h.disc.as_ref())
            .find(|(d, _)| d.id == id)
            .cloned()
    }

    /// [`open`](Self::open) by [`DriveDisc::clip_name`] (`00010.m2ts`).
    ///
    /// # Errors
    ///
    /// As [`open`](Self::open).
    pub fn open_clip(&self, id: &str, name: &str) -> pa_vfs::Result<Arc<dyn ByteSource>> {
        let path = self
            .disc(id)
            .and_then(|d| {
                d.files()
                    .find(|f| d.clip_name(f) == name)
                    .and_then(|f| VfsPath::parse(f.rel_path.strip_prefix(id)?).ok())
            })
            .ok_or_else(|| VfsError::new(ErrorKind::NotFound, "no such clip"))?;
        self.open(id, &path)
    }

    /// Opens `path`, a file a title of disc `id` plays.
    ///
    /// # Errors
    ///
    /// [`ErrorKind::NotFound`]: the disc was taken out, is protected, or no
    /// title of it plays this file.
    pub fn open(&self, id: &str, path: &VfsPath) -> pa_vfs::Result<Arc<dyn ByteSource>> {
        let (disc, vfs, out) = self
            .held
            .read()
            .unwrap_or_else(PoisonError::into_inner)
            .iter()
            .find_map(|h| {
                let (disc, vfs) = h.disc.as_ref().filter(|(d, _)| d.id == id)?;
                Some((disc.clone(), vfs.clone(), Arc::clone(&h.out)))
            })
            .ok_or_else(gone)?;
        let wanted = format!("{id}{}", path.as_str());
        let plays = |t: &DiscTitleFiles| t.angles.iter().flatten().any(|f| f.rel_path == wanted);
        let allowed = disc
            .playback
            .is_some_and(|p| p.main.iter().chain(&p.extras).any(plays));
        if !allowed {
            return Err(gone());
        }
        let file = vfs.ok_or_else(gone)?.open(path)?;
        Ok(Arc::new(OfDisc { file, out }))
    }
}

/// Whether the drive refuses to hand out the film of a DVD whose tables it
/// reads: that is what a drive does with a protected one, so its packs cannot
/// even be looked at.
fn sealed(vfs: &dyn Vfs, plan: &DiscPlan) -> bool {
    let film = (plan.kind == DiscKind::Dvd)
        .then_some(plan.main.as_ref())
        .flatten()
        .and_then(|t| t.angles.first()?.iter().max_by_key(|s| s.size));
    let Some(film) = film.filter(|s| s.size >= 2048) else {
        return false;
    };
    let Ok(file) = vfs.open(&film.path) else {
        return true;
    };
    let mut pack = [0u8; 2048];
    (0..4).all(|i| {
        let at = film.size / 2048 * i / 4 * 2048;
        file.read_exact_at(at, &mut pack).is_err()
    })
}

/// Folders below the root of a disc that are looked into for videos.
const DEPTH: usize = 4;
/// More folders or videos than this is an archive, not a shelf of films: the
/// rest is left out. Every folder is a move of the head.
const MAX_FOLDERS: usize = 300;
const MAX_FILES: usize = 300;

/// A disc with ordinary video files; `None`: no video on it.
fn video_files(vfs: &dyn Vfs, name: String, loaded: &Loaded) -> Option<DriveDisc> {
    let mut found: Vec<(VfsPath, u64)> = Vec::new();
    let mut folders = vec![(VfsPath::root(), 0)];
    let mut next = 0;
    while next < folders.len() && found.len() < MAX_FILES {
        let (dir, depth) = folders[next].clone();
        next += 1;
        // One folder that cannot be read does not hide the others.
        for e in vfs.list(&dir).unwrap_or_default() {
            let Ok(path) = dir.join(&e.name) else {
                continue;
            };
            let hidden = e.name.starts_with(['.', '$']);
            match e.metadata.kind {
                _ if hidden => {}
                EntryKind::Dir if depth < DEPTH && folders.len() < MAX_FOLDERS => {
                    folders.push((path, depth + 1));
                }
                EntryKind::File
                    if e.metadata.size > 0
                        && !e.name.to_ascii_lowercase().ends_with(".strm")
                        && pa_scanner::media_kind(&e.name)
                            == Some(pa_scanner::MediaKind::Video) =>
                {
                    found.push((path, e.metadata.size));
                }
                _ => {}
            }
        }
    }
    found.sort_by(|(a, _), (b, _)| crate::audiobooks::natural(a.as_str(), b.as_str()));
    found.truncate(MAX_FILES);
    if found.is_empty() {
        return None;
    }
    let mut hash = Sha256::new();
    hash.update(disc_id(vfs, &name));
    for (path, size) in &found {
        hash.update(format!("\n{} {size}", path.as_str().to_uppercase()));
    }
    let id = hex(&hash.finalize());
    let mut titles = found.into_iter().map(|(path, size)| DiscTitleFiles {
        id: path.as_str().trim_start_matches('/').to_owned(),
        duration_ms: 0,
        angles: vec![vec![DiscFile {
            rel_path: format!("{id}{}", path.as_str()),
            local_path: None,
            size,
            start_ms: None,
            length_ms: None,
        }]],
        chapters_ms: Vec::new(),
        streams: Vec::new(),
        uhd: false,
        is_3d: false,
    });
    let playback = DiscPlayback {
        kind: DiscKind::Dvd,
        protection: None,
        volume_id: name.clone(),
        main: titles.next(),
        extras: titles.collect(),
        menu: false,
    };
    Some(DriveDisc {
        id,
        name,
        drive: loaded.drive.clone(),
        kind: DriveDiscKind::Files,
        protection: None,
        playback: Some(playback),
    })
}

/// Folders and files whose listing makes a disc what it is.
const STRUCTURE: [&str; 5] = [
    "/BDMV",
    "/BDMV/PLAYLIST",
    "/BDMV/CLIPINF",
    "/BDMV/STREAM",
    "/VIDEO_TS",
];
/// Small files read whole.
const TABLES: [&str; 3] = [
    "/BDMV/index.bdmv",
    "/BDMV/MovieObject.bdmv",
    "/VIDEO_TS/VIDEO_TS.IFO",
];
const MAX_TABLE: usize = 1 << 20;

/// A stable id of the disc `vfs`: SHA-256 (hex) over the name of the volume,
/// the names and sizes of the files of its structure and its first tables.
/// Two copies of one release are one disc. Systems write names in different
/// case and change the odd sign, so neither counts.
#[must_use]
pub fn disc_id(vfs: &dyn Vfs, name: &str) -> String {
    let mut hash = Sha256::new();
    let name: String = name
        .chars()
        .filter(|c| c.is_alphanumeric())
        .flat_map(char::to_uppercase)
        .collect();
    hash.update(name);
    for dir in STRUCTURE {
        let Ok(path) = VfsPath::parse(dir) else {
            continue;
        };
        let files: BTreeSet<(String, u64)> = vfs
            .list(&path)
            .unwrap_or_default()
            .into_iter()
            .filter(|e| e.metadata.kind == EntryKind::File)
            .map(|e| (e.name.to_ascii_uppercase(), e.metadata.size))
            .collect();
        hash.update(format!("\n{dir} {files:?}"));
    }
    for table in TABLES {
        let file = VfsPath::parse(table).ok().and_then(|p| vfs.open(&p).ok());
        let Some(file) = file else { continue };
        let len = usize::try_from(file.size())
            .unwrap_or(MAX_TABLE)
            .min(MAX_TABLE);
        let mut bytes = vec![0; len];
        if file.read_exact_at(0, &mut bytes).is_ok() {
            hash.update(table);
            hash.update(&bytes);
        }
    }
    hex(&hash.finalize())
}

/// A disc in a drive of the own server, as the server tells it: its files are
/// those of the server's source ([`pa_remote::fs::DISC_DIR`]). `None` for a
/// kind this version does not know.
pub(crate) fn of_server(d: pa_remote::model::Disc) -> Option<DriveDisc> {
    let kind = match d.kind.as_str() {
        "bluray" => DriveDiscKind::BluRay,
        "dvd" => DriveDiscKind::Dvd,
        "audio_cd" => DriveDiscKind::AudioCd,
        "files" => DriveDiscKind::Files,
        _ => return None,
    };
    let protection = d.protection.as_deref().map(|p| match p {
        "bdplus" => Protection::BdPlus,
        "css" => Protection::Css,
        _ => Protection::Aacs,
    });
    let id = d.id;
    let title = |t: pa_remote::model::DiscTitle| DiscTitleFiles {
        id: t.id,
        duration_ms: t.duration_ms,
        angles: t
            .angles
            .into_iter()
            .map(|clips| {
                clips
                    .into_iter()
                    .map(|c| DiscFile {
                        rel_path: format!("{}/{id}/{}", pa_remote::fs::DISC_DIR, c.name),
                        local_path: None,
                        size: c.size,
                        start_ms: None,
                        length_ms: c.length_ms,
                    })
                    .collect()
            })
            .collect(),
        chapters_ms: t.chapters_ms,
        streams: t
            .streams
            .into_iter()
            .map(|s| DiscStream {
                kind: if s.kind == "audio" {
                    StreamKind::Audio
                } else {
                    StreamKind::Subtitle
                },
                id: s.id,
                codec: s.codec,
                lang: s.language,
            })
            .collect(),
        uhd: t.uhd,
        is_3d: t.is_3d,
    };
    let playback = d.main.map(|main| DiscPlayback {
        kind: if kind == DriveDiscKind::BluRay {
            DiscKind::BluRay
        } else {
            DiscKind::Dvd
        },
        protection: None,
        volume_id: d.name.clone(),
        main: Some(title(main)),
        extras: d.extras.into_iter().map(title).collect(),
        // The menu is read from the disc itself, which only the server can.
        menu: false,
    });
    Some(DriveDisc {
        name: d.name,
        drive: String::new(),
        kind,
        playback: playback.filter(|_| protection.is_none()),
        protection,
        id,
    })
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

/// The key of the position on a disc, or of one file of it:
/// `<disc id>/<title id>` ([`DriveDiscKind::Files`]).
fn disc_key(id: &str) -> Result<MediaKey, Error> {
    let fingerprint = if id.contains('/') {
        hex(&Sha256::digest(id))
    } else {
        id.to_owned()
    };
    let key = MediaKey::File { fingerprint };
    if key.is_valid() {
        Ok(key)
    } else {
        Err(Error::Invalid("disc id".into()))
    }
}

impl Catalog {
    /// The discs in the drives of the own server `source_id`; none for any
    /// other source. Asks the server.
    pub fn server_discs(&self, source_id: i64) -> Result<Vec<DriveDisc>, Error> {
        let source = crate::sources::get(&self.lock(), source_id)?
            .ok_or_else(|| Error::NotFound(format!("source {source_id}")))?;
        self.connector().discs(&source).unwrap_or(Ok(Vec::new()))
    }

    /// Records where the active profile is on the disc `id`; near its end the
    /// disc counts as watched, like a film.
    pub fn save_disc_progress(
        &self,
        id: &str,
        position_ms: i64,
        duration_ms: i64,
        updated_at_ms: i64,
    ) -> Result<(), Error> {
        let key = disc_key(id)?;
        let mut conn = self.lock();
        pa_library::durably(&mut conn, |conn| {
            self.report(
                conn,
                key,
                MediaKind::Movie,
                Vec::new(),
                position_ms,
                duration_ms,
                updated_at_ms,
                false,
            )
        })
    }

    /// Where the active profile was on the disc `id`; `None`: never seen.
    pub fn disc_progress(&self, id: &str) -> Result<Option<PlaybackItem>, Error> {
        let key = disc_key(id)?;
        let conn = self.lock();
        Ok(pa_library::progress::get(
            &conn,
            crate::progress::profile(&conn)?,
            &key,
        )?)
    }
}
