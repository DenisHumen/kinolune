// SPDX-License-Identifier: MPL-2.0
//! Helpers shared by the provider integration tests.

#![allow(dead_code)]

use std::sync::{Arc, Mutex};
use std::time::Duration;

use pa_metadata::cache::{CacheEntry, CacheError, ProviderCache};
use pa_metadata::clock::{Clock, ManualClock};
use pa_metadata::http::{HttpRequest, HttpResponse, HttpTransport, TransportError};

/// Generates a response for a request and its optional JSON body.
type Responder = Box<dyn Fn(&HttpRequest, Option<&str>) -> HttpResponse + Send + Sync>;

/// One recorded call: manual time, request, body.
pub type Call = (Duration, HttpRequest, Option<String>);

/// Answers every request with a generated response and records the
/// (manual) time of each call: the load-test transport.
pub struct ClockedTransport {
    clock: Arc<ManualClock>,
    respond: Responder,
    pub calls: Mutex<Vec<Call>>,
}

impl ClockedTransport {
    pub fn new(
        clock: Arc<ManualClock>,
        respond: impl Fn(&HttpRequest, Option<&str>) -> HttpResponse + Send + Sync + 'static,
    ) -> Self {
        Self {
            clock,
            respond: Box::new(respond),
            calls: Mutex::new(Vec::new()),
        }
    }

    pub fn times(&self) -> Vec<Duration> {
        self.calls.lock().unwrap().iter().map(|c| c.0).collect()
    }

    fn serve(&self, request: &HttpRequest, body: Option<&str>) -> HttpResponse {
        self.calls.lock().unwrap().push((
            self.clock.monotonic(),
            request.clone(),
            body.map(str::to_owned),
        ));
        (self.respond)(request, body)
    }
}

impl HttpTransport for ClockedTransport {
    fn get(&self, request: &HttpRequest) -> Result<HttpResponse, TransportError> {
        Ok(self.serve(request, None))
    }

    fn post_json(&self, request: &HttpRequest, body: &str) -> Result<HttpResponse, TransportError> {
        Ok(self.serve(request, Some(body)))
    }
}

/// A transport without `POST` support (only the trait's default).
pub struct GetOnly;

impl HttpTransport for GetOnly {
    fn get(&self, _: &HttpRequest) -> Result<HttpResponse, TransportError> {
        Err(TransportError("offline".into()))
    }
}

/// Largest number of calls inside any half-open window `[t, t + window)`.
pub fn max_in_window(times: &[Duration], window: Duration) -> usize {
    let mut sorted = times.to_vec();
    sorted.sort();
    let mut best = 0;
    let mut end = 0;
    for start in 0..sorted.len() {
        while end < sorted.len() && sorted[end] < sorted[start] + window {
            end += 1;
        }
        best = best.max(end - start);
    }
    best
}

pub fn ok(body: &str, headers: &[(&str, &str)]) -> HttpResponse {
    HttpResponse {
        status: 200,
        headers: headers
            .iter()
            .map(|(k, v)| ((*k).to_owned(), (*v).to_owned()))
            .collect(),
        body: body.to_owned(),
    }
}

/// A cache whose answers come from another device while this one stands in
/// the queue of the provider: the first two looks find nothing (BUG-902).
pub struct LateCache {
    pub inner: Arc<dyn ProviderCache>,
    pub looks: Mutex<usize>,
}

impl LateCache {
    pub fn new(inner: Arc<dyn ProviderCache>) -> Self {
        Self {
            inner,
            looks: Mutex::new(0),
        }
    }
}

impl ProviderCache for LateCache {
    fn get(&self, key: &str) -> Result<Option<CacheEntry>, CacheError> {
        let mut looks = self.looks.lock().unwrap();
        *looks += 1;
        if *looks <= 2 {
            return Ok(None);
        }
        self.inner.get(key)
    }
    fn put(&self, provider: &str, key: &str, entry: &CacheEntry) -> Result<(), CacheError> {
        self.inner.put(provider, key, entry)
    }
    fn purge_older_than(&self, cutoff: u64) -> Result<usize, CacheError> {
        self.inner.purge_older_than(cutoff)
    }
    fn purge_provider(&self, provider: &str) -> Result<usize, CacheError> {
        self.inner.purge_provider(provider)
    }
}
