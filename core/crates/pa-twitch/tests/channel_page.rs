// SPDX-License-Identifier: MPL-2.0
//! The channel page's extra calls (TWI-036) against recorded responses
//! (`tests/fixtures/channel_page/`). No network; the token is fake.

use std::sync::Arc;

use pa_twitch::testing::{FixtureTransport, ManualClock};
use pa_twitch::{AccessToken, ClientId, ClipsQuery, Error, HelixClient, HelixConfig};

const TOKEN: &str = "test-user-token-not-real";

macro_rules! fx {
    ($name:literal) => {
        include_str!(concat!("fixtures/", $name, ".json"))
    };
}

fn harness() -> (HelixClient, Arc<FixtureTransport>) {
    let transport = Arc::new(FixtureTransport::new());
    let clock = Arc::new(ManualClock::at_unix(1_800_000_000));
    let mut config = HelixConfig::new(ClientId::new("testclientid0000000000000000000").unwrap());
    config.base_url = "https://helix.test/helix".to_owned();
    let client = HelixClient::with_clock(config, transport.clone(), clock);
    client.set_access_token(AccessToken::new(TOKEN));
    (client, transport)
}

fn urls(t: &FixtureTransport) -> Vec<String> {
    t.requests()
        .into_iter()
        .map(|r| r.url.replace("https://helix.test/helix/", ""))
        .collect()
}

#[tokio::test]
async fn followers_total_with_a_viewer_token() {
    let (client, transport) = harness();
    transport.push_fixture(fx!("channel_page/followers_total"));
    let total = client.get_channel_followers_total("1001").await.unwrap();
    assert_eq!(total, Some(128_904));
    // One item asked for: only `total` matters, the list is not read.
    assert_eq!(
        urls(&transport),
        ["channels/followers?broadcaster_id=1001&first=1"]
    );
}

#[tokio::test]
async fn followers_total_missing_is_none() {
    let (client, transport) = harness();
    transport.push_fixture(fx!("channel_page/followers_no_total"));
    assert_eq!(
        client.get_channel_followers_total("1001").await.unwrap(),
        None
    );
}

#[tokio::test]
async fn followers_total_needs_a_channel() {
    let (client, transport) = harness();
    let err = client.get_channel_followers_total("").await.unwrap_err();
    assert!(matches!(err, Error::InvalidArgument(_)));
    assert!(transport.requests().is_empty());
}

#[tokio::test]
async fn followers_total_unauthorized_is_an_error() {
    let (client, transport) = harness();
    transport.push_fixture(fx!("unauthorized"));
    let err = client
        .get_channel_followers_total("1001")
        .await
        .unwrap_err();
    assert!(matches!(err, Error::Unauthorized { .. }), "{err:?}");
    // The token never lands in the error text.
    assert!(!format!("{err:?}").contains(TOKEN));
}

/// The «Клипы» periods (24 h, 7 days, 30 days) send both bounds: Helix
/// ends a range without `ended_at` a week after `started_at`. «Всё время»
/// sends none.
#[tokio::test]
async fn clips_of_a_period() {
    let (client, transport) = harness();
    transport.push_fixture(fx!("clips"));
    transport.push_fixture(fx!("clips"));
    for (started_at, ended_at) in [
        (
            Some("2026-11-02T00:00:00Z".to_owned()),
            Some("2026-12-02T00:00:00Z".to_owned()),
        ),
        (None, None),
    ] {
        client
            .get_clips(&ClipsQuery {
                broadcaster_id: Some("1001".to_owned()),
                started_at,
                ended_at,
                first: Some(20),
                ..ClipsQuery::default()
            })
            .await
            .unwrap();
    }
    assert_eq!(
        urls(&transport),
        [
            "clips?broadcaster_id=1001&started_at=2026-11-02T00%3A00%3A00Z&ended_at=2026-12-02T00%3A00%3A00Z&first=20",
            "clips?broadcaster_id=1001&first=20",
        ]
    );
}
