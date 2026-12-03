// SPDX-License-Identifier: MPL-2.0
//! `Notifier`: one interface for delivering a notification to the user
//! (SUB-005, ADR-0136 §2).
//!
//! The local implementations (system notifications of the desktop, the
//! Android notification of a background check) live next to the platform
//! code; the app's banners and system notifications go through the Dart
//! side of the same seam (`lib/notices/notifier.dart`).
//!
//! Push through our backend (SUB-013) is another implementation behind the
//! same trait, wired with [`RoutedNotifier`]: local delivery always works
//! and is free; push is added only while [`Entitlements`] allows
//! [`Feature::Push`] (Kinolune+, ADR-0136 §1). Callers never ask
//! `Entitlements` themselves.

use std::sync::Arc;

use crate::entitlements::{Entitlements, Feature};

/// One notification.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Notice {
    /// Stable key: showing a notice with the same key again replaces it.
    pub key: String,
    /// First line.
    pub title: String,
    /// Second line.
    pub body: String,
    /// `kinolune://` link opened by a click or tap, if any.
    pub link: Option<String>,
}

/// Why a notification was not shown.
#[derive(Debug, thiserror::Error)]
pub enum NotifyError {
    /// The system has no notification service (no session bus, a headless
    /// machine) or it is not supported on this platform.
    #[error("notifications unavailable: {0}")]
    Unavailable(String),
    /// The notification service refused it.
    #[error("notification failed: {0}")]
    Failed(String),
}

/// Delivers notifications.
pub trait Notifier: Send + Sync {
    /// Shows `notice`. A click opens `notice.link`; how is the
    /// implementation's business.
    fn notify(&self, notice: &Notice) -> Result<(), NotifyError>;
}

/// Shows nothing (no notification service).
#[derive(Debug, Clone, Copy, Default)]
pub struct NoNotifier;

impl Notifier for NoNotifier {
    fn notify(&self, _notice: &Notice) -> Result<(), NotifyError> {
        Err(NotifyError::Unavailable("no notifier".to_owned()))
    }
}

/// Local delivery plus, with Kinolune+, push through our backend.
///
/// Every notice goes to `local` (free forever). When a push implementation
/// is set and `entitlements` allows [`Feature::Push`] at the moment of the
/// call, the notice goes there too, so a subscription that starts or ends
/// changes the route without restarting anything. The result is `Ok` when
/// at least one route delivered it.
pub struct RoutedNotifier {
    local: Arc<dyn Notifier>,
    push: Option<Arc<dyn Notifier>>,
    entitlements: Arc<dyn Entitlements>,
}

impl std::fmt::Debug for RoutedNotifier {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("RoutedNotifier")
            .field("push", &self.push.is_some())
            .finish_non_exhaustive()
    }
}

impl RoutedNotifier {
    /// Only local delivery: no push implementation yet (until SUB-013).
    pub fn local(local: Arc<dyn Notifier>, entitlements: Arc<dyn Entitlements>) -> Self {
        Self {
            local,
            push: None,
            entitlements,
        }
    }

    /// Adds the push implementation (SUB-013).
    #[must_use]
    pub fn with_push(mut self, push: Arc<dyn Notifier>) -> Self {
        self.push = Some(push);
        self
    }

    /// Whether a notice shown now also goes through push.
    pub fn pushes(&self) -> bool {
        self.push.is_some() && self.entitlements.allows(Feature::Push)
    }
}

impl Notifier for RoutedNotifier {
    fn notify(&self, notice: &Notice) -> Result<(), NotifyError> {
        let local = self.local.notify(notice);
        let Some(push) = self.push.as_ref().filter(|_| self.pushes()) else {
            return local;
        };
        match (local, push.notify(notice)) {
            (Ok(()), _) | (_, Ok(())) => Ok(()),
            (Err(e), Err(_)) => Err(e),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::entitlements::{EntitlementService, LocalFree};
    use std::sync::Mutex;

    /// Remembers every notice; fails when told to.
    #[derive(Default)]
    struct Recorder {
        seen: Mutex<Vec<String>>,
        fail: bool,
    }

    impl Notifier for Recorder {
        fn notify(&self, notice: &Notice) -> Result<(), NotifyError> {
            self.seen.lock().unwrap().push(notice.key.clone());
            if self.fail {
                Err(NotifyError::Failed("test".to_owned()))
            } else {
                Ok(())
            }
        }
    }

    struct PushOnly;

    impl Entitlements for PushOnly {
        fn allows(&self, feature: Feature) -> bool {
            feature == Feature::Push
        }
    }

    fn notice(key: &str) -> Notice {
        Notice {
            key: key.to_owned(),
            title: "Ready".to_owned(),
            body: "Download finished".to_owned(),
            link: None,
        }
    }

    fn seen(r: &Recorder) -> Vec<String> {
        r.seen.lock().unwrap().clone()
    }

    #[test]
    fn local_free_never_pushes() {
        let local = Arc::new(Recorder::default());
        let push = Arc::new(Recorder::default());
        let n = RoutedNotifier::local(local.clone(), Arc::new(LocalFree)).with_push(push.clone());
        assert!(!n.pushes());
        n.notify(&notice("a")).unwrap();
        assert_eq!(seen(&local), ["a"]);
        assert!(seen(&push).is_empty());
    }

    #[test]
    fn push_follows_the_entitlement_at_call_time() {
        let service = Arc::new(EntitlementService::local_free());
        let local = Arc::new(Recorder::default());
        let push = Arc::new(Recorder::default());
        let n = RoutedNotifier::local(local.clone(), service.clone()).with_push(push.clone());
        n.notify(&notice("before")).unwrap();
        service.replace(Arc::new(PushOnly));
        assert!(n.pushes());
        n.notify(&notice("with-plus")).unwrap();
        service.replace(Arc::new(LocalFree));
        n.notify(&notice("after")).unwrap();
        assert_eq!(seen(&local), ["before", "with-plus", "after"]);
        assert_eq!(seen(&push), ["with-plus"]);
    }

    #[test]
    fn without_a_push_implementation_only_local() {
        let local = Arc::new(Recorder::default());
        let n = RoutedNotifier::local(local.clone(), Arc::new(PushOnly));
        assert!(!n.pushes());
        n.notify(&notice("a")).unwrap();
        assert_eq!(seen(&local), ["a"]);
    }

    #[test]
    fn one_route_is_enough() {
        let local = Arc::new(Recorder {
            fail: true,
            ..Recorder::default()
        });
        let push = Arc::new(Recorder::default());
        let n = RoutedNotifier::local(local.clone(), Arc::new(PushOnly)).with_push(push.clone());
        assert!(n.notify(&notice("a")).is_ok());
        let both_fail =
            RoutedNotifier::local(local, Arc::new(PushOnly)).with_push(Arc::new(Recorder {
                fail: true,
                ..Recorder::default()
            }));
        assert!(matches!(
            both_fail.notify(&notice("b")),
            Err(NotifyError::Failed(_))
        ));
        let local_only_fails = RoutedNotifier::local(Arc::new(NoNotifier), Arc::new(LocalFree));
        assert!(matches!(
            local_only_fails.notify(&notice("c")),
            Err(NotifyError::Unavailable(_))
        ));
    }
}
