// SPDX-License-Identifier: MPL-2.0
//! `Entitlements`: the one place that decides whether a feature that needs
//! our backend is available (SUB-002, ADR-0136 §2).
//!
//! Features from the "free forever" list never ask; only the candidates
//! below do. Until there are accounts and a subscription (SUB-010),
//! [`LocalFree`] is the only implementation: no backend, so none of them is
//! available, and the app shows no paid buttons.
//!
//! The app holds one [`EntitlementService`]: it answers for the current
//! source (by default [`LocalFree`]) and, when the source is replaced (an
//! account signs in or a subscription ends, SUB-010), publishes
//! [`EntitlementsChanged`] on its [`EventBus`] (CORE-009), so the UI hides
//! or shows the "Kinolune+" places without asking again.
//!
//! Who may ask is fixed by the table of ADR-0136 §2 and checked by the
//! `entitlements_callers` test: features from the "free forever" list
//! (playback, the local library, LAN sync, the own server at home…) never
//! depend on this module.

use std::sync::{Arc, PoisonError, RwLock};

use crate::events::{EventBus, SubscriptionId};

/// A feature that needs our backend (ADR-0136 §2).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
#[non_exhaustive]
pub enum Feature {
    /// Access outside the home through our relay.
    RemoteRelay,
    /// Sync through our cloud.
    CloudSync,
    /// Push notifications through APNs/FCM (SUB-013), among them "a new
    /// server on your network" (SRV-023).
    Push,
    /// Metadata and subtitle proxies with quotas.
    ProviderQuota,
    /// AI features on our servers.
    Ai,
    /// The beta update channel.
    BetaChannel,
    /// Cosmetics (themes, icons).
    Cosmetics,
}

impl Feature {
    /// Every candidate, in the order of ADR-0136 §2.
    pub const ALL: [Self; 7] = [
        Self::RemoteRelay,
        Self::CloudSync,
        Self::Push,
        Self::ProviderQuota,
        Self::Ai,
        Self::BetaChannel,
        Self::Cosmetics,
    ];

    /// Stable name (`remote_relay`, `push`…), as in ADR-0136.
    pub fn as_str(self) -> &'static str {
        match self {
            Self::RemoteRelay => "remote_relay",
            Self::CloudSync => "cloud_sync",
            Self::Push => "push",
            Self::ProviderQuota => "provider_quota",
            Self::Ai => "ai",
            Self::BetaChannel => "beta_channel",
            Self::Cosmetics => "cosmetics",
        }
    }

    /// The feature with this stable name, if any.
    pub fn from_name(name: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|f| f.as_str() == name)
    }
}

/// Whether a feature is available to this user.
pub trait Entitlements: Send + Sync {
    /// True if `feature` may be used now.
    fn allows(&self, feature: Feature) -> bool;
}

/// No account, no backend: everything free works (it never asks), and no
/// backend feature is available.
#[derive(Debug, Clone, Copy, Default)]
pub struct LocalFree;

impl Entitlements for LocalFree {
    fn allows(&self, _feature: Feature) -> bool {
        false
    }
}

/// The features `source` allows now, in the order of [`Feature::ALL`].
pub fn allowed_features(source: &dyn Entitlements) -> Vec<Feature> {
    Feature::ALL
        .into_iter()
        .filter(|&f| source.allows(f))
        .collect()
}

/// Published when the set of available features changes.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct EntitlementsChanged {
    /// The features available from now on, in the order of [`Feature::ALL`].
    pub allowed: Vec<Feature>,
}

/// The app's one decision point: answers through the current source and
/// tells subscribers when the answer changes.
pub struct EntitlementService {
    source: RwLock<Arc<dyn Entitlements>>,
    allowed: RwLock<Vec<Feature>>,
    events: EventBus<EntitlementsChanged>,
}

impl std::fmt::Debug for EntitlementService {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("EntitlementService")
            .field("allowed", &self.allowed())
            .finish_non_exhaustive()
    }
}

impl Default for EntitlementService {
    fn default() -> Self {
        Self::local_free()
    }
}

impl EntitlementService {
    /// Answers through `source`.
    pub fn new(source: Arc<dyn Entitlements>) -> Self {
        let allowed = allowed_features(source.as_ref());
        Self {
            source: RwLock::new(source),
            allowed: RwLock::new(allowed),
            events: EventBus::new(),
        }
    }

    /// The default until SUB-010: no backend feature is available.
    pub fn local_free() -> Self {
        Self::new(Arc::new(LocalFree))
    }

    /// The features available now, in the order of [`Feature::ALL`].
    pub fn allowed(&self) -> Vec<Feature> {
        self.allowed
            .read()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()
    }

    /// Switches to another source (sign-in, sign-out, a subscription that
    /// started or ended) and publishes [`EntitlementsChanged`] if the set
    /// of available features changed.
    pub fn replace(&self, source: Arc<dyn Entitlements>) {
        let now = allowed_features(source.as_ref());
        *self.source.write().unwrap_or_else(PoisonError::into_inner) = source;
        let changed = {
            let mut allowed = self.allowed.write().unwrap_or_else(PoisonError::into_inner);
            let changed = *allowed != now;
            allowed.clone_from(&now);
            changed
        };
        if changed {
            self.events.publish(&EntitlementsChanged { allowed: now });
        }
    }

    /// Calls `callback` on every change from now on (see [`EventBus`]).
    pub fn subscribe(
        &self,
        callback: impl Fn(&EntitlementsChanged) -> bool + Send + Sync + 'static,
    ) -> SubscriptionId {
        self.events.subscribe(callback)
    }

    /// Stops a subscription; returns whether it was there.
    pub fn unsubscribe(&self, id: SubscriptionId) -> bool {
        self.events.unsubscribe(id)
    }
}

impl Entitlements for EntitlementService {
    fn allows(&self, feature: Feature) -> bool {
        self.source
            .read()
            .unwrap_or_else(PoisonError::into_inner)
            .allows(feature)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex;

    /// A test source that allows exactly these features.
    struct Only(Vec<Feature>);

    impl Entitlements for Only {
        fn allows(&self, feature: Feature) -> bool {
            self.0.contains(&feature)
        }
    }

    fn recorder(service: &EntitlementService) -> Arc<Mutex<Vec<Vec<Feature>>>> {
        let seen = Arc::new(Mutex::new(Vec::new()));
        let s = Arc::clone(&seen);
        service.subscribe(move |e| {
            s.lock().unwrap().push(e.allowed.clone());
            true
        });
        seen
    }

    #[test]
    fn service_defaults_to_local_free() {
        let service = EntitlementService::default();
        assert!(service.allowed().is_empty());
        for feature in Feature::ALL {
            assert!(!service.allows(feature), "{}", feature.as_str());
        }
    }

    #[test]
    fn replacing_the_source_changes_the_answer_and_publishes() {
        let service = EntitlementService::local_free();
        let seen = recorder(&service);
        service.replace(Arc::new(Only(vec![Feature::Push, Feature::CloudSync])));
        assert!(service.allows(Feature::Push));
        assert!(service.allows(Feature::CloudSync));
        assert!(!service.allows(Feature::Ai));
        // In the order of Feature::ALL, not of the source.
        assert_eq!(service.allowed(), [Feature::CloudSync, Feature::Push]);
        service.replace(Arc::new(LocalFree));
        assert!(!service.allows(Feature::Push));
        assert_eq!(
            *seen.lock().unwrap(),
            [vec![Feature::CloudSync, Feature::Push], vec![]]
        );
    }

    #[test]
    fn same_set_publishes_nothing() {
        let service = EntitlementService::local_free();
        let seen = recorder(&service);
        service.replace(Arc::new(LocalFree));
        service.replace(Arc::new(Only(vec![])));
        assert!(seen.lock().unwrap().is_empty());
    }

    #[test]
    fn unsubscribed_listener_hears_nothing() {
        let service = EntitlementService::local_free();
        let seen = Arc::new(Mutex::new(0));
        let s = Arc::clone(&seen);
        let id = service.subscribe(move |_| {
            *s.lock().unwrap() += 1;
            true
        });
        assert!(service.unsubscribe(id));
        service.replace(Arc::new(Only(vec![Feature::Ai])));
        assert_eq!(*seen.lock().unwrap(), 0);
    }

    #[test]
    fn names_round_trip() {
        for feature in Feature::ALL {
            assert_eq!(Feature::from_name(feature.as_str()), Some(feature));
        }
        assert_eq!(Feature::from_name("playback"), None);
    }

    #[test]
    fn local_free_allows_no_backend_feature() {
        for feature in Feature::ALL {
            assert!(!LocalFree.allows(feature), "{}", feature.as_str());
        }
    }

    #[test]
    fn names_are_stable() {
        let names: Vec<_> = Feature::ALL.iter().map(|f| f.as_str()).collect();
        assert_eq!(
            names,
            [
                "remote_relay",
                "cloud_sync",
                "push",
                "provider_quota",
                "ai",
                "beta_channel",
                "cosmetics"
            ]
        );
    }
}
