// SPDX-License-Identifier: MPL-2.0
//! The family key and the [`Family`] of this device.
//!
//! The family key is a 256-bit symmetric key shared by all active members:
//! the E2E key of synced secrets (`SYNC-010`) and of the shared-folder
//! journal. It has an epoch; revoking a device rotates it, and each
//! remaining member gets the new key sealed to its X25519 key in a
//! [`KeyEnvelope`] (static-static X25519, HKDF-SHA256,
//! ChaCha20-Poly1305), signed by the sender.

use std::fmt;
use std::path::Path;

use chacha20poly1305::aead::{Aead, KeyInit, Payload};
use chacha20poly1305::{ChaCha20Poly1305, Nonce};
use hkdf::Hkdf;
use pa_secrets::{SecretKey, SecretStore, SecretString};
use serde::{Deserialize, Serialize};
use sha2::Sha256;
use zeroize::Zeroizing;

use crate::codec::{self, Transcript, hex_array};
use crate::identity::{self, DeviceIdentity};
use crate::roster::{DeviceKind, Member, MergeReport, Revocation, Roster};
use crate::{Error, Result};

/// Name of the family key in the secret store.
pub const FAMILY_KEY_SECRET: &str = "pairing.family_key";

/// Name of a family this device is changing to ([`Family::switch_to`]).
const FAMILY_NEXT_SECRET: &str = "pairing.family_next";

/// The symmetric key of the family at an epoch. `Debug` hides the key; the
/// memory is zeroed on drop.
#[derive(Clone)]
pub struct FamilyKey {
    epoch: u32,
    key: Zeroizing<[u8; 32]>,
}

impl FamilyKey {
    /// A random key for `epoch`.
    pub fn generate(epoch: u32) -> Result<Self> {
        Ok(Self {
            epoch,
            key: Zeroizing::new(codec::random::<32>()?),
        })
    }

    pub(crate) fn from_bytes(epoch: u32, key: [u8; 32]) -> Self {
        Self {
            epoch,
            key: Zeroizing::new(key),
        }
    }

    /// Epoch, from 1; grows on every rotation.
    pub fn epoch(&self) -> u32 {
        self.epoch
    }

    /// The key bytes, for encrypting synced secrets. Do not log them.
    pub fn expose(&self) -> &[u8; 32] {
        &self.key
    }

    /// A fresh key of the next epoch.
    pub fn next(&self) -> Result<Self> {
        let epoch = self
            .epoch
            .checked_add(1)
            .ok_or(Error::Invalid("key epoch"))?;
        Self::generate(epoch)
    }
}

impl fmt::Debug for FamilyKey {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "FamilyKey(epoch {}, ***)", self.epoch)
    }
}

/// The family key sealed by one member to another.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct KeyEnvelope {
    pub epoch: u32,
    /// Signing key of the sender.
    #[serde(with = "hex_array")]
    pub from: [u8; 32],
    /// Signing key of the receiver.
    #[serde(with = "hex_array")]
    pub to: [u8; 32],
    #[serde(with = "hex_array")]
    pub nonce: [u8; 12],
    /// ChaCha20-Poly1305 ciphertext of the key, hex.
    pub sealed: String,
    #[serde(with = "hex_array")]
    pub sig: [u8; 64],
}

impl KeyEnvelope {
    fn header(family: &str, epoch: u32, from: &[u8; 32], to: &[u8; 32]) -> Transcript {
        let mut t = Transcript::new("kinolune.family-key.v1");
        t.put_str(family)
            .put_u64(u64::from(epoch))
            .put(from)
            .put(to);
        t
    }

    fn signed(&self, family: &str) -> Transcript {
        let mut t = Self::header(family, self.epoch, &self.from, &self.to);
        t.put(&self.nonce).put_str(&self.sealed);
        t
    }

    fn cipher(family: &str, shared: &[u8; 32], from: &[u8; 32], to: &[u8; 32]) -> ChaCha20Poly1305 {
        let mut info = Transcript::new("kinolune.family-key.kdf.v1");
        info.put(from).put(to);
        let mut key = Zeroizing::new([0u8; 32]);
        Hkdf::<Sha256>::new(Some(family.as_bytes()), shared)
            .expand(info.bytes(), key.as_mut())
            .expect("32 bytes is a valid HKDF length");
        ChaCha20Poly1305::new_from_slice(key.as_ref()).expect("32-byte key")
    }

    /// Seals `key` from `from` to member `to`.
    pub fn seal(family: &str, from: &DeviceIdentity, to: &Member, key: &FamilyKey) -> Result<Self> {
        let sender = from.public().sign;
        let shared = from.agree(&to.keys.dh)?;
        let nonce = codec::random::<12>()?;
        let header = Self::header(family, key.epoch, &sender, &to.keys.sign);
        let sealed = Self::cipher(family, &shared, &sender, &to.keys.sign)
            .encrypt(
                &Nonce::from(nonce),
                Payload {
                    msg: key.expose(),
                    aad: header.bytes(),
                },
            )
            .map_err(|_| Error::Invalid("encryption"))?;
        let mut env = Self {
            epoch: key.epoch,
            from: sender,
            to: to.keys.sign,
            nonce,
            sealed: codec::to_hex(&sealed),
            sig: [0; 64],
        };
        env.sig = from.sign(env.signed(family).bytes());
        Ok(env)
    }

    /// Opens an envelope addressed to `me` from an active member of
    /// `roster`.
    pub fn open(&self, roster: &Roster, me: &DeviceIdentity) -> Result<FamilyKey> {
        if self.to != me.public().sign {
            return Err(Error::Invalid("envelope receiver"));
        }
        let sender = roster
            .member(&self.from)
            .ok_or_else(|| Error::Unknown(codec::to_hex(&self.from)))?;
        if !roster.is_active(&self.from) {
            return Err(Error::Revoked(sender.device_id.clone()));
        }
        let family = roster.family_id();
        identity::verify(
            &self.from,
            self.signed(family).bytes(),
            &self.sig,
            "key envelope",
        )?;
        let shared = me.agree(&sender.keys.dh)?;
        let sealed = codec::from_hex(&self.sealed, 64)?;
        let header = Self::header(family, self.epoch, &self.from, &self.to);
        let plain = Zeroizing::new(
            Self::cipher(family, &shared, &self.from, &self.to)
                .decrypt(
                    &Nonce::from(self.nonce),
                    Payload {
                        msg: &sealed,
                        aad: header.bytes(),
                    },
                )
                .map_err(|_| Error::BadSignature("key envelope"))?,
        );
        let key: [u8; 32] = plain
            .as_slice()
            .try_into()
            .map_err(|_| Error::Invalid("family key"))?;
        Ok(FamilyKey::from_bytes(self.epoch, key))
    }
}

/// What a member sends to another after a change (or on connect): the
/// roster and the current family key sealed to the receiver.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FamilyUpdate {
    pub roster: Roster,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub key: Option<KeyEnvelope>,
}

impl FamilyUpdate {
    /// JSON text.
    pub fn to_json(&self) -> String {
        serde_json::to_string(self).expect("update serializes")
    }

    /// Parses and verifies the roster in it.
    pub fn from_json(text: &str) -> Result<Self> {
        Ok(serde_json::from_str(text)?)
    }
}

/// Result of [`Family::apply_update`].
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct UpdateReport {
    pub roster: MergeReport,
    /// A newer family key was taken over.
    pub key_rotated: bool,
}

#[derive(Serialize, Deserialize)]
struct StoredKey {
    v: u8,
    family: String,
    epoch: u32,
    key: String,
}

/// The keys of a family for [`Family::switch_to`]; its roster is in a file
/// next to the current one (a secret has room for the keys only).
#[derive(Serialize, Deserialize)]
struct StoredNext {
    v: u8,
    device_id: String,
    sign: String,
    dh: String,
    family: String,
    epoch: u32,
    key: String,
}

/// This device's membership: its identity, the roster and the family key.
#[derive(Debug)]
pub struct Family {
    identity: DeviceIdentity,
    roster: Roster,
    key: FamilyKey,
}

impl Family {
    /// A second copy, to change and save it without holding a lock on the
    /// first one (BUG-155: a platform's secret store may answer only when
    /// the app's main thread is free).
    #[must_use]
    pub fn duplicate(&self) -> Self {
        Self {
            identity: self.identity.duplicate(),
            roster: self.roster.clone(),
            key: self.key.clone(),
        }
    }

    /// A new family with this device as the founder.
    pub fn found(
        identity: DeviceIdentity,
        name: &str,
        kind: DeviceKind,
        now_ms: u64,
    ) -> Result<Self> {
        let roster = Roster::found(&identity, name, kind, now_ms)?;
        Ok(Self {
            identity,
            roster,
            key: FamilyKey::generate(1)?,
        })
    }

    /// Joins parts; `identity` must be an active member of `roster`.
    pub fn new(identity: DeviceIdentity, roster: Roster, key: FamilyKey) -> Result<Self> {
        let me = identity.public().sign;
        if !roster.is_active(&me) {
            return Err(if roster.member(&me).is_some() {
                Error::Revoked(identity.device_id().to_owned())
            } else {
                Error::Unknown(identity.device_id().to_owned())
            });
        }
        Ok(Self {
            identity,
            roster,
            key,
        })
    }

    /// This device's keys.
    pub fn identity(&self) -> &DeviceIdentity {
        &self.identity
    }

    /// The trust store.
    pub fn roster(&self) -> &Roster {
        &self.roster
    }

    /// The current family key.
    pub fn key(&self) -> &FamilyKey {
        &self.key
    }

    /// Family id.
    pub fn family_id(&self) -> &str {
        self.roster.family_id()
    }

    /// Active records of `device_id`; see [`Roster::authorize`].
    pub fn authorize(&self, device_id: &str) -> Result<Vec<&Member>> {
        self.roster.authorize(device_id)
    }

    /// Admits a device (after pairing).
    pub fn admit(
        &mut self,
        device_id: &str,
        name: &str,
        kind: DeviceKind,
        keys: crate::PublicKeys,
        now_ms: u64,
    ) -> Result<Member> {
        self.roster
            .admit(&self.identity, device_id, name, kind, keys, now_ms)
    }

    /// Revokes `device_id` and rotates the family key, so the revoked
    /// device cannot read anything encrypted from now on. Send
    /// [`update_for`](Self::update_for) to the other members.
    pub fn revoke(&mut self, device_id: &str, now_ms: u64) -> Result<Vec<Revocation>> {
        if device_id == self.identity.device_id() {
            return Err(Error::Invalid("revoking this device"));
        }
        let revs = self.roster.revoke(&self.identity, device_id, now_ms)?;
        self.key = self.key.next()?;
        Ok(revs)
    }

    /// Vouches for every active device whose sponsor is out of the family
    /// ([`Roster::vouch_again`]).
    pub(crate) fn vouch_again(&mut self) -> Result<()> {
        self.roster.vouch_again(&self.identity)
    }

    /// The update for `device_id`: the roster and the key sealed to its
    /// newest active record.
    pub fn update_for(&self, device_id: &str) -> Result<FamilyUpdate> {
        let records = self.roster.authorize(device_id)?;
        let to = records
            .into_iter()
            .max_by_key(|m| m.added_ms)
            .expect("authorize returns at least one record");
        Ok(FamilyUpdate {
            roster: self.roster.clone(),
            key: Some(KeyEnvelope::seal(
                self.family_id(),
                &self.identity,
                to,
                &self.key,
            )?),
        })
    }

    /// The update that tells the removed `device_id` so, without a key
    /// ([`Roster::removal_notice`]).
    #[must_use]
    pub fn removal_notice(&self, device_id: &str) -> Option<FamilyUpdate> {
        Some(FamilyUpdate {
            roster: self.roster.removal_notice(device_id)?,
            key: None,
        })
    }

    /// Takes over an update from another member: merges the roster and
    /// adopts a newer family key. Fails with [`Error::Revoked`] when this
    /// device was revoked: the app then forgets the family.
    pub fn apply_update(&mut self, update: &FamilyUpdate) -> Result<UpdateReport> {
        let roster = self.roster.merge(&update.roster)?;
        if !self.roster.is_active(&self.identity.public().sign) {
            return Err(Error::Revoked(self.identity.device_id().to_owned()));
        }
        let mut report = UpdateReport {
            roster,
            key_rotated: false,
        };
        if let Some(env) = &update.key
            && env.epoch >= self.key.epoch
        {
            let key = env.open(&self.roster, &self.identity)?;
            // Two members may rotate at once and make different keys of the
            // same epoch; everyone keeps the one with the larger hash, so the
            // family converges as updates spread.
            let newer = key.epoch > self.key.epoch
                || (key.epoch == self.key.epoch && key_rank(&key) > key_rank(&self.key));
            if newer {
                self.key = key;
                report.key_rotated = true;
            }
        }
        Ok(report)
    }

    /// Loads the family of the identity in `store` with the roster at
    /// `roster_path`; `None` if this device has no family yet.
    pub fn load(store: &dyn SecretStore, roster_path: &Path) -> Result<Option<Self>> {
        let Some(identity) = DeviceIdentity::load(store)? else {
            return Ok(None);
        };
        let Some(roster) = Roster::load(roster_path)? else {
            return Ok(None);
        };
        let Some(secret) = store.get(&family_key_secret())? else {
            return Ok(None);
        };
        let StoredKey {
            v,
            family,
            epoch,
            key,
        } = serde_json::from_str(secret.expose())?;
        let key_hex = Zeroizing::new(key);
        if v != 1 || family != roster.family_id() {
            return Err(Error::OtherFamily);
        }
        let key = FamilyKey::from_bytes(epoch, codec::from_hex_array::<32>(&key_hex)?);
        Self::new(identity, roster, key).map(Some)
    }

    /// Saves the identity and the key into `store` and the roster to
    /// `roster_path`.
    pub fn save(&self, store: &dyn SecretStore, roster_path: &Path) -> Result<()> {
        self.identity.save(store)?;
        let key_hex = Zeroizing::new(codec::to_hex(self.key.expose()));
        let json = Zeroizing::new(serde_json::to_string(&StoredKey {
            v: 1,
            family: self.family_id().to_owned(),
            epoch: self.key.epoch,
            key: key_hex.to_string(),
        })?);
        store.set(&family_key_secret(), &SecretString::new(json.as_str()))?;
        self.roster.save(roster_path)
    }

    /// Saves this family over `current`, another one with other keys, so
    /// that a crash or a full disk in between never leaves a mix of both
    /// that does not load: the whole family is written aside first. Call
    /// [`finish_switch`](Self::finish_switch) before the next
    /// [`load`](Self::load).
    pub fn switch_to(
        &self,
        current: &Self,
        store: &dyn SecretStore,
        roster_path: &Path,
    ) -> Result<()> {
        self.write_aside(store, roster_path)?;
        if let Err(e) = self.save(store, roster_path) {
            // Back to the old family; if that fails, too, the copy stays
            // and the next start finishes the switch.
            if current.save(store, roster_path).is_ok() {
                Self::drop_aside(store, roster_path)?;
            }
            return Err(e);
        }
        Self::drop_aside(store, roster_path)
    }

    /// The keys last: they say that the copy is whole.
    fn write_aside(&self, store: &dyn SecretStore, roster_path: &Path) -> Result<()> {
        self.roster.save(&next_path(roster_path))?;
        let (sign, dh) = self.identity.seeds_hex();
        let json = Zeroizing::new(serde_json::to_string(&StoredNext {
            v: 1,
            device_id: self.identity.device_id().to_owned(),
            sign: sign.to_string(),
            dh: dh.to_string(),
            family: self.family_id().to_owned(),
            epoch: self.key.epoch,
            key: codec::to_hex(self.key.expose()),
        })?);
        store.set(&family_next_secret(), &SecretString::new(json.as_str()))?;
        Ok(())
    }

    fn drop_aside(store: &dyn SecretStore, roster_path: &Path) -> Result<()> {
        store.delete(&family_next_secret())?;
        // Without the keys the file means nothing.
        let _ = std::fs::remove_file(next_path(roster_path));
        Ok(())
    }

    /// Finishes a [`switch_to`](Self::switch_to) that was cut short.
    /// Returns whether there was one.
    pub fn finish_switch(store: &dyn SecretStore, roster_path: &Path) -> Result<bool> {
        let Some(secret) = store.get(&family_next_secret())? else {
            return Ok(false);
        };
        let StoredNext {
            v,
            device_id,
            sign,
            dh,
            family,
            epoch,
            key,
        } = serde_json::from_str(secret.expose())?;
        let (sign, dh, key) = (
            Zeroizing::new(sign),
            Zeroizing::new(dh),
            Zeroizing::new(key),
        );
        if v != 1 {
            return Err(Error::Invalid("family version"));
        }
        let roster = Roster::load(&next_path(roster_path))?
            .filter(|r| r.family_id() == family)
            .ok_or(Error::OtherFamily)?;
        let identity = DeviceIdentity::from_seeds_hex(device_id, &sign, &dh)?;
        let key = FamilyKey::from_bytes(epoch, codec::from_hex_array::<32>(&key)?);
        Self::new(identity, roster, key)?.save(store, roster_path)?;
        Self::drop_aside(store, roster_path)?;
        Ok(true)
    }

    /// Whether `store` still has the key of a family. Leaving one deletes it
    /// ([`forget`](Self::forget)), so without a roster it says that the files
    /// are gone and this device never left (BUG-724).
    pub fn key_is_kept(store: &dyn SecretStore) -> Result<bool> {
        Ok(store.get(&family_key_secret())?.is_some())
    }

    /// Forgets the family (after this device was revoked or left): deletes
    /// the key and the roster file; the device identity stays.
    pub fn forget(store: &dyn SecretStore, roster_path: &Path) -> Result<()> {
        store.delete(&family_key_secret())?;
        match std::fs::remove_file(roster_path) {
            Ok(()) => Ok(()),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(()),
            Err(e) => Err(e.into()),
        }
    }
}

fn key_rank(key: &FamilyKey) -> [u8; 32] {
    let mut t = Transcript::new("kinolune.family-key.rank.v1");
    t.put(key.expose());
    codec::sha256(t.bytes())
}

fn family_key_secret() -> SecretKey {
    SecretKey::new(FAMILY_KEY_SECRET).expect("valid secret key")
}

fn next_path(roster_path: &Path) -> std::path::PathBuf {
    roster_path.with_extension("next.json")
}

fn family_next_secret() -> SecretKey {
    SecretKey::new(FAMILY_NEXT_SECRET).expect("valid secret key")
}

#[cfg(test)]
mod tests {
    use pa_secrets::MemoryStore;

    use super::*;

    fn id(name: &str) -> DeviceIdentity {
        DeviceIdentity::generate(name).unwrap()
    }

    #[test]
    fn a_switch_cut_short_is_finished_and_a_failed_one_undone() {
        let dir = tempfile::tempdir().unwrap();
        let (store, roster) = (MemoryStore::new(), dir.path().join("devices.json"));
        let old = Family::found(id("server"), "Server", DeviceKind::Server, 1).unwrap();
        old.save(&store, &roster).unwrap();
        assert!(!Family::finish_switch(&store, &roster).unwrap());

        let new = Family::found(id("server"), "Server", DeviceKind::Server, 2).unwrap();
        // Nothing can be written: the old family stays whole.
        let nowhere = dir.path().join("missing").join("devices.json");
        assert!(new.switch_to(&old, &store, &nowhere).is_err());
        assert!(!Family::finish_switch(&store, &roster).unwrap());
        assert_eq!(
            Family::load(&store, &roster).unwrap().unwrap().family_id(),
            old.family_id()
        );

        // Cut short after the new keys were saved, before the roster.
        new.write_aside(&store, &roster).unwrap();
        new.identity.save(&store).unwrap();
        assert!(Family::load(&store, &roster).is_err(), "a mix of both");
        assert!(Family::finish_switch(&store, &roster).unwrap());
        let loaded = Family::load(&store, &roster).unwrap().unwrap();
        assert_eq!(loaded.family_id(), new.family_id());
        assert_eq!(loaded.key().expose(), new.key().expose());
        assert_eq!(loaded.identity().public(), new.identity().public());

        old.switch_to(&new, &store, &roster).unwrap();
        assert!(!Family::finish_switch(&store, &roster).unwrap());
        let loaded = Family::load(&store, &roster).unwrap().unwrap();
        assert_eq!(loaded.family_id(), old.family_id());
    }

    #[test]
    fn nobody_joins_under_the_id_of_the_sponsor() {
        let mut fam = Family::found(id("server"), "Server", DeviceKind::Server, 1).unwrap();
        let twin = id("server");
        assert!(
            fam.admit("server", "Server", DeviceKind::Server, twin.public(), 2)
                .is_err()
        );
        assert!(fam.roster().is_active(&fam.identity().public().sign));
    }

    #[test]
    fn envelope_opens_only_for_its_receiver() {
        let mut fam = Family::found(id("phone"), "Phone", DeviceKind::Phone, 1).unwrap();
        let tv = id("tv");
        let pc = id("pc");
        fam.admit("tv", "TV", DeviceKind::Tv, tv.public(), 2)
            .unwrap();
        fam.admit("pc", "PC", DeviceKind::Desktop, pc.public(), 3)
            .unwrap();
        let update = fam.update_for("tv").unwrap();
        let env = update.key.clone().unwrap();
        let key = env.open(fam.roster(), &tv).unwrap();
        assert_eq!(key.expose(), fam.key().expose());
        assert!(env.open(fam.roster(), &pc).is_err());
        let mut bad = env.clone();
        bad.sealed.replace_range(
            0..2,
            if &bad.sealed[0..2] == "00" {
                "01"
            } else {
                "00"
            },
        );
        assert!(bad.open(fam.roster(), &tv).is_err());
        assert!(format!("{key:?}").contains("***"));
    }

    #[test]
    fn revoke_rotates_the_key_for_the_others_only() {
        let mut phone = Family::found(id("phone"), "Phone", DeviceKind::Phone, 1).unwrap();
        let tv_id = id("tv");
        let pc_id = id("pc");
        phone
            .admit("tv", "TV", DeviceKind::Tv, tv_id.public(), 2)
            .unwrap();
        phone
            .admit("pc", "PC", DeviceKind::Desktop, pc_id.public(), 3)
            .unwrap();
        let mut tv = Family::new(tv_id, phone.roster().clone(), phone.key().clone()).unwrap();
        let mut pc = Family::new(pc_id, phone.roster().clone(), phone.key().clone()).unwrap();

        phone.revoke("pc", 4).unwrap();
        assert_eq!(phone.key().epoch(), 2);
        assert!(phone.update_for("pc").is_err());
        let report = tv.apply_update(&phone.update_for("tv").unwrap()).unwrap();
        assert!(report.key_rotated);
        assert_eq!(tv.key().expose(), phone.key().expose());
        assert!(matches!(tv.authorize("pc"), Err(Error::Revoked(_))));
        // The revoked device learns it was revoked and gets no key.
        let roster_only = FamilyUpdate {
            roster: phone.roster().clone(),
            key: None,
        };
        assert!(matches!(
            pc.apply_update(&roster_only),
            Err(Error::Revoked(_))
        ));
        assert!(phone.revoke("phone", 5).is_err());
    }

    #[test]
    fn concurrent_rotations_converge() {
        let mut a = Family::found(id("a"), "A", DeviceKind::Phone, 1).unwrap();
        let b_id = id("b");
        a.admit("b", "B", DeviceKind::Tv, b_id.public(), 2).unwrap();
        for (n, name) in ["c", "d"].into_iter().enumerate() {
            let other = id(name);
            a.admit(name, name, DeviceKind::Tv, other.public(), 3 + n as u64)
                .unwrap();
        }
        let mut b = Family::new(b_id, a.roster().clone(), a.key().clone()).unwrap();
        // A revokes C while B revokes D: two different keys of epoch 2.
        a.revoke("c", 10).unwrap();
        b.revoke("d", 10).unwrap();
        assert_eq!(a.key().epoch(), b.key().epoch());
        assert_ne!(a.key().expose(), b.key().expose());
        let (to_b, to_a) = (a.update_for("b").unwrap(), b.update_for("a").unwrap());
        a.apply_update(&to_a).unwrap();
        b.apply_update(&to_b).unwrap();
        assert_eq!(a.key().expose(), b.key().expose());
        for fam in [&a, &b] {
            assert!(fam.authorize("c").is_err());
            assert!(fam.authorize("d").is_err());
        }
    }

    #[test]
    fn family_survives_save_and_load() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("family.json");
        let store = MemoryStore::new();
        assert!(Family::load(&store, &path).unwrap().is_none());
        let fam = Family::found(id("server"), "Server", DeviceKind::Server, 1).unwrap();
        fam.save(&store, &path).unwrap();
        let back = Family::load(&store, &path).unwrap().unwrap();
        assert_eq!(back.roster(), fam.roster());
        assert_eq!(back.key().expose(), fam.key().expose());
        assert_eq!(back.identity().public(), fam.identity().public());
        Family::forget(&store, &path).unwrap();
        assert!(Family::load(&store, &path).unwrap().is_none());
        assert!(DeviceIdentity::load(&store).unwrap().is_some());
    }
}
