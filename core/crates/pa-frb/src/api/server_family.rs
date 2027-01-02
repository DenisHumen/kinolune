// SPDX-License-Identifier: MPL-2.0
//! One library of all the user's own servers in the app (SRV-025,
//! ADR-0193 «Семья серверов»).
//!
//! The servers are the Kinolune sources of the app (each signed in with
//! its own refresh token, SRV-006). [`server_family_catalog`] asks all of
//! them through `pa_remote::Family` and unites the answers: a work on two
//! servers is one entry with two sources; a server that does not answer
//! is left out silently and comes back on the next call. Posters are read
//! from the servers into the app's cache folder once.
//!
//! "Settings → Servers → Merge servers" uses [`server_family_admin`]: the
//! owner's session of a source (the account the source signed in with),
//! over the same pinned TLS connection, and the family calls of
//! [`CoreServerAdmin`].
//!
//! Every call blocks on the network.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, PoisonError};
use std::time::{Duration, Instant};

use pa_remote::model::{ImageKind, ItemKind, ListKind};
use pa_remote::union::UnitedItem;
use pa_remote::{Client, Family, FamilyCatalog};
use pa_sources::SourceKind;

use super::library::CoreLibrary;
use super::server_admin::{CoreServerAdmin, CoreServerAdminError};

type AdminResult<T> = Result<T, CoreServerAdminError>;
use super::sources::CoreSources;

/// Poster width asked from the server.
const POSTER_WIDTH: u32 = 342;
/// Posters read at once.
const POSTER_THREADS: usize = 6;

/// Where a work is stored.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreFamilySource {
    /// The server.
    pub server_id: String,
    /// The app's Kinolune source of that server, if the app has one.
    pub source_id: Option<i64>,
    /// Name of that source (the server as the user named it).
    pub server_name: String,
    /// Library on the server.
    pub library_id: i64,
    /// Path inside the library.
    pub path: String,
    /// Equal for the same file on two servers (LIB-034); `None` when a
    /// server does not tell.
    pub content_id: Option<String>,
}

/// An entry of the united catalog.
#[derive(Debug, Clone, PartialEq)]
pub struct CoreFamilyItem {
    /// `tmdb:movie:<id>`, `tmdb:tv:<id>` or the global id of the item.
    pub key: String,
    /// `movie`, `show`, `episode` or `track`.
    pub kind: String,
    pub title: String,
    pub original_title: Option<String>,
    pub year: Option<i64>,
    pub overview: Option<String>,
    pub tmdb_id: Option<i64>,
    pub duration_ms: Option<i64>,
    pub added_ms: Option<i64>,
    /// Poster in the app's cache folder, if the server has one.
    pub poster_path: Option<String>,
    /// Every server that has it now, in order.
    pub sources: Vec<CoreFamilySource>,
}

/// A server of the user as the app sees it now.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreFamilyServer {
    pub source_id: i64,
    pub name: String,
    /// `https://host:port`.
    pub address: String,
    /// Known once it answered.
    pub server_id: Option<String>,
    /// `online`, `offline` (left out silently) or `sign_in` (the user has
    /// to sign it in again).
    pub state: String,
    /// What the server calls itself (API 1.31); `None`: not known.
    pub own_name: Option<String>,
}

/// The united catalog of the user's servers.
#[derive(Debug, Clone, PartialEq)]
pub struct CoreFamilyCatalog {
    pub items: Vec<CoreFamilyItem>,
    pub servers: Vec<CoreFamilyServer>,
    /// Some posters are still to be read: call again (BUG-415).
    pub more_posters: bool,
}

struct Member {
    source_id: i64,
    name: String,
    address: String,
    fs: Option<Arc<pa_remote::ServerFs>>,
}

/// How long the name a server said counts: the catalog is read every minute
/// and for two kinds at once.
const NAME_FOR: Duration = Duration::from_secs(50);

/// What the server of `m` calls itself (BUG-761).
fn own_name(m: &Member) -> Option<String> {
    static SAID: Mutex<BTreeMap<String, (Instant, Option<String>)>> = Mutex::new(BTreeMap::new());
    let said = || SAID.lock().unwrap_or_else(PoisonError::into_inner);
    if let Some((at, name)) = said().get(&m.address)
        && at.elapsed() < NAME_FOR
    {
        return name.clone();
    }
    let name = m.fs.as_ref()?.client().server_name().ok()?;
    said().insert(m.address.clone(), (Instant::now(), name.clone()));
    name
}

fn members(sources: &CoreSources) -> AdminResult<Vec<Member>> {
    let list = sources.inner.list().map_err(|e| CoreServerAdminError {
        code: "other".into(),
        message: e.to_string(),
    })?;
    Ok(list
        .into_iter()
        .filter(|s| s.kind == SourceKind::Kinolune && s.enabled)
        .map(|s| {
            let fs = sources.inner.kinolune(s.id).ok();
            Member {
                source_id: s.id,
                name: s.name,
                address: fs
                    .as_ref()
                    .map_or_else(|| s.uri.clone(), |f| f.client().address().to_owned()),
                fs,
            }
        })
        .collect())
}

fn kind_name(kind: ItemKind) -> &'static str {
    match kind {
        ItemKind::Movie => "movie",
        ItemKind::Show => "show",
        ItemKind::Episode => "episode",
        ItemKind::Track => "track",
        _ => "other",
    }
}

/// File name of a cached poster: only characters safe in any file system.
fn poster_file(dir: &Path, server_id: &str, id: &str) -> PathBuf {
    let clean = |s: &str| -> String {
        s.chars()
            .map(|c| if c.is_ascii_alphanumeric() { c } else { '_' })
            .collect()
    };
    dir.join(format!("{}-{}.jpg", clean(server_id), clean(id)))
}

/// Reads the posters the cache lacks, for `wait` at most: titles do not wait
/// for the pictures of a big library (BUG-415). Also tells whether some were
/// left for the next call. A poster that fails is left out.
fn posters(
    items: &[UnitedItem],
    clients: &HashMap<String, Arc<Client>>,
    dir: &Path,
    wait: Duration,
) -> (Vec<Option<String>>, bool) {
    let until = Instant::now() + wait;
    let left = AtomicBool::new(false);
    let _ = std::fs::create_dir_all(dir);
    let jobs: Vec<_> = items
        .iter()
        .map(|u| {
            if !u.item.has_poster {
                return None;
            }
            // The metadata shown is that of the first online copy.
            let server = u.sources.first()?.server_id.clone();
            let id = match u.item.uid.split_once(':') {
                Some((_, id)) if !u.item.uid.is_empty() => id.to_owned(),
                _ => u.item.id.clone(),
            };
            Some((server, id))
        })
        .collect();
    let mut out = vec![None; jobs.len()];
    let chunk = jobs.len().div_ceil(POSTER_THREADS).max(1);
    std::thread::scope(|scope| {
        for (slots, jobs) in out.chunks_mut(chunk).zip(jobs.chunks(chunk)) {
            let left = &left;
            scope.spawn(move || {
                for (slot, job) in slots.iter_mut().zip(jobs) {
                    let Some((server, id)) = job else { continue };
                    let path = poster_file(dir, server, id);
                    if !path.exists() {
                        let Some(client) = clients.get(server) else {
                            continue;
                        };
                        if Instant::now() >= until {
                            left.store(true, Ordering::Relaxed);
                            continue;
                        }
                        match client.image(id, ImageKind::Poster, Some(POSTER_WIDTH)) {
                            Ok(bytes) => {
                                let tmp = path.with_extension("part");
                                if std::fs::write(&tmp, bytes).is_err()
                                    || std::fs::rename(&tmp, &path).is_err()
                                {
                                    continue;
                                }
                            }
                            Err(_) => continue,
                        }
                    }
                    *slot = Some(path.to_string_lossy().into_owned());
                }
            });
        }
    });
    (out, left.into_inner())
}

fn assemble(
    members: &[Member],
    catalog: FamilyCatalog,
    poster_dir: Option<&Path>,
    poster_wait: Duration,
) -> CoreFamilyCatalog {
    let by_address: HashMap<&str, &Member> =
        members.iter().map(|m| (m.address.as_str(), m)).collect();
    let source_of = |server_id: &str| -> Option<&Member> {
        catalog
            .addresses
            .get(server_id)
            .and_then(|a| by_address.get(a.as_str()).copied())
    };
    let clients: HashMap<String, Arc<Client>> = catalog
        .addresses
        .iter()
        .filter_map(|(id, address)| {
            let m = by_address.get(address.as_str())?;
            Some((id.clone(), Arc::clone(m.fs.as_ref()?.client())))
        })
        .collect();
    let (posters, more_posters) = match poster_dir {
        Some(dir) => posters(&catalog.items, &clients, dir, poster_wait),
        None => (vec![None; catalog.items.len()], false),
    };
    let items = catalog
        .items
        .iter()
        .zip(posters)
        .map(|(u, poster_path)| CoreFamilyItem {
            key: u.key.clone(),
            kind: kind_name(u.item.kind).to_owned(),
            title: u.item.title.clone(),
            original_title: u.item.original_title.clone(),
            year: u.item.year,
            overview: u.item.overview.clone(),
            tmdb_id: u.item.tmdb_id,
            duration_ms: u.item.duration_ms,
            added_ms: u.item.added_ms,
            poster_path,
            sources: u
                .sources
                .iter()
                .map(|s| {
                    let m = source_of(&s.server_id);
                    CoreFamilySource {
                        server_id: s.server_id.clone(),
                        source_id: m.map(|m| m.source_id),
                        server_name: m.map(|m| m.name.clone()).unwrap_or_default(),
                        library_id: s.library_id,
                        path: s.path.clone(),
                        content_id: s.content_id.clone(),
                    }
                })
                .collect(),
        })
        .collect();
    let servers = members
        .iter()
        .map(|m| {
            let server_id = catalog
                .addresses
                .iter()
                .find(|(_, a)| a.as_str() == m.address)
                .map(|(id, _)| id.clone());
            let state = if server_id.is_some() {
                "online"
            } else if m.fs.is_none() || catalog.needs_sign_in.contains(&m.address) {
                "sign_in"
            } else {
                "offline"
            };
            CoreFamilyServer {
                own_name: server_id.as_ref().and_then(|_| own_name(m)),
                source_id: m.source_id,
                name: m.name.clone(),
                address: m.address.clone(),
                server_id,
                state: state.into(),
            }
        })
        .collect();
    CoreFamilyCatalog {
        items,
        servers,
        more_posters,
    }
}

/// Takes out of `catalog` what the app's own library has under another kind
/// (BUG-901): the server calls a file a film, the person said it is a series.
/// Its own card is there already, and the server's would be an empty second
/// one. What cannot be asked now stays.
fn without_own(library: &CoreLibrary, members: &[Member], catalog: &mut CoreFamilyCatalog) {
    let mut roots: HashMap<(i64, i64), Option<String>> = HashMap::new();
    let mut places = Vec::new();
    let mut titles = Vec::new();
    for (i, item) in catalog.items.iter().enumerate() {
        let series = match item.kind.as_str() {
            "movie" => false,
            "show" => true,
            _ => continue,
        };
        for s in &item.sources {
            let Some(source_id) = s.source_id else {
                continue;
            };
            let path = s.path.trim_matches('/');
            // A show that lies in the folder of the library itself.
            if path.is_empty() {
                continue;
            }
            let root = roots.entry((source_id, s.library_id)).or_insert_with(|| {
                let m = members.iter().find(|m| m.source_id == source_id)?;
                m.fs.as_ref()?.root_of(s.library_id).ok()?
            });
            if let Some(root) = root {
                places.push(i);
                titles.push(pa_catalog::ServerTitle {
                    source_id,
                    path: format!("{root}/{path}"),
                    series,
                    tmdb_id: item.tmdb_id,
                });
            }
        }
    }
    match library.catalog().of_another_kind(&titles) {
        Ok(known) => {
            let own: HashSet<usize> = places
                .into_iter()
                .zip(known)
                .filter_map(|(i, known)| known.then_some(i))
                .collect();
            let mut i = 0;
            catalog.items.retain(|_| {
                i += 1;
                !own.contains(&(i - 1))
            });
        }
        Err(e) => {
            tracing::warn!(target: "pa_frb::server_family", error = %e, "own titles not read")
        }
    }
}

fn family(members: &[Member]) -> Family {
    Family::new(
        members
            .iter()
            .filter_map(|m| m.fs.as_ref().map(|f| Arc::clone(f.client())))
            .collect(),
    )
}

fn list_kind(kind: &str) -> ListKind {
    if kind == "shows" || kind == "show" {
        ListKind::Shows
    } else {
        ListKind::Movies
    }
}

/// `movies` or `shows` of all the user's servers that answer, united.
/// Posters go to `poster_dir` (`None`: no posters); new ones are read for
/// `poster_wait_ms` at most. Without what `library` has under another kind.
pub fn server_family_catalog(
    library: &CoreLibrary,
    sources: &CoreSources,
    kind: String,
    poster_dir: Option<String>,
    poster_wait_ms: u32,
) -> Result<CoreFamilyCatalog, CoreServerAdminError> {
    let members = members(sources)?;
    let catalog = family(&members).catalog(list_kind(&kind));
    let mut out = assemble(
        &members,
        catalog,
        poster_dir.as_deref().map(Path::new),
        Duration::from_millis(poster_wait_ms.into()),
    );
    without_own(library, &members, &mut out);
    Ok(out)
}

/// Search on all the user's servers that answer, united.
pub fn server_family_search(
    library: &CoreLibrary,
    sources: &CoreSources,
    text: String,
    limit: u32,
    poster_dir: Option<String>,
    poster_wait_ms: u32,
) -> Result<CoreFamilyCatalog, CoreServerAdminError> {
    let members = members(sources)?;
    let found = family(&members).search(text.trim(), limit.clamp(1, 200));
    let mut out = assemble(
        &members,
        found,
        poster_dir.as_deref().map(Path::new),
        Duration::from_millis(poster_wait_ms.into()),
    );
    without_own(library, &members, &mut out);
    Ok(out)
}

/// Path inside source `source_id` of a file of the united catalog, for the
/// app's stream proxy (`fileStreamUri`); `None` when the server no longer
/// has it.
pub fn server_family_file(
    sources: &CoreSources,
    source_id: i64,
    library_id: i64,
    path: String,
) -> Result<Option<String>, CoreServerAdminError> {
    let fs = sources
        .inner
        .kinolune(source_id)
        .map_err(|e| CoreServerAdminError {
            code: "unauthorized".into(),
            message: e.to_string(),
        })?;
    let found = fs
        .path_of(library_id, &path)
        .map_err(|e| CoreServerAdminError {
            code: "network".into(),
            message: e.message().to_owned(),
        })?;
    Ok(found.map(|p| p.as_str().trim_start_matches('/').to_owned()))
}

/// How long a tap on a title of a server waits for its page (BUG-415).
const TITLE_WAIT: Duration = Duration::from_secs(15);

/// The item id of a title of the united catalog in the app's own library;
/// brings it there when the scan has not reached it yet (BUG-415). `path` is
/// the file of a movie or the folder of a show. `None` when the server has
/// it no more, or a scan needs longer.
pub fn server_family_title(
    library: &CoreLibrary,
    sources: &CoreSources,
    source_id: i64,
    library_id: i64,
    path: String,
    series: bool,
    tmdb_id: Option<i64>,
) -> Result<Option<String>, CoreServerAdminError> {
    let error = |code: &str, message: String| CoreServerAdminError {
        code: code.into(),
        message,
    };
    // A show whose files lie in the library's own folder has no folder that
    // is only its own.
    if path.trim_matches('/').is_empty() && tmdb_id.is_none() {
        return Ok(None);
    }
    let fs = sources
        .inner
        .kinolune(source_id)
        .map_err(|e| error("unauthorized", e.to_string()))?;
    let Some(path) = fs
        .title_path(library_id, &path)
        .map_err(|e| error("network", e.message().to_owned()))?
    else {
        return Ok(None);
    };
    let title = pa_catalog::ServerTitle {
        source_id,
        path: path.as_str().to_owned(),
        series,
        tmdb_id,
    };
    Ok(library
        .catalog()
        .bring_server_title(&title, TITLE_WAIT)
        .map_err(|e| error("library", e.to_string()))?
        .map(|i| i.to_string()))
}

/// The session of source `source_id` for "Merge servers": the account the
/// source signed in with. Family calls answer `forbidden` unless it is the
/// owner signed in with a password; the app then asks for the owner's
/// password ([`CoreServerAdmin::sign_in`]).
pub fn server_family_admin(
    sources: &CoreSources,
    source_id: i64,
) -> Result<CoreServerAdmin, CoreServerAdminError> {
    let source = sources
        .inner
        .get(source_id)
        .map_err(|e| CoreServerAdminError {
            code: "not_found".into(),
            message: e.to_string(),
        })?;
    let fs = sources
        .inner
        .kinolune(source_id)
        .map_err(|e| CoreServerAdminError {
            code: "unauthorized".into(),
            message: e.to_string(),
        })?;
    Ok(CoreServerAdmin::from_client(
        Arc::clone(fs.client()),
        source.username.unwrap_or_default(),
    ))
}

/// Signs in as the owner of the server of source `source_id`, over the way
/// the source itself uses now: also away from home (BUG-904). The source
/// keeps its own session. A source that is not signed in has no way yet, and
/// its home address is asked.
pub fn server_owner_sign_in(
    sources: &CoreSources,
    source_id: i64,
    name: String,
    password: String,
) -> Result<CoreServerAdmin, CoreServerAdminError> {
    let error = |code: &str, message: String| CoreServerAdminError {
        code: code.into(),
        message,
    };
    let source = sources
        .inner
        .get(source_id)
        .map_err(|e| error("not_found", e.to_string()))?;
    let fs = match sources.inner.kinolune(source_id) {
        Ok(fs) => fs,
        Err(pa_sources::Error::Source {
            kind: pa_vfs::ErrorKind::AuthenticationFailed,
            ..
        }) => {
            return CoreServerAdmin::sign_in(source.uri, source.options.tls_pin, name, password);
        }
        Err(e) => return Err(error("network", e.to_string())),
    };
    let home = pa_remote::normalize_address(&source.uri)?;
    let client = fs.client().without_session()?;
    CoreServerAdmin::sign_in_with(client, Some(home), &name, &password)
}

/// A new family key (64 hex characters): stays in memory, goes to the
/// servers only over their pinned TLS sessions.
#[flutter_rust_bridge::frb(sync)]
pub fn server_family_new_key() -> String {
    pa_remote::admin::new_family_key()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn poster_files_are_safe_names() {
        let p = poster_file(Path::new("/c"), "1b2c-3d", "m/../12");
        assert_eq!(p, Path::new("/c/1b2c_3d-m____12.jpg"));
    }

    #[test]
    fn kinds() {
        assert_eq!(list_kind("shows"), ListKind::Shows);
        assert_eq!(list_kind("movies"), ListKind::Movies);
        assert_eq!(kind_name(ItemKind::Show), "show");
    }

    #[test]
    fn an_offline_server_is_reported_not_raised() {
        let members = vec![Member {
            source_id: 7,
            name: "NAS".into(),
            address: "https://nas:8487".into(),
            fs: None,
        }];
        let out = assemble(&members, FamilyCatalog::default(), None, Duration::ZERO);
        assert!(out.items.is_empty());
        assert_eq!(out.servers[0].state, "sign_in");
        assert_eq!(out.servers[0].server_id, None);
        assert_eq!(out.servers[0].own_name, None);
    }
}
