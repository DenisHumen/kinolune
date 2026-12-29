// SPDX-License-Identifier: MPL-2.0
//! The remote away from home (SUB-039): the second way for the `remote`
//! frames ([`crate::remote`]) of devices this one has no link to at home.
//!
//! The network is the app's: it holds the event stream of the account and
//! tells the core who else listens on it ([`SyncService::away_here`]) and
//! what came ([`SyncService::away_frame`]); the core answers with a request
//! body to post ([`ServiceEvent::RemoteAway`]). What travels is the same
//! sealed frame as at home, so the service in between reads nothing.
//!
//! Home comes first and a device gets a frame one way only: who is linked at
//! home gets it there, everybody else who listens gets it here. Only this
//! second way asks `Entitlements` ([`Feature::RemoteControl`]), and only when
//! there is somebody to reach by it: the remote at home is free and never
//! asks (ADR-0136 §2 rule 2).

use std::collections::HashSet;
use std::sync::Arc;

use pa_runtime::{Entitlements, Feature, LocalFree};

use super::{Inner, Result, Running, ServiceError, ServiceEvent, SyncService, lock};
use crate::Hlc;
use crate::hlc::is_valid_device_id;
use crate::remote::{RemoteFrame, STATE_TTL_MS};

/// Receivers one request may name (`docs/api/remote-away.md`).
pub const MAX_RECEIVERS: usize = 16;

/// Stamps kept before the old ones are dropped, and at most.
const SEEN_SWEEP: usize = 256;
const SEEN_MAX: usize = 4096;

/// What the second way knows. Its lock is a leaf: nothing is called and no
/// other lock is taken under it.
pub(super) struct Away {
    entitlements: Arc<dyn Entitlements>,
    /// Devices that listen on the account's event stream now.
    here: HashSet<String>,
    /// Frames taken lately, whichever way they came.
    seen: HashSet<Hlc>,
}

impl Default for Away {
    fn default() -> Self {
        Self {
            entitlements: Arc::new(LocalFree),
            here: HashSet::new(),
            seen: HashSet::new(),
        }
    }
}

impl Away {
    /// `true` the first time. A frame too old to count need not be
    /// remembered: it is refused by its age.
    pub(super) fn first_time(&mut self, stamp: &Hlc, now_ms: u64) -> bool {
        if self.seen.len() >= SEEN_SWEEP {
            self.seen
                .retain(|s| now_ms.saturating_sub(s.wall_ms) < STATE_TTL_MS);
            if self.seen.len() >= SEEN_MAX {
                self.seen.clear();
            }
        }
        self.seen.insert(stamp.clone())
    }
}

/// The body of `POST /v1/sync/remote`.
#[derive(serde::Serialize)]
struct Post<'a> {
    to: &'a [String],
    frame: &'a RemoteFrame,
}

impl Running {
    /// Whether a frame sent at home gets to `device`. Without a single link
    /// it gets to nobody, whatever mDNS still remembers: that is the phone
    /// that has just left home.
    fn reaches(&self, visible: &HashSet<String>, device: &str) -> bool {
        let links = self.node.links();
        let hub = self.node.hub();
        links.iter().any(|l| l == device)
            || hub.as_deref() == Some(device)
            || (visible.contains(device) && (hub.is_some() || !links.is_empty()))
    }
}

impl Inner {
    pub(super) fn entitlements(&self) -> Arc<dyn Entitlements> {
        Arc::clone(&lock(&self.away).entitlements)
    }

    /// Whether the subscription covers the second way. Call it only with
    /// somebody to reach by it.
    fn away_allowed(&self) -> bool {
        self.entitlements().allows(Feature::RemoteControl)
    }

    /// Those of `devices` that listen on the event stream; none of them when
    /// the subscription does not cover it.
    pub(super) fn away_devices<'a>(&self, devices: impl Iterator<Item = &'a str>) -> Vec<String> {
        let there: Vec<String> = {
            let away = lock(&self.away);
            devices
                .filter(|d| away.here.contains(*d))
                .map(str::to_owned)
                .collect()
        };
        if there.is_empty() || !self.away_allowed() {
            return Vec::new();
        }
        there
    }

    /// Who gets a frame for `to` (`None`: the family) the second way.
    pub(super) fn away_receivers(&self, to: Option<&str>) -> Vec<String> {
        let me = self.identity.device_id();
        let missed: Vec<String> = {
            let state = lock(&self.state);
            let Some(family) = &state.family else {
                return Vec::new();
            };
            family
                .roster()
                .active()
                .map(|m| m.device_id.clone())
                .filter(|d| d != me && to.is_none_or(|to| to == d))
                .filter(|d| {
                    !state
                        .running
                        .as_ref()
                        .is_some_and(|r| r.reaches(&state.visible, d))
                })
                .collect()
        };
        self.away_devices(missed.iter().map(String::as_str))
    }

    /// Hands `frame` for `to` to the app, ready to post.
    pub(super) fn post_away(&self, to: &[String], frame: &RemoteFrame) -> Result<()> {
        for to in to.chunks(MAX_RECEIVERS) {
            let body = serde_json::to_string(&Post { to, frame })
                .map_err(|e| ServiceError::new("invalid", e.to_string()))?;
            self.emit(&ServiceEvent::RemoteAway(body));
        }
        Ok(())
    }
}

impl SyncService {
    /// Who decides whether the remote works away from home. Until this is
    /// called nobody is: [`LocalFree`].
    pub fn set_entitlements(&self, entitlements: Arc<dyn Entitlements>) {
        lock(&self.inner.away).entitlements = entitlements;
    }

    /// The other devices of the account that listen on its event stream now
    /// (`event: here`); empty when the stream of this device ended. Devices
    /// outside the family are ignored.
    pub fn away_here(&self, devices: Vec<String>) {
        let here: HashSet<String> = devices
            .into_iter()
            .filter(|d| is_valid_device_id(d))
            .collect();
        let changed = {
            let mut away = lock(&self.inner.away);
            let changed = away.here != here;
            away.here = here;
            changed
        };
        if changed {
            self.inner.emit(&ServiceEvent::DevicesChanged);
        }
    }

    /// A frame that came on the event stream (`event: remote`, its JSON).
    /// The checks are those of a frame at home: for this device, fresh, from
    /// a device of the family and sealed with its key, once per stamp. Then
    /// it is [`ServiceEvent::Remote`], as at home. `false`: not taken.
    pub fn away_frame(&self, json: &str) -> bool {
        let Ok(frame) = serde_json::from_str::<RemoteFrame>(json) else {
            return false;
        };
        if frame.validate().is_err() {
            return false;
        }
        // At home the link proves the sender; here only the roster does.
        let known = lock(&self.inner.state)
            .family
            .as_ref()
            .is_some_and(|f| f.roster().active().any(|m| m.device_id == frame.hlc.device));
        if !known {
            return false;
        }
        let Some(event) = self.inner.remote_control(&frame) else {
            return false;
        };
        self.inner.emit(&ServiceEvent::Remote(event));
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn stamp(wall_ms: u64, counter: u32) -> Hlc {
        Hlc {
            wall_ms,
            counter,
            device: "phone".into(),
        }
    }

    #[test]
    fn a_stamp_counts_once_and_old_ones_are_forgotten() {
        let mut away = Away::default();
        assert!(away.first_time(&stamp(1_000, 0), 1_000));
        assert!(!away.first_time(&stamp(1_000, 0), 1_000));
        assert!(away.first_time(&stamp(1_000, 1), 1_000));
        let later = 1_000 + STATE_TTL_MS;
        for n in 0..SEEN_SWEEP {
            assert!(away.first_time(&stamp(later, u32::try_from(n).unwrap()), later));
        }
        assert!(away.first_time(&stamp(later, 9_999), later));
        assert!(!away.seen.contains(&stamp(1_000, 0)), "too old to count");
        assert!(!away.first_time(&stamp(later, 0), later), "still counts");
    }
}
