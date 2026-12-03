// SPDX-License-Identifier: MPL-2.0
//! TWI-003: public channel data without signing in. Hand-written fixtures
//! with made-up channels (`fake_cozy_caster`, id 7001, and friends) in the
//! shape of a real `users(logins:)` answer; no network: the fixture
//! transport fails on any unplanned request.

use std::sync::Arc;

use pa_remote_config::{ClientContext, KillSwitch, RemoteConfig};
use pa_twitch::playback::Flavor;
use pa_twitch::public::{self, PUBLIC_FLAG, PublicClient, PublicError, PublicGql, PublicGqlOff};
use pa_twitch::testing::{FixtureTransport, ManualClock, fixture};

macro_rules! fx {
    ($name:literal) => {
        include_str!(concat!("fixtures/public/", $name, ".json"))
    };
}

fn ctx() -> ClientContext {
    ClientContext {
        app_version: "0.1.0".into(),
        platform: "linux".into(),
    }
}

fn config() -> RemoteConfig {
    RemoteConfig::parse(fx!("remote-config-public").as_bytes()).unwrap()
}

fn parse(json: &str) -> Result<Vec<public::PublicChannel>, PublicError> {
    let response = fixture(json);
    public::parse_response(response.status, &response.body)
}

fn client(
    gql: PublicGql,
    transport: &Arc<FixtureTransport>,
    clock: &Arc<ManualClock>,
) -> PublicClient {
    let c = PublicClient::with_clock(gql, transport.clone(), clock.clone());
    #[cfg(pa_twitch_native)]
    let c = c.with_gql_endpoint("https://gql.test/gql");
    c
}

#[test]
fn answer_parses_into_channels() {
    let channels = parse(fx!("gql_users")).unwrap();
    assert_eq!(channels.len(), 2, "null and a non-numeric id are dropped");

    let cozy = &channels[0];
    assert_eq!(cozy.user_id, "7001");
    assert_eq!(cozy.login, "fake_cozy_caster");
    assert_eq!(cozy.display_name, "Fake_Cozy_Caster");
    assert_eq!(
        cozy.avatar_url.as_deref(),
        Some("https://avatars.example.com/7001-150x150.png")
    );
    let live = cozy.live.as_ref().expect("live");
    assert_eq!(live.id, "880001");
    assert_eq!(live.title, "Building a cabin, day 3");
    assert_eq!(live.viewers, 1234);
    assert_eq!(live.started_at_ms, Some(1_796_320_800_000));
    let category = live.category.as_ref().unwrap();
    assert_eq!(
        (category.id.as_str(), category.name.as_str()),
        ("509658", "Just Chatting")
    );

    let quiet = &channels[1];
    assert_eq!(
        quiet.display_name, "fake_quiet_painter",
        "empty name → login"
    );
    assert_eq!(quiet.avatar_url, None, "a non-https avatar is dropped");
    assert_eq!(quiet.live, None);
}

#[test]
fn gql_errors_are_classified() {
    assert_eq!(
        parse(fx!("gql_integrity")),
        Err(PublicError::IntegrityRequired)
    );
    let Err(PublicError::Gql { status, message }) = parse(fx!("gql_error")) else {
        panic!("a GQL error");
    };
    assert_eq!(status, 200);
    assert!(message.contains("Cannot query field"), "{message}");
    let Err(error) = parse(fx!("gql_bad_client")) else {
        panic!("a bad client id is an error");
    };
    assert_eq!(error.code(), "gql_error");
    assert_eq!(
        public::parse_response(200, b"<html>").unwrap_err().code(),
        "decode"
    );
}

#[test]
fn store_builds_never_ask_gql() {
    assert_eq!(
        PublicGql::resolve_for(&config(), &ctx(), Flavor::Store),
        PublicGql::Off(PublicGqlOff::StoreBuild)
    );
    let on = PublicGql::resolve_for(&config(), &ctx(), Flavor::Full);
    assert!(on.is_on());
    // Even when handed an «on» setting, a store binary sends nothing.
    let transport = Arc::new(FixtureTransport::new());
    let clock = Arc::new(ManualClock::at_unix(1_796_320_800));
    let c = client(on, &transport, &clock);
    if !cfg!(pa_twitch_native) {
        assert!(!c.uses_gql());
        let result = futures_block(c.channels(&["fake_cozy_caster"]));
        assert_eq!(
            result,
            Err(PublicError::Unavailable(PublicGqlOff::StoreBuild))
        );
        assert!(transport.requests().is_empty());
    }
}

#[test]
fn flag_kill_switch_and_missing_client_id_turn_it_off() {
    let mut killed = config();
    killed.kill_switches.push(KillSwitch {
        feature: PUBLIC_FLAG.into(),
        min_app_version: None,
        max_app_version: None,
        platforms: Vec::new(),
        reason: Some("test".into()),
    });
    assert_eq!(
        PublicGql::resolve_for(&killed, &ctx(), Flavor::Full),
        PublicGql::Off(PublicGqlOff::FlagOff)
    );

    let mut flag_off = config();
    flag_off.flags.insert(PUBLIC_FLAG.into(), false);
    assert_eq!(
        PublicGql::resolve_for(&flag_off, &ctx(), Flavor::Full),
        PublicGql::Off(PublicGqlOff::FlagOff)
    );

    let mut no_playback = config();
    no_playback
        .flags
        .insert("twitch.gql_playback".into(), false);
    assert_eq!(
        PublicGql::resolve_for(&no_playback, &ctx(), Flavor::Full),
        PublicGql::Off(PublicGqlOff::FlagOff),
        "needs the GQL client of the native player"
    );

    let mut no_client = config();
    no_client.twitch.gql_client_id = None;
    assert_eq!(
        PublicGql::resolve_for(&no_client, &ctx(), Flavor::Full),
        PublicGql::Off(PublicGqlOff::FlagOff)
    );
}

#[test]
fn off_client_sends_nothing() {
    let transport = Arc::new(FixtureTransport::new());
    let clock = Arc::new(ManualClock::at_unix(1_796_320_800));
    let c = client(PublicGql::Off(PublicGqlOff::FlagOff), &transport, &clock);
    assert!(!c.uses_gql());
    assert_eq!(
        futures_block(c.channels(&["fake_cozy_caster"])),
        Err(PublicError::Unavailable(PublicGqlOff::FlagOff))
    );
    assert!(transport.requests().is_empty());
}

#[cfg(pa_twitch_native)]
mod full {
    use std::time::Duration;

    use pa_twitch::public::PUBLIC_CACHE_TTL;

    use super::*;

    fn on() -> PublicGql {
        PublicGql::resolve_for(&config(), &ctx(), Flavor::Full)
    }

    #[test]
    fn favourites_resolve_in_order_with_one_request_and_a_cache() {
        let transport = Arc::new(FixtureTransport::new());
        transport.push_fixture(fx!("gql_users"));
        let clock = Arc::new(ManualClock::at_unix(1_796_320_800));
        let c = client(on(), &transport, &clock);
        assert!(c.uses_gql());

        let inputs = [
            "@Fake_Cozy_Caster",
            "not a login",
            "https://www.twitch.tv/fake_quiet_painter/videos",
            "fake_gone_channel",
            "fake_cozy_caster",
        ];
        let got = futures_block(c.channels(&inputs)).unwrap();
        let ids: Vec<Option<&str>> = got
            .iter()
            .map(|c| c.as_ref().map(|c| c.user_id.as_str()))
            .collect();
        assert_eq!(ids, [Some("7001"), None, Some("7002"), None, Some("7001")]);

        let requests = transport.requests();
        assert_eq!(requests.len(), 1, "one batch for all favourites");
        let request = &requests[0];
        assert_eq!(request.url, "https://gql.test/gql");
        assert!(
            request
                .headers
                .iter()
                .any(|(k, v)| k == "Client-ID" && v == "test-client-id-not-real")
        );
        assert!(
            !request.headers.iter().any(|(k, _)| k == "Authorization"),
            "no sign-in, no token"
        );
        let body: serde_json::Value =
            serde_json::from_slice(request.body.as_deref().unwrap()).unwrap();
        assert_eq!(body["query"], public::PUBLIC_QUERY);
        assert_eq!(
            body["variables"]["logins"],
            serde_json::json!([
                "fake_cozy_caster",
                "fake_quiet_painter",
                "fake_gone_channel"
            ]),
            "normalized, without doubles, logins only in variables"
        );

        // Within a minute: from the cache, the unknown login too.
        clock.advance(Duration::from_secs(30));
        let again = futures_block(c.channels(&["fake_gone_channel", "fake_cozy_caster"])).unwrap();
        assert_eq!(again[0], None);
        assert_eq!(again[1].as_ref().unwrap().login, "fake_cozy_caster");
        assert_eq!(transport.requests().len(), 1);

        // After the TTL: asked again, only what is stale.
        clock.advance(PUBLIC_CACHE_TTL);
        transport.push_fixture(fx!("gql_users_second"));
        let later = futures_block(c.channels(&["fake_night_runner"])).unwrap();
        assert_eq!(later[0].as_ref().unwrap().display_name, "Night Runner");
        assert_eq!(transport.requests().len(), 2);
    }

    #[test]
    fn many_favourites_go_in_batches() {
        let transport = Arc::new(FixtureTransport::new());
        let clock = Arc::new(ManualClock::at_unix(1_796_320_800));
        let logins: Vec<String> = (0..public::MAX_LOGINS_PER_REQUEST + 5)
            .map(|i| format!("fake_channel_{i}"))
            .collect();
        transport.push_fixture(fx!("gql_users_second"));
        transport.push_fixture(fx!("gql_users_second"));
        let c = client(on(), &transport, &clock);
        let refs: Vec<&str> = logins.iter().map(String::as_str).collect();
        let got = futures_block(c.channels(&refs)).unwrap();
        assert_eq!(got.len(), logins.len());
        assert!(got.iter().all(Option::is_none), "none of them exists");
        let sizes: Vec<usize> = transport
            .requests()
            .iter()
            .map(|r| {
                let body: serde_json::Value =
                    serde_json::from_slice(r.body.as_deref().unwrap()).unwrap();
                body["variables"]["logins"].as_array().unwrap().len()
            })
            .collect();
        assert_eq!(sizes, [public::MAX_LOGINS_PER_REQUEST, 5]);
    }

    #[test]
    fn failures_are_not_cached() {
        let transport = Arc::new(FixtureTransport::new());
        transport.push_fixture(fx!("gql_integrity"));
        transport.push_error("offline");
        transport.push_fixture(fx!("gql_users"));
        let clock = Arc::new(ManualClock::at_unix(1_796_320_800));
        let c = client(on(), &transport, &clock);
        let first = futures_block(c.channels(&["fake_cozy_caster"]));
        assert_eq!(first, Err(PublicError::IntegrityRequired));
        let second = futures_block(c.channels(&["fake_cozy_caster"])).unwrap_err();
        assert_eq!(second.code(), "network");
        let third = futures_block(c.channels(&["fake_cozy_caster"])).unwrap();
        assert!(third[0].as_ref().unwrap().live.is_some());
    }
}

fn futures_block<F: std::future::Future>(future: F) -> F::Output {
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap()
        .block_on(future)
}
