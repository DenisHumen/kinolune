// SPDX-License-Identifier: MPL-2.0
//! Family updates through a storage nobody trusts (SYNC-022).
//!
//! On the LAN members hand each other a [`FamilyUpdate`] over an
//! authenticated connection. Devices that never share a network leave it in
//! the cloud instead: a [`SealedUpdate`] for each receiver, encrypted with
//! the key the two agree on (static-static X25519, HKDF-SHA256,
//! ChaCha20-Poly1305), since the roster names the devices. The storage sees
//! the public signing keys of both ends and a length.
//!
//! What is inside is checked like on the LAN: every record of the roster is
//! signed and merged under the receiver's own rules, the family key comes in
//! a signed envelope. An old copy put back by the storage changes nothing:
//! rosters only grow, epochs only rise.

use chacha20poly1305::aead::{Aead, KeyInit, Payload};
use chacha20poly1305::{ChaCha20Poly1305, Nonce};
use hkdf::Hkdf;
use serde::{Deserialize, Serialize};
use sha2::Sha256;
use zeroize::Zeroizing;

use crate::codec::{self, Transcript, hex_array};
use crate::family::{Family, FamilyUpdate};
use crate::roster::Member;
use crate::{Error, Result};

/// Longest update accepted, in hex characters.
const MAX_SEALED: usize = 4 << 20;

/// A [`FamilyUpdate`] only its receiver can read.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SealedUpdate {
    /// Signing key of the sender.
    #[serde(with = "hex_array")]
    pub from: [u8; 32],
    /// Signing key of the receiver.
    #[serde(with = "hex_array")]
    pub to: [u8; 32],
    #[serde(with = "hex_array")]
    pub nonce: [u8; 12],
    /// Ciphertext of the update's JSON, hex.
    pub sealed: String,
}

fn cipher(family: &str, shared: &[u8; 32], from: &[u8; 32], to: &[u8; 32]) -> ChaCha20Poly1305 {
    let mut info = Transcript::new("kinolune.family-mail.kdf.v1");
    info.put(from).put(to);
    let mut key = Zeroizing::new([0u8; 32]);
    Hkdf::<Sha256>::new(Some(family.as_bytes()), shared)
        .expand(info.bytes(), key.as_mut())
        .expect("32 bytes is a valid HKDF length");
    ChaCha20Poly1305::new_from_slice(key.as_ref()).expect("32-byte key")
}

fn header(family: &str, from: &[u8; 32], to: &[u8; 32]) -> Transcript {
    let mut t = Transcript::new("kinolune.family-mail.v1");
    t.put_str(family).put(from).put(to);
    t
}

impl Family {
    /// A name of the current roster and key: it changes whenever the others
    /// have to hear of something.
    pub fn mark(&self) -> String {
        let mut t = Transcript::new("kinolune.family-mail.mark.v1");
        t.put_str(&self.roster().to_json())
            .put_u64(u64::from(self.key().epoch()));
        codec::to_hex(&codec::sha256(t.bytes()))
    }

    /// The current state for every other device that is or was in the
    /// family. A revoked one gets the roster without the key: it learns that
    /// it is out, as it would on the LAN.
    ///
    /// The account writes to itself as well (SUB-051): the next device that
    /// signs in reads as the account, and hears of the ones it let in while
    /// all the others were off.
    pub fn seal_updates(&self) -> Result<Vec<SealedUpdate>> {
        let mut out = Vec::new();
        let me = self.identity().device_id();
        for device in self.roster().devices() {
            if device.device_id == me && !crate::account::is_account(me) {
                continue;
            }
            // One record per key; a device added again has several.
            let Some(to) = self.roster().records_of(&device.device_id).find(|m| {
                m.keys.fingerprint() == device.fingerprint && m.added_ms == device.added_ms
            }) else {
                continue;
            };
            let update = match device.revoked_ms {
                Some(_) => FamilyUpdate {
                    roster: self.roster().clone(),
                    key: None,
                },
                None => self.update_for(&device.device_id)?,
            };
            out.push(self.seal_update(to, &update)?);
        }
        Ok(out)
    }

    fn seal_update(&self, to: &Member, update: &FamilyUpdate) -> Result<SealedUpdate> {
        let from = self.identity().public().sign;
        let shared = self.identity().agree(&to.keys.dh)?;
        let nonce = codec::random::<12>()?;
        let sealed = cipher(self.family_id(), &shared, &from, &to.keys.sign)
            .encrypt(
                &Nonce::from(nonce),
                Payload {
                    msg: update.to_json().as_bytes(),
                    aad: header(self.family_id(), &from, &to.keys.sign).bytes(),
                },
            )
            .map_err(|_| Error::Invalid("encryption"))?;
        Ok(SealedUpdate {
            from,
            to: to.keys.sign,
            nonce,
            sealed: codec::to_hex(&sealed),
        })
    }

    /// Opens an update for this device from an active member.
    pub fn open_update(&self, mail: &SealedUpdate) -> Result<FamilyUpdate> {
        if mail.to != self.identity().public().sign {
            return Err(Error::Invalid("update receiver"));
        }
        let sender = self
            .roster()
            .member(&mail.from)
            .ok_or_else(|| Error::Unknown(codec::to_hex(&mail.from)))?;
        if !self.roster().is_active(&mail.from) {
            return Err(Error::Revoked(sender.device_id.clone()));
        }
        let shared = self.identity().agree(&sender.keys.dh)?;
        let sealed = codec::from_hex(&mail.sealed, MAX_SEALED)?;
        let plain = cipher(self.family_id(), &shared, &mail.from, &mail.to)
            .decrypt(
                &Nonce::from(mail.nonce),
                Payload {
                    msg: &sealed,
                    aad: header(self.family_id(), &mail.from, &mail.to).bytes(),
                },
            )
            .map_err(|_| Error::BadSignature("family update"))?;
        let text = std::str::from_utf8(&plain).map_err(|_| Error::Invalid("family update"))?;
        FamilyUpdate::from_json(text)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{DeviceIdentity, DeviceKind, Roster};

    fn member_of(family: &Family, identity: DeviceIdentity) -> Family {
        let roster = Roster::from_json(&family.roster().to_json()).unwrap();
        Family::new(identity, roster, family.key().clone()).unwrap()
    }

    /// The mail for `to` among `all`, applied.
    fn take(to: &mut Family, all: &[SealedUpdate]) -> Result<crate::UpdateReport> {
        let mine = to.identity().public().sign;
        let mail = all.iter().find(|m| m.to == mine).expect("mail for it");
        let update = to.open_update(mail)?;
        to.apply_update(&update)
    }

    fn three() -> (Family, Family, DeviceIdentity) {
        let phone = DeviceIdentity::generate("phone").unwrap();
        let tv = DeviceIdentity::generate("tv").unwrap();
        let mut a = Family::found(phone, "Phone", DeviceKind::Phone, 1).unwrap();
        a.admit("tv", "Living room", DeviceKind::Tv, tv.public(), 2)
            .unwrap();
        let b = member_of(&a, tv);
        (a, b, DeviceIdentity::generate("pc").unwrap())
    }

    #[test]
    fn a_device_admitted_by_one_member_is_known_to_the_others() {
        let (mut phone, mut tv, pc) = three();
        let before = phone.mark();
        phone
            .admit("pc", "Desk", DeviceKind::Desktop, pc.public(), 3)
            .unwrap();
        assert_ne!(phone.mark(), before);
        assert!(tv.authorize("pc").is_err());
        let mails = phone.seal_updates().unwrap();
        let text = serde_json::to_string(&mails).unwrap();
        assert!(!text.contains("Desk") && !text.contains("Living room"));
        assert!(take(&mut tv, &mails).unwrap().roster.changed());
        assert!(tv.authorize("pc").is_ok());
        assert_eq!(tv.mark(), phone.mark());
        // Once more: nothing new.
        assert!(!take(&mut tv, &mails).unwrap().roster.changed());
    }

    #[test]
    fn a_removal_brings_the_new_key_to_the_rest_and_the_news_to_the_removed() {
        let (mut phone, mut tv, pc) = three();
        phone
            .admit("pc", "Desk", DeviceKind::Desktop, pc.public(), 3)
            .unwrap();
        let mut desk = member_of(&phone, pc);
        take(&mut tv, &phone.seal_updates().unwrap()).unwrap();
        phone.revoke("pc", 4).unwrap();
        let mails = phone.seal_updates().unwrap();
        assert!(take(&mut tv, &mails).unwrap().key_rotated);
        assert_eq!(tv.key().expose(), phone.key().expose());
        let update = desk
            .open_update(
                mails
                    .iter()
                    .find(|m| m.to == desk.identity().public().sign)
                    .unwrap(),
            )
            .unwrap();
        assert!(update.key.is_none(), "the removed device gets no key");
        assert!(matches!(
            desk.apply_update(&update),
            Err(Error::Revoked(id)) if id == "pc"
        ));
        // What the removed device sends from now on is not taken.
        let late = desk.seal_updates().unwrap();
        assert!(matches!(take(&mut tv, &late), Err(Error::Revoked(_))));
    }

    #[test]
    fn strangers_and_tampering_are_refused() {
        let (phone, tv, _) = three();
        let mails = phone.seal_updates().unwrap();
        let mut bad = mails[0].clone();
        let flip = if bad.sealed.starts_with('0') {
            "1"
        } else {
            "0"
        };
        bad.sealed.replace_range(0..1, flip);
        assert!(tv.open_update(&bad).is_err());
        let stranger = Family::found(
            DeviceIdentity::generate("x").unwrap(),
            "X",
            DeviceKind::Phone,
            1,
        )
        .unwrap();
        assert!(stranger.open_update(&mails[0]).is_err());
        let mut forged = mails[0].clone();
        forged.from = stranger.identity().public().sign;
        assert!(matches!(tv.open_update(&forged), Err(Error::Unknown(_))));
    }
}
