// SPDX-License-Identifier: MPL-2.0
//! Deleting films at the server from the app (SRV-030): the app names the
//! media files, the server says what goes with them and deletes itself, to
//! its trash or for good.
//!
//! Only the owner signed in with a password may. A device that was let in
//! without one asks through the session its owner opened in this run of the
//! app ([`keep_owner`]): the owner types the password once.

use std::collections::BTreeSet;
use std::sync::{Arc, Mutex, PoisonError, Weak};

use pa_vfs::media_delete::{DeletionPlan, PlannedEntry, Reason};
use pa_vfs::{DeletionAnswer, ErrorKind, MediaDeleter, VfsError, VfsPath};
use serde::Deserialize;

use crate::client::Client;
use crate::fs::ServerFs;
use crate::{Error, Result, vfs_error};

/// First minor version of the API that deletes.
const API_MINOR: u32 = 21;

const PLAN: &str = "/api/v1/deletions/plan";

/// Sessions of owners, as long as somebody else holds them.
static OWNERS: Mutex<Vec<Weak<Client>>> = Mutex::new(Vec::new());

/// Lets deletions at the server of `owner` go through this session when the
/// source itself is signed in without the right. Ends with the last `Arc`.
pub fn keep_owner(owner: &Arc<Client>) {
    let mut all = OWNERS.lock().unwrap_or_else(PoisonError::into_inner);
    all.retain(|c| c.strong_count() > 0);
    all.push(Arc::downgrade(owner));
}

/// The sessions owners opened at the server of `client`, the latest first.
pub(crate) fn owners_of(client: &Client) -> Vec<Arc<Client>> {
    let all = OWNERS.lock().unwrap_or_else(PoisonError::into_inner);
    let mut all: Vec<Arc<Client>> = all.iter().filter_map(Weak::upgrade).collect();
    all.retain(|o| o.same_server(client));
    all.reverse();
    all
}

#[derive(Debug, Clone, Deserialize)]
pub(crate) struct PlanEntry {
    library_id: i64,
    path: String,
    folder: bool,
    size: u64,
    reason: String,
}

#[derive(Debug, Clone, Deserialize)]
pub(crate) struct Plan {
    entries: Vec<PlanEntry>,
    blocked: Option<String>,
    /// The folder `blocked` is about.
    #[serde(default)]
    blocked_folder: Option<String>,
}

impl Plan {
    /// Why the server keeps the files; `None` when it does not. A reason
    /// this app does not know yet counts as read-only.
    fn refusal(&self) -> Option<DeletionAnswer> {
        Some(match self.blocked.as_deref()? {
            "off" => DeletionAnswer::Off,
            "read_only" => DeletionAnswer::ReadOnly {
                folder: self.blocked_folder.clone(),
            },
            _ => DeletionAnswer::ReadOnly { folder: None },
        })
    }
}

impl Client {
    /// Sends `body` to `path` with this session, or, when it may not or has
    /// ended, with one the owner of the same server opened.
    ///
    /// `first` is the body of a [`PLAN`] an owner's session is tried with
    /// before `body` goes through it. A request that deletes needs it: one
    /// without an answer may have been carried out, so it is never sent again
    /// through another session.
    fn as_owner<T: serde::de::DeserializeOwned>(
        &self,
        path: &str,
        body: &serde_json::Value,
        first: Option<&serde_json::Value>,
    ) -> Result<T> {
        let refused = match self.post_json(path, body) {
            Err(e @ (Error::Forbidden(_) | Error::Unauthorized(_))) => e,
            Err(Error::NotFound(m)) => {
                let api = self.health()?.api;
                return Err(if api.minor < API_MINOR {
                    Error::Incompatible("the server is too old to delete".into())
                } else {
                    Error::NotFound(m)
                });
            }
            r => return r,
        };
        for owner in owners_of(self) {
            if let Some(first) = first {
                match owner.post_json::<serde::de::IgnoredAny>(PLAN, first) {
                    Err(Error::Forbidden(_) | Error::Unauthorized(_) | Error::Network(_)) => {
                        continue;
                    }
                    Err(e) => return Err(e),
                    Ok(_) => {}
                }
            }
            match owner.post_json(path, body) {
                // Signed out or not the owner after all: the next one.
                Err(Error::Forbidden(_) | Error::Unauthorized(_)) => {}
                // Opened over a way that is gone (at home, and now we are
                // not): the next one too.
                Err(Error::Network(_)) if first.is_none() => {}
                r => return r,
            }
        }
        Err(refused)
    }

    /// Whether both talk to one server, as its certificate proves it; what a
    /// server says of itself is not asked, another one could say the same.
    fn same_server(&self, other: &Self) -> bool {
        match (&self.pinned, &other.pinned) {
            (Some(a), Some(b)) => a == b,
            (None, None) => self.address() == other.address(),
            _ => false,
        }
    }

    /// Whether this session may manage the server: only such one deletes
    /// there. The device of an owner that came in without the password may
    /// not, though its user is the owner (BUG-907).
    ///
    /// # Errors
    ///
    /// The server does not answer or the session ended.
    pub fn manages(&self) -> Result<bool> {
        #[derive(Deserialize)]
        struct Me {
            scope: String,
            method: String,
        }
        let me: Me = self.get_json("/api/v1/auth/me")?;
        Ok(me.scope == "admin" && me.method == "password")
    }

    /// Whether an owner signed in at this server already ([`keep_owner`]),
    /// or this session is theirs.
    #[must_use]
    pub fn has_owner(&self) -> bool {
        self.manages().unwrap_or(false)
            || owners_of(self).iter().any(|o| o.manages().unwrap_or(false))
    }

    pub(crate) fn plan_deletion(&self, files: &[i64]) -> Result<Plan> {
        self.as_owner(PLAN, &serde_json::json!({ "files": files }), None)
    }

    pub(crate) fn delete_files(&self, files: &[i64], permanent: bool) -> Result<()> {
        self.as_owner::<serde::de::IgnoredAny>(
            "/api/v1/deletions",
            &serde_json::json!({ "files": files, "permanent": permanent }),
            Some(&serde_json::json!({ "files": files })),
        )
        .map(|_| ())
    }
}

/// Something in the trash of a server.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct TrashItem {
    pub library_id: i64,
    /// Id inside the trash of that library.
    pub id: String,
    /// Where it was, inside the library.
    pub path: String,
    pub folder: bool,
    pub deleted_ms: i64,
    pub expires_ms: i64,
}

/// A film in the trash with what went with it: one thing for a person.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TrashedFilm {
    pub film: TrashItem,
    /// Its subtitles and pictures.
    pub with: Vec<TrashItem>,
}

/// Deleted together: one request takes less.
const TOGETHER_MS: u64 = 60_000;

/// Puts subtitles and pictures with their film, what was deleted last first.
fn films(items: Vec<TrashItem>) -> Vec<TrashedFilm> {
    let extra = |i: &TrashItem| {
        let name = i.path.rsplit('/').next().unwrap_or_default();
        !i.folder && pa_vfs::media_delete::is_accessory(name)
    };
    let (extras, films): (Vec<_>, Vec<_>) = items.into_iter().partition(extra);
    let mut out: Vec<TrashedFilm> = films
        .into_iter()
        .map(|film| TrashedFilm {
            film,
            with: Vec::new(),
        })
        .collect();
    for i in extras {
        let of = out.iter_mut().find(|f| {
            let path = &f.film.path;
            let name = path.rfind('/').map_or(0, |at| at + 1);
            let stem = path[name..].rfind('.').map_or(path.len(), |at| name + at);
            !f.film.folder
                && f.film.library_id == i.library_id
                && f.film.deleted_ms.abs_diff(i.deleted_ms) < TOGETHER_MS
                && i.path
                    .strip_prefix(&path[..stem])
                    .is_some_and(|rest| rest.starts_with(['.', '-', '_']))
        });
        match of {
            Some(f) => f.with.push(i),
            None => out.push(TrashedFilm {
                film: i,
                with: Vec::new(),
            }),
        }
    }
    out.sort_by_key(|f| std::cmp::Reverse(f.film.deleted_ms));
    out
}

impl Client {
    /// The trash of the server, for its owner; `None` for a server that does
    /// not delete yet.
    pub fn trash(&self) -> Result<Option<Vec<TrashedFilm>>> {
        match self.get_json("/api/v1/deletions") {
            Ok(items) => Ok(Some(films(items))),
            Err(Error::NotFound(_)) => Ok(None),
            Err(e) => Err(e),
        }
    }

    /// Brings `id` of the trash of `library` back to where it was.
    ///
    /// # Errors
    ///
    /// `Status(409)` when there is such a file again.
    pub fn restore_trashed(&self, library: i64, id: &str) -> Result<()> {
        let url = self.trash_url(library, id) + "/restore";
        self.done(&|h| h.post(&url))
    }

    /// Deletes `id` of the trash of `library` for good.
    pub fn purge_trashed(&self, library: i64, id: &str) -> Result<()> {
        let url = self.trash_url(library, id);
        self.done(&|h| h.delete(&url))
    }

    fn trash_url(&self, library: i64, id: &str) -> String {
        self.url(&format!(
            "/api/v1/deletions/{library}/{}",
            crate::client::encode(id)
        ))
    }
}

impl ServerFs {
    /// Ids at the server of the media files at `files`.
    fn ids(&self, files: &[VfsPath]) -> pa_vfs::Result<Vec<i64>> {
        let mut ids = BTreeSet::new();
        for path in files {
            ids.insert(self.media_id(path)?.ok_or_else(|| {
                VfsError::new(
                    ErrorKind::Unsupported,
                    format!("{path}: not a media file of the server"),
                )
            })?);
        }
        Ok(ids.into_iter().collect())
    }
}

/// What a server says of a deletion it did not do (BUG-833).
fn not_done(e: &Error) -> VfsError {
    let kind = match e {
        Error::Status(409, _) => ErrorKind::ReadOnly,
        Error::Status(423, _) => ErrorKind::InUse,
        Error::Status(503, _) => ErrorKind::Unavailable,
        e => return vfs_error(e),
    };
    VfsError::new(kind, e.to_string())
}

impl MediaDeleter for ServerFs {
    fn plan(&self, files: &[VfsPath]) -> pa_vfs::Result<DeletionAnswer> {
        let ids = self.ids(files)?;
        let plan = self
            .client()
            .plan_deletion(&ids)
            .map_err(|e| not_done(&e))?;
        if let Some(refusal) = plan.refusal() {
            return Ok(refusal);
        }
        let mut entries = Vec::with_capacity(plan.entries.len());
        for e in plan.entries {
            let path = self.place(e.library_id, &e.path)?.ok_or_else(|| {
                VfsError::new(ErrorKind::Other, "a library that is not listed".to_owned())
            })?;
            entries.push(PlannedEntry {
                path,
                is_dir: e.folder,
                reason: match e.reason.as_str() {
                    "satellite" => Reason::Satellite,
                    "folder" => Reason::EmptyFolder,
                    _ => Reason::Media,
                },
                size: e.size,
            });
        }
        Ok(DeletionAnswer::Plan(DeletionPlan { entries }))
    }

    fn delete(&self, files: &[VfsPath], permanent: bool) -> pa_vfs::Result<()> {
        let ids = self.ids(files)?;
        self.client()
            .delete_files(&ids, permanent)
            .map_err(|e| not_done(&e))
    }
}

#[cfg(test)]
mod tests {
    use std::io::{BufRead, BufReader, Read, Write};
    use std::net::TcpListener;

    use super::*;
    use crate::{Config, Trust};

    fn refusal(blocked: &str) -> Option<DeletionAnswer> {
        let plan: Plan =
            serde_json::from_str(&format!(r#"{{"entries":[],"size":0{blocked}}}"#)).unwrap();
        plan.refusal()
    }

    #[test]
    fn the_server_says_why_it_keeps_the_files() {
        assert_eq!(refusal(""), None);
        assert_eq!(
            refusal(r#","blocked":"off","blocked_folder":"/media""#),
            Some(DeletionAnswer::Off)
        );
        assert_eq!(
            refusal(r#","blocked":"read_only","blocked_folder":"/media/Films""#),
            Some(DeletionAnswer::ReadOnly {
                folder: Some("/media/Films".into())
            })
        );
        // Without the folder, and a reason of a newer server.
        for blocked in [
            r#","blocked":"read_only""#,
            r#","blocked":"moon_phase","blocked_folder":"/media""#,
        ] {
            assert_eq!(
                refusal(blocked),
                Some(DeletionAnswer::ReadOnly { folder: None }),
                "{blocked}"
            );
        }
    }

    /// Signs everybody in; the name is the access token. «owner» gets a
    /// plan and deletes, «gone» gets no answer, «cut» a plan but no answer
    /// to the deletion, «ended» 401, anybody else 403.
    fn server() -> String {
        let l = TcpListener::bind("127.0.0.1:0").unwrap();
        let address = format!("http://{}", l.local_addr().unwrap());
        std::thread::spawn(move || {
            for s in l.incoming() {
                let mut s = s.unwrap();
                let mut r = BufReader::new(s.try_clone().unwrap());
                let mut first = String::new();
                r.read_line(&mut first).unwrap();
                let (mut len, mut who) = (0, String::new());
                loop {
                    let mut h = String::new();
                    r.read_line(&mut h).unwrap();
                    let h = h.trim_end().to_ascii_lowercase();
                    if h.is_empty() {
                        break;
                    }
                    if let Some(v) = h.strip_prefix("content-length:") {
                        len = v.trim().parse().unwrap();
                    }
                    if let Some(v) = h.strip_prefix("authorization: bearer ") {
                        who = v.trim().to_owned();
                    }
                }
                let mut body = vec![0; len];
                r.read_exact(&mut body).unwrap();
                let (status, answer) = if first.starts_with("POST /api/v1/auth/login") {
                    let body: serde_json::Value = serde_json::from_slice(&body).unwrap();
                    let answer = serde_json::json!({
                        "access_token": body["name"], "expires_in": 900, "refresh_token": "r",
                    });
                    (200, answer.to_string())
                } else if first.starts_with("POST /api/v1/deletions") {
                    let plan = first.contains("/deletions/plan");
                    match who.as_str() {
                        "cut" if !plan => continue,
                        "owner" | "cut" => (200, r#"{"entries":[]}"#.to_owned()),
                        "gone" => continue,
                        "ended" => (401, "{}".to_owned()),
                        _ => (403, "{}".to_owned()),
                    }
                } else if first.starts_with("GET /api/v1/auth/me") {
                    let (scope, method) = match who.as_str() {
                        "owner" => ("admin", "password"),
                        "pin" => ("admin", "pin"),
                        _ => ("member", "device"),
                    };
                    let user = serde_json::json!({ "role": "admin" });
                    let me = serde_json::json!({
                        "scope": scope, "method": method, "user": user,
                    });
                    (200, me.to_string())
                } else {
                    (401, "{}".to_owned())
                };
                write!(
                    s,
                    "HTTP/1.1 {status} X\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{answer}",
                    answer.len()
                )
                .unwrap();
            }
        });
        address
    }

    fn signed_in(address: &str, name: &str) -> Arc<Client> {
        let config = Config::new(address, Trust::System).unwrap();
        let client = Client::new(&config).unwrap();
        client.login(name, "a long password").unwrap();
        Arc::new(client)
    }

    /// BUG-904: an owner's session opened at home does not answer away from
    /// it, another one ended: the one that works is found behind them.
    #[test]
    fn an_owner_session_without_a_connection_is_passed_over() {
        let address = server();
        let (device, old) = (signed_in(&address, "tv"), signed_in(&address, "ended"));
        let (owner, ended) = (signed_in(&address, "owner"), signed_in(&address, "ended"));
        let gone = signed_in(&address, "gone");
        keep_owner(&gone);
        assert!(matches!(gone.plan_deletion(&[1]), Err(Error::Network(_))));
        // Nobody else: the refusal of the source itself, so that the app asks
        // for the owner.
        assert!(matches!(
            device.plan_deletion(&[1]),
            Err(Error::Forbidden(_))
        ));
        assert!(matches!(
            old.plan_deletion(&[1]),
            Err(Error::Unauthorized(_))
        ));
        drop(gone);

        let gone = signed_in(&address, "gone");
        keep_owner(&owner);
        keep_owner(&ended);
        keep_owner(&gone);
        assert!(device.plan_deletion(&[1]).is_ok());
        // BUG-904: the source's own session may have ended too.
        let old = signed_in(&address, "ended");
        assert!(old.plan_deletion(&[1]).is_ok());
    }

    /// BUG-907: the device of the owner came in without the password. It may
    /// not delete, so the password is asked for, and taken.
    #[test]
    fn a_device_of_the_owner_is_not_the_owner() {
        let address = server();
        let (device, pin) = (signed_in(&address, "tv"), signed_in(&address, "pin"));
        assert!(!device.manages().unwrap());
        assert!(!pin.manages().unwrap());
        assert!(!device.has_owner());
        let owner = signed_in(&address, "owner");
        assert!(owner.manages().unwrap());
        keep_owner(&owner);
        assert!(device.has_owner());
    }

    /// A deletion without an answer may have been carried out: it is not
    /// sent again, and it does not look like a missing right.
    #[test]
    fn a_deletion_without_an_answer_is_not_repeated() {
        let address = server();
        let device = signed_in(&address, "tv");
        let (owner, cut) = (signed_in(&address, "owner"), signed_in(&address, "cut"));
        keep_owner(&owner);
        keep_owner(&cut);
        assert!(matches!(
            device.delete_files(&[1], true),
            Err(Error::Network(_))
        ));
        drop(cut);
        // A session that is gone is found out by the plan, before anything.
        let gone = signed_in(&address, "gone");
        keep_owner(&gone);
        assert!(device.delete_files(&[1], true).is_ok());
        drop(owner);
        assert!(matches!(
            device.delete_files(&[1], true),
            Err(Error::Forbidden(_))
        ));
    }

    #[test]
    fn another_sign_in_goes_the_same_way() {
        let address = server();
        let device = signed_in(&address, "tv");
        let owner = device.without_session().unwrap();
        assert_eq!(owner.address(), device.address());
        assert!(owner.access().is_none());
        owner.login("owner", "a long password").unwrap();
        assert_eq!(device.access().as_deref(), Some("tv"));
    }

    fn item(id: &str, path: &str, deleted_ms: i64) -> TrashItem {
        TrashItem {
            library_id: 1,
            id: id.into(),
            path: path.into(),
            folder: !path.contains(".m") && !path.contains(".s"),
            deleted_ms,
            expires_ms: 0,
        }
    }

    /// BUG-833: each reason has its own words in the app; only a 403 asks for
    /// the owner.
    #[test]
    fn a_refusal_says_what_is_in_the_way() {
        let kind = |status| not_done(&Error::Status(status, "x".into())).kind();
        assert_eq!(kind(409), ErrorKind::ReadOnly);
        assert_eq!(kind(423), ErrorKind::InUse);
        assert_eq!(kind(503), ErrorKind::Unavailable);
        assert_eq!(
            not_done(&Error::Forbidden("x".into())).kind(),
            ErrorKind::PermissionDenied
        );
    }

    #[test]
    fn a_film_in_the_trash_keeps_its_subtitles() {
        let got = films(vec![
            item("a", "Dune.2021.mkv", 1_000),
            item("b", "Dune.2021.ru.srt", 1_005),
            item("c", "Dune.2021.srt", 500_000),
            item("d", "Heat (1995)", 2_000),
            item("e", "Season.1/Dark", 3_000),
        ]);
        let ids: Vec<_> = got
            .iter()
            .map(|f| {
                let with: Vec<_> = f.with.iter().map(|w| w.id.as_str()).collect();
                (f.film.id.as_str(), with)
            })
            .collect();
        assert_eq!(
            ids,
            [
                ("c", vec![]),
                ("e", vec![]),
                ("d", vec![]),
                ("a", vec!["b"])
            ]
        );
    }
}
