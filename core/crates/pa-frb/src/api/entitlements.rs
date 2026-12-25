// SPDX-License-Identifier: MPL-2.0
//! `Entitlements` (SUB-002, ADR-0136 §2) for Dart: the app's one
//! [`EntitlementService`], so the account screen (SUB-010) can show the
//! subscription status and features can ask the same answer.
//!
//! The app starts with [`LocalFree`] (no account, no backend feature).
//! When the account backend reports a subscription, Dart calls
//! [`entitlements_grant`] with the feature names and the expiry it got; on
//! sign-out or account deletion it calls [`entitlements_reset`]. Free
//! features never ask, so none of this can switch them off.

use std::sync::{Arc, OnceLock};

use flutter_rust_bridge::frb;
use pa_runtime::{EntitlementService, Entitlements, Feature, Granted, LocalFree};

/// The app's one decision point.
pub(crate) fn service() -> &'static EntitlementService {
    static SERVICE: OnceLock<EntitlementService> = OnceLock::new();
    SERVICE.get_or_init(EntitlementService::local_free)
}

/// The app's answer for the parts of the core that ask it themselves.
#[frb(ignore)]
pub(crate) struct AppEntitlements;

impl Entitlements for AppEntitlements {
    fn allows(&self, feature: Feature) -> bool {
        service().allows(feature)
    }
}

fn names(features: &[Feature]) -> Vec<String> {
    features.iter().map(|f| f.as_str().to_owned()).collect()
}

/// Stable names of the features available now (`push`, `cloud_sync`…), in
/// the order of ADR-0136 §2. Empty without a subscription.
#[frb(sync)]
pub fn entitlements_allowed() -> Vec<String> {
    names(&service().allowed())
}

/// Every feature a subscription can include, in the order of ADR-0136 §2.
#[frb(sync)]
pub fn entitlements_all_features() -> Vec<String> {
    names(&Feature::ALL)
}

/// The account backend granted `features` until `expires_at_ms` (Unix ms;
/// `None` = until the next refresh). Unknown names are ignored. Returns the
/// features available now (none if the grant has already expired).
#[frb(sync)]
pub fn entitlements_grant(features: Vec<String>, expires_at_ms: Option<i64>) -> Vec<String> {
    service().replace(Arc::new(Granted::from_names(features, expires_at_ms)));
    entitlements_allowed()
}

/// Back to the free default: signed out, account deleted or no
/// subscription.
#[frb(sync)]
pub fn entitlements_reset() {
    service().replace(Arc::new(LocalFree));
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn grant_and_reset_round_trip() {
        // One test: the service is global to the process.
        assert_eq!(entitlements_all_features().len(), Feature::ALL.len());
        let now = entitlements_grant(vec!["push".into(), "ai".into(), "teleport".into()], None);
        assert_eq!(now, ["push", "ai"]);
        assert_eq!(entitlements_allowed(), ["push", "ai"]);
        assert!(entitlements_grant(vec!["push".into()], Some(1)).is_empty());
        entitlements_reset();
        assert!(entitlements_allowed().is_empty());
    }
}
