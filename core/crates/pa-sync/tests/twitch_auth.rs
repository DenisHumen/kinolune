// SPDX-License-Identifier: MPL-2.0
//! TWI-045 on two devices in memory: the shared Twitch sign-in over
//! `pa-sync` with `pa_twitch::TwitchAuth` and a fake Twitch identity
//! service (single-use refresh tokens, revocation, validation).

use std::collections::{BTreeMap, BTreeSet};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use pa_library::rusqlite::Connection;
use pa_secrets::{MemoryStore, SecretKey, SecretStore};
use pa_sync::seal::SealKey;
use pa_sync::twitch_auth::{self, Action};
use pa_sync::{Op, OpBody, Replica, folder, outbox};
use pa_twitch::testing::ManualClock;
use pa_twitch::{AuthConfig, AuthError, ClientId, SharedTokens, TokenSync, TwitchAuth};
use pa_twitch::{BoxFuture, HttpRequest, HttpResponse, Transport, TransportError};

const PROFILE: &str = "default";
const USER_ID: &str = "141981764";
const LOGIN: &str = "twitchdev";
const START: u64 = 1_764_000_000;
const EXPIRES_IN: u64 = 4 * 60 * 60;

// ----- fake Twitch identity service --------------------------------------

#[derive(Default)]
struct IdState {
    next: u32,
    access: BTreeSet<String>,
    refresh: BTreeSet<String>,
    /// Refresh token of each access token (revoking one kills both).
    pair_of: BTreeMap<String, String>,
    revoked: Vec<String>,
    /// Every token ever handed out: none may leak anywhere.
    minted: Vec<String>,
}

#[derive(Default)]
struct FakeTwitch(Mutex<IdState>);

/// 30 characters of `[a-z0-9]`, like real Twitch tokens.
fn token(kind: char, n: u32) -> String {
    format!("{kind}{n:0>5}tok{}", "q7x2m9k4p1z8w3v6r5n0c8h")
        .chars()
        .take(30)
        .collect()
}

fn json(status: u16, body: serde_json::Value) -> HttpResponse {
    HttpResponse {
        status,
        headers: Vec::new(),
        body: body.to_string().into_bytes(),
    }
}

fn form(request: &HttpRequest) -> BTreeMap<String, String> {
    let body = String::from_utf8(request.body.clone().unwrap_or_default()).unwrap();
    body.split('&')
        .filter_map(|kv| kv.split_once('='))
        .map(|(k, v)| (k.to_owned(), v.replace("%3A", ":").replace("%20", " ")))
        .collect()
}

impl FakeTwitch {
    fn mint(&self) -> (String, String) {
        let mut s = self.0.lock().unwrap();
        s.next += 1;
        let (a, r) = (token('a', s.next), token('r', s.next));
        s.access.insert(a.clone());
        s.refresh.insert(r.clone());
        s.pair_of.insert(a.clone(), r.clone());
        s.minted.extend([a.clone(), r.clone()]);
        (a, r)
    }

    fn pair(&self, (a, r): (String, String)) -> HttpResponse {
        json(
            200,
            serde_json::json!({
                "access_token": a, "refresh_token": r, "expires_in": EXPIRES_IN,
                "scope": ["user:read:follows", "user:read:chat"], "token_type": "bearer"
            }),
        )
    }

    fn answer(&self, request: &HttpRequest) -> HttpResponse {
        let path = request.url.rsplit('/').next().unwrap_or_default();
        let f = form(request);
        match path {
            "device" => json(
                200,
                serde_json::json!({
                    "device_code": "dc-1", "user_code": "ABCDEFGH", "expires_in": 1800,
                    "interval": 5, "verification_uri": "https://www.twitch.tv/activate"
                }),
            ),
            "token" if f.get("grant_type").map(String::as_str) == Some("refresh_token") => {
                let spent = f["refresh_token"].clone();
                if !self.0.lock().unwrap().refresh.remove(&spent) {
                    return json(
                        400,
                        serde_json::json!({"status": 400, "message": "Invalid refresh token"}),
                    );
                }
                let pair = self.mint();
                self.pair(pair)
            }
            "token" => {
                let pair = self.mint();
                self.pair(pair)
            }
            "revoke" => {
                let mut s = self.0.lock().unwrap();
                let access = f["token"].clone();
                s.access.remove(&access);
                if let Some(r) = s.pair_of.get(&access).cloned() {
                    s.refresh.remove(&r);
                }
                s.revoked.push(access);
                json(200, serde_json::json!({}))
            }
            "validate" => {
                let header = request.header("Authorization").unwrap_or_default();
                let access = header.trim_start_matches("OAuth ").to_owned();
                if self.0.lock().unwrap().access.contains(&access) {
                    json(
                        200,
                        serde_json::json!({
                            "client_id": "kinolunetest", "login": LOGIN, "user_id": USER_ID,
                            "scopes": ["user:read:follows", "user:read:chat"], "expires_in": 3600
                        }),
                    )
                } else {
                    json(
                        401,
                        serde_json::json!({"status": 401, "message": "invalid access token"}),
                    )
                }
            }
            _ => json(404, serde_json::json!({})),
        }
    }

    fn is_valid(&self, access: &str) -> bool {
        self.0.lock().unwrap().access.contains(access)
    }
}

impl Transport for FakeTwitch {
    fn send(&self, request: HttpRequest) -> BoxFuture<'_, Result<HttpResponse, TransportError>> {
        let response = self.answer(&request);
        Box::pin(async move { Ok(response) })
    }
}

// ----- one device: replica, outbox, secret store, TwitchAuth -------------

/// What the app's glue holds: the replica, the library connection, the
/// family key. `log` is what a glue would log (Debug of everything).
struct Family {
    device: String,
    conn: Mutex<Connection>,
    replica: Mutex<Replica>,
    key: SealKey,
    clock: Arc<ManualClock>,
    log: Mutex<Vec<String>>,
}

impl Family {
    fn now_ms(&self) -> i64 {
        use pa_twitch::Clock;
        let secs = self
            .clock
            .now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_millis();
        i64::try_from(secs).unwrap()
    }

    fn record(&self, body: OpBody) -> Op {
        let conn = self.conn.lock().unwrap();
        let op = self
            .replica
            .lock()
            .unwrap()
            .record(&conn, body, self.now_ms())
            .unwrap();
        self.log.lock().unwrap().push(format!("recorded {op:?}"));
        op
    }

    fn own_flag(&self) -> Option<bool> {
        self.replica
            .lock()
            .unwrap()
            .state()
            .twitch_auth_devices
            .get(&(PROFILE.to_owned(), self.device.clone()))
            .map(|r| r.value)
    }

    fn mark_active(&self) {
        if self.own_flag() != Some(true) {
            self.record(twitch_auth::device_op(PROFILE, &self.device, true));
        }
    }
}

impl TokenSync for Family {
    fn publish(&self, tokens: &SharedTokens) {
        let payload = tokens.to_payload().unwrap();
        let body = twitch_auth::set_op(
            &self.key,
            PROFILE,
            tokens.user_id(),
            tokens.login(),
            payload.expose().as_bytes(),
        )
        .unwrap();
        self.record(body);
        self.mark_active();
    }

    fn latest(&self, user_id: &str) -> Option<SharedTokens> {
        let replica = self.replica.lock().unwrap();
        let account = twitch_auth::shared_account(replica.state(), PROFILE)?;
        if account.user_id != user_id {
            return None;
        }
        let opened = twitch_auth::open_tokens(&self.key, PROFILE, account).ok()?;
        SharedTokens::from_payload(&opened).ok()
    }
}

struct Device {
    family: Arc<Family>,
    auth: Arc<TwitchAuth>,
    store: Arc<MemoryStore>,
}

impl Device {
    fn new(name: &str, twitch: &Arc<FakeTwitch>, clock: &Arc<ManualClock>) -> Self {
        let family = Arc::new(Family {
            device: name.to_owned(),
            conn: Mutex::new(pa_library::open_in_memory().unwrap()),
            replica: Mutex::new(Replica::new(name).unwrap()),
            key: SealKey::new("fam-1", 1, &[42; 32]),
            clock: clock.clone(),
            log: Mutex::new(Vec::new()),
        });
        let store = Arc::new(MemoryStore::new());
        let mut config = AuthConfig::new(ClientId::new("kinolunetest").unwrap());
        config.id_base_url = "https://id.example.test/oauth2".to_owned();
        let auth = Arc::new(TwitchAuth::with_clock(
            config,
            twitch.clone(),
            clock.clone(),
            store.clone(),
        ));
        auth.set_token_sync(Some(family.clone()));
        Self {
            family,
            auth,
            store,
        }
    }

    async fn sign_in(&self) {
        let mut device = self.auth.start_device_login().await.unwrap();
        let account = self.auth.poll_device_login(&mut device).await.unwrap();
        assert_eq!(account.unwrap().login, LOGIN);
    }

    /// What the app does after a sync round.
    async fn apply(&self) {
        let has_local = self.auth.account().is_some();
        let action = {
            let replica = self.family.replica.lock().unwrap();
            twitch_auth::plan(
                replica.state(),
                &self.family.key,
                PROFILE,
                &self.family.device,
                has_local,
            )
            .unwrap()
        };
        self.family
            .log
            .lock()
            .unwrap()
            .push(format!("plan {action:?}"));
        match action {
            Action::Adopt { tokens, .. } => {
                let shared = SharedTokens::from_payload(&tokens).unwrap();
                self.auth.adopt(shared).await.unwrap();
                self.family.mark_active();
            }
            Action::Forget { .. } => self.auth.forget_local().await.unwrap(),
            Action::Nothing | Action::Reseal => {}
        }
    }

    /// "Sign out on this device".
    async fn sign_out_here(&self) {
        self.auth.forget_local().await.unwrap();
        self.family
            .record(twitch_auth::device_op(PROFILE, &self.family.device, false));
    }

    /// "Sign out on all devices".
    async fn sign_out_everywhere(&self) {
        let user = self.auth.account().unwrap().user_id;
        self.auth.sign_out().await.unwrap();
        self.family.record(twitch_auth::clear_op(PROFILE, &user));
    }

    fn access(&self) -> Option<String> {
        self.auth
            .export()
            .map(|t| {
                serde_json::from_str::<serde_json::Value>(t.to_payload().unwrap().expose()).unwrap()
            })
            .map(|v| v["access_token"].as_str().unwrap().to_owned())
    }

    fn stored(&self) -> bool {
        self.store
            .get(&SecretKey::twitch_tokens(USER_ID).unwrap())
            .unwrap()
            .is_some()
    }

    /// Everything that left this device or would be written down: wire
    /// JSON of the outbox, the folder form of the ops, Debug of state and
    /// auth, the glue's log.
    fn traces(&self, sent: &[Op]) -> String {
        let conn = self.family.conn.lock().unwrap();
        let mut stmt = conn
            .prepare("SELECT op_id || ' ' || op || ' ' || payload FROM sync_outbox")
            .unwrap();
        let mut out: Vec<String> = stmt
            .query_map([], |r| r.get::<_, String>(0))
            .unwrap()
            .map(Result::unwrap)
            .collect();
        for op in sent {
            out.push(serde_json::to_string(op).unwrap());
            if let Some(f) = folder::for_folder(op) {
                out.push(serde_json::to_string(&f).unwrap());
            }
            out.push(format!("{op:?}"));
        }
        out.push(format!("{:?}", self.family.replica.lock().unwrap().state()));
        out.push(format!("{:?}", self.auth));
        out.push(format!("{:?}", self.auth.export()));
        out.extend(self.family.log.lock().unwrap().iter().cloned());
        out.join("\n")
    }
}

/// One sync round both ways (what LAN, folder or iroh would carry);
/// returns the ops that crossed.
async fn sync(a: &Device, b: &Device) -> Vec<Op> {
    // Time passes between a user's action and the next round.
    a.family.clock.advance(Duration::from_secs(1));
    let mut crossed = Vec::new();
    for (from, to) in [(a, b), (b, a)] {
        let ops: Vec<Op> = {
            let conn = from.family.conn.lock().unwrap();
            outbox::due(&conn, i64::MAX, 1000)
                .unwrap()
                .into_iter()
                .map(|p| p.op)
                .collect()
        };
        for op in &ops {
            // Over the wire: JSON both ways.
            let wire: Op = serde_json::from_str(&serde_json::to_string(op).unwrap()).unwrap();
            let now = to.family.now_ms();
            to.family
                .replica
                .lock()
                .unwrap()
                .receive(&wire, now)
                .unwrap();
            outbox::ack(&from.family.conn.lock().unwrap(), op.op_id).unwrap();
        }
        crossed.extend(ops);
    }
    a.apply().await;
    b.apply().await;
    crossed
}

struct Two {
    twitch: Arc<FakeTwitch>,
    clock: Arc<ManualClock>,
    a: Device,
    b: Device,
}

async fn signed_in_on_a() -> (Two, Vec<Op>) {
    let twitch = Arc::new(FakeTwitch::default());
    let clock = Arc::new(ManualClock::at_unix(START));
    let a = Device::new("phone", &twitch, &clock);
    let b = Device::new("tv", &twitch, &clock);
    a.sign_in().await;
    let crossed = sync(&a, &b).await;
    (
        Two {
            twitch,
            clock,
            a,
            b,
        },
        crossed,
    )
}

fn assert_no_token(t: &Two, traces: &str) {
    let minted = t.twitch.0.lock().unwrap().minted.clone();
    assert!(!minted.is_empty());
    for token in minted {
        assert!(!traces.contains(&token), "a token leaked: {traces}");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn sign_in_on_a_signs_in_b_after_one_sync() {
    let (t, crossed) = signed_in_on_a().await;
    let account = t.b.auth.account().expect("B is signed in");
    assert_eq!(
        (account.user_id.as_str(), account.login.as_str()),
        (USER_ID, LOGIN)
    );
    assert!(t.b.stored(), "B keeps the pair in its own secret store");
    let token = t.b.auth.access_token().await.unwrap();
    assert!(t.twitch.is_valid(token.secret()), "B's token works");
    assert_eq!(t.a.access(), t.b.access());
    let validation = t.b.auth.validate().await.unwrap();
    assert_eq!(validation.user_id, USER_ID);
    // B says it took the sign-in in the next round.
    let mut crossed = crossed;
    crossed.extend(sync(&t.a, &t.b).await);
    let devices = twitch_auth::devices(t.a.family.replica.lock().unwrap().state(), PROFILE);
    assert!(devices.iter().all(|d| d.active), "{devices:?}");
    assert_eq!(devices.len(), 2);
    let mut traces = t.a.traces(&crossed);
    traces.push_str(&t.b.traces(&crossed));
    assert_no_token(&t, &traces);
}

#[tokio::test(flavor = "multi_thread")]
async fn refresh_race_converges_to_one_pair_without_sign_out() {
    let (t, mut crossed) = signed_in_on_a().await;
    // Both pairs are about to expire: both devices refresh the same pair.
    t.clock.advance(Duration::from_secs(EXPIRES_IN - 60));
    let a_token = t.a.auth.access_token().await.unwrap();
    let b_result = t.b.auth.access_token().await;
    assert_eq!(b_result.unwrap_err(), AuthError::AwaitingSync);
    assert!(t.b.auth.account().is_some(), "B is not signed out");
    assert!(t.b.stored());
    crossed.extend(sync(&t.a, &t.b).await);
    let b_token = t.b.auth.access_token().await.unwrap();
    assert_eq!(a_token, b_token, "one pair on both devices");
    assert!(t.twitch.is_valid(b_token.secret()));
    // The next refresh by B is published back to A.
    t.clock.advance(Duration::from_secs(EXPIRES_IN - 60));
    let b_next = t.b.auth.access_token().await.unwrap();
    crossed.extend(sync(&t.a, &t.b).await);
    assert_eq!(t.a.auth.access_token().await.unwrap(), b_next);
    let mut traces = t.a.traces(&crossed);
    traces.push_str(&t.b.traces(&crossed));
    assert_no_token(&t, &traces);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_spent_token_without_news_asks_to_sign_in_after_the_grace() {
    let (t, _) = signed_in_on_a().await;
    t.clock.advance(Duration::from_secs(EXPIRES_IN - 60));
    t.a.auth.access_token().await.unwrap();
    assert_eq!(
        t.b.auth.access_token().await.unwrap_err(),
        AuthError::AwaitingSync
    );
    // A's pair never arrives (A is off the network).
    t.clock
        .advance(pa_twitch::PEER_GRACE + Duration::from_secs(1));
    assert_eq!(
        t.b.auth.access_token().await.unwrap_err(),
        AuthError::ReauthRequired
    );
    assert!(t.b.auth.account().is_none());
}

#[tokio::test(flavor = "multi_thread")]
async fn sign_out_here_leaves_a_and_does_not_come_back() {
    let (t, _) = signed_in_on_a().await;
    t.b.sign_out_here().await;
    assert!(t.b.auth.account().is_none());
    assert!(!t.b.stored());
    sync(&t.a, &t.b).await;
    let a_token = t.a.auth.access_token().await.unwrap();
    assert!(
        t.twitch.is_valid(a_token.secret()),
        "not revoked: A keeps it"
    );
    // A refreshes: a new pair is published, B still does not take it.
    t.clock.advance(Duration::from_secs(EXPIRES_IN - 60));
    t.a.auth.access_token().await.unwrap();
    sync(&t.a, &t.b).await;
    assert!(t.b.auth.account().is_none(), "sign-out here stays");
    let devices = twitch_auth::devices(t.a.family.replica.lock().unwrap().state(), PROFILE);
    let tv = devices.iter().find(|d| d.device == "tv").unwrap();
    assert!(!tv.active);
    // Signing in on B itself lifts it.
    t.b.sign_in().await;
    sync(&t.a, &t.b).await;
    assert!(t.b.auth.account().is_some());
    assert_eq!(
        t.a.access(),
        t.b.access(),
        "the newest pair is shared again"
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn sign_out_on_a_device_chosen_in_devices() {
    let (t, _) = signed_in_on_a().await;
    // Later, on A, in Devices: "sign out" on the TV.
    t.clock.advance(Duration::from_secs(5));
    t.a.family
        .record(twitch_auth::device_op(PROFILE, "tv", false));
    sync(&t.a, &t.b).await;
    assert!(t.b.auth.account().is_none());
    assert!(!t.b.stored());
    assert!(t.a.auth.account().is_some());
}

#[tokio::test(flavor = "multi_thread")]
async fn sign_out_everywhere_revokes_and_erases_on_both() {
    let (t, _) = signed_in_on_a().await;
    let token = t.a.access().unwrap();
    t.a.sign_out_everywhere().await;
    assert_eq!(t.twitch.0.lock().unwrap().revoked, vec![token.clone()]);
    assert!(!t.twitch.is_valid(&token));
    sync(&t.a, &t.b).await;
    for d in [&t.a, &t.b] {
        assert!(d.auth.account().is_none());
        assert!(!d.stored());
    }
    let devices = twitch_auth::devices(t.a.family.replica.lock().unwrap().state(), PROFILE);
    assert!(devices.iter().all(|d| !d.active));
}

#[tokio::test(flavor = "multi_thread")]
async fn an_op_with_a_clear_token_is_refused() {
    let (t, _) = signed_in_on_a().await;
    let token = t.a.access().unwrap();
    let body = OpBody::TwitchAuthSet {
        profile: PROFILE.into(),
        user_id: USER_ID.into(),
        login: LOGIN.into(),
        secret: token.clone(),
    };
    let conn = pa_library::open_in_memory().unwrap();
    let mut evil = Replica::new("evil").unwrap();
    assert!(evil.record(&conn, body.clone(), 1).is_err());
    // A peer that sends it anyway is refused on receipt.
    let op: Op = serde_json::from_value(serde_json::json!({
        "op_id": "0190f3c2-7d1e-7a00-8000-000000000001",
        "hlc": {"wall_ms": START * 1000, "counter": 0, "device": "evil"},
        "op": "twitch_auth.set", "profile": PROFILE, "user_id": USER_ID,
        "login": LOGIN, "secret": token
    }))
    .unwrap();
    let now = t.b.family.now_ms();
    assert!(
        t.b.family
            .replica
            .lock()
            .unwrap()
            .receive(&op, now)
            .is_err()
    );
    // Tokens hidden in the id fields are refused too.
    for (user_id, login) in [(token.as_str(), LOGIN), (USER_ID, token.as_str())] {
        let op = OpBody::TwitchAuthClear {
            profile: PROFILE.into(),
            user_id: user_id.into(),
        };
        let set = twitch_auth::set_op(&t.a.family.key, PROFILE, user_id, login, b"x");
        assert!(op.validate().is_err() || set.is_err());
    }
}

#[test]
fn the_folder_journal_never_gets_the_sealed_pair() {
    let key = SealKey::new("fam-1", 1, &[1; 32]);
    let conn = pa_library::open_in_memory().unwrap();
    let mut r = Replica::new("phone").unwrap();
    let set = r
        .record(
            &conn,
            twitch_auth::set_op(&key, PROFILE, USER_ID, LOGIN, b"pair").unwrap(),
            1,
        )
        .unwrap();
    assert!(folder::for_folder(&set).is_none());
    let clear = r
        .record(&conn, twitch_auth::clear_op(PROFILE, USER_ID), 2)
        .unwrap();
    assert!(folder::for_folder(&clear).is_some(), "the tombstone goes");
}
