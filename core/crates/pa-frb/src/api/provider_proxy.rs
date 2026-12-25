// SPDX-License-Identifier: MPL-2.0
//! TMDB, Fanart.tv and OpenSubtitles through our service (SUB-014,
//! Kinolune+) for Dart: a subscriber without keys of their own turns it on
//! in Settings.
//!
//! [`key_source`] is what every provider client of the app asks which way
//! a request goes: the user's own key always wins, then our service, then
//! the key of the build. The app gives a callback that names the account
//! and its `proxy` service token ([`provider_proxy_connect`]); requests are
//! signed by this device's key here in Rust. Nothing is sent while the
//! switch is off ([`provider_proxy_set`]), without the subscription or
//! without an account.

use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock, PoisonError};
use std::time::{Duration, Instant};

use flutter_rust_bridge::{DartFnFuture, frb};
use pa_catalog::pa_metadata::clock::{Clock, SystemClock};
use pa_catalog::pa_metadata::http::{HttpResponse, TransportError};
use pa_catalog::pa_metadata::key_source::{ApiKeySource, Provider};
use pa_catalog::pa_metadata::proxy::{ProxyRoute, ProxySender, ProxyTrouble};
use pa_sources::pa_cloud::kinolune::{ProxyHttp, proxy_query};

use super::entitlements::AppEntitlements;
use super::secrets::block_on_timeout;

/// How long the app may take for a service token (a request of its own).
const TOKEN_TIMEOUT: Duration = Duration::from_secs(20);
/// A token is asked of the app again after this: the app keeps it and
/// renews it half a minute before it ends.
const TOKEN_KEPT: Duration = Duration::from_secs(20);

/// Who asks, and with which token.
#[derive(Clone, PartialEq, Eq)]
pub struct CoreProxyAccess {
    /// The account backend.
    pub base_url: String,
    pub account_id: String,
    /// Service token of the account for `proxy`.
    pub service_token: String,
}

impl std::fmt::Debug for CoreProxyAccess {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("CoreProxyAccess").finish_non_exhaustive()
    }
}

/// How our service does now, for the one sentence in Settings.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreProviderProxyStatus {
    /// Turned on by the user.
    pub enabled: bool,
    /// Requests without an own key go through it (turned on, and the
    /// subscription allows it).
    pub active: bool,
    /// `quota` (the share for today is used up), `downloads` (only the one
    /// of subtitle downloads), `down` (it does not answer) or `partly` (it
    /// does not help with one of the providers); `None`: all is well.
    pub trouble: Option<String>,
    /// When the share is renewed, Unix ms (`quota`, `downloads`).
    pub until_ms: Option<i64>,
}

/// Asks the app for access; `renew`: the last token was refused.
type AccessFn = dyn Fn(bool) -> DartFnFuture<Option<CoreProxyAccess>> + Send + Sync;

#[frb(ignore)]
#[derive(Default)]
struct AppSender {
    app: Mutex<Option<Arc<AccessFn>>>,
    /// The token in use, and of which [`Self::turn`].
    kept: Mutex<Option<(Instant, u64, CoreProxyAccess)>>,
    /// Grows with every change of the switch or the account: a token from
    /// before is not used after it.
    turn: AtomicU64,
    http: ProxyHttp,
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

impl AppSender {
    fn access(&self, renew: bool) -> Result<CoreProxyAccess, TransportError> {
        let no = |m: &str| TransportError(m.to_owned());
        // Whoever else asks meanwhile takes the same answer.
        let mut kept = lock(&self.kept);
        let turn = self.turn.load(Ordering::SeqCst);
        if let Some((at, of, access)) = kept.as_ref()
            && !renew
            && *of == turn
            && at.elapsed() < TOKEN_KEPT
        {
            return Ok(access.clone());
        }
        *kept = None;
        let app = lock(&self.app).clone();
        let app = app.ok_or_else(|| no("no account"))?;
        let access = block_on_timeout(app(renew), TOKEN_TIMEOUT)
            .flatten()
            .ok_or_else(|| no("no service token"))?;
        if !pa_sources::device_key::allowed_backend(&access.base_url) {
            return Err(no("the backend must be https"));
        }
        if self.turn.load(Ordering::SeqCst) != turn {
            return Err(no("the account changed"));
        }
        *kept = Some((Instant::now(), turn, access.clone()));
        Ok(access)
    }

    fn once(&self, body: &str, renew: bool) -> Result<HttpResponse, TransportError> {
        let access = self.access(renew)?;
        let store = super::secrets::store().map_err(|e| TransportError(e.code))?;
        let auth = pa_sources::device_key::CloudAuth {
            store,
            account_id: access.account_id,
            token: access.service_token,
        };
        let r = proxy_query(&self.http, &access.base_url, &auth, body)
            .map_err(|e| TransportError(e.to_string()))?;
        let header = |name: &str, v: Option<u64>| v.map(|v| (name.to_owned(), v.to_string()));
        Ok(HttpResponse {
            status: r.status,
            headers: [header("retry-after", r.retry_after), header("age", r.age)]
                .into_iter()
                .flatten()
                .collect(),
            body: r.body,
        })
    }
}

impl ProxySender for AppSender {
    fn send(&self, body: &str) -> Result<HttpResponse, TransportError> {
        let r = self.once(body, false)?;
        if r.status != 401 {
            return Ok(r);
        }
        // The token ended, or the account's sessions did: one new one.
        self.once(body, true)
    }
}

#[frb(ignore)]
struct Service {
    sender: Arc<AppSender>,
    route: Arc<ProxyRoute>,
    source: ApiKeySource,
}

fn service() -> &'static Service {
    static SERVICE: OnceLock<Service> = OnceLock::new();
    SERVICE.get_or_init(|| {
        let sender = Arc::new(AppSender::default());
        let clock: Arc<dyn Clock> = Arc::new(SystemClock::default());
        let route = Arc::new(ProxyRoute::new(sender.clone(), clock));
        Service {
            sender,
            source: ApiKeySource::new(Arc::new(AppEntitlements)).with_proxy(route.clone()),
            route,
        }
    })
}

/// Which way the requests of the app's provider clients go.
pub(crate) fn key_source() -> &'static ApiKeySource {
    &service().source
}

/// Whether `provider` can be asked at all: with the user's key, through our
/// service or with the key of the build.
pub(crate) fn usable(provider: Provider, user_key: Option<&str>) -> bool {
    let source = key_source();
    source.usable(provider, &source.keys(provider, user_key))
}

/// Gives the core the app's account: `access` answers with the account and
/// a `proxy` service token, or `None` when there is none now (signed out, no
/// Kinolune+). Its argument is true when the last token was refused. It is
/// asked only while the switch is on.
pub fn provider_proxy_connect(
    access: impl Fn(bool) -> DartFnFuture<Option<CoreProxyAccess>> + Send + Sync + 'static,
) {
    let s = &service().sender;
    *lock(&s.app) = Some(Arc::new(access));
    s.turn.fetch_add(1, Ordering::SeqCst);
}

/// The user's switch, or another account: earlier trouble and the kept
/// token are forgotten.
#[frb(sync)]
pub fn provider_proxy_set(enabled: bool) {
    let s = service();
    s.route.set_on(false);
    s.route.set_on(enabled);
    s.sender.turn.fetch_add(1, Ordering::SeqCst);
}

/// How it does now. No network.
#[frb(sync)]
pub fn provider_proxy_status() -> CoreProviderProxyStatus {
    let s = service();
    let active = s.source.proxy_allowed();
    let trouble = s.route.status().filter(|_| active);
    CoreProviderProxyStatus {
        enabled: s.route.is_on(),
        active,
        trouble: trouble.and_then(|t| {
            Some(
                match t {
                    ProxyTrouble::Quota {
                        downloads: true, ..
                    } => "downloads",
                    ProxyTrouble::Quota { .. } => "quota",
                    ProxyTrouble::Down => "down",
                    ProxyTrouble::Partly => "partly",
                    ProxyTrouble::Busy | ProxyTrouble::Unknown => return None,
                }
                .to_owned(),
            )
        }),
        until_ms: match trouble {
            Some(ProxyTrouble::Quota { until_unix, .. }) => {
                i64::try_from(until_unix.saturating_mul(1000)).ok()
            }
            _ => None,
        },
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// One test: the service is global to the process.
    #[test]
    fn nothing_is_asked_of_the_app_until_a_request_goes_out() {
        let status = provider_proxy_status();
        assert_eq!(
            (status.enabled, status.active, status.trouble),
            (false, false, None)
        );
        // Turned on without a subscription it is still not used.
        provider_proxy_set(true);
        let status = provider_proxy_status();
        assert_eq!((status.enabled, status.active), (true, false));
        // Without an account there is nobody to ask as.
        assert_eq!(
            service().sender.send("{}"),
            Err(TransportError("no account".into()))
        );
        provider_proxy_connect(|_| {
            Box::pin(async {
                Some(CoreProxyAccess {
                    base_url: "http://nas.local".into(),
                    account_id: "a".into(),
                    service_token: "s3cret".into(),
                })
            })
        });
        // A token never goes out in the clear.
        let e = service().sender.send("{}").unwrap_err();
        assert_eq!(e.0, "the backend must be https");
        provider_proxy_connect(|_| Box::pin(async { None }));
        assert!(service().sender.send("{}").is_err());
        provider_proxy_set(false);
        assert!(!provider_proxy_status().enabled);
        let access = CoreProxyAccess {
            base_url: String::new(),
            account_id: "a".into(),
            service_token: "s3cret".into(),
        };
        assert!(!format!("{access:?}").contains("s3cret"));
    }
}
