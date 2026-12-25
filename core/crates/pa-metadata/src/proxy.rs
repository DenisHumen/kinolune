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

/// Longest wait of one question for its turn, all waits together, when
/// there is no other way to ask.
const PATIENCE: Duration = Duration::from_secs(90);
/// Waits for our turn, one after another, within [`PATIENCE`].
const TURNS: u32 = 4;
/// A service that did not answer is asked again after this.
const DOWN: Duration = Duration::from_secs(60);
/// The same when it said that it does not serve this provider or account.
const OFF: Duration = Duration::from_secs(900);
/// Waits before a question that got lost is sent again, when there is no
/// other way to ask: a moment without network, a provider that failed once.
const AGAIN: [Duration; 2] = [Duration::from_secs(1), Duration::from_secs(4)];
/// Not after this since it was first sent: a service that is silent until
/// the time runs out is not worth another wait.
const AGAIN_WITHIN: Duration = Duration::from_secs(20);
/// Lost questions in a row, each after [`AGAIN`], that make the provider
/// silent for [`DOWN`]: one title it cannot answer must not stop the rest.
const LOST: u32 = 3;

/// Sends one question to our service: the JSON body of the request, with
/// the credentials of the account. Any HTTP answer is an answer; an error
/// means there was none.
pub trait ProxySender: Send + Sync {
    /// Sends `body` and returns the answer, whatever its status.
    fn send(&self, body: &str) -> Result<HttpResponse, TransportError>;
}

/// Why our service does not help with a question now.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ProxyTrouble {
    /// The subscriber's share for today is used up until `until_unix`.
    Quota {
        /// Unix seconds.
        until_unix: u64,
        /// Only the subtitle downloads: everything else goes on.
        downloads: bool,
    },
    /// The service does not answer.
    Down,
    /// The service answers, but not for this provider: it does not serve
    /// it, or the provider is silent or used up.
    Partly,
    /// It asked to wait a little. Nothing to tell the user about.
    Busy,
    /// It does not know this one question (an app newer than it). Nothing
    /// to tell the user about: the other questions go on.
    Unknown,
}

/// What the service counts apart: a provider, and the downloads of
/// OpenSubtitles apart from its searches. Trouble with one is no trouble
/// with the others.
type Bucket = (Provider, bool);

fn bucket(provider: Provider, path: &str) -> Bucket {
    let downloads = provider == Provider::OpenSubtitles && path == "/download";
    (provider, downloads)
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
struct Noted {
    /// Monotonic time.
    until: Duration,
    why: ProxyTrouble,
    /// [`Notes::turn`] when it happened.
    turn: u64,
}

#[derive(Default)]
struct Notes {
    trouble: HashMap<Bucket, Noted>,
    /// Lost questions since the last answer.
    lost: HashMap<Bucket, u32>,
    /// Counts the answers and the troubles.
    turn: u64,
    /// The turn of the last word of our service.
    answered: u64,
}

/// The way through our service, shared by the clients of the app.
pub struct ProxyRoute {
    sender: Arc<dyn ProxySender>,
    clock: Arc<dyn Clock>,
    on: AtomicBool,
    notes: Mutex<Notes>,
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
            notes: Mutex::default(),
        }
    }

    /// The user's switch. Turning it on forgets earlier trouble.
    pub fn set_on(&self, on: bool) {
        if on && !self.on.swap(true, Ordering::Relaxed) {
            let mut notes = self.notes();
            notes.trouble.clear();
            notes.lost.clear();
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

    fn notes(&self) -> MutexGuard<'_, Notes> {
        self.notes.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Why it is not worth asking about `bucket` now. Not for a used-up
    /// share of downloads: a link the service still has costs nothing, and
    /// a person asks for one file at a time.
    fn in_vain(&self, bucket: Bucket) -> Option<ProxyTrouble> {
        let now = self.clock.monotonic();
        self.notes()
            .trouble
            .get(&bucket)
            .filter(|n| n.until > now)
            .map(|n| n.why)
            .filter(|why| {
                !matches!(
                    why,
                    ProxyTrouble::Quota {
                        downloads: true,
                        ..
                    }
                )
            })
    }

    /// The trouble to tell the user about, the one that takes the most
    /// away first. A service that has answered anything since is not down.
    pub fn status(&self) -> Option<ProxyTrouble> {
        let now = self.clock.monotonic();
        let notes = self.notes();
        notes
            .trouble
            .values()
            .filter(|n| n.until > now)
            .filter_map(|n| match n.why {
                ProxyTrouble::Busy | ProxyTrouble::Unknown => None,
                ProxyTrouble::Down if notes.answered > n.turn => Some(ProxyTrouble::Partly),
                why => Some(why),
            })
            .min_by_key(|why| match why {
                ProxyTrouble::Quota {
                    downloads,
                    until_unix,
                } => (2 * u8::from(*downloads), *until_unix),
                ProxyTrouble::Down => (1, 0),
                _ => (3, 0),
            })
    }

    fn answered(&self) {
        let mut notes = self.notes();
        notes.turn += 1;
        notes.answered = notes.turn;
    }

    fn note(&self, bucket: Bucket, wait: Duration, why: ProxyTrouble) -> Proxied {
        let until = self.clock.monotonic() + wait;
        let mut notes = self.notes();
        notes.turn += 1;
        let turn = notes.turn;
        notes.trouble.insert(bucket, Noted { until, why, turn });
        Proxied::No(why)
    }

    /// A question of `bucket` got lost for `why`. With `patient` it was
    /// sent again already, and only [`LOST`] of them in a row are trouble
    /// for the next ones; without it they go another way at once.
    fn lose(&self, bucket: Bucket, patient: bool, why: ProxyTrouble) -> Proxied {
        let lost = {
            let mut notes = self.notes();
            let lost = notes.lost.entry(bucket).or_default();
            *lost = lost.saturating_add(1);
            *lost
        };
        if patient && lost < LOST {
            return Proxied::No(why);
        }
        self.note(bucket, DOWN, why)
    }

    /// Asks `request` (its base and credentials are left out). With
    /// `patient` a busy service is waited for and a lost question is sent
    /// again: there is no other way to ask. Without it the caller goes
    /// another way at once.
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
        let bucket = bucket(provider, path);
        if let Some(why) = self.in_vain(bucket) {
            return Proxied::No(why);
        }
        let body = serde_json::json!({
            "provider": provider.as_str(),
            "path": path,
            "params": params,
        })
        .to_string();
        let start = self.clock.monotonic();
        let enough = start + PATIENCE;
        let mut turns = 0;
        let mut again = AGAIN.iter();
        // Waits to send a lost question once more, if it is worth it.
        let mut once_more = || {
            let Some(wait) = again.next().filter(|_| patient) else {
                return false;
            };
            if self.clock.monotonic() + *wait > start + AGAIN_WITHIN {
                return false;
            }
            self.clock.sleep(*wait);
            // Turned off meanwhile: nothing goes out any more.
            self.is_on()
        };
        loop {
            let answer = match self.sender.send(&body) {
                Ok(a) => a,
                Err(e) => {
                    tracing::info!(provider = provider.as_str(), "Kinolune+ service: {}", e.0);
                    if once_more() {
                        continue;
                    }
                    return self.lose(bucket, patient, ProxyTrouble::Down);
                }
            };
            if answer.status == 200 {
                self.answered();
                self.notes().lost.remove(&bucket);
                return Proxied::Answer(answer);
            }
            let code = error_code(&answer.body);
            if answer.status == 404 && code == "provider_not_found" {
                self.answered();
                self.notes().lost.remove(&bucket);
                return Proxied::Answer(answer);
            }
            tracing::info!(
                provider = provider.as_str(),
                status = answer.status,
                code,
                "Kinolune+ service gave no answer"
            );
            let wait = parse_retry_after(answer.header("retry-after"));
            if matches!(
                code.as_str(),
                "provider_quota"
                    | "provider_busy"
                    | "provider_off"
                    | "provider_failed"
                    | "rate_limited"
                    | "not_allowed"
            ) {
                self.answered();
            }
            match code.as_str() {
                "provider_quota" => {
                    let wait = wait.unwrap_or(OFF);
                    let why = ProxyTrouble::Quota {
                        until_unix: self.clock.unix_secs() + wait.as_secs(),
                        downloads: bucket.1,
                    };
                    return self.note(bucket, wait, why);
                }
                "rate_limited" | "provider_busy" => {
                    let wait = wait.unwrap_or(DOWN).max(Duration::from_secs(1));
                    if patient && turns < TURNS && self.clock.monotonic() + wait <= enough {
                        turns += 1;
                        self.clock.sleep(wait);
                        continue;
                    }
                    let why = if code == "provider_busy" && wait > PATIENCE {
                        ProxyTrouble::Partly
                    } else {
                        ProxyTrouble::Busy
                    };
                    return self.note(bucket, wait, why);
                }
                // A question the service does not know: the others go on.
                "not_allowed" | "malformed" => return Proxied::No(ProxyTrouble::Unknown),
                "provider_off" => return self.note(bucket, OFF, ProxyTrouble::Partly),
                "provider_failed" => {
                    if once_more() {
                        continue;
                    }
                    return self.lose(bucket, patient, ProxyTrouble::Partly);
                }
                "plus_required" | "account_banned" | "not_found" => {
                    return self.note(bucket, OFF, ProxyTrouble::Down);
                }
                // Its server is there, but it is not: restarting, most often.
                _ if answer.status >= 500 => {
                    if once_more() {
                        continue;
                    }
                    return self.lose(bucket, patient, ProxyTrouble::Down);
                }
                _ => return self.note(bucket, DOWN, ProxyTrouble::Down),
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
            downloads: false,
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
        let no = Proxied::No(ProxyTrouble::Busy);
        assert_eq!(other.ask(Provider::Tmdb, &film(), false), no);
        assert_eq!(other.ask(Provider::Tmdb, &film(), false), no);
        assert_eq!(script.sent.lock().unwrap().len(), 1);
        // A short wait is nothing to tell the user about.
        assert_eq!(other.status(), None);
        // Not for ever.
        let (script, _, other) = route((0..9).map(|_| busy()).collect());
        assert_eq!(other.ask(Provider::Tmdb, &film(), true), no);
        assert_eq!(script.sent.lock().unwrap().len(), 5);
        // Long waits do not add up: a minute and a half in all.
        let long = || says(503, r#"{"error":"provider_busy"}"#, Some("60"));
        let (script, clock, other) = route((0..9).map(|_| long()).collect());
        let before = clock.monotonic();
        assert_eq!(other.ask(Provider::Tmdb, &film(), true), no);
        assert_eq!(script.sent.lock().unwrap().len(), 2);
        assert_eq!(clock.monotonic() - before, Duration::from_secs(60));
    }

    fn subtitles(route: &ProxyRoute, path: &str) -> Proxied {
        route.query(Provider::OpenSubtitles, path, serde_json::Map::new(), true)
    }

    #[test]
    fn used_up_downloads_do_not_stop_the_search() {
        let quota = || says(429, r#"{"error":"provider_quota"}"#, Some("36000"));
        let (_, _, route) = route(vec![
            quota(),
            says(200, "{}", None),
            quota(),
            says(200, r#"{"link":"kept"}"#, None),
        ]);
        let used_up = ProxyTrouble::Quota {
            until_unix: 1_800_036_000,
            downloads: true,
        };
        assert_eq!(subtitles(&route, "/download"), Proxied::No(used_up));
        assert!(matches!(
            subtitles(&route, "/subtitles"),
            Proxied::Answer(_)
        ));
        assert_eq!(route.status(), Some(used_up));
        // A link the service has kept is still given.
        assert_eq!(subtitles(&route, "/download"), Proxied::No(used_up));
        assert!(matches!(subtitles(&route, "/download"), Proxied::Answer(_)));
    }

    #[test]
    fn one_silent_provider_is_not_a_silent_service() {
        for (answer, status) in [
            (
                says(503, r#"{"error":"provider_off"}"#, None),
                Some(ProxyTrouble::Partly),
            ),
            (
                says(502, r#"{"error":"provider_failed"}"#, None),
                Some(ProxyTrouble::Partly),
            ),
            // Our own ceiling of the day.
            (
                says(503, r#"{"error":"provider_busy"}"#, Some("36000")),
                Some(ProxyTrouble::Partly),
            ),
            (says(503, r#"{"error":"provider_busy"}"#, Some("30")), None),
            (says(429, r#"{"error":"rate_limited"}"#, Some("40")), None),
            (
                Err(TransportError("a moment without network".into())),
                Some(ProxyTrouble::Partly),
            ),
        ] {
            let (_, _, route) = route(vec![answer.clone(), says(200, "{}", None)]);
            assert!(matches!(
                route.ask(Provider::Fanart, &film(), false),
                Proxied::No(_)
            ));
            assert!(matches!(
                route.ask(Provider::Tmdb, &film(), false),
                Proxied::Answer(_)
            ));
            assert_eq!(route.status(), status, "{answer:?}");
        }
    }

    #[test]
    fn a_silent_service_means_another_way() {
        for answer in [
            Err(TransportError("offline".into())),
            says(403, r#"{"error":"plus_required"}"#, None),
            says(401, r#"{"error":"invalid_token"}"#, None),
            // Not our service at all.
            says(404, "<html>", None),
            says(500, "", None),
        ] {
            let (_, _, route) = route(vec![answer.clone(); 9]);
            for _ in 0..3 {
                assert_eq!(
                    route.ask(Provider::Tmdb, &film(), true),
                    Proxied::No(ProxyTrouble::Down),
                    "{answer:?}"
                );
            }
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
            Proxied::No(ProxyTrouble::Unknown)
        );
        assert_eq!(route.status(), None);
    }

    /// Without another way to ask, a question that got lost is sent again;
    /// only several in a row make the provider silent for a while.
    #[test]
    fn one_lost_question_does_not_silence_the_provider() {
        let failed = || says(502, r#"{"error":"provider_failed"}"#, None);
        let offline = || Err(TransportError("a moment without network".into()));
        for lost in [failed(), offline(), says(502, "<html>", None)] {
            // The second or the third time it arrives.
            let fine = || says(200, "{}", None);
            let (script, clock, r) = route(vec![lost.clone(), lost.clone(), fine()]);
            let before = clock.monotonic();
            let got = r.ask(Provider::Tmdb, &film(), true);
            assert!(matches!(got, Proxied::Answer(_)), "{lost:?}");
            assert_eq!(clock.monotonic() - before, Duration::from_secs(5));
            assert_eq!(script.sent.lock().unwrap().len(), 3);

            // One title it never answers: the next ones are asked, and
            // nobody is told that something is wrong.
            let mut answers = vec![lost.clone(); 6];
            answers.push(fine());
            answers.extend(vec![lost.clone(); 9]);
            let (script, clock, r) = route(answers);
            for _ in 0..2 {
                let no = r.ask(Provider::Tmdb, &film(), true);
                assert!(matches!(no, Proxied::No(_)));
                assert_eq!(r.status(), None, "{lost:?}");
            }
            let got = r.ask(Provider::Tmdb, &film(), true);
            assert!(matches!(got, Proxied::Answer(_)));
            // Three in a row: it is asked again in a minute.
            for _ in 0..4 {
                let no = r.ask(Provider::Tmdb, &film(), true);
                assert!(matches!(no, Proxied::No(_)));
            }
            assert_eq!(script.sent.lock().unwrap().len(), 16);
            assert!(r.status().is_some());
            clock.sleep(DOWN);
            assert_eq!(r.status(), None);
        }
    }

    #[test]
    fn a_lost_question_is_not_sent_again_after_the_switch_is_off() {
        struct Off(Mutex<Option<Arc<ProxyRoute>>>, Mutex<u32>);
        impl ProxySender for Off {
            fn send(&self, _: &str) -> Result<HttpResponse, TransportError> {
                *self.1.lock().unwrap() += 1;
                let route = self.0.lock().unwrap().take();
                route.expect("sent once").set_on(false);
                Err(TransportError("signed out".into()))
            }
        }
        let off = Arc::new(Off(Mutex::default(), Mutex::default()));
        let clock = Arc::new(ManualClock::at_unix(1));
        let route = Arc::new(ProxyRoute::new(off.clone(), clock));
        route.set_on(true);
        *off.0.lock().unwrap() = Some(route.clone());
        assert!(matches!(
            route.ask(Provider::Tmdb, &film(), true),
            Proxied::No(_)
        ));
        assert_eq!(*off.1.lock().unwrap(), 1);
    }

    /// Collects what a log at its most detailed level would get.
    struct Log(Mutex<String>);

    impl tracing::field::Visit for &Log {
        fn record_debug(&mut self, field: &tracing::field::Field, v: &dyn std::fmt::Debug) {
            self.0.lock().unwrap().push_str(&format!("{field}={v:?} "));
        }
    }

    impl tracing::Subscriber for Log {
        fn enabled(&self, _: &tracing::Metadata<'_>) -> bool {
            true
        }
        fn new_span(&self, attrs: &tracing::span::Attributes<'_>) -> tracing::span::Id {
            attrs.record(&mut &*self);
            tracing::span::Id::from_u64(1)
        }
        fn record(&self, _: &tracing::span::Id, values: &tracing::span::Record<'_>) {
            values.record(&mut &*self);
        }
        fn record_follows_from(&self, _: &tracing::span::Id, _: &tracing::span::Id) {}
        fn event(&self, event: &tracing::Event<'_>) {
            event.record(&mut &*self);
        }
        fn enter(&self, _: &tracing::span::Id) {}
        fn exit(&self, _: &tracing::span::Id) {}
    }

    #[test]
    fn the_log_never_names_the_title() {
        // With only one listener in the process, tracing asks the thread that
        // logs first whether anybody listens: another test, and nobody does.
        let _second = tracing::Dispatch::new(Log(Mutex::default()));
        let log = Arc::new(Log(Mutex::default()));
        tracing::subscriber::with_default(log.clone(), || {
            for answer in [
                says(200, r#"{"title":"Дюна"}"#, None),
                says(404, r#"{"error":"provider_not_found"}"#, None),
                says(400, r#"{"error":"not_allowed"}"#, None),
                says(429, r#"{"error":"provider_quota"}"#, Some("60")),
                says(500, "", None),
                Err(TransportError("no network".into())),
            ] {
                let (_, _, route) = route(vec![answer]);
                let mut search = film();
                search.path = "/search/movie".into();
                search.query.push(("query".into(), "Дюна".into()));
                route.ask(Provider::Tmdb, &search, false);
            }
        });
        let log = log.0.lock().unwrap();
        // It does say what went wrong.
        for said in ["provider_quota", "no network", "tmdb"] {
            assert!(log.contains(said), "{said}: {log}");
        }
        for private in ["Дюна", "query", "s3cret"] {
            assert!(!log.contains(private), "{private}: {log}");
        }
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
