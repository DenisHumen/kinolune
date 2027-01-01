// SPDX-License-Identifier: MPL-2.0
//! The account in the family of this device (SUB-051), see
//! [`pa_pairing::account`] and [`crate::account`].

use std::sync::Arc;

use pa_pairing::account::is_account;
use pa_pairing::{DeviceKind, Error, Family, Member};
use pa_secrets::{SecretKey, SecretStore, SecretString};
use serde::{Deserialize, Serialize};

use super::{
    Inner, Result, ServiceError, ServiceEvent, SyncService, kind_of, lock, now_ms, seal_key,
};
use crate::account::{AccountOffer, AccountPeer, AccountState, AccountTie};

/// Exists while this device stays out of the account's family
/// ([`AccountState::removed`]).
const REMOVED_FILE: &str = "account-removed";

/// The [`AccountTie`] of the family.
const TIE_FILE: &str = "account.json";

#[derive(Serialize, Deserialize)]
struct StoredTie {
    /// Of another family it means nothing.
    family: String,
    #[serde(flatten)]
    tie: AccountTie,
}

/// Name of the [`replaced`] ids in the secret store: they have to outlive the
/// files.
const REPLACED_SECRET: &str = "pairing.replaced";

/// How many of them are kept, the latest: a secret has little room.
const MAX_REPLACED: usize = 32;

fn replaced_secret() -> SecretKey {
    SecretKey::new(REPLACED_SECRET).expect("valid secret key")
}

/// The ids this device had before its files were gone (BUG-724). They stay in
/// the family, so that their journals are read, but are no other devices.
pub(super) fn replaced(store: &dyn SecretStore) -> Result<Vec<String>> {
    let kept = store.get(&replaced_secret()).map_err(Error::from)?;
    Ok(kept
        .and_then(|s| serde_json::from_str(s.expose()).ok())
        .unwrap_or_default())
}

/// `id` is one of them from now on.
pub(super) fn note_replaced(store: &dyn SecretStore, id: &str) -> Result<()> {
    let mut all = replaced(store)?;
    all.retain(|known| known != id);
    all.push(id.to_owned());
    all.drain(..all.len().saturating_sub(MAX_REPLACED));
    let text = serde_json::to_string(&all).map_err(std::io::Error::from)?;
    let text = SecretString::new(text.as_str());
    Ok(store.set(&replaced_secret(), &text).map_err(Error::from)?)
}

/// [`AccountState::fresh`].
const FRESH_MS: u64 = 2 * 24 * 60 * 60 * 1000;

/// A family made ready, and the one it was made from ([`Family::mark`]).
pub(super) struct Next {
    family: Family,
    from: Option<String>,
    joins: bool,
}

/// One letter for each receiver, a line each.
pub(super) fn letter(family: &Family) -> Result<String> {
    let mut text = String::new();
    for mail in family.seal_updates()? {
        let line = serde_json::to_string(&mail);
        text.push_str(&line.map_err(|e| ServiceError::new("pairing", e.to_string()))?);
        text.push('\n');
    }
    Ok(text)
}

impl SyncService {
    /// The user signed in or asks for the other devices: a device that was
    /// removed may go back.
    pub fn account_forgive(&self) {
        let _ = std::fs::remove_file(self.inner.config.dir.join(REMOVED_FILE));
    }

    pub(super) fn read_tie(&self) -> Option<AccountTie> {
        let family = self.family_id()?;
        let bytes = std::fs::read(self.inner.config.dir.join(TIE_FILE)).ok()?;
        let stored: StoredTie = serde_json::from_slice(&bytes).ok()?;
        (stored.family == family).then_some(stored.tie)
    }

    pub(super) fn write_tie(&self, tie: &AccountTie) -> Result<()> {
        let Some(family) = self.family_id() else {
            return Ok(());
        };
        let stored = StoredTie {
            family,
            tie: tie.clone(),
        };
        let bytes = serde_json::to_vec(&stored).map_err(std::io::Error::from)?;
        let path = self.inner.config.dir.join(TIE_FILE);
        let part = path.with_extension("part");
        std::fs::write(&part, bytes)?;
        Ok(std::fs::rename(&part, &path)?)
    }

    fn prepare(&self, family: Family, from: Option<String>, joins: bool) {
        *lock(&self.inner.account_next) = Some(Next {
            family,
            from,
            joins,
        });
    }
}

impl AccountPeer for SyncService {
    fn account_state(&self) -> AccountState {
        let removed = self.inner.config.dir.join(REMOVED_FILE).exists();
        let state = lock(&self.inner.state);
        let family = state.family.as_ref();
        AccountState {
            family: family.map(|f| f.family_id().to_owned()),
            account: family
                .and_then(Family::account)
                .map(|m| m.device_id.clone()),
            made: family.and_then(Family::account).is_some_and(|m| {
                let me = family.map(|f| f.identity().public().sign);
                me == Some(m.sponsor)
            }),
            gone: family.map_or_else(Vec::new, |f| {
                let all = f.roster().devices().into_iter();
                all.filter(|d| is_account(&d.device_id) && d.revoked_ms.is_some())
                    .map(|d| d.device_id)
                    .collect()
            }),
            stale: family.is_some_and(Family::account_is_stale),
            devices: {
                let all = family.map_or_else(Vec::new, |f| f.roster().devices());
                all.into_iter()
                    .map(|d| d.device_id)
                    .chain(self.inner.replaced.iter().cloned())
                    .collect()
            },
            others: family.map_or(0, |f| self.inner.other_devices(f).count()),
            fresh: family.is_some_and(|f| {
                let since = now_ms().saturating_sub(FRESH_MS);
                self.inner
                    .other_devices(f)
                    .all(|m| m.added_ms >= since && m.kind != DeviceKind::Server)
            }),
            removed,
        }
    }

    fn account_offer(&self) -> std::result::Result<AccountOffer, String> {
        let offer = || -> Result<AccountOffer> {
            let now = self.inner.family_copy();
            let from = now.as_ref().map(Family::mark);
            let mut family = match now {
                Some(family) => family,
                None => Family::found(
                    self.inner.identity_copy()?,
                    &self.inner.config.name,
                    kind_of(self.inner.config.class),
                    now_ms(),
                )?,
            };
            let (id, text) = family.account_key(now_ms())?;
            self.prepare(family, from, false);
            Ok(AccountOffer { id, text })
        };
        offer().map_err(|e| e.to_string())
    }

    fn account_empty(&self, text: &str, letters: &[String]) -> std::result::Result<bool, String> {
        let read = || -> Result<bool> {
            let mut account = Family::of_account(text)?;
            account.read_letters(letters)?;
            let me = self.inner.identity.public().sign;
            let empty = account.roster().active().all(|m| {
                m.keys.sign == me
                    || is_account(&m.device_id)
                    || self.inner.replaced.contains(&m.device_id)
            });
            Ok(empty)
        };
        read().map_err(|e| e.to_string())
    }

    fn account_join(&self, text: &str, letters: &[String]) -> std::result::Result<String, String> {
        let join = || -> Result<String> {
            let mut account = Family::of_account(text)?;
            account.read_letters(letters)?;
            let family = account.admit_self(
                self.inner.identity_copy()?,
                &self.inner.config.name,
                kind_of(self.inner.config.class),
                now_ms(),
            )?;
            let told = letter(&account)?;
            let from = self.inner.family_copy().as_ref().map(Family::mark);
            self.prepare(family, from, true);
            Ok(told)
        };
        join().map_err(|e| e.to_string())
    }

    fn account_take(&self, text: &str, letters: &[String]) -> std::result::Result<bool, String> {
        self.rt()
            .block_on(self.inner.take_account(text, letters))
            .map_err(|e| e.to_string())
    }

    fn account_drop(&self) -> std::result::Result<bool, String> {
        let Some(mut family) = self.inner.family_copy() else {
            return Ok(false);
        };
        let from = Some(family.mark());
        let there = family.drop_account(now_ms()).map_err(|e| e.to_string())?;
        if there {
            self.prepare(family, from, false);
        }
        Ok(there)
    }

    fn account_done(&self) -> std::result::Result<(), String> {
        let Some(next) = lock(&self.inner.account_next).take() else {
            return Ok(());
        };
        self.rt()
            .block_on(self.inner.take_next(next))
            .map_err(|e| e.to_string())
    }
}

impl Inner {
    /// The active devices of `family` but this one, also as it was before a
    /// reinstall (BUG-724); the account is none.
    pub(super) fn other_devices<'a>(
        &'a self,
        family: &'a Family,
    ) -> impl Iterator<Item = &'a Member> {
        let me = family.identity().public().sign;
        family.roster().active().filter(move |m| {
            m.keys.sign != me && !is_account(&m.device_id) && !self.replaced.contains(&m.device_id)
        })
    }

    /// The family goes, and with it what was noted for its account: a letter
    /// that still waits tells of keys this device gives up (BUG-724).
    pub(super) fn drop_tie(&self) {
        match std::fs::remove_file(self.config.dir.join(TIE_FILE)) {
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => {
                tracing::warn!(error = %e, "sync: {TIE_FILE} not deleted");
            }
            _ => {}
        }
    }

    async fn take_next(self: &Arc<Self>, next: Next) -> Result<()> {
        let key = {
            let _io = lock(&self.family_io);
            let now = self.family_copy();
            let same = now.as_ref().map(Family::mark) == next.from;
            let family = match now {
                // Something came meanwhile, a letter perhaps: both count.
                Some(mut now) if !same && !next.joins => {
                    now.apply_update(&next.family.update_for(self.identity.device_id())?)?;
                    now
                }
                Some(_) if !same => {
                    return Err(ServiceError::new(
                        "already_paired",
                        "the devices of this family changed meanwhile",
                    ));
                }
                None if next.from.is_some() => {
                    return Err(Error::Expired.into());
                }
                Some(_) | None => next.family,
            };
            if next.joins {
                // The one it leaves.
                self.drop_tie();
                Family::forget(self.store.as_ref(), &self.config.roster_path())?;
            }
            self.save_family(&family)?;
            let key = seal_key(&family);
            let mut state = lock(&self.state);
            state.family = Some(family);
            if next.joins {
                state.setup = None;
                state.setup_refused.clear();
                state.asking = None;
                state.host = None;
            }
            key
        };
        // The cloud needs no node on the home network.
        self.library.set_seal_key(Some(key));
        if next.joins {
            // Who is there already is no news here.
            self.note_members();
        }
        // The family is there, whatever the home network says: a step that
        // failed now would be taken for one that is still to be done.
        if let Err(e) = self.restart().await {
            tracing::warn!(error = %e, "sync: not on the home network after joining");
        }
        self.emit(&ServiceEvent::DevicesChanged);
        Ok(())
    }

    async fn take_account(self: &Arc<Self>, text: &str, letters: &[String]) -> Result<bool> {
        let me = self.identity.device_id();
        let key = {
            let _io = lock(&self.family_io);
            let Some(mut family) = self.family_copy() else {
                return Ok(false);
            };
            match family.take_account(text, letters) {
                Ok(true) => {
                    self.save_family(&family)?;
                    let key = seal_key(&family);
                    lock(&self.state).family = Some(family);
                    Some(key)
                }
                Ok(false) => return Ok(false),
                Err(Error::Revoked(id)) if id == me => {
                    // The family it leaves did not know of the account yet.
                    self.note_removed(Some(&family));
                    None
                }
                Err(e) => return Err(e.into()),
            }
        };
        let Some(key) = key else {
            tracing::info!("sync: removed from the family on another device");
            self.unpair(me).await?;
            return Ok(true);
        };
        self.library.set_seal_key(Some(key));
        if let Err(e) = self.restart().await {
            tracing::warn!(error = %e, "sync: not on the home network with the account");
        }
        self.emit(&ServiceEvent::DevicesChanged);
        Ok(true)
    }

    /// Called when this device was removed from `family`.
    pub(super) fn note_removed(&self, family: Option<&Family>) {
        let account = family.is_some_and(|f| {
            f.roster()
                .devices()
                .iter()
                .any(|d| is_account(&d.device_id))
        });
        if account && let Err(e) = std::fs::write(self.config.dir.join(REMOVED_FILE), "") {
            tracing::warn!(error = %e, "sync: {REMOVED_FILE} not written");
        }
    }
}
