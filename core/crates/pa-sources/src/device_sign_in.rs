// SPDX-License-Identifier: MPL-2.0
//! The own server on every device of the person (SRV-029, ADR-0262).
//!
//! A Kinolune source goes to the other devices of the device family without
//! any secret ([`crate::sync`]): its session token works once, two devices
//! with the same one would end the session of both. The other device signs
//! in with its own device key instead ([`pa_remote::away`]), if the owner of
//! the account let the family's devices in
//! ([`SourceManager::let_family_in`]). Otherwise it asks for the password.
//!
//! The keys live with the sync service; the app facade plugs them in per
//! library database with [`set_device_prover`].

use std::path::{Path, PathBuf};
use std::sync::{Mutex, PoisonError};

use pa_remote::away::DeviceProver;
use sha2::{Digest, Sha256};

use crate::{Error, Result, SourceKind, SourceManager, SourceOptions};

static PROVERS: Mutex<Vec<(PathBuf, DeviceProver)>> = Mutex::new(Vec::new());

fn canonical(db: &Path) -> PathBuf {
    std::fs::canonicalize(db).unwrap_or_else(|_| db.to_owned())
}

/// Sets who signs for this device in the library at `db`; `None` takes it
/// away.
pub fn set_device_prover(db: &Path, prover: Option<DeviceProver>) {
    let db = canonical(db);
    let mut all = PROVERS.lock().unwrap_or_else(PoisonError::into_inner);
    all.retain(|(path, _)| *path != db);
    if let Some(prover) = prover {
        all.push((db, prover));
    }
}

pub(crate) fn prover(db: Option<&Path>) -> Option<DeviceProver> {
    let db = canonical(db?);
    let all = PROVERS.lock().unwrap_or_else(PoisonError::into_inner);
    all.iter()
        .find(|(path, _)| *path == db)
        .map(|(_, prover)| prover.clone())
}

/// The sync id of a Kinolune source: the same on every device for the same
/// account of the same server, so that two devices that added it by hand
/// have one source, not two. A server is its certificate, or its address
/// when a public CA vouches for it.
pub(crate) fn sync_id(uri: &str, username: Option<&str>, options: &SourceOptions) -> String {
    let server = options.tls_pin.as_deref().unwrap_or(uri);
    let mut h = Sha256::new();
    h.update(b"kinolune source v1\0");
    h.update(server.trim().to_lowercase());
    h.update(b"\0");
    h.update(username.unwrap_or_default().trim().to_lowercase());
    let hex: String = h.finalize()[..15]
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect();
    format!("{PREFIX}{hex}")
}

/// Not a hex digit: a random id never starts like this.
const PREFIX: &str = "k1";

/// Whether [`sync_id`] made this id.
pub(crate) fn is_settled(sync_id: &str) -> bool {
    sync_id.starts_with(PREFIX)
}

impl SourceManager {
    /// Lets the devices of this device's family sign in to server `id` as
    /// the account of the source, without the password. `false`: the server
    /// is not in the family (connect it first), or too old for it. The
    /// source must be signed in with the password. Blocks on the network.
    ///
    /// Only when the person asked for it: the setup of a new server says
    /// so on its page; for a server that has it off — a new password on the
    /// server takes it back, maybe because a device was lost — the app asks
    /// first ([`family_devices`](Self::family_devices)).
    ///
    /// # Errors
    ///
    /// [`Error::Invalid`] if the source is not a Kinolune server;
    /// [`Error::Server`] if the server refuses.
    pub fn let_family_in(&self, id: i64) -> Result<bool> {
        if self.get(id)?.kind != SourceKind::Kinolune {
            return Err(Error::Invalid(format!(
                "source {id} is not a Kinolune server"
            )));
        }
        let Some(prover) = prover(self.db_path()) else {
            return Ok(false);
        };
        let fs = self.kinolune(id)?;
        let server_error = |e| crate::kinolune::server_error(&e, None);
        if !fs.client().knows_device(&prover).map_err(server_error)? {
            return Ok(false);
        }
        fs.client().set_family_devices(true).map_err(server_error)
    }

    /// Whether the family's devices use server `id` without the password.
    /// `None`: the server is not in this device's family or too old for it.
    /// Blocks on the network.
    ///
    /// # Errors
    ///
    /// As [`let_family_in`](Self::let_family_in).
    pub fn family_devices(&self, id: i64) -> Result<Option<pa_remote::away::FamilyDevices>> {
        let Some(prover) = prover(self.db_path()) else {
            return Ok(None);
        };
        let fs = self.kinolune(id)?;
        let server_error = |e| crate::kinolune::server_error(&e, None);
        if !fs.client().knows_device(&prover).map_err(server_error)? {
            return Ok(None);
        }
        fs.client().family_devices().map_err(server_error)
    }

    /// Takes it back: the other devices of the family are signed out and
    /// ask for the password. Blocks on the network.
    ///
    /// # Errors
    ///
    /// As [`let_family_in`](Self::let_family_in).
    pub fn keep_family_out(&self, id: i64) -> Result<bool> {
        self.kinolune(id)?
            .client()
            .set_family_devices(false)
            .map_err(|e| crate::kinolune::server_error(&e, None))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn one_account_of_one_server_has_one_id() {
        let pinned = |pin: &str| SourceOptions {
            tls_pin: Some(pin.into()),
            ..SourceOptions::default()
        };
        let a = sync_id(
            "https://192.168.1.5:8487",
            Some("Anna"),
            &pinned("sha256:aa"),
        );
        assert_eq!(a.len(), 32);
        // Another address of the same server.
        assert_eq!(
            a,
            sync_id("https://nas.local:8487", Some("anna"), &pinned("sha256:AA"))
        );
        // Another account, another server.
        assert_ne!(
            a,
            sync_id(
                "https://192.168.1.5:8487",
                Some("Ben"),
                &pinned("sha256:aa")
            )
        );
        assert_ne!(
            a,
            sync_id(
                "https://192.168.1.5:8487",
                Some("Anna"),
                &pinned("sha256:bb")
            )
        );
        let ca = SourceOptions::default();
        assert_ne!(
            sync_id("https://a.example", Some("Anna"), &ca),
            sync_id("https://b.example", Some("Anna"), &ca)
        );
    }
}
