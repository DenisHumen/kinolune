// SPDX-License-Identifier: MPL-2.0
//! A relay that is used up for now (BUG-349).
//!
//! Our relay (SUB-011) has a monthly amount of traffic. When it is gone the
//! relay refuses the node in the handshake with a code ([`Refusal`]) and
//! lets it in again by itself later. iroh would knock again every few
//! seconds for as long as the endpoint lives; [`watch`] takes the relay off
//! the endpoint instead (iroh stops within a minute) and puts it back after [`PAUSE`], or when the
//! account backend says when ([`Gate::refuse`], [`Gate::admit`]). Direct
//! connections of the endpoint live on all the while.

use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use iroh::{Endpoint, RelayConfig, RelayUrl, Watcher};
use tokio::sync::Notify;

/// How long a relay that refused is left alone when nobody said until when.
pub const PAUSE: Duration = Duration::from_secs(5 * 60);

/// Why a relay does not serve this node for now. Any other refusal (no
/// grant yet, a relay that is starting) is not one of these: iroh tries
/// again soon, because it may be over in seconds.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Refusal {
    /// The account used up its traffic of the month.
    LimitReached,
    /// All accounts together used up the relay's.
    Full,
}

impl Refusal {
    /// The code of the relay and of the account backend.
    #[must_use]
    pub fn code(self) -> &'static str {
        match self {
            Self::LimitReached => "relay_limit_reached",
            Self::Full => "relay_full",
        }
    }

    /// The refusal with this code.
    #[must_use]
    pub fn parse(code: &str) -> Option<Self> {
        [Self::LimitReached, Self::Full]
            .into_iter()
            .find(|r| r.code() == code)
    }
}

/// Whether the relay of an endpoint (or of the endpoints of one node) is
/// left alone now.
#[derive(Debug, Default)]
pub struct Gate {
    refused: Mutex<Option<(Refusal, Instant)>>,
    changed: Notify,
}

impl Gate {
    fn lock(&self) -> MutexGuard<'_, Option<(Refusal, Instant)>> {
        self.refused.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn until(&self) -> Option<(Refusal, Instant)> {
        self.lock().filter(|(_, until)| Instant::now() < *until)
    }

    /// Why the relay is left alone now, if it is.
    #[must_use]
    pub fn refused(&self) -> Option<Refusal> {
        self.until().map(|(why, _)| why)
    }

    /// Leaves the relay alone for `pause`.
    pub fn refuse(&self, why: Refusal, pause: Duration) {
        *self.lock() = Some((why, Instant::now() + pause));
        self.changed.notify_waiters();
    }

    /// The relay serves this node again.
    pub fn admit(&self) {
        *self.lock() = None;
        self.changed.notify_waiters();
    }

    /// The relay refused in the handshake: a pause that is already longer
    /// (the backend said until when) stays.
    fn denied(&self, why: Refusal) {
        if self.refused().is_none() {
            self.refuse(why, PAUSE);
        }
    }

    /// Returns once the relay is refused.
    #[cfg(feature = "tunnel")]
    pub(crate) async fn wait_refused(&self) -> Refusal {
        loop {
            let changed = self.changed.notified();
            tokio::pin!(changed);
            changed.as_mut().enable();
            if let Some(why) = self.refused() {
                return why;
            }
            changed.await;
        }
    }

    /// Returns once the relay may be asked again.
    async fn wait_over(&self) {
        loop {
            let changed = self.changed.notified();
            tokio::pin!(changed);
            changed.as_mut().enable();
            let Some((_, until)) = self.until() else {
                return;
            };
            tokio::select! {
                () = tokio::time::sleep_until(until.into()) => {}
                () = changed => {}
            }
        }
    }
}

/// Takes `relay` off `endpoint` while it is refused; ends with the endpoint.
pub(crate) async fn watch(endpoint: Endpoint, relay: RelayUrl, gate: Arc<Gate>) {
    let closed = endpoint.clone();
    tokio::select! {
        () = watch_open(endpoint, relay, gate) => {}
        _ = closed.closed() => {}
    }
}

async fn watch_open(endpoint: Endpoint, relay: RelayUrl, gate: Arc<Gate>) {
    let mut status = endpoint.home_relay_status();
    // The log says it once, not every five minutes for the rest of a month.
    let mut told = None;
    loop {
        let refusal = status
            .get()
            .iter()
            .filter(|s| *s.url() == relay)
            .find_map(|s| s.auth_denied_reason().and_then(Refusal::parse));
        let Some(why) = refusal else {
            if status
                .get()
                .iter()
                .any(iroh::endpoint::RelayStatus::is_connected)
            {
                told = None;
            }
            if status.updated().await.is_err() {
                return;
            }
            continue;
        };
        gate.denied(why);
        if told.replace(why) != Some(why) {
            tracing::warn!(
                relay = %relay,
                why = why.code(),
                "the relay's traffic of this month is used up; direct connections work, \
                 the relay is asked again later"
            );
        }
        let config = endpoint
            .remove_relay(&relay)
            .await
            .unwrap_or_else(|| Arc::new(RelayConfig::from(relay.clone())));
        // Its last answer goes away with it: it must not count twice.
        while status.get().iter().any(|s| *s.url() == relay) {
            if status.updated().await.is_err() {
                return;
            }
        }
        gate.wait_over().await;
        endpoint.insert_relay(relay.clone(), config).await;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_the_months_codes_pause_the_relay() {
        for why in [Refusal::LimitReached, Refusal::Full] {
            assert_eq!(Refusal::parse(why.code()), Some(why));
        }
        assert_eq!(Refusal::parse("kinolune_plus_required"), None);
        assert_eq!(Refusal::parse(""), None);
    }

    #[test]
    fn a_known_end_is_not_shortened_by_the_handshake() {
        let gate = Gate::default();
        assert_eq!(gate.refused(), None);
        gate.refuse(Refusal::LimitReached, 2 * PAUSE);
        gate.denied(Refusal::Full);
        let (why, until) = gate.until().unwrap();
        assert_eq!(why, Refusal::LimitReached);
        assert!(until > Instant::now() + PAUSE);
        gate.admit();
        assert_eq!(gate.refused(), None);
        gate.refuse(Refusal::Full, Duration::ZERO);
        assert_eq!(gate.refused(), None);
    }
}
