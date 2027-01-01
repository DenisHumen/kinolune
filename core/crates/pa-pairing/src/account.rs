// SPDX-License-Identifier: MPL-2.0
//! The account as a member of the family (SUB-051).
//!
//! With Kinolune+ a new device has everything right after the sign-in, also
//! while all the others are off. So the family has one more member that is
//! no device: the account. Its private keys lie with our backend
//! ([`Family::account_key`]), sealed there and handed only to a device that
//! is signed in. A new device takes them, admits itself in the name of that
//! member and tells the others in its letters ([`crate::mail`]).
//!
//! The others need to know nothing about it, older versions included: they
//! write to that member as to any other, so the text at the backend never
//! gets old. A new family key reaches it in their letters.
//!
//! Whoever holds the text can read what the family syncs, our backend
//! included. That is the price of «sign in and it is there»; a user who does
//! not want it switches it off, and the family takes a new key
//! ([`Family::drop_account`]).

use serde::{Deserialize, Serialize};
use zeroize::Zeroizing;

use crate::codec;
use crate::family::{Family, FamilyKey, FamilyUpdate};
use crate::identity::DeviceIdentity;
use crate::mail::SealedUpdate;
use crate::roster::{DeviceKind, Member, Roster};
use crate::{Error, Result};

/// How the id of that member begins; the ids of devices begin with `k`.
const PREFIX: &str = "account-";
/// Its name in the list of devices of versions that do not know it.
const NAME: &str = "Kinolune+";
/// Longest text accepted.
const MAX_TEXT: usize = 192 * 1024;

/// Whether `device_id` is the account and not a device.
pub fn is_account(device_id: &str) -> bool {
    device_id.starts_with(PREFIX)
}

#[derive(Serialize, Deserialize)]
struct Stored {
    v: u8,
    device_id: String,
    sign: String,
    dh: String,
    roster: Roster,
    epoch: u32,
    key: String,
}

impl Family {
    /// The account among the active members.
    pub fn account(&self) -> Option<&Member> {
        self.roster().active().find(|m| is_account(&m.device_id))
    }

    /// Active devices but this one; the account is none.
    pub fn others(&self) -> usize {
        let me = self.identity().public().sign;
        self.roster()
            .active()
            .filter(|m| m.keys.sign != me && !is_account(&m.device_id))
            .count()
    }

    /// Whether a device was removed after the account came in. It may have
    /// kept the account's keys: they have to be replaced.
    pub fn account_is_stale(&self) -> bool {
        let Some(account) = self.account() else {
            return false;
        };
        self.roster()
            .devices()
            .iter()
            .filter(|d| !is_account(&d.device_id))
            .any(|d| d.revoked_ms.is_some_and(|at| at >= account.added_ms))
    }

    /// Brings the account in, in place of an earlier one, and returns its id
    /// and the text for the backend. Save the family only after the backend
    /// has taken the text.
    pub fn account_key(&mut self, now_ms: u64) -> Result<(String, Zeroizing<String>)> {
        self.drop_account(now_ms)?;
        // Not earlier than what was removed, whatever the clock says.
        let last = self
            .roster()
            .devices()
            .iter()
            .filter_map(|d| d.revoked_ms)
            .max();
        let now_ms = now_ms.max(last.map_or(0, |at| at.saturating_add(1)));
        let id = format!("{PREFIX}{}", codec::to_hex(&codec::random::<8>()?));
        let account = DeviceIdentity::generate(id.clone())?;
        self.admit(&id, NAME, DeviceKind::Other, account.public(), now_ms)?;
        let (sign, dh) = account.seeds_hex();
        let text = Zeroizing::new(serde_json::to_string(&Stored {
            v: 1,
            device_id: id.clone(),
            sign: sign.to_string(),
            dh: dh.to_string(),
            roster: self.roster().clone(),
            epoch: self.key().epoch(),
            key: codec::to_hex(self.key().expose()),
        })?);
        if text.len() > MAX_TEXT {
            return Err(Error::Invalid("too many devices"));
        }
        Ok((id, text))
    }

    /// The account goes: whom it admitted this device vouches for from now
    /// on, and the family takes a new key. `false`: there was none.
    pub fn drop_account(&mut self, now_ms: u64) -> Result<bool> {
        let Some(id) = self.account().map(|m| m.device_id.clone()) else {
            return Ok(false);
        };
        self.revoke(&id, now_ms)?;
        self.vouch_again()?;
        Ok(true)
    }

    /// The family as the account sees it, from the text of
    /// [`account_key`](Self::account_key).
    pub fn of_account(text: &str) -> Result<Self> {
        if text.len() > MAX_TEXT {
            return Err(Error::Invalid("account key"));
        }
        let stored: Stored = serde_json::from_str(text)?;
        let (sign, dh, key) = (
            Zeroizing::new(stored.sign),
            Zeroizing::new(stored.dh),
            Zeroizing::new(stored.key),
        );
        if stored.v != 1 || !is_account(&stored.device_id) {
            return Err(Error::Invalid("account key"));
        }
        let identity = DeviceIdentity::from_seeds_hex(stored.device_id, &sign, &dh)?;
        let key = FamilyKey::from_bytes(stored.epoch, codec::from_hex_array::<32>(&key)?);
        Self::new(identity, stored.roster, key)
    }

    /// Reads the letters of the devices (the texts of their files) until none
    /// brings news: a sender may be known only from another letter. Fails
    /// with [`Error::Revoked`] when the account is out of the family.
    pub fn read_letters(&mut self, letters: &[String]) -> Result<()> {
        let me = self.identity().public().sign;
        let mails: Vec<SealedUpdate> = letters
            .iter()
            .flat_map(|text| text.lines())
            .filter_map(|line| serde_json::from_str(line).ok())
            .filter(|m: &SealedUpdate| m.to == me)
            .collect();
        loop {
            let mut news = false;
            for mail in &mails {
                let Ok(update) = self.open_update(mail) else {
                    continue;
                };
                match self.apply_update(&update) {
                    Ok(r) => news |= r.roster.changed() || r.key_rotated,
                    Err(e @ Error::Revoked(_)) => return Err(e),
                    Err(_) => {}
                }
            }
            if !news {
                return Ok(());
            }
        }
    }

    /// Takes the account over from `text`, a key of this family at the
    /// backend, and what the devices left for it in `letters`: whoever made
    /// the key may not have told, this device included (BUG-724). `false`:
    /// the key opens nothing any more. Fails with [`Error::Revoked`] when this
    /// device is out of the family.
    pub fn take_account(&mut self, text: &str, letters: &[String]) -> Result<bool> {
        let mut account = Self::of_account(text)?;
        let key = account.identity().public().sign;
        if let Err(e) = account.read_letters(letters) {
            return if account.roster().is_active(&key) {
                Err(e)
            } else {
                Ok(false)
            };
        }
        // The account may not know this device: the roster is enough then.
        let update = match account.update_for(self.identity().device_id()) {
            Ok(update) => update,
            Err(Error::Unknown(_) | Error::Revoked(_)) => FamilyUpdate {
                roster: account.roster().clone(),
                key: None,
            },
            Err(e) => return Err(e),
        };
        self.apply_update(&update)?;
        Ok(self.roster().is_active(&key))
    }

    /// Admits `device` in the name of the account and returns the family as
    /// that device sees it. The others hear of it in the letter of `self`.
    pub fn admit_self(
        &mut self,
        device: DeviceIdentity,
        name: &str,
        kind: DeviceKind,
        now_ms: u64,
    ) -> Result<Self> {
        self.admit(device.device_id(), name, kind, device.public(), now_ms)?;
        Self::new(device, self.roster().clone(), self.key().clone())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn id(name: &str) -> DeviceIdentity {
        DeviceIdentity::generate(name).unwrap()
    }

    /// The file a device leaves for the others.
    fn letter(f: &Family) -> String {
        let mails = f.seal_updates().unwrap();
        let lines: Vec<String> = mails
            .iter()
            .map(|m| serde_json::to_string(m).unwrap())
            .collect();
        lines.join("\n")
    }

    fn take(to: &mut Family, text: &str) {
        to.read_letters(&[text.to_owned()]).unwrap();
    }

    fn joined(text: &str, letters: &[String], name: &str, now: u64) -> (Family, String) {
        let mut account = Family::of_account(text).unwrap();
        account.read_letters(letters).unwrap();
        let device = account
            .admit_self(id(name), name, DeviceKind::Phone, now)
            .unwrap();
        let told = letter(&account);
        (device, told)
    }

    #[test]
    fn a_signed_in_device_joins_while_the_others_are_off() {
        let mut pc = Family::found(id("pc"), "PC", DeviceKind::Desktop, 1).unwrap();
        assert!(pc.account().is_none());
        let (account, text) = pc.account_key(2).unwrap();
        assert!(is_account(&account) && !is_account("pc"));
        assert_eq!(pc.others(), 0, "the account is no device");

        let (mut phone, told) = joined(&text, &[letter(&pc)], "phone", 3);
        assert_eq!(phone.key().expose(), pc.key().expose());
        assert_eq!(phone.others(), 1);

        // The computer comes back and knows the phone, by the account's word.
        take(&mut pc, &told);
        assert!(pc.authorize("phone").is_ok());
        assert_eq!(pc.others(), 1);

        // The text is as it was, and a third one still finds everybody.
        let (tv, told) = joined(&text, &[letter(&pc), letter(&phone)], "tv", 4);
        assert_eq!(tv.others(), 2);
        take(&mut pc, &told);
        take(&mut phone, &told);
        assert!(pc.authorize("tv").is_ok() && phone.authorize("tv").is_ok());
    }

    /// The computer is gone for good: whoever signs in later still knows,
    /// and is known to, the ones that signed in before.
    #[test]
    fn a_third_one_finds_the_second_while_the_first_is_off() {
        let mut pc = Family::found(id("pc"), "PC", DeviceKind::Desktop, 1).unwrap();
        let (_, text) = pc.account_key(2).unwrap();
        let (mut phone, of_phone) = joined(&text, &[letter(&pc)], "phone", 3);
        let left = [letter(&phone), letter(&pc), of_phone];
        let (tv, of_tv) = joined(&text, &left, "tv", 4);
        assert!(tv.authorize("phone").is_ok());
        assert_eq!(tv.others(), 2);
        take(&mut phone, &of_tv);
        assert!(phone.authorize("tv").is_ok());
    }

    #[test]
    fn two_that_join_at_once_are_both_known() {
        let mut pc = Family::found(id("pc"), "PC", DeviceKind::Desktop, 1).unwrap();
        let (_, text) = pc.account_key(2).unwrap();
        let before = [letter(&pc)];
        let (_, first) = joined(&text, &before, "phone", 3);
        let (_, second) = joined(&text, &before, "tv", 3);
        pc.read_letters(&[first, second]).unwrap();
        assert!(pc.authorize("phone").is_ok() && pc.authorize("tv").is_ok());
    }

    #[test]
    fn a_new_family_key_reaches_whoever_joins_later() {
        let mut pc = Family::found(id("pc"), "PC", DeviceKind::Desktop, 1).unwrap();
        let old = id("old");
        pc.admit("old", "Old", DeviceKind::Tv, old.public(), 2)
            .unwrap();
        let (_, text) = pc.account_key(3).unwrap();
        // An older version removes a device: the account stays as it is.
        pc.revoke("old", 4).unwrap();
        assert!(pc.account_is_stale());
        let (phone, _) = joined(&text, &[letter(&pc)], "phone", 5);
        assert_eq!(phone.key().epoch(), 2);
        assert_eq!(phone.key().expose(), pc.key().expose());
        assert!(phone.authorize("old").is_err());
    }

    #[test]
    fn a_replaced_account_admits_nobody_and_nobody_is_lost() {
        let mut pc = Family::found(id("pc"), "PC", DeviceKind::Desktop, 1).unwrap();
        let mac = id("mac");
        pc.admit("mac", "Mac", DeviceKind::Desktop, mac.public(), 2)
            .unwrap();
        let mut mac = Family::new(mac, pc.roster().clone(), pc.key().clone()).unwrap();
        let (old_id, old) = pc.account_key(3).unwrap();
        take(&mut mac, &letter(&pc));
        let (_, told) = joined(&old, &[letter(&pc)], "phone", 4);
        take(&mut pc, &told);

        let (new_id, new) = pc.account_key(5).unwrap();
        assert_ne!(old_id, new_id);
        assert!(!pc.account_is_stale());
        assert!(pc.authorize("phone").is_ok());
        // The Mac was off all the time: it knows the phone from the computer.
        take(&mut mac, &letter(&pc));
        assert!(mac.authorize("phone").is_ok(), "vouched for again");
        assert_eq!(mac.account().unwrap().device_id, new_id);

        // The old text opens nothing any more, the new one does.
        let mut gone = Family::of_account(&old).unwrap();
        assert!(matches!(
            gone.read_letters(&[letter(&pc)]),
            Err(Error::Revoked(_))
        ));
        let (tv, _) = joined(&new, &[letter(&pc), letter(&mac)], "tv", 6);
        assert_eq!(tv.others(), 3);

        assert!(pc.drop_account(7).unwrap());
        assert!(pc.account().is_none() && !pc.drop_account(8).unwrap());
        assert!(pc.authorize("phone").is_ok());
    }

    /// BUG-724: the family was not saved after the backend took the key.
    #[test]
    fn a_key_nobody_told_of_is_taken_from_its_text() {
        let mut pc = Family::found(id("pc"), "PC", DeviceKind::Desktop, 1).unwrap();
        let (account, text) = pc.duplicate().account_key(2).unwrap();
        let (_, told) = joined(&text, &[letter(&pc)], "phone", 3);
        take(&mut pc, &told);
        assert!(pc.authorize("phone").is_err(), "the sender is a stranger");

        assert!(pc.take_account(&text, &[]).unwrap());
        assert_eq!(pc.account().unwrap().device_id, account);
        take(&mut pc, &told);
        assert!(pc.authorize("phone").is_ok());

        // The same with the next key: a new family key comes along.
        let mut next = pc.duplicate();
        let (second, newer) = next.account_key(4).unwrap();
        assert!(pc.take_account(&newer, &[]).unwrap());
        assert_eq!(pc.account().unwrap().device_id, second);
        assert_eq!(pc.key().expose(), next.key().expose());
        assert!(!pc.take_account(&text, &[]).unwrap(), "replaced");
    }

    #[test]
    fn a_removed_device_learns_it_from_the_account() {
        let mut pc = Family::found(id("pc"), "PC", DeviceKind::Desktop, 1).unwrap();
        let tv = id("tv");
        pc.admit("tv", "TV", DeviceKind::Tv, tv.public(), 2)
            .unwrap();
        let mut tv = Family::new(tv, pc.roster().clone(), pc.key().clone()).unwrap();
        pc.revoke("tv", 3).unwrap();
        let (_, text) = pc.account_key(4).unwrap();
        assert!(matches!(
            tv.take_account(&text, &[]),
            Err(Error::Revoked(id)) if id == "tv"
        ));
    }

    #[test]
    fn a_damaged_or_foreign_text_is_refused() {
        let mut pc = Family::found(id("pc"), "PC", DeviceKind::Desktop, 1).unwrap();
        let (_, text) = pc.account_key(2).unwrap();
        assert!(Family::of_account("").is_err());
        assert!(Family::of_account(&text.replace("account-", "acc-")).is_err());
        let other = Family::found(id("x"), "X", DeviceKind::Phone, 1).unwrap();
        let foreign = text.replacen(
            &format!("\"family\":\"{}\"", pc.family_id()),
            &format!("\"family\":\"{}\"", other.family_id()),
            1,
        );
        assert!(Family::of_account(&foreign).is_err());
    }
}
