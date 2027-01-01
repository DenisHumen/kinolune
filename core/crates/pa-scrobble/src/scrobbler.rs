// SPDX-License-Identifier: MPL-2.0
//! The scrobbler of the app: the [`Tracker`] of the player, a [`Queue`]
//! per service and the requests over a [`Transport`].

use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard, PoisonError};

use crate::key::LastFmKey;
use crate::queue::Queue;
use crate::rules::{Action, Tracker};
use crate::{
    ApiError, Listen, Outcome, Request, Response, Service, Track, Transport, lastfm, listenbrainz,
};

/// A connected Last.fm account. `Debug` hides the keys.
#[derive(Clone, PartialEq, Eq)]
pub struct LastFmConfig {
    pub key: LastFmKey,
    pub session_key: String,
}

impl std::fmt::Debug for LastFmConfig {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("LastFmConfig(..)")
    }
}

/// Where scrobbles go now. `Debug` hides the token.
#[derive(Clone, Default, PartialEq, Eq)]
pub struct Config {
    pub lastfm: Option<LastFmConfig>,
    pub listenbrainz: Option<String>,
}

impl std::fmt::Debug for Config {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Config")
            .field("lastfm", &self.lastfm.is_some())
            .field("listenbrainz", &self.listenbrainz.is_some())
            .finish()
    }
}

/// What the settings show.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Status {
    pub lastfm_pending: u64,
    pub listenbrainz_pending: u64,
    /// The account must be connected again.
    pub lastfm_needs_auth: bool,
    pub listenbrainz_needs_auth: bool,
}

/// A queue and its sending.
struct Lane {
    queue: Queue,
    /// Somebody sends it now: one at a time, or a batch would go out twice.
    sending: bool,
    /// Grows with every change of the account.
    account: u64,
}

impl Lane {
    fn open(path: Option<PathBuf>) -> Self {
        Self {
            queue: Queue::open(path),
            sending: false,
            account: 0,
        }
    }
}

struct State {
    config: Config,
    tracker: Tracker,
    lastfm: Lane,
    listenbrainz: Lane,
}

impl State {
    fn enabled(&self) -> bool {
        self.config.lastfm.is_some() || self.config.listenbrainz.is_some()
    }

    fn lane(&mut self, service: Service) -> &mut Lane {
        match service {
            Service::LastFm => &mut self.lastfm,
            Service::ListenBrainz => &mut self.listenbrainz,
        }
    }

    /// The next batch of `service` that is due, and its request.
    fn due(&self, service: Service, now_ms: u64) -> Option<(Vec<Listen>, Request)> {
        match service {
            Service::LastFm => {
                let c = self.config.lastfm.as_ref()?;
                let batch = self.lastfm.queue.due(lastfm::MAX_BATCH, now_ms)?;
                let request = lastfm::scrobble(&c.key, &c.session_key, &batch);
                Some((batch, request))
            }
            Service::ListenBrainz => {
                let token = self.config.listenbrainz.as_ref()?;
                let batch = self
                    .listenbrainz
                    .queue
                    .due(listenbrainz::MAX_BATCH, now_ms)?;
                let request = listenbrainz::listens(token, &batch);
                Some((batch, request))
            }
        }
    }

    /// Queues the scrobbles of `actions`; the «now playing» requests of the
    /// others, and whether anything was queued.
    fn plan(&mut self, actions: Vec<Action>) -> (Vec<Request>, bool) {
        let mut requests = Vec::new();
        let mut queued = false;
        for a in actions {
            match a {
                Action::NowPlaying(t) => self.now_playing(&t, &mut requests),
                Action::Scrobble(l) => {
                    self.enqueue(l);
                    queued = true;
                }
            }
        }
        (requests, queued)
    }

    fn now_playing(&self, track: &Track, out: &mut Vec<Request>) {
        if let Some(c) = &self.config.lastfm
            && !self.lastfm.queue.needs_auth()
        {
            out.push(lastfm::now_playing(&c.key, &c.session_key, track));
        }
        if let Some(token) = &self.config.listenbrainz
            && !self.listenbrainz.queue.needs_auth()
        {
            out.push(listenbrainz::now_playing(token, track));
        }
    }

    fn enqueue(&mut self, listen: Listen) {
        if self.config.lastfm.is_some() {
            self.lastfm.queue.push(listen.clone());
        }
        if self.config.listenbrainz.is_some() {
            self.listenbrainz.queue.push(listen);
        }
    }

    fn status(&self) -> Status {
        Status {
            lastfm_pending: self.lastfm.queue.len() as u64,
            listenbrainz_pending: self.listenbrainz.queue.len() as u64,
            lastfm_needs_auth: self.lastfm.queue.needs_auth(),
            listenbrainz_needs_auth: self.listenbrainz.queue.needs_auth(),
        }
    }
}

/// Scrobbles what the player plays; usable from several threads. The lock
/// is never held during a request: a slow service holds nobody up.
pub struct Scrobbler<T: Transport> {
    transport: T,
    state: Mutex<State>,
}

impl<T: Transport> Scrobbler<T> {
    /// A scrobbler that keeps its queues in `dir` (`None`: in memory).
    pub fn new(transport: T, dir: Option<&Path>) -> Self {
        let file = |s: Service| dir.map(|d| d.join(format!("scrobble-{}.json", s.as_str())));
        Self {
            transport,
            state: Mutex::new(State {
                config: Config::default(),
                tracker: Tracker::default(),
                lastfm: Lane::open(file(Service::LastFm)),
                listenbrainz: Lane::open(file(Service::ListenBrainz)),
            }),
        }
    }

    fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Sets the accounts. A service that is gone forgets its queue; a
    /// changed account tries its queue again at once.
    pub fn configure(&self, config: Config) {
        fn change<A: PartialEq>(lane: &mut Lane, old: Option<&A>, new: Option<&A>) {
            if old == new {
                return;
            }
            lane.account += 1;
            if new.is_none() {
                lane.queue.clear();
            } else {
                lane.queue.reset();
            }
        }
        let mut guard = self.lock();
        let s = &mut *guard;
        change(
            &mut s.lastfm,
            s.config.lastfm.as_ref(),
            config.lastfm.as_ref(),
        );
        change(
            &mut s.listenbrainz,
            s.config.listenbrainz.as_ref(),
            config.listenbrainz.as_ref(),
        );
        s.config = config;
    }

    /// Whether any service is connected.
    pub fn enabled(&self) -> bool {
        self.lock().enabled()
    }

    /// The player moved to track `id` at `position_ms` (Unix ms `now_ms`).
    pub fn track_started(&self, id: &str, track: Track, position_ms: u64, now_ms: u64) {
        let work = {
            let mut s = self.lock();
            if !s.enabled() {
                s.tracker.stop();
                return;
            }
            let actions = s.tracker.start(id, track, position_ms, now_ms);
            s.plan(actions)
        };
        self.run(work, now_ms);
    }

    /// The playhead and the play state (reported every few seconds and on
    /// every change).
    pub fn progress(&self, position_ms: u64, playing: bool, now_ms: u64) {
        let work = {
            let mut s = self.lock();
            let actions = s.tracker.progress(position_ms, playing, now_ms);
            s.plan(actions)
        };
        self.run(work, now_ms);
    }

    /// Nothing plays any more.
    pub fn stopped(&self) {
        self.lock().tracker.stop();
    }

    fn run(&self, (now_playing, queued): (Vec<Request>, bool), now_ms: u64) {
        // Sent once and not retried.
        for r in &now_playing {
            let _ = self.transport.send(r);
        }
        if queued {
            self.flush(now_ms);
        }
    }

    /// Sends what is due in both queues, batch after batch, until a queue
    /// is empty or an attempt fails. Call it now and then (the app does
    /// every minute and when the network comes back). A queue that another
    /// thread sends already is left to it, with what was added meanwhile.
    pub fn flush(&self, now_ms: u64) -> Status {
        self.send_queue(Service::LastFm, now_ms);
        self.send_queue(Service::ListenBrainz, now_ms);
        self.status()
    }

    fn send_queue(&self, service: Service, now_ms: u64) {
        let mut mine = false;
        loop {
            let (batch, request, account) = {
                let mut s = self.lock();
                if !mine && s.lane(service).sending {
                    return;
                }
                let due = s.due(service, now_ms);
                let lane = s.lane(service);
                lane.sending = due.is_some();
                let Some((batch, request)) = due else {
                    return;
                };
                mine = true;
                (batch, request, lane.account)
            };
            let outcome = match (self.transport.send(&request), service) {
                (Ok(r), Service::LastFm) => lastfm::outcome(&r),
                (Ok(r), Service::ListenBrainz) => listenbrainz::outcome(&r),
                (Err(_), _) => Outcome::Retry { after_ms: None },
            };
            let sent = matches!(outcome, Outcome::Done | Outcome::Drop);
            let mut s = self.lock();
            let lane = s.lane(service);
            let same = lane.account == account;
            // A failure of the account before says nothing about this one.
            if sent || same {
                lane.queue.answer(&batch, &outcome, now_ms);
            }
            if !sent && same {
                lane.sending = false;
                return;
            }
        }
    }

    pub fn status(&self) -> Status {
        self.lock().status()
    }

    // -- sign-in -------------------------------------------------------------

    fn send(&self, r: &Request) -> Result<Response, ApiError> {
        self.transport
            .send(r)
            .map_err(|e| ApiError::Unavailable(e.0))
    }

    /// Step 1 of the Last.fm sign-in: a token and the page where the user
    /// approves it.
    pub fn lastfm_begin(&self, key: &LastFmKey) -> Result<(String, String), ApiError> {
        let token = lastfm::parse_token(&self.send(&lastfm::get_token(key))?)?;
        let url = lastfm::auth_url(key, &token);
        Ok((token, url))
    }

    /// Step 2: the session once the user approved `token`.
    pub fn lastfm_finish(&self, key: &LastFmKey, token: &str) -> Result<lastfm::Session, ApiError> {
        lastfm::parse_session(&self.send(&lastfm::get_session(key, token))?)
    }

    /// The ListenBrainz user of `token`.
    pub fn listenbrainz_user(&self, token: &str) -> Result<String, ApiError> {
        listenbrainz::parse_validate(&self.send(&listenbrainz::validate_token(token))?)
    }
}
