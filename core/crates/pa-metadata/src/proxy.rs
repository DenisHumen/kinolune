// SPDX-License-Identifier: MPL-2.0
//! Provider requests through our service (SUB-014, Kinolune+): TMDB,
//! Fanart.tv and OpenSubtitles for a subscriber who has no key of their
//! own.
//!
//! The clients ask [`ApiKeySource`](crate::key_source::ApiKeySource) for
//! every request; when it says [`KeyChoice::Proxy`], the request goes as
//! `{provider, path, params}` (never with a key) to the [`ProxySender`] of
//! the app. Whatever goes wrong there, the client goes on the way it would
//! without Kinolune+: with the key of the build, or without the answer.
//! What went wrong is remembered for a while ([`ProxyRoute::status`]), so
//! that the settings can say it in one sentence and the service is not
//! asked in vain.
//!
//! Nothing is sent while the user has not turned it on
//! ([`ProxyRoute::set_on`]) or the subscription does not allow it.
//!
//! [`KeyChoice::Proxy`]: crate::key_source::KeyChoice::Proxy

use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::Duration;

use crate::clock::Clock;
use crate::http::{AUTH_QUERY_PARAMS, HttpRequest, HttpResponse, TransportError};
use crate::key_source::Provider;
use crate::rate::parse_retry_after;

/// Longest wait for our turn when there is no other way to ask.
const PATIENCE: Duration = Duration::from_secs(90);
/// Waits for our turn, one after another.
const TURNS: u32 = 4;
/// A service that did not answer is asked again after this.
const DOWN: Duration = Duration::from_secs(60);
/// The same when it said that it does not serve this provider or account.
const OFF: Duration = Duration::from_secs(900);

/// Sends one question to our service: the JSON body of the request, with
/// the credentials of the account. Any HTTP answer is an answer; an error
/// means there was none.
pub trait ProxySender: Send + Sync {
    /// Sends `body` and returns the answer, whatever its status.
    fn send(&self, body: &str) -> Result<HttpResponse, TransportError>;
}

/// Why our service does not help with a provider now.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ProxyTrouble {
    /// The subscriber's share for today is used up until `until_unix`.
    Quota {
        /// Unix seconds.
        until_unix: u64,
    },
    /// The service, or the provider behind it, does not answer.
    Down,
}

/// What came of a question.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Proxied {
    /// The provider's answer: status 200 or 404. An `age` header says how
    /// old it is.
    Answer(HttpResponse),
    /// No answer: go another way.
    No(ProxyTrouble),
}

#[derive(Clone, Copy)]
struct Blocked {
    /// Monotonic time.
    until: Duration,
    why: ProxyTrouble,
}

/// The way through our service, shared by the clients of the app.
pub struct ProxyRoute {
    sender: Arc<dyn ProxySender>,
    clock: Arc<dyn Clock>,
    on: AtomicBool,
    blocked: Mutex<HashMap<Provider, Blocked>>,
}

impl std::fmt::Debug for ProxyRoute {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("ProxyRoute")
            .field("on", &self.is_on())
            .finish_non_exhaustive()
    }
}

impl ProxyRoute {
    /// A route that is off until [`set_on`](Self::set_on).
    pub fn new(sender: Arc<dyn ProxySender>, clock: Arc<dyn Clock>) -> Self {
        Self {
            sender,
            clock,
            on: AtomicBool::new(false),
            blocked: Mutex::default(),
        }
    }

    /// The user's switch. Turning it on forgets earlier trouble.
    pub fn set_on(&self, on: bool) {
        if on && !self.on.swap(true, Ordering::Relaxed) {
            self.blocks().clear();
        }
        self.on.store(on, Ordering::Relaxed);
    }

    /// Whether the user turned it on.
    pub fn is_on(&self) -> bool {
        self.on.load(Ordering::Relaxed)
    }

    /// Providers our service asks.
    pub fn serves(provider: Provider) -> bool {
        matches!(
            provider,
            Provider::Tmdb | Provider::Fanart | Provider::OpenSubtitles
        )
    }

    fn blocks(&self) -> MutexGuard<'_, HashMap<Provider, Blocked>> {
        self.blocked.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// What stands in the way for `provider` now.
    pub fn trouble(&self, provider: Provider) -> Option<ProxyTrouble> {
        let now = self.clock.monotonic();
        self.blocks()
            .get(&provider)
            .filter(|b| b.until > now)
            .map(|b| b.why)
    }

    /// The trouble to tell the user about: a used-up share before a
    /// service that does not answer.
    pub fn status(&self) -> Option<ProxyTrouble> {
        let all: Vec<ProxyTrouble> = Provider::ALL
            .into_iter()
            .filter_map(|p| self.trouble(p))
            .collect();
        all.iter()
            .find(|t| matches!(t, ProxyTrouble::Quota { .. }))
            .or(all.first())
            .copied()
    }

    fn block(&self, provider: Provider, wait: Duration, why: ProxyTrouble) -> Proxied {
        let until = self.clock.monotonic() + wait;
        self.blocks().insert(provider, Blocked { until, why });
        Proxied::No(why)
    }

    /// Asks `request` (its base and credentials are left out). With
    /// `patient` a busy service is waited for: there is no other way to
    /// ask. Without it the caller goes another way at once.
    pub fn ask(&self, provider: Provider, request: &HttpRequest, patient: bool) -> Proxied {
        let params: serde_json::Map<String, serde_json::Value> = request
            .query
            .iter()
            .filter(|(k, _)| !AUTH_QUERY_PARAMS.contains(&k.as_str()))
            .map(|(k, v)| (k.clone(), v.clone().into()))
            .collect();
        self.query(provider, &request.path, params, patient)
    }

    /// [`ask`](Self::ask) from its parts.
    pub fn query(
        &self,
        provider: Provider,
        path: &str,
        params: serde_json::Map<String, serde_json::Value>,
        patient: bool,
    ) -> Proxied {
        if let Some(why) = self.trouble(provider) {
            return Proxied::No(why);
        }
        let body = serde_json::json!({
            "provider": provider.as_str(),
            "path": path,
            "params": params,
        })
        .to_string();
        let mut turns = 0;
        loop {
            let answer = match self.sender.send(&body) {
                Ok(a) => a,
                Err(e) => {
                    tracing::info!(provider = provider.as_str(), "Kinolune+ service: {}", e.0);
                    return self.block(provider, DOWN, ProxyTrouble::Down);
                }
            };
            if answer.status == 200 {
                return Proxied::Answer(answer);
            }
            let code = error_code(&answer.body);
            if answer.status == 404 && code == "provider_not_found" {
                return Proxied::Answer(answer);
            }
            tracing::info!(
                provider = provider.as_str(),
                status = answer.status,
                code,
                "Kinolune+ service gave no answer"
            );
            let wait = parse_retry_after(answer.header("retry-after"));
            match code.as_str() {
                "provider_quota" => {
                    let wait = wait.unwrap_or(OFF);
                    let until_unix = self.clock.unix_secs() + wait.as_secs();
                    return self.block(provider, wait, ProxyTrouble::Quota { until_unix });
                }
                "rate_limited" | "provider_busy" => {
                    let wait = wait.unwrap_or(DOWN);
                    if patient && wait <= PATIENCE && turns < TURNS {
                        turns += 1;
                        self.clock.sleep(wait);
                        continue;
                    }
                    return self.block(provider, wait, ProxyTrouble::Down);
                }
                // A question the service does not know: the others go on.
                "not_allowed" | "malformed" => return Proxied::No(ProxyTrouble::Down),
                "provider_off" | "plus_required" | "account_banned" | "not_found" => {
                    return self.block(provider, OFF, ProxyTrouble::Down);
                }
                _ => return self.block(provider, DOWN, ProxyTrouble::Down),
            }
        }
    }
}

/// The stable code of an error answer (`{"error": "…"}`).
fn error_code(body: &str) -> String {
    serde_json::from_str::<serde_json::Value>(body)
        .ok()
        .and_then(|v| v.get("error")?.as_str().map(str::to_owned))
        .unwrap_or_default()
}

/// Seconds an answer had lain in our service (`Age`): the clients count
/// the life of their copy from when the provider said it.
pub(crate) fn age(response: &HttpResponse) -> u64 {
    response
        .header("age")
        .and_then(|a| a.trim().parse().ok())
        .unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::clock::ManualClock;

    struct Script {
        answers: Mutex<Vec<Result<HttpResponse, TransportError>>>,
        sent: Mutex<Vec<String>>,
    }

    impl ProxySender for Script {
        fn send(&self, body: &str) -> Result<HttpResponse, TransportError> {
            self.sent.lock().unwrap().push(body.to_owned());
            self.answers.lock().unwrap().remove(0)
        }
    }

    fn says(status: u16, body: &str, retry: Option<&str>) -> Result<HttpResponse, TransportError> {
        Ok(HttpResponse {
            status,
            headers: retry
                .map(|r| ("retry-after".to_owned(), r.to_owned()))
                .into_iter()
                .collect(),
            body: body.to_owned(),
        })
    }

    fn route(
        answers: Vec<Result<HttpResponse, TransportError>>,
    ) -> (Arc<Script>, Arc<ManualClock>, ProxyRoute) {
        let script = Arc::new(Script {
            answers: Mutex::new(answers),
            sent: Mutex::default(),
        });
        let clock = Arc::new(ManualClock::at_unix(1_800_000_000));
        let route = ProxyRoute::new(script.clone(), clock.clone());
        route.set_on(true);
        (script, clock, route)
    }

    fn film() -> HttpRequest {
        HttpRequest {
            base: "https://api.example/3".into(),
            path: "/movie/1".into(),
            query: vec![
                ("language".into(), "ru-RU".into()),
                ("api_key".into(), "s3cret".into()),
            ],
            headers: vec![("authorization".into(), "Bearer s3cret".into())],
        }
    }

    #[test]
    fn a_question_carries_no_key_and_no_address() {
        let (script, _, route) = route(vec![says(200, "{}", None)]);
        assert!(matches!(
            route.ask(Provider::Tmdb, &film(), false),
            Proxied::Answer(_)
        ));
        let sent: serde_json::Value =
            serde_json::from_str(&script.sent.lock().unwrap()[0]).unwrap();
        assert_eq!(
            sent,
            serde_json::json!({"provider": "tmdb", "path": "/movie/1",
                "params": {"language": "ru-RU"}})
        );
    }

    #[test]
    fn a_used_up_share_is_remembered_until_it_is_renewed() {
        let (script, clock, route) = route(vec![
            says(429, r#"{"error":"provider_quota"}"#, Some("3600")),
            says(200, "{}", None),
            says(200, "{}", None),
        ]);
        let quota = ProxyTrouble::Quota {
            until_unix: 1_800_003_600,
        };
        for _ in 0..3 {
            assert_eq!(route.ask(Provider::Tmdb, &film(), true), Proxied::No(quota));
        }
        assert_eq!(script.sent.lock().unwrap().len(), 1);
        assert_eq!(route.status(), Some(quota));
        // Another provider has a share of its own.
        assert!(matches!(
            route.ask(Provider::Fanart, &film(), true),
            Proxied::Answer(_)
        ));
        clock.sleep(Duration::from_secs(3600));
        assert_eq!(route.status(), None);
        assert!(matches!(
            route.ask(Provider::Tmdb, &film(), true),
            Proxied::Answer(_)
        ));
    }

    #[test]
    fn a_busy_service_is_waited_for_only_without_another_way() {
        let busy = || says(429, r#"{"error":"rate_limited"}"#, Some("20"));
        let (_, clock, patient) = route(vec![busy(), busy(), says(200, "{}", None)]);
        let before = clock.monotonic();
        assert!(matches!(
            patient.ask(Provider::Tmdb, &film(), true),
            Proxied::Answer(_)
        ));
        assert_eq!(clock.monotonic() - before, Duration::from_secs(40));

        let (script, _, other) = route(vec![busy()]);
        let no = Proxied::No(ProxyTrouble::Down);
        assert_eq!(other.ask(Provider::Tmdb, &film(), false), no);
        assert_eq!(other.ask(Provider::Tmdb, &film(), false), no);
        assert_eq!(script.sent.lock().unwrap().len(), 1);
        // Not for ever.
        let (script, _, other) = route((0..9).map(|_| busy()).collect());
        assert_eq!(other.ask(Provider::Tmdb, &film(), true), no);
        assert_eq!(script.sent.lock().unwrap().len(), 5);
    }

    #[test]
    fn every_other_answer_means_another_way() {
        for answer in [
            Err(TransportError("offline".into())),
            says(502, r#"{"error":"provider_failed"}"#, None),
            says(503, r#"{"error":"provider_off"}"#, None),
            says(403, r#"{"error":"plus_required"}"#, None),
            says(401, r#"{"error":"invalid_token"}"#, None),
            // Not our service at all.
            says(404, "<html>", None),
            says(500, "", None),
        ] {
            let (_, _, route) = route(vec![answer.clone()]);
            assert_eq!(
                route.ask(Provider::Tmdb, &film(), true),
                Proxied::No(ProxyTrouble::Down),
                "{answer:?}"
            );
            assert_eq!(route.status(), Some(ProxyTrouble::Down));
            // Turned off and on again it is asked anew.
            route.set_on(false);
            route.set_on(true);
            assert_eq!(route.status(), None);
        }
        // One question it does not know stops nothing.
        let (_, _, route) = route(vec![says(400, r#"{"error":"not_allowed"}"#, None)]);
        assert_eq!(
            route.ask(Provider::Tmdb, &film(), true),
            Proxied::No(ProxyTrouble::Down)
        );
        assert_eq!(route.status(), None);
    }

    #[test]
    fn what_does_not_exist_is_an_answer() {
        let (_, _, route) = route(vec![says(404, r#"{"error":"provider_not_found"}"#, None)]);
        assert!(matches!(
            route.ask(Provider::Tmdb, &film(), true),
            Proxied::Answer(HttpResponse { status: 404, .. })
        ));
    }
}
