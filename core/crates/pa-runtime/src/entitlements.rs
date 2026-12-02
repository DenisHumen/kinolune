// SPDX-License-Identifier: MPL-2.0
//! `Entitlements`: the one place that decides whether a feature that needs
//! our backend is available (SUB-002, ADR-0136 §2).
//!
//! Features from the "free forever" list never ask; only the candidates
//! below do. Until there are accounts and a subscription (SUB-010),
//! [`LocalFree`] is the only implementation: no backend, so none of them is
//! available, and the app shows no paid buttons. This is the minimal seam
//! SRV-023 needs (the push relay); SUB-002 completes it (events, UI badge).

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

#[cfg(test)]
mod tests {
    use super::*;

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
