// SPDX-License-Identifier: MPL-2.0
//! The account in the family of the server (SUB-044): what
//! `pa_sync::lan::service` does for an app (SUB-051), over [`Pairing`]. A
//! server whose administrator signs in to the account of their devices joins
//! their family, and the other way round.
//!
//! Every call blocks (files, the secret store).

use std::path::PathBuf;
use std::sync::Mutex;

use pa_pairing::account::is_account;
use pa_pairing::mail::SealedUpdate;
use pa_pairing::{DeviceIdentity, DeviceKind, Family, Member};
use pa_sync::account::{AccountOffer, AccountPeer, AccountState, AccountTie};
use pa_sync::folder::{CloudPeer, FolderPeer, FolderTrust};
use serde::{Deserialize, Serialize};

use super::{FamilyEvent, Pairing, SERVER_NAME, lock, now_ms};

/// The [`AccountTie`] of the family, in the data directory.
const TIE_FILE: &str = "account-tie.json";
/// Exists while the server stays out of the account's family
/// ([`AccountState::removed`]).
const REMOVED_FILE: &str = "account-removed";

#[derive(Serialize, Deserialize)]
struct StoredTie {
    /// Of another family it means nothing.
    family: String,
    #[serde(flatten)]
    tie: AccountTie,
}

/// A family made ready, and the one it was made from ([`Family::mark`]).
struct Next {
    family: Family,
    from: String,
    joins: bool,
}

/// The server as a device of an account.
pub(crate) struct AccountDevice {
    pairing: Pairing,
    device_id: String,
    dir: PathBuf,
    next: Mutex<Option<Next>>,
}

type Said<T> = Result<T, String>;

fn text(e: impl std::fmt::Display) -> String {
    e.to_string()
}

/// One letter for each receiver, a line each.
fn letter(family: &Family) -> Said<String> {
    let mut out = String::new();
    for mail in family.seal_updates().map_err(text)? {
        out.push_str(&serde_json::to_string(&mail).map_err(text)?);
        out.push('\n');
    }
    Ok(out)
}

impl AccountDevice {
    pub(crate) fn new(pairing: Pairing) -> Self {
        let dir = pairing
            .inner
            .roster_path
            .parent()
            .map_or_else(PathBuf::new, PathBuf::from);
        Self {
            device_id: pairing.device_id(),
            pairing,
            dir,
            next: Mutex::new(None),
        }
    }

    /// The administrator signed in just now: a server that was removed may go
    /// back.
    pub(crate) fn forgive(&self) {
        let _ = std::fs::remove_file(self.dir.join(REMOVED_FILE));
    }

    /// The active devices of `family` but this server; the account is none.
    fn others<'a>(&'a self, family: &'a Family) -> impl Iterator<Item = &'a Member> {
        family
            .roster()
            .active()
            .filter(|m| m.device_id != self.device_id && !is_account(&m.device_id))
    }

    fn prepare(&self, family: Family, from: String, joins: bool) {
        *lock(&self.next) = Some(Next {
            family,
            from,
            joins,
        });
    }

    fn changed(&self) {
        self.pairing.forget_marks_of_strangers();
        let _ = self.pairing.inner.events.send(FamilyEvent::Changed);
    }

    /// Another device removed this server: it goes on with a family of its
    /// own and new keys, as on its first day, and stays out until somebody
    /// signs in here again.
    fn leave(&self) -> Said<()> {
        let fresh = || -> Result<Family, pa_pairing::Error> {
            let identity = DeviceIdentity::generate(self.device_id.clone())?;
            Family::found(identity, SERVER_NAME, DeviceKind::Server, now_ms())
        };
        let family = fresh().map_err(text)?;
        let gone = {
            let mut current = self.pairing.family();
            // Written first: a server that stops here must not come back by
            // itself.
            std::fs::write(self.dir.join(REMOVED_FILE), "").map_err(text)?;
            let gone = self.others(&current).map(|m| m.device_id.clone()).collect();
            self.switch(&mut current, family)?;
            gone
        };
        tracing::info!("account: this server was removed on another device");
        // Their connections were of the family it has left.
        let _ = self.pairing.inner.events.send(FamilyEvent::Revoked(gone));
        self.changed();
        Ok(())
    }

    /// `family` in place of `current`, on the disk first.
    fn switch(&self, current: &mut Family, family: Family) -> Said<()> {
        let inner = &self.pairing.inner;
        family
            .switch_to(current, inner.store.as_ref(), &inner.roster_path)
            .map_err(text)?;
        *current = family;
        Ok(())
    }

    /// Keeps `family`, a newer state of the same one.
    fn keep(&self, current: &mut Family, family: Family) -> Said<()> {
        let inner = &self.pairing.inner;
        family
            .save(inner.store.as_ref(), &inner.roster_path)
            .map_err(text)?;
        *current = family;
        Ok(())
    }
}

impl FolderPeer for AccountDevice {
    fn device_id(&self) -> &str {
        &self.device_id
    }

    fn folder_trust(&self) -> Option<Box<dyn FolderTrust>> {
        // For the journals in the cloud, which a server does not write: its
        // devices get everything from its hub.
        None
    }

    fn library_changed(&self) {}
}

impl CloudPeer for AccountDevice {
    // The server's changes go to the devices through its hub.
    fn cloud_pending(&self) {}

    fn family_mail(&self) -> Said<Option<(String, String)>> {
        let family = self.pairing.family();
        Ok(Some((family.mark(), letter(&family)?)))
    }

    fn take_family_mail(&self, mail: &str) -> Said<bool> {
        let mut changed = false;
        let mut removed = false;
        {
            let mut current = self.pairing.family();
            let mut family = current.duplicate();
            for line in mail.lines() {
                // Lines for others, of strangers and damaged ones say
                // nothing to this server.
                let Ok(mail) = serde_json::from_str::<SealedUpdate>(line) else {
                    continue;
                };
                let Ok(update) = family.open_update(&mail) else {
                    continue;
                };
                match family.apply_update(&update) {
                    Ok(report) => changed |= report.roster.changed() || report.key_rotated,
                    Err(pa_pairing::Error::Revoked(id)) if id == self.device_id => {
                        removed = true;
                        break;
                    }
                    Err(e) => tracing::warn!(error = %e, "account: family update not taken"),
                }
            }
            if changed && !removed {
                self.keep(&mut current, family)?;
            }
        }
        if removed {
            self.leave()?;
            return Ok(true);
        }
        if changed {
            self.changed();
        }
        Ok(changed)
    }

    fn account_tie(&self) -> Option<AccountTie> {
        let bytes = std::fs::read(self.dir.join(TIE_FILE)).ok()?;
        let stored: StoredTie = serde_json::from_slice(&bytes).ok()?;
        (stored.family == self.pairing.family_id()).then_some(stored.tie)
    }

    fn tie_account(&self, tie: &AccountTie) -> Said<()> {
        let stored = StoredTie {
            family: self.pairing.family_id(),
            tie: tie.clone(),
        };
        let path = self.dir.join(TIE_FILE);
        let part = path.with_extension("part");
        std::fs::write(&part, serde_json::to_vec(&stored).map_err(text)?).map_err(text)?;
        std::fs::rename(&part, &path).map_err(text)
    }
}

impl AccountPeer for AccountDevice {
    fn account_state(&self) -> AccountState {
        let family = self.pairing.family();
        let account = family.account();
        let all = family.roster().devices();
        AccountState {
            family: Some(family.family_id().to_owned()),
            account: account.map(|m| m.device_id.clone()),
            made: account.is_some_and(|m| m.sponsor == family.identity().public().sign),
            gone: all
                .iter()
                .filter(|d| is_account(&d.device_id) && d.revoked_ms.is_some())
                .map(|d| d.device_id.clone())
                .collect(),
            stale: family.account_is_stale(),
            devices: all.into_iter().map(|d| d.device_id).collect(),
            others: self.others(&family).count(),
            // A server with devices is one that somebody set up: it never
            // leaves them without being told to.
            fresh: false,
            removed: self.dir.join(REMOVED_FILE).exists(),
        }
    }

    fn account_offer(&self) -> Said<AccountOffer> {
        let mut family = self.pairing.family().duplicate();
        let from = family.mark();
        let (id, text) = family.account_key(now_ms()).map_err(text)?;
        self.prepare(family, from, false);
        Ok(AccountOffer { id, text })
    }

    fn account_empty(&self, key: &str, letters: &[String]) -> Said<bool> {
        let mut account = Family::of_account(key).map_err(text)?;
        account.read_letters(letters).map_err(text)?;
        let empty = account
            .roster()
            .active()
            .all(|m| m.device_id == self.device_id || is_account(&m.device_id));
        Ok(empty)
    }

    fn account_join(&self, key: &str, letters: &[String]) -> Said<String> {
        let mut account = Family::of_account(key).map_err(text)?;
        account.read_letters(letters).map_err(text)?;
        // New keys: a family that removed this server once refuses the old
        // ones for good.
        let identity = DeviceIdentity::generate(self.device_id.clone()).map_err(text)?;
        let family = account
            .admit_self(identity, SERVER_NAME, DeviceKind::Server, now_ms())
            .map_err(text)?;
        let told = letter(&account)?;
        let from = self.pairing.family().mark();
        self.prepare(family, from, true);
        Ok(told)
    }

    fn account_take(&self, key: &str, letters: &[String]) -> Said<bool> {
        {
            let mut current = self.pairing.family();
            let mut family = current.duplicate();
            match family.take_account(key, letters) {
                Ok(true) => self.keep(&mut current, family)?,
                Ok(false) => return Ok(false),
                Err(pa_pairing::Error::Revoked(id)) if id == self.device_id => {
                    drop(current);
                    self.leave()?;
                    return Ok(true);
                }
                Err(e) => return Err(text(e)),
            }
        }
        self.changed();
        Ok(true)
    }

    fn account_drop(&self) -> Said<bool> {
        let mut family = self.pairing.family().duplicate();
        let from = family.mark();
        let there = family.drop_account(now_ms()).map_err(text)?;
        if there {
            self.prepare(family, from, false);
        }
        Ok(there)
    }

    fn account_done(&self) -> Said<()> {
        let Some(next) = lock(&self.next).take() else {
            return Ok(());
        };
        let gone = {
            let mut current = self.pairing.family();
            let same = current.mark() == next.from;
            if next.joins {
                if !same {
                    return Err("the devices of this server changed meanwhile".into());
                }
                let gone: Vec<String> =
                    self.others(&current).map(|m| m.device_id.clone()).collect();
                let gone = gone
                    .into_iter()
                    .filter(|id| next.family.authorize(id).is_err())
                    .collect();
                self.switch(&mut current, next.family)?;
                gone
            } else if same {
                self.keep(&mut current, next.family)?;
                Vec::new()
            } else {
                // Something came meanwhile, a letter perhaps: both count.
                let update = next.family.update_for(&self.device_id).map_err(text)?;
                let mut family = current.duplicate();
                family.apply_update(&update).map_err(text)?;
                self.keep(&mut current, family)?;
                Vec::new()
            }
        };
        if !gone.is_empty() {
            let _ = self.pairing.inner.events.send(FamilyEvent::Revoked(gone));
        }
        // An open code was of the family it may have left.
        *lock(&self.pairing.inner.invitation) = None;
        self.changed();
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::super::AccountMark;
    use super::*;
    use crate::config::SecretsConfig;

    /// SUB-044: a server that left its family recognises the people of that
    /// family no more, after a restart neither.
    #[test]
    fn a_server_that_left_forgets_the_accounts_of_its_people() {
        let tmp = tempfile::tempdir().unwrap();
        let open = || Pairing::open(tmp.path(), "server", None, &SecretsConfig::default()).unwrap();
        let pairing = open();
        pairing.change_marks(|marks| {
            let key = "ab".repeat(32);
            let seen_ms = now_ms();
            marks.insert("phone".into(), AccountMark { key, seen_ms });
            true
        });
        assert_eq!(pairing.account_marks().len(), 1);
        AccountDevice::new(pairing.clone()).leave().unwrap();
        assert!(pairing.account_marks().is_empty());
        drop(pairing);
        assert!(open().account_marks().is_empty());
    }
}
