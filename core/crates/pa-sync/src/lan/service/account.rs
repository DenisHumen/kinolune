// SPDX-License-Identifier: MPL-2.0
//! The account in the family of this device (SUB-051), see
//! [`pa_pairing::account`] and [`crate::account`].

use std::sync::Arc;

use pa_pairing::account::is_account;
use pa_pairing::{DeviceKind, Error, Family};

use super::{
    Inner, Result, ServiceError, ServiceEvent, SyncService, kind_of, lock, now_ms, seal_key,
};
use crate::account::{AccountOffer, AccountPeer, AccountState};

/// Exists while this device stays out of the account's family
/// ([`AccountState::removed`]).
const REMOVED_FILE: &str = "account-removed";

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
            gone: family.map_or_else(Vec::new, |f| {
                let all = f.roster().devices().into_iter();
                all.filter(|d| is_account(&d.device_id) && d.revoked_ms.is_some())
                    .map(|d| d.device_id)
                    .collect()
            }),
            stale: family.is_some_and(Family::account_is_stale),
            devices: family.map_or_else(Vec::new, |f| {
                let all = f.roster().devices().into_iter();
                all.map(|d| d.device_id).collect()
            }),
            others: family.map_or(0, Family::others),
            fresh: family.is_some_and(|f| {
                let me = self.device_id();
                let since = now_ms().saturating_sub(FRESH_MS);
                f.roster()
                    .active()
                    .filter(|m| m.device_id != me && !is_account(&m.device_id))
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
            let empty = account
                .roster()
                .active()
                .all(|m| m.keys.sign == me || is_account(&m.device_id));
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
