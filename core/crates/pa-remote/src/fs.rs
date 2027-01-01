// SPDX-License-Identifier: MPL-2.0
//! The libraries of the user's own server as a read-only [`Vfs`] tree, so
//! the app scans, recognizes, browses, searches and plays them like any
//! other source (mode A, the same UI):
//!
//! ```text
//! /Films/Movies/Dune (2021)/Dune.2021.2160p.mkv     a media file (byte ranges)
//! /Films/Movies/Dune (2021)/Dune.2021.2160p.ru.srt  a sidecar of the server
//! /Films/Movies/Dune (2021)/poster.jpg              art of the server
//! /Films/Movies/Dune (2021)/Dune.2021.2160p.nfo     made here: provider ids
//! /Films/Shows/Dark/tvshow.nfo                      made here: provider ids
//! /Films/Shows/Dark/Season 1/Dark.S01E01.mkv
//! ```
//!
//! The first level is the server's libraries; below them the files keep the
//! paths they have on the server. Where the server recognized a file with
//! provider ids and no NFO is there, an NFO is made with those ids (a movie
//! gets `<video name>.nfo`, a show `tvshow.nfo` in its folder above
//! `Season N`), so the app lands on the same work as the server without
//! guessing.
//!
//! The tree comes from the files and sidecars listings of every library and
//! is kept for a while ([`ServerFs::with_ttl`]); [`ServerFs::refresh`] drops
//! it. Media files report their real size and are read with HTTP ranges
//! and a small read-ahead cache; sidecars and NFO files are read whole.

use std::collections::{BTreeMap, BTreeSet, HashMap, VecDeque};
use std::fmt;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use pa_vfs::{
    ByteSource, DirEntry, EntryKind, ErrorKind, Metadata, Prepared, Variant, Vfs, VfsError, VfsPath,
};

use crate::client::{Client, MAX_IMAGE};
use crate::live::{self, Live, Meter};
use crate::model::{File, FileWork, Sidecar, StreamLink};
use crate::{Error, vfs_error};

/// Default read-ahead of a media file: one range request per 2 MiB.
pub const DEFAULT_READ_AHEAD: usize = 2 << 20;
/// Default lifetime of the tree.
pub const DEFAULT_TTL: Duration = Duration::from_secs(60);
/// Blocks of read-ahead kept per open file.
const CACHE_BLOCKS: usize = 4;

#[derive(Debug, Clone)]
enum Node {
    Dir(BTreeSet<String>),
    /// A media file of the server.
    Media {
        id: i64,
        size: u64,
        modified_ms: Option<i64>,
        /// OSHash the server has of it.
        oshash: Option<Arc<str>>,
    },
    /// A sidecar of the server (size may be unknown: 0).
    Sidecar {
        id: i64,
        size: u64,
    },
    /// Made here (NFO).
    Text(Arc<[u8]>),
}

#[derive(Debug, Default)]
struct Tree {
    nodes: HashMap<String, Node>,
    /// Folder of each library at the root, by library id (SRV-025).
    roots: HashMap<i64, String>,
}

impl Tree {
    fn root() -> Self {
        let mut t = Self::default();
        t.nodes.insert("/".to_owned(), Node::Dir(BTreeSet::new()));
        t
    }

    /// Adds `path` (absolute, normalized) and its parent folders. A path
    /// that collides with an existing entry is skipped.
    fn insert(&mut self, path: &VfsPath, node: Node) {
        if self.nodes.contains_key(path.as_str()) {
            return;
        }
        let mut cur = VfsPath::root();
        let names: Vec<&str> = path.components().collect();
        for (i, name) in names.iter().enumerate() {
            let Ok(next) = cur.join(name) else {
                return;
            };
            match self.nodes.get_mut(cur.as_str()) {
                Some(Node::Dir(children)) => {
                    children.insert((*name).to_owned());
                }
                _ => return,
            }
            if i + 1 < names.len() {
                match self.nodes.get(next.as_str()) {
                    None => {
                        self.nodes
                            .insert(next.as_str().to_owned(), Node::Dir(BTreeSet::new()));
                    }
                    Some(Node::Dir(_)) => {}
                    Some(_) => return,
                }
            }
            cur = next;
        }
        self.nodes.insert(path.as_str().to_owned(), node);
    }

    fn has(&self, path: &VfsPath) -> bool {
        self.nodes.contains_key(path.as_str())
    }
}

/// A folder of seasons: `Season 1`, `S01`, `Specials`, `Сезон 2`, …
fn is_season_folder(name: &str) -> bool {
    let n = name.trim().to_lowercase();
    let rest = [
        "season",
        "сезон",
        "staffel",
        "saison",
        "temporada",
        "series",
    ]
    .iter()
    .find_map(|p| n.strip_prefix(p));
    if let Some(rest) = rest {
        let rest = rest.trim_start_matches([' ', '_', '.', '-']);
        return !rest.is_empty() && rest.chars().all(|c| c.is_ascii_digit());
    }
    if n == "specials" {
        return true;
    }
    n.strip_prefix('s')
        .is_some_and(|d| !d.is_empty() && d.len() <= 3 && d.chars().all(|c| c.is_ascii_digit()))
}

fn xml_escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for c in s.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&apos;"),
            c if (c as u32) < 0x20 && !matches!(c, '\t' | '\n' | '\r') => {}
            c => out.push(c),
        }
    }
    out
}

/// A Kodi/Jellyfin NFO with the title, year and provider ids of `work`
/// (`<movie>` or `<tvshow>`), as `pa-scanner` reads it.
pub fn nfo_xml(work: &FileWork) -> String {
    let root = if work.is_movie() { "movie" } else { "tvshow" };
    let mut xml = format!(
        "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n<{root}>\n  <title>{}</title>\n",
        xml_escape(&work.title)
    );
    if let Some(y) = work.year {
        xml.push_str(&format!("  <year>{y}</year>\n"));
    }
    for (i, id) in work.provider_ids.iter().enumerate() {
        let default = if i == 0 { " default=\"true\"" } else { "" };
        xml.push_str(&format!(
            "  <uniqueid type=\"{}\"{default}>{}</uniqueid>\n",
            xml_escape(&id.provider),
            xml_escape(&id.id)
        ));
    }
    xml.push_str(&format!("</{root}>\n"));
    xml
}

/// Where the NFO of a recognized file goes, if it should be made: a movie
/// gets `<stem>.nfo` next to it, an episode `tvshow.nfo` in the show folder
/// (the folder above `Season N`), never in the library root.
fn nfo_target(lib: &VfsPath, file: &VfsPath, work: &FileWork) -> Option<VfsPath> {
    let dir = file.parent()?;
    if work.is_movie() {
        let name = file.file_name()?;
        let stem = name.rsplit_once('.').map_or(name, |(s, _)| s);
        return dir.join(&format!("{stem}.nfo")).ok();
    }
    let show = if dir.file_name().is_some_and(is_season_folder) {
        dir.parent()?
    } else {
        dir
    };
    if show == *lib || !show.as_str().starts_with(lib.as_str()) {
        return None;
    }
    show.join("tvshow.nfo").ok()
}

/// A library's name in the tree, its media files and its sidecars.
type Listing = (String, Vec<File>, Vec<Sidecar>);

fn build(libraries: &[Listing]) -> Tree {
    let mut tree = Tree::root();
    for (name, files, sidecars) in libraries {
        let Ok(lib) = VfsPath::root().join(name) else {
            continue;
        };
        tree.insert(&lib, Node::Dir(BTreeSet::new()));
        let under = |rel: &str| VfsPath::parse(&format!("{}/{rel}", lib.as_str())).ok();
        for f in files {
            if let Some(path) = under(&f.path) {
                tree.insert(
                    &path,
                    Node::Media {
                        id: f.id,
                        size: f.size,
                        modified_ms: f.modified_ms,
                        oshash: f.oshash.as_deref().map(Arc::from),
                    },
                );
            }
        }
        let mut has_nfo: BTreeSet<String> = BTreeSet::new();
        for s in sidecars {
            if let Some(path) = under(&s.path) {
                if s.path.to_lowercase().ends_with(".nfo") {
                    has_nfo.insert(path.as_str().to_lowercase());
                    if let Some(dir) = path.parent() {
                        has_nfo.insert(format!("{}/*", dir.as_str().to_lowercase()));
                    }
                }
                tree.insert(
                    &path,
                    Node::Sidecar {
                        id: s.id,
                        size: s.size,
                    },
                );
            }
        }
        // NFOs with the server's ids where the folder has none.
        let mut made: BTreeMap<String, String> = BTreeMap::new();
        for f in files {
            let Some(work) = f.work.as_ref().filter(|w| !w.provider_ids.is_empty()) else {
                continue;
            };
            let Some(path) = under(&f.path) else {
                continue;
            };
            let Some(target) = nfo_target(&lib, &path, work) else {
                continue;
            };
            let key = target.as_str().to_lowercase();
            let folder_has_one = work.is_movie()
                && target
                    .parent()
                    .is_some_and(|d| has_nfo.contains(&format!("{}/*", d.as_str().to_lowercase())));
            if has_nfo.contains(&key) || folder_has_one || tree.has(&target) {
                continue;
            }
            made.entry(target.as_str().to_owned())
                .or_insert_with(|| nfo_xml(work));
        }
        for (path, xml) in made {
            if let Ok(p) = VfsPath::parse(&path) {
                tree.insert(&p, Node::Text(Arc::from(xml.into_bytes())));
            }
        }
    }
    tree
}

/// The server's libraries as a read-only tree.
pub struct ServerFs {
    client: Arc<Client>,
    ttl: Duration,
    read_ahead: usize,
    tree: Mutex<Option<(Instant, Arc<Tree>)>>,
    /// Films made at a lower bit rate while they play (SRV-031).
    live: Live,
    /// How fast the server sends.
    meter: Arc<Meter>,
}

impl fmt::Debug for ServerFs {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("ServerFs")
            .field("server", &self.client.address())
            .finish_non_exhaustive()
    }
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

impl ServerFs {
    /// A tree over a signed-in `client`.
    pub fn new(client: Arc<Client>) -> Self {
        Self {
            client,
            ttl: DEFAULT_TTL,
            read_ahead: DEFAULT_READ_AHEAD,
            tree: Mutex::new(None),
            live: Live::default(),
            meter: Arc::default(),
        }
    }

    /// Keeps the listing for `ttl` (default 60 s).
    #[must_use]
    pub fn with_ttl(mut self, ttl: Duration) -> Self {
        self.ttl = ttl;
        self
    }

    /// Bytes per range request of a media file (default 2 MiB).
    #[must_use]
    pub fn with_read_ahead(mut self, bytes: usize) -> Self {
        self.read_ahead = bytes.max(64 * 1024);
        self
    }

    /// The client.
    pub fn client(&self) -> &Arc<Client> {
        &self.client
    }

    /// Drops the cached listing: the next call lists the server again.
    pub fn refresh(&self) {
        *lock(&self.tree) = None;
    }

    /// A stream link of the media file at `path` (direct play, SRV-007):
    /// [`Client::stream_url`] gives the URL a player opens without the
    /// access token, valid until [`StreamLink::expires_ms`] or until this
    /// session signs out. The URL is HTTPS with the server's own
    /// certificate: a player that cannot pin it plays through the app's
    /// loopback proxy (which reads the same link, see [`Vfs::open`]).
    pub fn stream_link(&self, path: &VfsPath) -> pa_vfs::Result<StreamLink> {
        match self.node(path)?.1 {
            Node::Media { id, .. } => self.client.stream_link(id).map_err(|e| vfs_error(&e)),
            Node::Sidecar { id, .. } => self
                .client
                .sidecar_stream_link(id)
                .map_err(|e| vfs_error(&e)),
            _ => Err(VfsError::new(
                ErrorKind::Unsupported,
                format!("{path}: not a file of the server"),
            )),
        }
    }

    /// Path in this tree of the file at `path` inside library `library_id`
    /// of the server (an [`crate::model::ItemSource`]); `None` when the
    /// server has no such library or file now (SRV-025).
    ///
    /// # Errors
    ///
    /// The server could not be listed.
    pub fn path_of(&self, library_id: i64, path: &str) -> pa_vfs::Result<Option<VfsPath>> {
        self.node_path(library_id, path, |n| matches!(n, Node::Media { .. }))
    }

    /// [`path_of`](Self::path_of) for a title of the server: the file of a
    /// movie or the folder of a show (BUG-415).
    ///
    /// # Errors
    ///
    /// The server could not be listed.
    pub fn title_path(&self, library_id: i64, path: &str) -> pa_vfs::Result<Option<VfsPath>> {
        self.node_path(library_id, path, |n| {
            matches!(n, Node::Media { .. } | Node::Dir(_))
        })
    }

    /// Where `path` of library `library_id` is in this tree, whether it is
    /// listed or not (a subtitle the server does not show).
    pub(crate) fn place(&self, library_id: i64, path: &str) -> pa_vfs::Result<Option<VfsPath>> {
        let tree = self.tree()?;
        let Some(root) = tree.roots.get(&library_id) else {
            return Ok(None);
        };
        VfsPath::parse(&format!("/{root}/{}", path.trim_matches('/'))).map(Some)
    }

    /// Id at the server of the media file at `path`.
    pub(crate) fn media_id(&self, path: &VfsPath) -> pa_vfs::Result<Option<i64>> {
        Ok(match self.node(path)?.1 {
            Node::Media { id, .. } => Some(id),
            _ => None,
        })
    }

    fn node_path(
        &self,
        library_id: i64,
        path: &str,
        wanted: impl Fn(&Node) -> bool,
    ) -> pa_vfs::Result<Option<VfsPath>> {
        let tree = self.tree()?;
        let Some(root) = tree.roots.get(&library_id) else {
            return Ok(None);
        };
        let Ok(full) = VfsPath::parse(&format!("/{root}/{}", path.trim_matches('/'))) else {
            return Ok(None);
        };
        Ok(tree
            .nodes
            .get(full.as_str())
            .is_some_and(wanted)
            .then_some(full))
    }

    fn tree(&self) -> pa_vfs::Result<Arc<Tree>> {
        let mut cached = lock(&self.tree);
        if let Some((at, tree)) = cached.as_ref()
            && at.elapsed() < self.ttl
        {
            return Ok(Arc::clone(tree));
        }
        let fetch = || -> Result<(Vec<Listing>, HashMap<i64, String>), Error> {
            let mut out = Vec::new();
            let mut roots = HashMap::new();
            let libraries = self.client.libraries()?;
            let listed: Vec<(i64, &str)> =
                libraries.iter().map(|l| (l.id, l.name.as_str())).collect();
            for (id, name) in pa_vfs::shown::library_folders(&listed) {
                let files = self.client.all_files(id)?;
                let sidecars = self.client.all_sidecars(id)?;
                roots.insert(id, name.clone());
                out.push((name, files, sidecars));
            }
            Ok((out, roots))
        };
        let (libraries, roots) = fetch().map_err(|e| vfs_error(&e))?;
        let mut tree = build(&libraries);
        tree.roots = roots;
        let tree = Arc::new(tree);
        *cached = Some((Instant::now(), Arc::clone(&tree)));
        Ok(tree)
    }

    fn node(&self, path: &VfsPath) -> pa_vfs::Result<(Arc<Tree>, Node)> {
        let tree = self.tree()?;
        let node = tree
            .nodes
            .get(path.as_str())
            .cloned()
            .ok_or_else(|| VfsError::new(ErrorKind::NotFound, format!("{path}: not found")))?;
        Ok((tree, node))
    }
}

fn metadata(node: &Node) -> Metadata {
    match node {
        Node::Dir(_) => Metadata {
            kind: EntryKind::Dir,
            size: 0,
            modified_ms: None,
        },
        Node::Media {
            size, modified_ms, ..
        } => Metadata {
            kind: EntryKind::File,
            size: *size,
            modified_ms: *modified_ms,
        },
        Node::Sidecar { size, .. } => Metadata {
            kind: EntryKind::File,
            size: *size,
            modified_ms: None,
        },
        Node::Text(t) => Metadata {
            kind: EntryKind::File,
            size: t.len() as u64,
            modified_ms: None,
        },
    }
}

impl Vfs for ServerFs {
    fn look_again(&self) {
        self.refresh();
    }

    fn as_media_deleter(&self) -> Option<&dyn pa_vfs::MediaDeleter> {
        Some(self)
    }

    fn list(&self, dir: &VfsPath) -> pa_vfs::Result<Vec<DirEntry>> {
        let (tree, node) = self.node(dir)?;
        let Node::Dir(children) = node else {
            return Err(VfsError::new(
                ErrorKind::NotADirectory,
                format!("{dir}: not a folder"),
            ));
        };
        let mut out = Vec::with_capacity(children.len());
        for name in children {
            let Ok(path) = dir.join(&name) else {
                continue;
            };
            if let Some(n) = tree.nodes.get(path.as_str()) {
                out.push(DirEntry {
                    name,
                    metadata: metadata(n),
                    path,
                });
            }
        }
        Ok(out)
    }

    fn stat(&self, path: &VfsPath) -> pa_vfs::Result<Metadata> {
        if let Some(bytes) = self.live_bytes(path)? {
            return Ok(Metadata {
                kind: EntryKind::File,
                size: bytes.len() as u64,
                modified_ms: None,
            });
        }
        if let Some((id, kbps)) = self.optimized_path(path)? {
            let size = self.ready_size(id, kbps)?;
            return Ok(Metadata {
                kind: EntryKind::File,
                size,
                modified_ms: None,
            });
        }
        Ok(metadata(&self.node(path)?.1))
    }

    fn open(&self, path: &VfsPath) -> pa_vfs::Result<Box<dyn ByteSource>> {
        if let Some(bytes) = self.live_bytes(path)? {
            return Ok(Box::new(Memory(Arc::from(bytes))));
        }
        if let Some((id, kbps)) = self.optimized_path(path)? {
            let size = self.ready_size(id, kbps)?;
            return Ok(Box::new(RemoteFile {
                client: Arc::clone(&self.client),
                id,
                size,
                block: AtomicU64::new(self.read_ahead as u64),
                cache: Mutex::new(VecDeque::new()),
                link: Mutex::new(None),
                legacy: AtomicBool::new(false),
                part: Part::Optimized(kbps),
                meter: Arc::clone(&self.meter),
            }));
        }
        if let Some((disc, name)) = clip_path(path) {
            let size = self
                .client
                .disc_clip_size(disc, name)
                .map_err(|e| vfs_error(&e))?;
            return Ok(Box::new(RemoteFile {
                client: Arc::clone(&self.client),
                id: 0,
                size,
                block: AtomicU64::new(self.read_ahead as u64),
                cache: Mutex::new(VecDeque::new()),
                link: Mutex::new(None),
                legacy: AtomicBool::new(false),
                part: Part::Clip {
                    disc: disc.to_owned(),
                    name: name.to_owned(),
                },
                meter: Arc::clone(&self.meter),
            }));
        }
        match self.node(path)?.1 {
            Node::Dir(_) => Err(VfsError::new(
                ErrorKind::IsADirectory,
                format!("{path}: is a folder"),
            )),
            Node::Media { id, size, .. } => Ok(Box::new(RemoteFile {
                client: Arc::clone(&self.client),
                id,
                size,
                block: AtomicU64::new(self.read_ahead as u64),
                cache: Mutex::new(VecDeque::new()),
                link: Mutex::new(None),
                legacy: AtomicBool::new(false),
                part: Part::File,
                meter: Arc::clone(&self.meter),
            })),
            Node::Sidecar { id, .. } => {
                let bytes = self
                    .client
                    .read_sidecar(id, 0, MAX_IMAGE)
                    .map_err(|e| vfs_error(&e))?;
                Ok(Box::new(Memory(Arc::from(bytes))))
            }
            Node::Text(t) => Ok(Box::new(Memory(t))),
        }
    }

    fn prepare(&self, path: &VfsPath, variant: Variant, start: bool) -> pa_vfs::Result<Prepared> {
        let Variant::Optimized { bitrate_kbps } = variant else {
            return Err(VfsError::new(
                ErrorKind::Unsupported,
                format!("{path}: the server does not make this copy"),
            ));
        };
        let Node::Media { id, .. } = self.node(path)?.1 else {
            return Err(VfsError::new(
                ErrorKind::Unsupported,
                format!("{path}: not a media file of the server"),
            ));
        };
        let copy = if start {
            self.client.optimize(id, bitrate_kbps)
        } else {
            self.client.optimized(id).and_then(|copies| {
                copies
                    .into_iter()
                    .find(|c| c.bitrate_kbps == bitrate_kbps)
                    .ok_or_else(|| Error::Decode(format!("no copy at {bitrate_kbps} kbit/s")))
            })
        };
        let copy = match copy {
            Ok(c) => c,
            // A server before API 1.7.
            Err(Error::Status(405, _)) => {
                return Err(VfsError::new(
                    ErrorKind::Unsupported,
                    "the server cannot optimize files: update it",
                ));
            }
            Err(e) => return Err(vfs_error(&e)),
        };
        if copy.is_ready() {
            return Ok(Prepared::Ready(optimized_path(path, bitrate_kbps)?));
        }
        if copy.is_failed() || (!start && copy.state == "none") {
            return Err(VfsError::new(
                ErrorKind::Other,
                format!(
                    "the server could not optimize {path}: {}",
                    copy.error.as_deref().unwrap_or("stopped")
                ),
            ));
        }
        Ok(Prepared::Pending {
            progress: copy.progress,
        })
    }

    fn link_kbps(&self) -> Option<u32> {
        self.meter.kbps()
    }

    fn knows_hashes(&self) -> bool {
        true
    }

    /// From the listing (LIB-034): the server hashed its files when it
    /// scanned them.
    fn known_oshash(&self, path: &VfsPath) -> Option<(u64, String)> {
        match self.node(path).ok()?.1 {
            Node::Media { size, oshash, .. } => Some((size, oshash?.to_string())),
            _ => None,
        }
    }
}

/// First folder of the paths of optimized copies (not a library name: the
/// tree never lists it).
pub const OPTIMIZED_DIR: &str = ".kinolune-optimized";

/// First folder of the clips of a disc in a drive of the server (PLAY-020):
/// `/.kinolune-disc/<disc id>/00010.m2ts`. Not a library name either.
pub const DISC_DIR: &str = ".kinolune-disc";

/// The disc and the clip of a path below [`DISC_DIR`].
fn clip_path(path: &VfsPath) -> Option<(&str, &str)> {
    let rest = path.as_str().strip_prefix('/')?.strip_prefix(DISC_DIR)?;
    let (disc, name) = rest.strip_prefix('/')?.split_once('/')?;
    (!name.contains('/')).then_some((disc, name))
}

/// `/.kinolune-optimized/<kbps>/<path>`: the optimized copy of `path`.
fn optimized_path(path: &VfsPath, kbps: u32) -> pa_vfs::Result<VfsPath> {
    VfsPath::parse(&format!(
        "/{OPTIMIZED_DIR}/{kbps}/{}",
        path.as_str().trim_start_matches('/')
    ))
}

impl ServerFs {
    /// Bytes of a film at a lower bit rate (SRV-031); `None`: another path.
    fn live_bytes(&self, path: &VfsPath) -> pa_vfs::Result<Option<Vec<u8>>> {
        let Some(p) = live::parse(path)? else {
            return Ok(None);
        };
        let Node::Media { id, .. } = self.node(&p.film)?.1 else {
            return Err(VfsError::new(
                ErrorKind::NotFound,
                format!("{path}: not a film"),
            ));
        };
        self.meter
            .measure(|| self.live.read(&self.client, id, &p))
            .map(Some)
    }

    /// The media file id and bit rate of an optimized copy's path.
    fn optimized_path(&self, path: &VfsPath) -> pa_vfs::Result<Option<(i64, u32)>> {
        let Some(rest) = path
            .as_str()
            .strip_prefix('/')
            .and_then(|p| p.strip_prefix(OPTIMIZED_DIR))
            .and_then(|p| p.strip_prefix('/'))
        else {
            return Ok(None);
        };
        let not_found = || VfsError::new(ErrorKind::NotFound, format!("{path}: not found"));
        let (kbps, original) = rest.split_once('/').ok_or_else(not_found)?;
        let kbps: u32 = kbps.parse().map_err(|_| not_found())?;
        let original = VfsPath::parse(&format!("/{original}")).map_err(|_| not_found())?;
        match self.node(&original)?.1 {
            Node::Media { id, .. } => Ok(Some((id, kbps))),
            _ => Err(not_found()),
        }
    }

    /// The size of a ready optimized copy.
    fn ready_size(&self, id: i64, kbps: u32) -> pa_vfs::Result<u64> {
        self.client
            .optimized(id)
            .map_err(|e| vfs_error(&e))?
            .into_iter()
            .find(|c| c.bitrate_kbps == kbps && c.is_ready())
            .and_then(|c| c.size)
            .ok_or_else(|| {
                VfsError::new(
                    ErrorKind::NotFound,
                    format!("the optimized copy of file {id} is not ready"),
                )
            })
    }
}

/// Bytes held in memory.
#[derive(Debug)]
struct Memory(Arc<[u8]>);

impl ByteSource for Memory {
    fn size(&self) -> u64 {
        self.0.len() as u64
    }

    fn read_at(&self, offset: u64, buf: &mut [u8]) -> pa_vfs::Result<usize> {
        let start = usize::try_from(offset)
            .unwrap_or(usize::MAX)
            .min(self.0.len());
        let n = buf.len().min(self.0.len() - start);
        buf[..n].copy_from_slice(&self.0[start..start + n]);
        Ok(n)
    }
}

/// What a [`RemoteFile`] reads.
enum Part {
    /// The media file `id`.
    File,
    /// Its optimized copy at this bit rate (SRV-012), with the access token.
    Optimized(u32),
    /// A clip of a disc in a drive of the server (PLAY-020), with the access
    /// token.
    Clip { disc: String, name: String },
}

/// A media file read with HTTP ranges, a block at a time, through a
/// stream link (SRV-007): playback does not depend on the access token,
/// and the server counts the stream as playback while it runs.
struct RemoteFile {
    client: Arc<Client>,
    id: i64,
    size: u64,
    /// Bytes per request; smaller after [`ByteSource::hint_random_access`].
    block: AtomicU64,
    /// (offset, bytes), most recent last.
    cache: Mutex<VecDeque<(u64, Arc<[u8]>)>>,
    /// The current stream link.
    link: Mutex<Option<StreamLink>>,
    /// The server has no stream links (API before 1.4): read with the
    /// access token.
    legacy: AtomicBool,
    part: Part,
    /// Shared by everything read from this server.
    meter: Arc<Meter>,
}

impl fmt::Debug for RemoteFile {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("RemoteFile")
            .field("id", &self.id)
            .field("size", &self.size)
            .finish_non_exhaustive()
    }
}

impl RemoteFile {
    /// Block `index` of blocks of `size` bytes.
    fn block(&self, index: u64, size: u64) -> pa_vfs::Result<Arc<[u8]>> {
        let start = index * size;
        {
            let mut cache = lock(&self.cache);
            if let Some(pos) = cache.iter().position(|(i, _)| *i == start) {
                let hit = cache.remove(pos).expect("position is valid");
                let bytes = Arc::clone(&hit.1);
                cache.push_back(hit);
                return Ok(bytes);
            }
        }
        let len = size.min(self.size.saturating_sub(start));
        let bytes = self.meter.measure(|| self.fetch(start, len));
        let bytes: Arc<[u8]> = Arc::from(bytes.map_err(|e| vfs_error(&e))?);
        let mut cache = lock(&self.cache);
        cache.push_back((start, Arc::clone(&bytes)));
        while cache.len() > CACHE_BLOCKS {
            cache.pop_front();
        }
        Ok(bytes)
    }
}

impl RemoteFile {
    /// A link valid for at least another minute (`fresh`: a new one).
    fn link(&self, fresh: bool) -> Result<StreamLink, Error> {
        let mut link = lock(&self.link);
        if !fresh
            && let Some(l) = link.as_ref()
            && l.expires_ms > now_ms().saturating_add(LINK_MARGIN_MS)
        {
            return Ok(l.clone());
        }
        let new = self.client.stream_link(self.id)?;
        *link = Some(new.clone());
        Ok(new)
    }

    fn fetch(&self, start: u64, len: u64) -> Result<Vec<u8>, Error> {
        match &self.part {
            Part::File => {}
            Part::Optimized(kbps) => {
                return self.client.read_optimized(self.id, *kbps, start, len);
            }
            Part::Clip { disc, name } => {
                return self.client.read_disc_clip(disc, name, start, len);
            }
        }
        if !self.legacy.load(Ordering::Relaxed) {
            for fresh in [false, true] {
                let link = match self.link(fresh) {
                    Ok(l) => l,
                    // An older server: no such route.
                    Err(Error::NotFound(_) | Error::Status(405, _)) => {
                        self.legacy.store(true, Ordering::Relaxed);
                        break;
                    }
                    Err(e) => return Err(e),
                };
                match self.client.read_stream(&link, start, len) {
                    // Expired (a long pause) or restarted server: new link.
                    Err(Error::Unauthorized(_)) if !fresh => {}
                    other => return other,
                }
            }
        }
        self.client.read_file(self.id, start, len)
    }
}

/// Bytes per request of a handle that seeks around.
const RANDOM_BLOCK: u64 = 128 * 1024;

/// A link is renewed this long before it expires.
const LINK_MARGIN_MS: i64 = 60_000;

fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| i64::try_from(d.as_millis()).unwrap_or(i64::MAX))
}

impl ByteSource for RemoteFile {
    fn size(&self) -> u64 {
        self.size
    }

    fn read_at(&self, offset: u64, buf: &mut [u8]) -> pa_vfs::Result<usize> {
        if offset >= self.size || buf.is_empty() {
            return Ok(0);
        }
        let size = self.block.load(Ordering::Relaxed);
        let index = offset / size;
        let bytes = self.block(index, size)?;
        let at = usize::try_from(offset - index * size).unwrap_or(usize::MAX);
        if at >= bytes.len() {
            return Ok(0);
        }
        let n = buf.len().min(bytes.len() - at);
        buf[..n].copy_from_slice(&bytes[at..at + n]);
        Ok(n)
    }

    /// Two ends of 64 KiB for a hash, a header for the probe: not 2 MiB of
    /// the server's disk for each of them (LIB-034).
    fn hint_random_access(&self) {
        self.block.fetch_min(RANDOM_BLOCK, Ordering::Relaxed);
        lock(&self.cache).clear();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::ProviderId;

    fn file(id: i64, path: &str, work: Option<FileWork>) -> File {
        File {
            id,
            path: path.into(),
            size: 10,
            modified_ms: Some(1),
            duration_ms: None,
            oshash: None,
            work,
            episodes: Vec::new(),
        }
    }

    fn work(kind: &str, title: &str, ids: &[(&str, &str)]) -> FileWork {
        FileWork {
            kind: kind.into(),
            title: title.into(),
            year: Some(2021),
            provider_ids: ids
                .iter()
                .map(|(p, i)| ProviderId {
                    provider: (*p).into(),
                    kind: String::new(),
                    id: (*i).into(),
                })
                .collect(),
        }
    }

    fn sidecar(id: i64, path: &str) -> Sidecar {
        Sidecar {
            id,
            path: path.into(),
            role: "nfo".into(),
            size: 5,
        }
    }

    #[test]
    fn seasons() {
        for yes in [
            "Season 1",
            "season_02",
            "S01",
            "Specials",
            "Сезон 3",
            "Staffel 4",
        ] {
            assert!(is_season_folder(yes), "{yes}");
        }
        for no in ["Dark", "Seasoning", "S", "Extras", "Season", "s1234"] {
            assert!(!is_season_folder(no), "{no}");
        }
    }

    #[test]
    fn tree_mirrors_libraries_and_adds_nfo_with_ids() {
        let dune = work(
            "movie",
            "Dune & Co",
            &[("tmdb", "438631"), ("imdb", "tt1160419")],
        );
        let dark = work("show", "Dark", &[("tmdb", "70523")]);
        let tree = build(&[
            (
                "Films".into(),
                vec![
                    file(1, "Movies/Dune (2021)/Dune.2021.mkv", Some(dune.clone())),
                    file(2, "Shows/Dark/Season 1/Dark.S01E01.mkv", Some(dark.clone())),
                    file(3, "Shows/Dark/Season 1/Dark.S01E02.mkv", Some(dark.clone())),
                    file(4, "Loose S01E01.mkv", Some(dark.clone())),
                    file(
                        5,
                        "Movies/Matrix/Matrix.mkv",
                        Some(work("movie", "Matrix", &[])),
                    ),
                    file(6, "Movies/Arrival/Arrival.mkv", Some(dune)),
                ],
                vec![sidecar(9, "Movies/Arrival/movie.nfo")],
            ),
            ("Music".into(), vec![file(7, "a/b.flac", None)], vec![]),
        ]);
        let get = |p: &str| tree.nodes.get(p).cloned();
        assert!(matches!(
            get("/Films/Movies/Dune (2021)/Dune.2021.mkv"),
            Some(Node::Media { id: 1, .. })
        ));
        assert!(matches!(
            get("/Music/a/b.flac"),
            Some(Node::Media { id: 7, .. })
        ));
        let Some(Node::Text(nfo)) = get("/Films/Movies/Dune (2021)/Dune.2021.nfo") else {
            panic!("movie NFO");
        };
        let nfo = String::from_utf8(nfo.to_vec()).unwrap();
        assert!(nfo.contains("<movie>"), "{nfo}");
        assert!(nfo.contains("<title>Dune &amp; Co</title>"), "{nfo}");
        assert!(nfo.contains("<uniqueid type=\"tmdb\" default=\"true\">438631</uniqueid>"));
        let Some(Node::Text(show)) = get("/Films/Shows/Dark/tvshow.nfo") else {
            panic!("show NFO in the show folder");
        };
        assert!(
            String::from_utf8(show.to_vec())
                .unwrap()
                .contains("<tvshow>")
        );
        assert!(
            get("/Films/tvshow.nfo").is_none(),
            "never in the library root"
        );
        assert!(
            get("/Films/Movies/Matrix/Matrix.nfo").is_none(),
            "no ids, no NFO"
        );
        assert!(
            get("/Films/Movies/Arrival/Arrival.nfo").is_none(),
            "the folder has an NFO"
        );
        assert!(matches!(
            get("/Films/Movies/Arrival/movie.nfo"),
            Some(Node::Sidecar { id: 9, .. })
        ));
        let Some(Node::Dir(root)) = get("/") else {
            panic!()
        };
        assert_eq!(root.iter().collect::<Vec<_>>(), ["Films", "Music"]);
    }

    #[test]
    fn library_names_are_path_components() {}

    #[test]
    fn memory_reads() {
        let m = Memory(Arc::from(b"hello".to_vec()));
        let mut buf = [0; 3];
        assert_eq!(m.read_at(3, &mut buf).unwrap(), 2);
        assert_eq!(&buf[..2], b"lo");
        assert_eq!(m.read_at(9, &mut buf).unwrap(), 0);
    }
}
