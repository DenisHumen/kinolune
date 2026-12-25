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
//! An account with a subscription (SUB-010) replaces the source with
//! [`Granted`]: the features the account backend reported, until their
//! expiry. Signing out or deleting the account goes back to [`LocalFree`].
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
    /// Achievements in full: names, the unlock window, rarity (SUB-023).
    Achievements,
    /// The remote for devices away from home (SUB-039). At home it is free
    /// and never asks.
    RemoteControl,
}

impl Feature {
    /// Every candidate, in the order of ADR-0136 §2.
    pub const ALL: [Self; 9] = [
        Self::RemoteRelay,
        Self::CloudSync,
        Self::Push,
        Self::ProviderQuota,
        Self::Ai,
        Self::BetaChannel,
        Self::Cosmetics,
        Self::Achievements,
        Self::RemoteControl,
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
            Self::Achievements => "achievements",
            Self::RemoteControl => "remote_control",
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

/// What the account backend granted (SUB-010): these features until
/// `expires_at_ms` (Unix ms; `None` = until the next refresh). After the
/// expiry nothing is allowed, even if the app has not refreshed yet, so a
/// subscription that ended while the device was offline switches its
/// features off on time. Free features never ask, so they keep working.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Granted {
    features: Vec<Feature>,
    expires_at_ms: Option<i64>,
}

impl Granted {
    /// A grant of `features` (duplicates ignored) until `expires_at_ms`.
    pub fn new(features: impl IntoIterator<Item = Feature>, expires_at_ms: Option<i64>) -> Self {
        let wanted: Vec<Feature> = features.into_iter().collect();
        Self {
            features: Feature::ALL
                .into_iter()
                .filter(|f| wanted.contains(f))
                .collect(),
            expires_at_ms,
        }
    }

    /// A grant from stable feature names (`push`, `cloud_sync`…), as the
    /// backend sends them. Unknown names (a newer backend) are ignored.
    pub fn from_names<S: AsRef<str>>(
        names: impl IntoIterator<Item = S>,
        expires_at_ms: Option<i64>,
    ) -> Self {
        Self::new(
            names
                .into_iter()
                .filter_map(|n| Feature::from_name(n.as_ref())),
            expires_at_ms,
        )
    }

    /// The granted features, in the order of [`Feature::ALL`].
    pub fn features(&self) -> &[Feature] {
        &self.features
    }

    /// When the grant ends (Unix ms), if it does.
    pub fn expires_at_ms(&self) -> Option<i64> {
        self.expires_at_ms
    }

    /// Whether `feature` is allowed at `now_ms` (Unix ms).
    pub fn allows_at(&self, feature: Feature, now_ms: i64) -> bool {
        self.expires_at_ms.is_none_or(|end| now_ms < end) && self.features.contains(&feature)
    }
}

impl Entitlements for Granted {
    fn allows(&self, feature: Feature) -> bool {
        let now_ms = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_or(0, |d| i64::try_from(d.as_millis()).unwrap_or(i64::MAX));
        self.allows_at(feature, now_ms)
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
    fn grant_allows_until_expiry() {
        let grant = Granted::new(
            [Feature::Push, Feature::CloudSync, Feature::Push],
            Some(1_000),
        );
        assert_eq!(grant.features(), [Feature::CloudSync, Feature::Push]);
        assert!(grant.allows_at(Feature::Push, 999));
        assert!(!grant.allows_at(Feature::Push, 1_000));
        assert!(!grant.allows_at(Feature::Ai, 0));
        let open = Granted::new([Feature::Ai], None);
        assert!(open.allows_at(Feature::Ai, i64::MAX));
    }

    #[test]
    fn grant_from_names_ignores_unknown() {
        let grant = Granted::from_names(["ai", "teleport", "beta_channel"], None);
        assert_eq!(grant.features(), [Feature::Ai, Feature::BetaChannel]);
        assert!(grant.allows(Feature::Ai));
    }

    #[test]
    fn expired_grant_allows_nothing_through_the_service() {
        let service = EntitlementService::local_free();
        service.replace(Arc::new(Granted::new([Feature::Push], Some(1))));
        assert!(!service.allows(Feature::Push));
        // The cached set is computed through `allows`, so it is empty too.
        assert!(service.allowed().is_empty());
        service.replace(Arc::new(Granted::new([Feature::Push], None)));
        assert_eq!(service.allowed(), [Feature::Push]);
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
                "cosmetics",
                "achievements",
                "remote_control"
            ]
        );
    }
}
