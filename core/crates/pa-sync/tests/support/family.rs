// SPDX-License-Identifier: MPL-2.0
//! Families of test devices for sync through a shared folder (BUG-040):
//! the folder takes and gives ops only with the family's keys.
#![allow(dead_code)]

use std::collections::HashMap;
use std::sync::OnceLock;

use pa_pairing::opsig::OpSigner;
use pa_pairing::{DeviceIdentity, DeviceKind, Family};
use pa_sync::folder::{FolderTrust, Refusal};

/// A device's keys as the folder uses them.
#[derive(Debug, Clone)]
pub struct Keys(pub OpSigner);

fn refusal(e: &pa_pairing::Error) -> Refusal {
    match e {
        pa_pairing::Error::Unknown(_) => Refusal::Unknown,
        pa_pairing::Error::Revoked(_) => Refusal::Revoked,
        _ => Refusal::BadSignature,
    }
}

impl FolderTrust for Keys {
    fn device_id(&self) -> &str {
        self.0.device_id()
    }
    fn sign(&self, text: &str) -> String {
        self.0.sign(text)
    }
    fn check_device(&self, device: &str) -> Result<(), Refusal> {
        self.0.check_device(device).map_err(|e| refusal(&e))
    }
    fn verify(&self, device: &str, text: &str, sig: &str) -> Result<(), Refusal> {
        self.0.verify(device, text, sig).map_err(|e| refusal(&e))
    }
}

/// One family of `ids` (the first founds it): the keys of each, and the
/// founder's [`Family`] to admit or remove devices later.
pub fn family_with(ids: &[&str]) -> (HashMap<String, Keys>, Family) {
    let mut identities: Vec<DeviceIdentity> = ids
        .iter()
        .map(|id| DeviceIdentity::generate(*id).unwrap())
        .collect();
    let founder = identities.remove(0);
    let mut family = Family::found(founder, ids[0], DeviceKind::Phone, 1).unwrap();
    for (n, identity) in identities.iter().enumerate() {
        let id = identity.device_id().to_owned();
        family
            .admit(&id, &id, DeviceKind::Tv, identity.public(), 2 + n as u64)
            .unwrap();
    }
    let (roster, key) = (family.roster().clone(), family.key().clone());
    let mut out = HashMap::new();
    out.insert(ids[0].to_owned(), Keys(OpSigner::new(&family)));
    for identity in identities {
        let id = identity.device_id().to_owned();
        let member = Family::new(identity, roster.clone(), key.clone()).unwrap();
        out.insert(id, Keys(OpSigner::new(&member)));
    }
    (out, family)
}

/// One family of `ids`: the keys of each.
pub fn family(ids: &[&str]) -> HashMap<String, Keys> {
    family_with(ids).0
}

/// Keys of someone outside any family who calls itself `id`.
pub fn stranger(id: &str) -> Keys {
    family(&[id]).remove(id).unwrap()
}

/// The keys of `id` in one family of the devices the folder tests use.
pub fn member(id: &str) -> Option<&'static Keys> {
    static FAMILY: OnceLock<HashMap<String, Keys>> = OnceLock::new();
    FAMILY
        .get_or_init(|| family(&["a", "b", "c", "phone", "tv", "laptop"]))
        .get(id)
}
