// SPDX-License-Identifier: MPL-2.0
//! The user's own Kinolune server as a source (SRV-006): its libraries as
//! files through [`pa_remote::ServerFs`], scanned, recognized and played
//! like any other source.
//!
//! Adding one: [`kinolune_probe`] asks the server for `/health` and shows
//! the fingerprint of its certificate (trust on first use; the app shows it
//! or compares it with the mDNS TXT `fp`), [`kinolune_sign_in`] signs in
//! with a name and password over the pinned certificate, and
//! [`SourceManager::create_kinolune`] stores the source. The password is
//! used once and dropped: the secret store keeps the single-use refresh
//! token, and every rotated one replaces it. The pinned fingerprint is the
//! source's `tls_pin`.
//!
//! On the person's other devices the source comes by itself without a
//! session ([`crate::sync`]); its client signs in with the device key on the
//! first request ([`crate::device_sign_in`], SRV-029).

use std::collections::HashMap;
use std::path::Path;
use std::sync::{Arc, LazyLock, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use pa_remote::{Client, Config, Fingerprint, Probe, ServerFs, Trust};
use pa_secrets::{SecretKey, SecretString};
use pa_vfs::{ErrorKind, VfsError, VfsPath};

use crate::manager::Stored;
use crate::relocate;
use crate::{Error, NewSource, Result, Source, SourceKind, SourceManager, SourceOptions, scrub};

/// The signed-in tree of one source.
struct Tree {
    /// The settings it was made with.
    key: String,
    /// The refresh token its client holds, shared with the client's sink, so
    /// a rotation does not look like a new sign-in. `None` until the client
    /// signs in with the device key.
    held: Arc<Mutex<Option<String>>>,
    /// The account it is signed in to.
    user: Option<String>,
    fs: Arc<ServerFs>,
}

type Slot = Arc<Mutex<Option<Tree>>>;

/// The trees of this process by credential reference (BUG-197). A refresh
/// token works once and the server ends the session when it comes again, so
/// there must be one client per sign-in, not one per [`SourceManager`]: the
/// library, the sources screen and the availability checks each have their
/// own manager, and they start at the same moment.
static TREES: LazyLock<Mutex<HashMap<String, Slot>>> = LazyLock::new(Mutex::default);

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

fn slot(credential_ref: &str) -> Slot {
    Arc::clone(lock(&TREES).entry(credential_ref.to_owned()).or_default())
}

/// Forgets the tree of a source that was deleted or signed in again.
pub(crate) fn forget(credential_ref: &str) {
    lock(&TREES).remove(credential_ref);
}

/// The slot of a source that has no session of its own yet.
pub(crate) fn device_slot(db: Option<&Path>, id: i64) -> String {
    format!("device:{id}:{}", db.unwrap_or(Path::new("")).display())
}

/// The path (same source) of `film` of an own server as HLS for the system
/// player of Apple, its streams copied (PLAY-APL-002). Asks nothing: a film
/// that would lose sound or subtitles is not found when it is opened.
#[must_use]
pub fn kinolune_system_path(film: &VfsPath) -> Option<VfsPath> {
    pa_remote::live::system_path(film).ok()
}

/// Default name of a new source.
const DEFAULT_NAME: &str = "Kinolune";

pub(crate) fn server_error(e: &pa_remote::Error, secret: Option<&SecretString>) -> Error {
    let v = pa_remote::vfs_error(e);
    Error::Server {
        kind: v.kind(),
        message: scrub(v.message(), secret),
    }
}

pub(crate) fn trust(address: &str, pin: Option<&str>) -> Result<Trust> {
    match pin.map(str::trim).filter(|p| !p.is_empty()) {
        Some(p) => Ok(Trust::Pinned(
            p.parse::<Fingerprint>()
                .map_err(|e| Error::Invalid(e.to_string()))?,
        )),
        None if address.starts_with("http://") => Ok(Trust::System),
        // HTTPS without a pin: a certificate a CA vouches for (a server
        // behind a reverse proxy).
        None => Ok(Trust::System),
    }
}

/// Asks the server at `address` who it is and which certificate it
/// presents, sending nothing secret.
///
/// # Errors
///
/// [`Error::Invalid`] for a bad address; [`Error::Server`] when the server
/// cannot be reached or is not a compatible Kinolune server.
pub fn kinolune_probe(address: &str) -> Result<Probe> {
    pa_remote::probe(address, Duration::from_secs(10)).map_err(|e| match e {
        pa_remote::Error::Address(m) => Error::Invalid(m),
        other => server_error(&other, None),
    })
}

/// A signed-in account, ready for [`SourceManager::create_kinolune`].
/// `Debug` hides the token.
#[derive(Clone)]
pub struct KinoluneAccount {
    /// `https://host:port`.
    pub address: String,
    /// Pinned certificate (`sha256:…`), if the server uses its own.
    pub fingerprint: Option<String>,
    /// Account name.
    pub user: String,
    /// Single-use refresh token.
    pub refresh_token: SecretString,
}

impl std::fmt::Debug for KinoluneAccount {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("KinoluneAccount")
            .field("address", &self.address)
            .field("user", &self.user)
            .finish_non_exhaustive()
    }
}

/// Signs in to the server with a name and password. `fingerprint` is the
/// certificate the user accepted ([`kinolune_probe`]).
///
/// # Errors
///
/// [`Error::Invalid`] for a bad address or fingerprint; [`Error::Server`]
/// with [`ErrorKind::AuthenticationFailed`] for a wrong name or password,
/// [`ErrorKind::PermissionDenied`] for another certificate.
pub fn kinolune_sign_in(
    address: &str,
    fingerprint: Option<&str>,
    user: &str,
    password: &SecretString,
) -> Result<KinoluneAccount> {
    let address =
        pa_remote::normalize_address(address).map_err(|e| Error::Invalid(e.to_string()))?;
    let config = Config::new(&address, trust(&address, fingerprint)?)
        .map_err(|e| Error::Invalid(e.to_string()))?;
    let client = Client::new(&config).map_err(|e| server_error(&e, Some(password)))?;
    let refresh = client
        .login(user.trim(), password.expose())
        .map_err(|e| server_error(&e, Some(password)))?;
    Ok(KinoluneAccount {
        address,
        fingerprint: fingerprint
            .map(str::trim)
            .filter(|p| !p.is_empty())
            .map(str::to_owned),
        user: user.trim().to_owned(),
        refresh_token: SecretString::new(refresh),
    })
}

/// Saves the new address of the server of `s`, unless the source was changed
/// meanwhile.
fn move_to(conn: &pa_library::rusqlite::Connection, s: &Source, address: &str) {
    let _ = conn.execute(
        "UPDATE sources SET uri = ?2 WHERE id = ?1 AND uri = ?3",
        pa_library::rusqlite::params![s.id, address, s.uri],
    );
}

impl SourceManager {
    /// Adds the server of a signed-in `account` as a source named `name`
    /// (default "Kinolune"). The refresh token goes to the secret store.
    ///
    /// A server that is among the sources already takes its old place
    /// (SRV-029): the same account signed in again, or a server set up anew
    /// at the address of an old one, whose entry could never work again.
    /// Another account of the same server stays a source of its own.
    ///
    /// # Errors
    ///
    /// As [`create`](Self::create).
    pub fn create_kinolune(&self, account: KinoluneAccount, name: Option<&str>) -> Result<Source> {
        let (same, gone) = self.known_kinolune(&account)?;
        if let Some(&id) = same.as_ref().or(gone.first()) {
            for &old in gone.iter().filter(|&&old| old != id) {
                self.delete(old)?;
            }
            if !self.get(id)?.enabled {
                self.update(
                    id,
                    crate::SourceUpdate {
                        enabled: Some(true),
                        ..crate::SourceUpdate::default()
                    },
                )?;
            }
            return self.update_kinolune(id, account, name);
        }
        let name = name
            .map(str::trim)
            .filter(|n| !n.is_empty())
            .unwrap_or(DEFAULT_NAME);
        let options = SourceOptions {
            tls_pin: account.fingerprint.clone(),
            remote: Some(crate::remote::RemoteOptions::fresh()),
            ..SourceOptions::default()
        };
        self.create(
            NewSource::new(SourceKind::Kinolune, name, &account.address)
                .with_login(account.user.clone(), account.refresh_token.clone())
                .with_options(options)
                .with_sync(crate::SourceSync::Settings),
        )
    }

    /// What the sources know of the server of `account`: the source of this
    /// very account, and those of a server that was at this address before
    /// and had another certificate.
    fn known_kinolune(&self, account: &KinoluneAccount) -> Result<(Option<i64>, Vec<i64>)> {
        let lower = |s: &Option<String>| s.as_deref().map(str::to_lowercase);
        let (mut same, mut gone) = (None, Vec::new());
        for s in self.list()? {
            if s.kind != SourceKind::Kinolune {
                continue;
            }
            let here = s.uri == account.address;
            let certificate = lower(&s.options.tls_pin) == lower(&account.fingerprint);
            if here && !certificate {
                gone.push(s.id);
            } else if (here || certificate && account.fingerprint.is_some())
                && lower(&s.username) == Some(account.user.to_lowercase())
            {
                same = same.or(Some(s.id));
            }
        }
        Ok((same, gone))
    }

    /// Signs Kinolune source `id` in again with a new `account` (another
    /// address, certificate or account, or a session that ended), and
    /// renames it to `name` if given.
    ///
    /// # Errors
    ///
    /// [`Error::Invalid`] if the source is not a Kinolune server; as
    /// [`update`](Self::update).
    pub fn update_kinolune(
        &self,
        id: i64,
        account: KinoluneAccount,
        name: Option<&str>,
    ) -> Result<Source> {
        let current = self.get(id)?;
        if current.kind != SourceKind::Kinolune {
            return Err(Error::Invalid(format!(
                "source {id} is not a Kinolune server"
            )));
        }
        let options = SourceOptions {
            tls_pin: account.fingerprint.clone(),
            ..current.options
        };
        let source = self.update(
            id,
            crate::SourceUpdate {
                name: name
                    .map(str::trim)
                    .filter(|n| !n.is_empty())
                    .map(str::to_owned),
                address: Some(account.address.clone()),
                username: Some(Some(account.user.clone())),
                password: crate::PasswordChange::Set(account.refresh_token.clone()),
                options: Some(options),
                ..crate::SourceUpdate::default()
            },
        )?;
        if let Some(key) = self.stored(id)?.credential_ref {
            forget(&key);
        }
        Ok(source)
    }

    /// The tree of a Kinolune source, signed in with its stored refresh
    /// token; reused while the settings stay the same and the stored token
    /// is the one its client holds.
    pub(crate) fn kinolune_tree(
        &self,
        stored: &Stored,
        secret: Option<SecretString>,
    ) -> pa_vfs::Result<Arc<ServerFs>> {
        let s = &stored.source;
        let signed_out = || {
            VfsError::new(
                ErrorKind::AuthenticationFailed,
                "not signed in to the Kinolune server; sign in again",
            )
        };
        let prover = crate::device_sign_in::prover(self.db_path());
        if secret.is_none() && prover.is_none() {
            return Err(signed_out());
        }
        // SRV-013: with remote access on, the route is chosen again after
        // the device changed networks; what the server said at home does
        // not count as a change of settings.
        let remote = s.options.remote.clone().unwrap_or_default().effective();
        let remote = remote.enabled.then_some(&remote);
        let mut settings = s.options.clone();
        settings.remote = settings.remote.as_ref().map(|r| r.settings_only());
        let key = format!(
            "{}\n{}\n{}\n{}",
            s.uri,
            s.username.as_deref().unwrap_or(""),
            serde_json::to_string(&settings).unwrap_or_default(),
            remote.map_or(0, |_| crate::remote::epoch()),
        );
        // Held until the tree is made: two callers at once share one.
        let own_slot = match &stored.credential_ref {
            Some(key) => slot(key),
            None => slot(&device_slot(self.db_path(), s.id)),
        };
        let mut slot = lock(&own_slot);
        if stored.credential_ref.is_none() {
            // Signed in with the device key since the caller read the row.
            let now = self
                .stored(s.id)
                .map_err(|e| VfsError::new(ErrorKind::Other, e.to_string()))?;
            if now.credential_ref.is_some() {
                drop(slot);
                let secret = self
                    .password_of(&now)
                    .map_err(|e| VfsError::new(ErrorKind::Other, e.to_string()))?;
                return self.kinolune_tree(&now, secret);
            }
        }
        // The caller's copy of the token may have been used by now. With
        // `held` locked no rotation is half way between it and the store.
        let read = || {
            let secret = self
                .password_of(stored)
                .map_err(|e| VfsError::new(ErrorKind::Other, e.to_string()))?;
            if secret.is_none() && prover.is_none() {
                return Err(signed_out());
            }
            Ok(secret.map(|s| s.expose().to_owned()))
        };
        let mut before = None;
        let secret = match &*slot {
            Some(tree) => {
                let held = lock(&tree.held);
                let secret = read()?;
                if tree.key == key && *held == secret {
                    return Ok(Arc::clone(&tree.fs));
                }
                // The same sign-in over another route: its client may still
                // be at work, so both share one session (BUG-642).
                before = (*held == secret && tree.user == s.username)
                    .then(|| (Arc::clone(tree.fs.client()), Arc::clone(&tree.held)));
                secret
            }
            None => read()?,
        };
        let invalid = |m: String| VfsError::new(ErrorKind::InvalidPath, m);
        let trust =
            trust(&s.uri, s.options.tls_pin.as_deref()).map_err(|e| invalid(e.to_string()))?;
        // SRV-013: home network, direct address or a tunnel through the
        // chosen relay; without remote access the home address as before.
        let route = match remote {
            Some(r) => Some(self.kinolune_route(s.id, &s.uri, trust, r)?),
            None => None,
        };
        let mut config = match &route {
            Some(r) => r.config(),
            None => Config::new(&s.uri, trust),
        }
        .map_err(|e| invalid(e.to_string()))?;
        if let Some(t) = s.options.timeout_secs {
            config.timeout = Duration::from_secs(t.into());
        }
        let held = match &before {
            Some((_, held)) => Arc::clone(held),
            None => Arc::new(Mutex::new(secret.clone())),
        };
        let sink: pa_remote::TokenSink = {
            let held = Arc::clone(&held);
            let store = self.secret_store();
            let first = std::sync::OnceLock::new();
            let key = stored
                .credential_ref
                .as_ref()
                .and_then(|k| SecretKey::new(k.clone()).ok());
            let (conn, id, own_slot) = (self.shared_conn(), s.id, Arc::downgrade(&own_slot));
            // A failed write only means the old token is tried next time
            // (and the user is asked to sign in again).
            Arc::new(move |token: &str| {
                let mut held = lock(&held);
                let token_secret = SecretString::new(token.to_owned());
                match &key {
                    Some(key) => {
                        let _ = store.set(key, &token_secret);
                    }
                    // The first sign-in with the device key: from now on the
                    // source has a session, and this client holds it.
                    None => {
                        let key = first.get_or_init(|| crate::manager::new_secret_key().ok());
                        if let Some(key) = key
                            && store.set(key, &token_secret).is_ok()
                        {
                            if let Some(own_slot) = own_slot.upgrade() {
                                lock(&TREES).insert(key.as_str().to_owned(), own_slot);
                            }
                            let _ = lock(&conn).execute(
                                "UPDATE sources SET credential_ref = ?2
                                  WHERE id = ?1 AND credential_ref IS NULL",
                                pa_library::rusqlite::params![id, key.as_str()],
                            );
                        }
                    }
                }
                *held = Some(token.to_owned());
            })
        };
        let mut client = Client::new(&config).map_err(|e| pa_remote::vfs_error(&e))?;
        client = match (&before, &secret) {
            (Some((old, _)), _) => client.with_session_of(old),
            (None, Some(token)) => client.with_refresh_token(token, Some(sink)),
            (None, None) => client.with_sink(sink),
        };
        if let (Some(prove), Some(user)) = (&prover, &s.username) {
            client = client.with_device_sign_in(user, prove.clone());
        }
        if let Some(r) = &route {
            client = client.with_route(r);
        }
        let mut fs = ServerFs::new(Arc::new(client));
        if let Some(b) = s.options.read_ahead_bytes {
            fs = fs.with_read_ahead(usize::try_from(b).unwrap_or(usize::MAX));
        }
        let fs = Arc::new(fs);
        *slot = Some(Tree {
            key,
            held,
            user: s.username.clone(),
            fs: Arc::clone(&fs),
        });
        Ok(fs)
    }

    /// The files of a Kinolune source. A server that does not answer at its
    /// saved home address any more (the router gave it another one) is looked
    /// for on the LAN by its pinned certificate first (BUG-887).
    pub(crate) fn kinolune_backend(
        &self,
        stored: &Stored,
        secret: Option<SecretString>,
    ) -> pa_vfs::Result<Arc<ServerFs>> {
        let s = &stored.source;
        let tree = self.kinolune_tree(stored, secret.clone());
        let Some(pin) = relocate::home_pin(s) else {
            return tree;
        };
        if !lock(&self.asked).still_there(s.id) {
            return tree;
        }
        // Not a file: that would list the whole library.
        let answer = match &tree {
            Ok(fs) => fs
                .client()
                .health()
                .map(drop)
                .map_err(|e| pa_remote::vfs_error(&e)),
            Err(e) => Err(VfsError::new(e.kind(), e.message())),
        };
        match answer {
            Ok(()) => {
                self.look_at_home(s, pin);
                tree
            }
            // Nobody there, or somebody else with another certificate.
            Err(e) if relocate::is_unreachable(&e) || e.kind() == ErrorKind::PermissionDenied => {
                let resolver = self.lan_resolver();
                let Some(found) = relocate::find_kinolune(&*resolver, s, pin) else {
                    return tree;
                };
                move_to(&lock(&self.shared_conn()), s, &found);
                let moved = self
                    .stored(s.id)
                    .map_err(|e| VfsError::new(ErrorKind::Other, e.to_string()))?;
                self.kinolune_tree(&moved, secret)
            }
            Err(_) => tree,
        }
    }

    /// A server reached by a way from outside may still be in this very
    /// network, at another address: looked for now and then, in the
    /// background, so that a film outside the home does not wait for it.
    fn look_at_home(&self, s: &Source, pin: Fingerprint) {
        let remote = s.options.remote.clone().unwrap_or_default();
        let outside = remote.effective().enabled
            && crate::remote::current_route(s.id)
                .is_some_and(|r| r.transport != pa_remote::Transport::Lan);
        if !outside || !lock(&self.asked).at_home(s.id, crate::remote::epoch(), Instant::now()) {
            return;
        }
        let (resolver, conn, s) = (self.lan_resolver(), self.shared_conn(), s.clone());
        let _ = std::thread::Builder::new()
            .name("pa-sources-home".into())
            .spawn(move || {
                if let Some(found) = relocate::find_kinolune(&*resolver, &s, pin) {
                    move_to(&lock(&conn), &s, &found);
                }
            });
    }

    /// The server tree of Kinolune source `id`.
    ///
    /// # Errors
    ///
    /// [`Error::Invalid`] if the source is not a Kinolune server;
    /// [`Error::Source`] if it is not signed in.
    pub fn kinolune(&self, id: i64) -> Result<Arc<ServerFs>> {
        let stored = self.stored(id)?;
        if stored.source.kind != SourceKind::Kinolune {
            return Err(Error::Invalid(format!(
                "source {id} is not a Kinolune server"
            )));
        }
        let secret = self.password_of(&stored)?;
        let masked = secret.clone();
        self.kinolune_tree(&stored, secret)
            .map_err(|e| Error::Source {
                id,
                kind: e.kind(),
                message: scrub(e.message(), masked.as_ref()),
            })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn trust_from_the_pin() {
        let fp = Fingerprint::of_der(b"cert");
        assert_eq!(
            trust("https://nas:8487", Some(&fp.to_string())).unwrap(),
            Trust::Pinned(fp)
        );
        assert_eq!(trust("http://nas:8487", None).unwrap(), Trust::System);
        assert_eq!(trust("https://nas:8487", Some(" ")).unwrap(), Trust::System);
        assert!(trust("https://nas:8487", Some("md5:00")).is_err());
    }

    #[test]
    fn accounts_hide_the_token() {
        let a = KinoluneAccount {
            address: "https://nas:8487".into(),
            fingerprint: None,
            user: "kira".into(),
            refresh_token: SecretString::new("refresh-secret"),
        };
        assert!(!format!("{a:?}").contains("refresh-secret"));
    }
}
