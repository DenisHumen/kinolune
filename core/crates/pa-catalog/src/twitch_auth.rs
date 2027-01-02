// SPDX-License-Identifier: MPL-2.0
//! The shared Twitch sign-in of the family's devices (TWI-045,
//! `pa_sync::twitch_auth`): recording its ops and reading its registers.
//! Received ops land in the replica through [`Catalog::apply_remote`] like
//! any other; `pa-ffi` `twitch_family.rs` decides what to do with them.

use pa_sync::seal::SealKey;
use pa_sync::{OpBody, SyncState};

use crate::{Catalog, Error, now_ms};

impl Catalog {
    /// Records a `twitch_auth.*` op. `Ok(false)` while sync is off (the
    /// device has no family): then the sign-in stays on this device only.
    pub fn record_twitch_auth(&self, body: OpBody) -> Result<bool, Error> {
        if !matches!(
            body,
            OpBody::TwitchAuthSet { .. }
                | OpBody::TwitchAuthClear { .. }
                | OpBody::TwitchAuthDevice { .. }
        ) {
            return Err(Error::Invalid("not a twitch_auth op".into()));
        }
        let conn = self.lock();
        let mut sync = self.sync_lock();
        let Some(replica) = sync.as_mut() else {
            return Ok(false);
        };
        let op = replica.record(&conn, body, now_ms())?;
        crate::cloud_state::keep_twitch_auth(&conn, &op)?;
        Ok(true)
    }

    /// Runs `read` over the merged state, the family's sealing key and
    /// this device's id. `None` while sync is off.
    pub fn with_twitch_auth<T>(
        &self,
        read: impl FnOnce(&SyncState, Option<&SealKey>, &str) -> T,
    ) -> Option<T> {
        let key = self.seal_key();
        let sync = self.sync_lock();
        let replica = sync.as_ref()?;
        Some(read(replica.state(), key.as_ref(), replica.device_id()))
    }
}

#[cfg(test)]
mod tests {
    use pa_sync::twitch_auth::{self, Left};

    use super::*;

    #[test]
    fn records_only_twitch_auth_ops_and_only_with_sync() {
        let dir = tempfile::tempdir().unwrap();
        let catalog = Catalog::open(dir.path().join("library.db")).unwrap();
        let op = twitch_auth::device_op("default", "tv", false);
        assert!(!catalog.record_twitch_auth(op.clone()).unwrap());
        assert!(catalog.with_twitch_auth(|_, _, _| ()).is_none());
        catalog.enable_sync("phone").unwrap();
        assert!(catalog.record_twitch_auth(op).unwrap());
        let other = OpBody::SourceDelete {
            source: "s".into(),
            mark: None,
        };
        assert!(catalog.record_twitch_auth(other).is_err());
        let flags = catalog
            .with_twitch_auth(|state, key, me| {
                assert!(key.is_none());
                assert_eq!(me, "phone");
                twitch_auth::device_allows(state, "default", "tv")
            })
            .unwrap();
        assert!(!flags);
    }

    #[test]
    fn how_the_family_ended_is_kept_until_it_is_dealt_with() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("library.db");
        let open = || Catalog::open(&path).unwrap();
        let catalog = open();
        assert_eq!(catalog.twitch_left().unwrap(), None);
        catalog.enable_sync("laptop").unwrap();
        catalog
            .record_twitch_auth(twitch_auth::clear_op("default", "1"))
            .unwrap();
        catalog.leave_sync(Some(Left::Alone)).unwrap();
        drop(catalog);
        // Kept across a restart, and by a "sync off" without a reason.
        let catalog = open();
        assert_eq!(catalog.twitch_left().unwrap(), Some(Left::Alone));
        catalog.disable_sync().unwrap();
        assert_eq!(catalog.twitch_left().unwrap(), Some(Left::Alone));
        // It is no sign-in op: the state for the cloud passes over it.
        catalog.enable_sync("laptop").unwrap();
        let key = SealKey::new("fam", 1, &[1; 32]);
        catalog.set_seal_key(Some(key)).unwrap();
        catalog.twitch_left_done().unwrap();
        assert_eq!(catalog.twitch_left().unwrap(), None);
        catalog.leave_sync(Some(Left::Removed)).unwrap();
        assert_eq!(catalog.twitch_left().unwrap(), Some(Left::Removed));
    }
}
