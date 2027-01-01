// SPDX-License-Identifier: MPL-2.0
//! Nextcloud sources (NET-025): a WebDAV source added with the browser
//! sign-in (Login Flow v2) instead of a password.
//!
//! The source is stored as `webdav` with [`NextcloudOptions`]: its
//! address is the user's WebDAV root, its password the app password. Builds
//! without NET-025 (and devices it syncs to that lack it) read it as plain
//! WebDAV; with it, [`pa_nextcloud::NextcloudFs`] adds ETag rescans and
//! chunked uploads.

use std::sync::{Mutex, PoisonError};

use pa_nextcloud::{Account, LoginFlow, LoginGrant, ServerInfo};
use pa_secrets::SecretString;
use pa_vfs::VfsError;
use pa_vfs_webdav::TlsTrust;

use crate::model::{
    NewSource, NextcloudOptions, PasswordChange, Source, SourceKind, SourceOptions, SourceUpdate,
};
use crate::{Error, Result, SourceManager};

fn server_error(e: &VfsError, secret: Option<&str>) -> Error {
    let secret = secret.map(SecretString::new);
    Error::Server {
        kind: e.kind(),
        message: crate::scrub(e.message(), secret.as_ref()),
    }
}

fn trust(pin: Option<&str>) -> Result<TlsTrust> {
    match pin.map(str::trim).filter(|p| !p.is_empty()) {
        None => Ok(TlsTrust::System),
        Some(p) => Ok(TlsTrust::Pinned(
            p.parse().map_err(|e| Error::Invalid(format!("{e}")))?,
        )),
    }
}

/// Finds the Nextcloud at `address` (what the user typed). `tls_pin`: the
/// certificate the user accepted (`sha256:…`) for a self-signed server.
/// An untrusted certificate comes back as [`Error::Server`] with the
/// message of [`pa_vfs_webdav::UntrustedCertificate`]; the app then shows
/// the fingerprint ([`pa_vfs_webdav::fetch_fingerprint`]).
pub fn nextcloud_discover(address: &str, tls_pin: Option<&str>) -> Result<ServerInfo> {
    let tls = trust(tls_pin)?;
    pa_nextcloud::discover(address, tls).map_err(|e| server_error(&e, None))
}

/// A browser sign-in to a Nextcloud in progress.
#[derive(Debug)]
pub struct NextcloudSignIn {
    server: ServerInfo,
    tls_pin: Option<String>,
    flow: LoginFlow,
    /// The server gives it once: kept for the next poll when the account
    /// cannot be read (BUG-732).
    grant: Mutex<Option<LoginGrant>>,
}

impl NextcloudSignIn {
    /// Finds the server at `address` and starts Login Flow v2. `app_name`
    /// names the access in the user's Nextcloud security settings.
    pub fn start(address: &str, tls_pin: Option<&str>, app_name: &str) -> Result<Self> {
        let tls = trust(tls_pin)?;
        let server = pa_nextcloud::discover(address, tls).map_err(|e| server_error(&e, None))?;
        let flow = LoginFlow::start(&server, tls, app_name).map_err(|e| server_error(&e, None))?;
        Ok(Self {
            server,
            tls_pin: tls_pin.map(str::to_owned).filter(|p| !p.trim().is_empty()),
            flow,
            grant: Mutex::new(None),
        })
    }

    /// The server found.
    #[must_use]
    pub fn server(&self) -> &ServerInfo {
        &self.server
    }

    /// The page to open in the browser.
    #[must_use]
    pub fn login_url(&self) -> &str {
        self.flow.login_url()
    }

    /// `None` until the user granted access in the browser; then the
    /// signed-in account.
    pub fn poll(&self) -> Result<Option<Account>> {
        let mut kept = self.grant.lock().unwrap_or_else(PoisonError::into_inner);
        if kept.is_none() {
            *kept = self.flow.poll().map_err(|e| server_error(&e, None))?;
        }
        let Some(grant) = kept.as_ref() else {
            return Ok(None);
        };
        // The server may call itself differently from the address typed
        // (a proxy): the address that answered is the one that works here.
        let account = Account::connect(
            &self.server.base_url,
            &grant.login_name,
            &grant.app_password,
            trust(self.tls_pin.as_deref())?,
        )
        .map_err(|e| server_error(&e, Some(&grant.app_password)))?;
        Ok(Some(account))
    }

    /// The certificate pin the sign-in uses.
    #[must_use]
    pub fn tls_pin(&self) -> Option<&str> {
        self.tls_pin.as_deref()
    }
}

/// Signs in with an app password made by hand (ownCloud, or a Nextcloud
/// whose browser sign-in is turned off).
pub fn nextcloud_password_login(
    server: &ServerInfo,
    login_name: &str,
    app_password: &str,
    tls_pin: Option<&str>,
) -> Result<Account> {
    Account::connect(&server.base_url, login_name, app_password, trust(tls_pin)?)
        .map_err(|e| server_error(&e, Some(app_password)))
}

fn options(server: &ServerInfo, account: &Account, tls_pin: Option<&str>) -> SourceOptions {
    SourceOptions {
        tls_pin: tls_pin.map(str::to_owned),
        nextcloud: Some(NextcloudOptions {
            server: account.base_url.clone(),
            user_id: account.user_id.clone(),
            version: server.version.clone(),
            chunked: !server.is_owncloud() && server.major >= 26,
        }),
        ..SourceOptions::default()
    }
}

impl SourceManager {
    /// Adds the signed-in Nextcloud `account` as a source named `name`
    /// (default: `Nextcloud · <user>`). The app password goes to the
    /// secret store.
    pub fn create_nextcloud(
        &self,
        server: &ServerInfo,
        account: &Account,
        tls_pin: Option<&str>,
        name: Option<&str>,
    ) -> Result<Source> {
        let name = name.map(str::trim).filter(|n| !n.is_empty()).map_or_else(
            || format!("{} · {}", server.product, account.display_name),
            str::to_owned,
        );
        let new = NewSource::new(SourceKind::WebDav, name, account.dav_url.as_str())
            .with_login(
                account.login_name.as_str(),
                SecretString::new(account.app_password()),
            )
            .with_options(options(server, account, tls_pin));
        let added = self.create(new)?;
        // BUG-793: it is added either way; an error would add it twice.
        self.share_new(added.id).or(Ok(added))
    }

    /// Signs source `id` in again with `account` (an app password that was
    /// revoked or expired): new password, same everything else.
    pub fn relink_nextcloud(
        &self,
        id: i64,
        server: &ServerInfo,
        account: &Account,
        tls_pin: Option<&str>,
    ) -> Result<Source> {
        let stored = self.get(id)?;
        if stored.kind != SourceKind::WebDav {
            return Err(Error::Invalid(format!("source {id} is not WebDAV")));
        }
        let mut opts = options(server, account, tls_pin);
        opts.lan_name = stored.options.lan_name.clone();
        opts.timeout_secs = stored.options.timeout_secs;
        opts.read_ahead_bytes = stored.options.read_ahead_bytes;
        self.update(
            id,
            SourceUpdate {
                address: Some(account.dav_url.clone()),
                username: Some(Some(account.login_name.clone())),
                password: PasswordChange::Set(SecretString::new(account.app_password())),
                options: Some(opts),
                ..SourceUpdate::default()
            },
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn options_are_optional_for_older_builds() {
        let o = SourceOptions {
            nextcloud: Some(NextcloudOptions {
                server: "https://c.example".into(),
                user_id: "anna".into(),
                version: "31.0.4".into(),
                chunked: true,
            }),
            ..SourceOptions::default()
        };
        let json = serde_json::to_string(&o).unwrap();
        assert!(json.contains("\"nextcloud\""), "{json}");
        let back: SourceOptions = serde_json::from_str(&json).unwrap();
        assert_eq!(back, o);
        // Plain WebDAV sources stay as they were stored.
        assert!(
            !serde_json::to_string(&SourceOptions::default())
                .unwrap()
                .contains("nextcloud")
        );
        let old: SourceOptions = serde_json::from_str(r#"{"tls_pin":null}"#).unwrap();
        assert!(old.nextcloud.is_none());
    }

    #[test]
    fn bad_pins_are_refused() {
        assert!(matches!(trust(Some("nonsense")), Err(Error::Invalid(_))));
        assert_eq!(trust(Some("  ")).unwrap(), TlsTrust::System);
        assert_eq!(trust(None).unwrap(), TlsTrust::System);
    }
}
