// SPDX-License-Identifier: MPL-2.0
//! "Found your device — join it?" with the app closed (BUG-072): what the
//! desktop agent needs to know of the sync family.
//!
//! The app's sync keeps `sync/alone.json` in the data directory while this
//! device is not joined with others and removes it once it is
//! (`pa_sync::lan::service::ALONE_FILE`), so there is nothing to look for
//! without the file. The other devices are found the way the app finds them:
//! a lone device offers itself as `_alpha-pair._tcp`, a family's device is a
//! `_alpha-sync._tcp` peer.

use std::collections::BTreeMap;
use std::path::Path;

use pa_discovery::{Discovery, ServiceKind};
use serde::Deserialize;

/// The file of the sync service, under the app's data directory.
pub const ALONE_FILE: &str = "sync/alone.json";
/// Opens Home, where the card joins the devices.
pub const JOIN_LINK: &str = "kinolune://family/join";
/// What this module browses for.
pub const KINDS: [ServiceKind; 2] = [ServiceKind::Pairing, ServiceKind::SyncPeer];

/// This device while it is not joined with others.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
pub struct Alone {
    pub device_id: String,
    /// Marks of its network sources (ADR-0239).
    #[serde(default)]
    pub marks: Vec<String>,
}

impl Alone {
    /// `None` once it is joined, or before sync ever ran.
    pub fn read(data_dir: &Path) -> Option<Self> {
        serde_json::from_slice(&std::fs::read(data_dir.join(ALONE_FILE)).ok()?).ok()
    }
}

/// The user's devices that can be joined: one entry per family.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NearbyDevice {
    pub family_id: String,
    /// The first of its names.
    pub name: String,
    /// It has a network source this device has too.
    pub same_source: bool,
}

impl NearbyDevice {
    /// Its key among the shown notices (`server-notices.json`), shared with
    /// the app and the Android check.
    pub fn seen_key(&self) -> String {
        format!("fam-{}", self.family_id)
    }
}

/// The devices `discovery` sees now that `alone` could join.
pub fn nearby(discovery: &Discovery, alone: &Alone) -> Vec<NearbyDevice> {
    let mut found: BTreeMap<String, NearbyDevice> = BTreeMap::new();
    let mut add = |family: &str, name: String, same_source: bool| {
        if !crate::link::valid_id(family) || name.trim().is_empty() {
            return;
        }
        let seen = found
            .entry(family.to_owned())
            .or_insert_with(|| NearbyDevice {
                family_id: family.to_owned(),
                name: name.clone(),
                same_source: false,
            });
        seen.same_source |= same_source;
        if name < seen.name {
            seen.name = name;
        }
    };
    for s in discovery.services_of(ServiceKind::Pairing) {
        // The steps of a join (SYNC-015) are not offers.
        if ["join", "for", "ack"]
            .iter()
            .any(|k| s.txt.get(k).is_some())
            || s.txt.get("id") == Some(alone.device_id.as_str())
        {
            continue;
        }
        let Some(family) = s.txt.get("fam") else {
            continue;
        };
        let same = s
            .txt
            .get("src")
            .is_some_and(|marks| marks.split(',').any(|m| alone.marks.iter().any(|o| o == m)));
        let name = s.txt.get("name").unwrap_or(&s.instance);
        add(family, name.to_owned(), same);
    }
    for s in discovery.services_of(ServiceKind::SyncPeer) {
        let Ok(txt) = s.peer_txt() else { continue };
        if txt.id == alone.device_id {
            continue;
        }
        if let Some(family) = txt.family {
            add(&family, txt.name.unwrap_or(s.instance), false);
        }
    }
    found.into_values().collect()
}
