// SPDX-License-Identifier: MPL-2.0
//! Nextcloud sources (NET-025) for Dart.
//!
//! A Nextcloud source is a WebDAV source (`CoreSources`) added without a
//! password typed into the app:
//!
//! 1. [`CoreNextcloud::start`] with the address the user typed: the core
//!    finds the server (`status.php`) and returns the login page;
//! 2. the app opens it in the browser and calls [`CoreNextcloud::poll`]
//!    every two seconds until the user granted access there;
//! 3. [`CoreNextcloud::finish`] adds the source (or signs an existing one
//!    in again). The app password goes to the secret store.
//!
//! ownCloud, or a Nextcloud with the browser sign-in turned off:
//! [`CoreNextcloud::sign_in_with_app_password`].
//!
//! Every method but [`CoreNextcloud::cancel`] blocks on the network.

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, PoisonError};

use flutter_rust_bridge::frb;
use pa_sources as s;

use super::library::CoreLibrary;
use super::sources::{CoreManagedSource, SourcesError};

type NcResult<T> = std::result::Result<T, SourcesError>;

fn no_sign_in() -> SourcesError {
    SourcesError {
        code: "other".into(),
        message: "no such Nextcloud sign-in".into(),
    }
}

fn not_granted() -> SourcesError {
    SourcesError {
        code: "other".into(),
        message: "access has not been granted in the browser yet".into(),
    }
}

/// A browser sign-in that waits for the user.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreNextcloudStart {
    pub handle: u64,
    /// The page to open in the browser.
    pub login_url: String,
    /// Where the server lives (`https://cloud.example`).
    pub server: String,
    /// `Nextcloud` or `ownCloud`.
    pub product: String,
    /// `31.0.4`.
    pub version: String,
}

/// A folder the source shows beyond the user's own: shared with them, or
/// an external storage.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreNextcloudFolder {
    /// Path in the source (`/Movies`).
    pub path: String,
    /// `shared` or `external`.
    pub kind: String,
    /// Who shared it, or the storage type (`SMB/CIFS`).
    pub detail: String,
}

/// Who signed in, once access is granted.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreNextcloudAccount {
    pub user_id: String,
    pub display_name: String,
    pub server: String,
    pub product: String,
    pub version: String,
    /// Shared with the user and external storages; empty when the server
    /// does not say (those apps off).
    pub folders: Vec<CoreNextcloudFolder>,
}

/// A sign-in with an app password ([`CoreNextcloud::sign_in_with_app_password`]).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreNextcloudSignedIn {
    pub handle: u64,
    pub account: CoreNextcloudAccount,
}

struct SignInState {
    sign_in: Option<s::NextcloudSignIn>,
    server: s::pa_nextcloud::ServerInfo,
    tls_pin: Option<String>,
    account: Option<s::pa_nextcloud::Account>,
}

/// Nextcloud sign-ins over the sources of one library.
#[frb(opaque)]
pub struct CoreNextcloud {
    sources: Arc<s::SourceManager>,
    db_path: PathBuf,
    pending: Mutex<HashMap<u64, SignInState>>,
    next: AtomicU64,
}

fn folders(account: &s::pa_nextcloud::Account) -> Vec<CoreNextcloudFolder> {
    // Optional extras: a server without these apps still signs in.
    let mut out: Vec<CoreNextcloudFolder> = account
        .shared_with_me()
        .unwrap_or_default()
        .into_iter()
        .filter(|f| f.is_folder)
        .map(|f| CoreNextcloudFolder {
            path: f.path,
            kind: "shared".into(),
            detail: f.owner,
        })
        .collect();
    out.extend(
        account
            .external_storages()
            .unwrap_or_default()
            .into_iter()
            .map(|e| CoreNextcloudFolder {
                path: e.path,
                kind: "external".into(),
                detail: e.backend,
            }),
    );
    out
}

/// Asks the server for the folders: do not call it under the `pending` lock.
fn account_of(
    server: &s::pa_nextcloud::ServerInfo,
    a: &s::pa_nextcloud::Account,
) -> CoreNextcloudAccount {
    CoreNextcloudAccount {
        user_id: a.user_id.clone(),
        display_name: a.display_name.clone(),
        server: a.base_url.clone(),
        product: server.product.clone(),
        version: server.version.clone(),
        folders: folders(a),
    }
}

impl CoreNextcloud {
    /// Opens the Nextcloud sign-in for `library`, with the secret store
    /// whose fallback file is in `data_dir` (the same as for
    /// `CoreSources.open`).
    pub fn open(library: &CoreLibrary, data_dir: String) -> NcResult<CoreNextcloud> {
        let catalog = library.catalog();
        let opened =
            crate::shared::secret_store(std::path::Path::new(&data_dir)).map_err(s::Error::from)?;
        let sources = s::SourceManager::open(catalog.path(), Arc::clone(&opened.store))?;
        Ok(Self {
            sources: Arc::new(sources),
            db_path: catalog.path().to_owned(),
            pending: Mutex::new(HashMap::new()),
            next: AtomicU64::new(1),
        })
    }

    fn insert(&self, p: SignInState) -> u64 {
        let handle = self.next.fetch_add(1, Ordering::Relaxed);
        self.pending
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .insert(handle, p);
        handle
    }

    /// Finds the Nextcloud at `address` and starts the browser sign-in;
    /// `app_name` names the access in the user's security settings
    /// (`Kinolune (Pixel 9)`). `tls_pin`: a self-signed certificate the
    /// user accepted. Errors: `unsupported` (not a Nextcloud, or the
    /// browser sign-in is off: offer the app password), `unavailable`,
    /// an untrusted certificate (`untrusted_certificate`).
    pub fn start(
        &self,
        address: String,
        app_name: String,
        tls_pin: Option<String>,
    ) -> NcResult<CoreNextcloudStart> {
        let pin = tls_pin.filter(|p| !p.trim().is_empty());
        let sign_in = s::NextcloudSignIn::start(&address, pin.as_deref(), &app_name)?;
        let server = sign_in.server().clone();
        let out = CoreNextcloudStart {
            handle: 0,
            login_url: sign_in.login_url().to_owned(),
            server: server.base_url.clone(),
            product: server.product.clone(),
            version: server.version.clone(),
        };
        let handle = self.insert(SignInState {
            sign_in: Some(sign_in),
            server,
            tls_pin: pin,
            account: None,
        });
        Ok(CoreNextcloudStart { handle, ..out })
    }

    /// `None` until the user granted access in the browser; then who
    /// signed in and the shared folders and external storages they see.
    pub fn poll(&self, handle: u64) -> NcResult<Option<CoreNextcloudAccount>> {
        // The network calls, the folders of the account too, run outside the
        // lock: `cancel` waits for it on the UI thread (BUG-735).
        let (sign_in, server) = {
            let mut pending = self.pending.lock().unwrap_or_else(PoisonError::into_inner);
            let p = pending.get_mut(&handle).ok_or_else(no_sign_in)?;
            if let Some(a) = &p.account {
                let (server, account) = (p.server.clone(), a.clone());
                drop(pending);
                return Ok(Some(account_of(&server, &account)));
            }
            let sign_in = p.sign_in.take().ok_or_else(no_sign_in)?;
            (sign_in, p.server.clone())
        };
        let result = sign_in
            .poll()
            .map(|granted| granted.map(|a| (account_of(&server, &a), a)));
        let mut pending = self.pending.lock().unwrap_or_else(PoisonError::into_inner);
        let Some(p) = pending.get_mut(&handle) else {
            return Err(no_sign_in()); // cancelled meanwhile
        };
        match result {
            Ok(Some((out, account))) => {
                p.account = Some(account);
                Ok(Some(out))
            }
            Ok(None) => {
                p.sign_in = Some(sign_in);
                Ok(None)
            }
            Err(e) => {
                p.sign_in = Some(sign_in);
                Err(e.into())
            }
        }
    }

    /// Signs in with an app password made by hand in the server's security
    /// settings (ownCloud, or a Nextcloud without the browser sign-in).
    /// Then [`finish`](Self::finish) as after [`poll`](Self::poll).
    pub fn sign_in_with_app_password(
        &self,
        address: String,
        login_name: String,
        app_password: String,
        tls_pin: Option<String>,
    ) -> NcResult<CoreNextcloudSignedIn> {
        let pin = tls_pin.filter(|p| !p.trim().is_empty());
        let server = s::nextcloud_discover(&address, pin.as_deref())?;
        let account =
            s::nextcloud_password_login(&server, login_name.trim(), &app_password, pin.as_deref())?;
        let p = SignInState {
            sign_in: None,
            server,
            tls_pin: pin,
            account: None,
        };
        let out = account_of(&p.server, &account);
        let handle = self.insert(SignInState {
            account: Some(account),
            ..p
        });
        Ok(CoreNextcloudSignedIn {
            handle,
            account: out,
        })
    }

    /// Adds the signed-in account as a source named `name` (default:
    /// `Nextcloud · <user>`), or with `source_id` signs that source in
    /// again (a revoked app password). The sign-in ends unless this
    /// fails.
    pub fn finish(
        &self,
        handle: u64,
        name: Option<String>,
        source_id: Option<i64>,
    ) -> NcResult<CoreManagedSource> {
        // The secret store and the database: not under the lock.
        let (server, pin, account) = {
            let mut pending = self.pending.lock().unwrap_or_else(PoisonError::into_inner);
            let p = pending.get_mut(&handle).ok_or_else(no_sign_in)?;
            let account = p.account.take().ok_or_else(not_granted)?;
            (p.server.clone(), p.tls_pin.clone(), account)
        };
        let pin = pin.as_deref();
        let added = match source_id {
            Some(id) => self.sources.relink_nextcloud(id, &server, &account, pin),
            None => self
                .sources
                .create_nextcloud(&server, &account, pin, name.as_deref()),
        };
        if added.is_ok() {
            // BUG-793: the other devices get it now, not at the next change.
            crate::shared::sources_changed(&self.db_path);
        }
        let mut pending = self.pending.lock().unwrap_or_else(PoisonError::into_inner);
        match added {
            Ok(source) => {
                pending.remove(&handle);
                Ok(source.into())
            }
            Err(e) => {
                // The user may press again, unless they left meanwhile.
                if let Some(p) = pending.get_mut(&handle) {
                    p.account = Some(account);
                }
                Err(e.into())
            }
        }
    }

    /// The certificate of the server at `address` (`sha256:…`), to show
    /// when [`start`](Self::start) failed on an untrusted (self-signed)
    /// certificate; once the user accepts it, `start` again with it as
    /// `tls_pin`. No request and no credentials are sent.
    pub fn fingerprint(&self, address: String) -> NcResult<String> {
        let url = s::pa_nextcloud::candidates(&address)
            .into_iter()
            .find(|u| u.starts_with("https://"))
            .ok_or_else(|| SourcesError {
                code: "invalid".into(),
                message: format!("{address:?} is not an https address"),
            })?;
        s::pa_nextcloud::fetch_fingerprint(&url, std::time::Duration::from_secs(10))
            .map(|f| f.to_string())
            .map_err(|e| {
                s::Error::Server {
                    kind: e.kind(),
                    message: e.message().to_owned(),
                }
                .into()
            })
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
    use std::io::{BufRead as _, BufReader, Write as _};
    use std::net::TcpListener;

    use super::*;

    /// An account of a server that answers only who signed in.
    fn signed_in() -> SignInState {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let server = s::pa_nextcloud::ServerInfo {
            base_url: format!("http://{}", listener.local_addr().unwrap()),
            product: "Nextcloud".into(),
            version: "31.0.4".into(),
            major: 31,
            maintenance: false,
        };
        let answer = std::thread::spawn(move || {
            let (stream, _) = listener.accept().unwrap();
            let mut reader = BufReader::new(stream);
            let mut line = String::new();
            while reader.read_line(&mut line).unwrap() > 2 {
                line.clear();
            }
            let body = r#"{"ocs":{"data":{"id":"anna"}}}"#;
            write!(
                reader.get_mut(),
                "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n\
                 Content-Length: {}\r\nConnection: close\r\n\r\n{body}",
                body.len()
            )
            .unwrap();
        });
        let account = s::nextcloud_password_login(&server, "anna", "made-up", None).unwrap();
        answer.join().unwrap();
        SignInState {
            sign_in: None,
            server,
            tls_pin: None,
            account: Some(account),
        }
    }

    #[test]
    fn a_failed_finish_keeps_the_sign_in() {
        let sources = s::SourceManager::new(
            pa_library::open_in_memory().unwrap(),
            Arc::new(pa_secrets::MemoryStore::new()),
        );
        let core = CoreNextcloud {
            sources: Arc::new(sources),
            db_path: PathBuf::new(),
            pending: Mutex::new(HashMap::from([(1, signed_in())])),
            next: AtomicU64::new(2),
        };
        // No such source to sign in again.
        assert!(core.finish(1, None, Some(999)).is_err());
        let added = core.finish(1, None, None).expect("pressed again");
        assert_eq!(added.sync, "password", "BUG-793: the others get it");
        assert!(core.pending.lock().unwrap().is_empty());
    }
}
