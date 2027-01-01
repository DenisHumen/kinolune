// SPDX-License-Identifier: MPL-2.0
//! Plex Media Servers (NET-012, ADR-0131) for Dart.
//!
//! A Plex source is a source like the others (`CoreSources`): its
//! libraries are scanned into the library and its files play through the
//! stream proxy. [`CorePlex`] adds the sign-in, which needs no password:
//!
//! 1. [`CorePlex::start`] — a code to show with `plex.tv/link`;
//! 2. [`CorePlex::poll`] every few seconds until the user entered it;
//! 3. if the account is in a Plex Home with several users,
//!    [`CorePlex::switch_user`] (with the user's PIN when protected);
//! 4. if there are several servers, the user picks one;
//! 5. [`CorePlex::finish`] picks the connection that answers (local, then
//!    remote, then relay) and adds the source. The server token goes to
//!    the secret store; the account token is dropped with the sign-in.
//!
//! Every method but [`CorePlex::cancel`] blocks on the network.

use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, PoisonError};

use flutter_rust_bridge::frb;
use pa_sources as s;

use super::library::CoreLibrary;
use super::sources::{CoreManagedSource, SourcesError};

type PlexResult<T> = std::result::Result<T, SourcesError>;

fn no_sign_in() -> SourcesError {
    SourcesError {
        code: "other".into(),
        message: "no such Plex sign-in".into(),
    }
}

/// A sign-in waiting for its code.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CorePlexPin {
    pub handle: u64,
    /// Four characters to enter at [`link_url`](Self::link_url).
    pub code: String,
    /// `https://plex.tv/link`.
    pub link_url: String,
}

/// A user of the account's Plex Home.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CorePlexUser {
    pub uuid: String,
    pub name: String,
    /// The Home's owner (the signed-in account).
    pub admin: bool,
    /// Switching to this user needs their PIN.
    pub protected: bool,
    /// A managed user with restrictions.
    pub restricted: bool,
}

/// A server the user can reach.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CorePlexServer {
    /// Machine identifier.
    pub id: String,
    pub name: String,
    pub version: String,
    /// The user owns it (else it is shared with them).
    pub owned: bool,
    /// Online, as plex.tv last saw it.
    pub online: bool,
    /// The one to preselect (matches the server found on the LAN, or
    /// the only one).
    pub suggested: bool,
}

/// Where the sign-in stands after [`CorePlex::poll`] or
/// [`CorePlex::switch_user`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CorePlexState {
    /// The code has been entered.
    pub linked: bool,
    /// The account's display name.
    pub account: String,
    /// The Home users (empty without a Home, or with only the account).
    pub users: Vec<CorePlexUser>,
    /// The uuid of the user the servers are listed for.
    pub current_user: Option<String>,
    pub servers: Vec<CorePlexServer>,
}

/// A Plex server added as a source.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CorePlexAdded {
    pub source: CoreManagedSource,
    /// How it is reached: `local`, `remote` or `relay`.
    pub connection: String,
}

struct Pending {
    /// `None` while a request of the sign-in runs. The entry stays in the
    /// map meanwhile: without it the sign-in was cancelled.
    sign_in: Option<s::PlexSignIn>,
    /// A server found on the LAN (its URL), to preselect.
    hint: Option<String>,
}

/// Plex sign-ins over the sources of one library.
#[frb(opaque)]
pub struct CorePlex {
    sources: Arc<s::SourceManager>,
    pending: Mutex<HashMap<u64, Pending>>,
    next: AtomicU64,
}

fn state(si: &s::PlexSignIn, hint: Option<&str>, linked: bool) -> CorePlexState {
    let suggested = si
        .suggested_server(hint)
        .map(|r| r.client_identifier.clone());
    // A Home with only the account has nothing to choose.
    let users = if si.users().len() > 1 {
        si.users()
            .iter()
            .map(|u| CorePlexUser {
                uuid: u.uuid.clone(),
                name: u.display_name().to_owned(),
                admin: u.admin,
                protected: u.protected,
                restricted: u.restricted,
            })
            .collect()
    } else {
        Vec::new()
    };
    CorePlexState {
        linked,
        account: si
            .account()
            .map(|a| a.display_name().to_owned())
            .unwrap_or_default(),
        users,
        current_user: si.current_user().map(str::to_owned),
        servers: si
            .servers()
            .iter()
            .map(|r| CorePlexServer {
                id: r.client_identifier.clone(),
                name: r.name.clone(),
                version: r.product_version.clone(),
                owned: r.owned,
                online: r.presence,
                suggested: suggested.as_deref() == Some(r.client_identifier.as_str()),
            })
            .collect(),
    }
}

impl CorePlex {
    /// Opens the Plex sign-in for `library`, with the secret store whose
    /// fallback file is in `data_dir` (the same as for `CoreSources.open`).
    pub fn open(library: &CoreLibrary, data_dir: String) -> PlexResult<CorePlex> {
        let catalog = library.catalog();
        let opened =
            crate::shared::secret_store(std::path::Path::new(&data_dir)).map_err(s::Error::from)?;
        let sources = s::SourceManager::open(catalog.path(), Arc::clone(&opened.store))?;
        Ok(Self {
            sources: Arc::new(sources),
            pending: Mutex::new(HashMap::new()),
            next: AtomicU64::new(1),
        })
    }

    /// Starts a sign-in as a device named `device_name`: show the code
    /// and the link, then [`poll`](Self::poll). `hint`: the URL of a
    /// server found on the LAN (or of the source that signs in again),
    /// preselected later.
    pub fn start(&self, device_name: String, hint: Option<String>) -> PlexResult<CorePlexPin> {
        let sign_in = s::PlexSignIn::start(&device_name)?;
        let handle = self.next.fetch_add(1, Ordering::Relaxed);
        let out = CorePlexPin {
            handle,
            code: sign_in.code().to_owned(),
            link_url: s::PLEX_LINK_URL.to_owned(),
        };
        self.pending
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .insert(
                handle,
                Pending {
                    sign_in: Some(sign_in),
                    hint: hint.filter(|h| !h.trim().is_empty()),
                },
            );
        Ok(out)
    }

    /// Takes the sign-in of `handle` out for a request, with its hint. The
    /// request runs without the lock: [`cancel`](Self::cancel) is called on
    /// the UI thread and must not wait for the network (BUG-735).
    fn take(&self, handle: u64) -> PlexResult<(s::PlexSignIn, Option<String>)> {
        let mut pending = self.pending.lock().unwrap_or_else(PoisonError::into_inner);
        let p = pending.get_mut(&handle).ok_or_else(no_sign_in)?;
        let sign_in = p.sign_in.take().ok_or_else(no_sign_in)?;
        Ok((sign_in, p.hint.clone()))
    }

    /// Puts a sign-in back after [`take`](Self::take); `false` if it was
    /// cancelled meanwhile (then it is dropped).
    fn put_back(&self, handle: u64, sign_in: s::PlexSignIn) -> bool {
        let mut pending = self.pending.lock().unwrap_or_else(PoisonError::into_inner);
        match pending.get_mut(&handle) {
            Some(p) => {
                p.sign_in = Some(sign_in);
                true
            }
            None => false,
        }
    }

    /// Whether the code of `handle` has been entered; once it has, the
    /// Home users and the servers.
    pub fn poll(&self, handle: u64) -> PlexResult<CorePlexState> {
        let (mut sign_in, hint) = self.take(handle)?;
        let result = sign_in
            .poll()
            .map(|linked| state(&sign_in, hint.as_deref(), linked));
        if !self.put_back(handle, sign_in) {
            return Err(no_sign_in());
        }
        Ok(result?)
    }

    /// Switches to Home user `uuid` (`pin`: their PIN when protected) and
    /// lists that user's servers.
    pub fn switch_user(
        &self,
        handle: u64,
        uuid: String,
        pin: Option<String>,
    ) -> PlexResult<CorePlexState> {
        let (mut sign_in, hint) = self.take(handle)?;
        let result = sign_in
            .switch_user(&uuid, pin.as_deref())
            .map(|()| state(&sign_in, hint.as_deref(), true));
        if !self.put_back(handle, sign_in) {
            return Err(no_sign_in());
        }
        Ok(result?)
    }

    /// Picks the connection of server `server_id` that answers and adds
    /// the server as a source named `name` (default: the server's name),
    /// or with `source_id` signs that source in again. The sign-in ends
    /// unless this fails.
    pub fn finish(
        &self,
        handle: u64,
        server_id: String,
        name: Option<String>,
        source_id: Option<i64>,
    ) -> PlexResult<CorePlexAdded> {
        // Probing takes a few seconds: not under the lock.
        let (sign_in, _) = self.take(handle)?;
        let added = sign_in.finish(&server_id).and_then(|account| {
            let connection = account.connected.1.as_str().to_owned();
            let source = match source_id {
                Some(id) => self.sources.relink_plex(id, account)?,
                None => self
                    .sources
                    .create_plex(account, name.as_deref(), Vec::new())?,
            };
            Ok(CorePlexAdded {
                source: source.into(),
                connection,
            })
        });
        if added.is_err() {
            // Let the user pick another server or try again.
            self.put_back(handle, sign_in);
        } else {
            self.cancel(handle);
        }
        Ok(added?)
    }

    /// Forgets a sign-in.
    #[frb(sync)]
    pub fn cancel(&self, handle: u64) {
        self.pending
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .remove(&handle);
    }
}

#[cfg(test)]
mod tests {
    use std::io::{BufRead as _, BufReader, Read as _, Write as _};
    use std::net::TcpListener;
    use std::sync::mpsc::{Receiver, Sender, channel};
    use std::time::Duration;

    use super::*;

    /// A server that answers a request with the next of `answers`; the
    /// last one only once the test sends on the returned sender. The
    /// receiver tells when that last request came in.
    fn held_server(answers: Vec<&'static str>) -> (String, Receiver<()>, Sender<()>) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        let (asked, was_asked) = channel();
        let (release, released) = channel();
        std::thread::spawn(move || {
            let last = answers.len() - 1;
            for (i, body) in answers.into_iter().enumerate() {
                let (stream, _) = listener.accept().unwrap();
                let mut reader = BufReader::new(stream);
                let mut len = 0;
                loop {
                    let mut line = String::new();
                    reader.read_line(&mut line).unwrap();
                    if line.trim().is_empty() {
                        break;
                    }
                    if let Some((name, value)) = line.split_once(':')
                        && name.eq_ignore_ascii_case("content-length")
                    {
                        len = value.trim().parse().unwrap();
                    }
                }
                reader.read_exact(&mut vec![0; len]).unwrap();
                if i == last {
                    asked.send(()).unwrap();
                    let _ = released.recv();
                }
                let _ = write!(
                    reader.get_mut(),
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n\
                     Content-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
            }
        });
        (base, was_asked, release)
    }

    fn core(sign_in: s::PlexSignIn) -> CorePlex {
        let sources = s::SourceManager::new(
            pa_library::open_in_memory().unwrap(),
            Arc::new(pa_secrets::MemoryStore::new()),
        );
        let p = Pending {
            sign_in: Some(sign_in),
            hint: None,
        };
        CorePlex {
            sources: Arc::new(sources),
            pending: Mutex::new(HashMap::from([(1, p)])),
            next: AtomicU64::new(2),
        }
    }

    const PIN: &str = r#"{"id":1,"code":"K7Q2"}"#;

    /// BUG-735: leaving the form does not wait for a poll on the network.
    #[test]
    fn cancel_does_not_wait_for_a_poll() {
        let (base, asked, release) = held_server(vec![PIN, PIN]);
        let core = Arc::new(core(s::PlexSignIn::start_at(&base, "Test").unwrap()));
        let poll = std::thread::spawn({
            let core = Arc::clone(&core);
            move || core.poll(1)
        });
        asked.recv_timeout(Duration::from_secs(10)).unwrap();
        let (done, is_done) = channel();
        std::thread::spawn({
            let core = Arc::clone(&core);
            move || {
                core.cancel(1);
                let _ = done.send(());
            }
        });
        let cancelled = is_done.recv_timeout(Duration::from_secs(5));
        release.send(()).unwrap();
        cancelled.expect("cancel waited for the request");
        // The answer of the poll does not bring the sign-in back.
        assert_eq!(poll.join().unwrap(), Err(no_sign_in()));
        assert!(core.pending.lock().unwrap().is_empty());
    }

    #[test]
    fn a_failed_request_keeps_the_sign_in() {
        // The last answer is no PIN: the poll fails.
        let (base, _asked, release) = held_server(vec![PIN, "no json"]);
        let core = core(s::PlexSignIn::start_at(&base, "Test").unwrap());
        release.send(()).unwrap();
        assert!(core.poll(1).is_err());
        // Not signed in yet: these fail before any request.
        assert!(core.switch_user(1, "kid".into(), None).is_err());
        assert!(core.finish(1, "server".into(), None, None).is_err());
        let pending = core.pending.lock().unwrap();
        assert!(pending.get(&1).is_some_and(|p| p.sign_in.is_some()));
    }
}
