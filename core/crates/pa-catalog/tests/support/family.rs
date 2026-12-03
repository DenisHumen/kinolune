// SPDX-License-Identifier: MPL-2.0
//! The devices of the folder sync tests as one family (BUG-040): a shared
//! folder takes and gives ops only with the family's keys.
#![allow(dead_code)]

use std::collections::HashMap;
use std::sync::OnceLock;

use pa_catalog::pa_sync::folder::FolderTrust;
use pa_pairing::opsig::OpSigner;
use pa_pairing::{DeviceIdentity, DeviceKind, Family};

/// Device ids of the tests that are in the family.
const MEMBERS: &[&str] = &[
    "phone", "tv", "laptop", "ka", "kb", "kc", "kphone", "ktv", "kpc",
];

/// One family of `ids` (the first founds it): the signer of each.
pub fn family(ids: &[&str]) -> HashMap<String, OpSigner> {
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
    out.insert(ids[0].to_owned(), OpSigner::new(&family));
    for identity in identities {
        let id = identity.device_id().to_owned();
        let member = Family::new(identity, roster.clone(), key.clone()).unwrap();
        out.insert(id, OpSigner::new(&member));
    }
    out
}

/// The keys of `id` in the family of [`MEMBERS`]; `None` for a device
/// outside it.
pub fn trust(id: &str) -> Option<&'static dyn FolderTrust> {
    static FAMILY: OnceLock<HashMap<String, OpSigner>> = OnceLock::new();
    FAMILY
        .get_or_init(|| family(MEMBERS))
        .get(id)
        .map(|s| s as &dyn FolderTrust)
}
