// SPDX-License-Identifier: MPL-2.0
//! TWI-037: channel panels. Hand-written fixtures with a made-up channel
//! (`fake_cozy_caster`, id 7001) in the shape of a real `ChannelPanels`
//! answer; no network: the fixture transport fails on any unplanned
//! request.

use std::sync::Arc;

use pa_remote_config::{ClientContext, KillSwitch, RemoteConfig};
use pa_twitch::panels::{
    self, Block, Inline, PANELS_FLAG, PANELS_OPERATION, PanelsClient, PanelsError, PanelsGql,
    PanelsGqlOff,
};
use pa_twitch::playback::Flavor;
use pa_twitch::testing::{FixtureTransport, ManualClock, fixture};

macro_rules! fx {
    ($name:literal) => {
        include_str!(concat!("fixtures/panels/", $name, ".json"))
    };
}

const CHANNEL: &str = "7001";

fn ctx() -> ClientContext {
    ClientContext {
        app_version: "0.1.0".into(),
        platform: "linux".into(),
    }
}

fn config() -> RemoteConfig {
    RemoteConfig::parse(fx!("remote-config-panels").as_bytes()).unwrap()
}

fn parse(json: &str) -> Result<panels::ChannelPanels, PanelsError> {
    let response = fixture(json);
    panels::parse_response(response.status, &response.body)
}

fn client(
    gql: PanelsGql,
    transport: &Arc<FixtureTransport>,
    clock: &Arc<ManualClock>,
) -> PanelsClient {
    let c = PanelsClient::with_clock(gql, transport.clone(), clock.clone());
    #[cfg(pa_twitch_extras)]
    let c = c.with_gql_endpoint("https://gql.test/gql");
    c
}

#[test]
fn panels_parse_into_the_model() {
    let parsed = parse(fx!("gql_panels")).unwrap();
    assert_eq!(
        parsed.extensions_hidden, 1,
        "extension panels are counted, not shown"
    );
    assert_eq!(
        parsed.panels.len(),
        2,
        "the empty panel and null are dropped"
    );

    let support = &parsed.panels[0];
    assert_eq!(support.id, "901");
    assert_eq!(support.title.as_deref(), Some("Support the stream"));
    assert_eq!(
        support.image_url.as_deref(),
        Some("https://panels.example.com/support.png")
    );
    let link = support.link.as_ref().unwrap();
    assert_eq!(link.url, "https://shop.example.com/cozy");
    assert_eq!(link.domain, "shop.example.com");

    let [
        Block::Paragraph(intro),
        Block::List {
            ordered: false,
            items,
        },
    ] = support.body.as_slice()
    else {
        panic!("paragraph then bullets: {:?}", support.body);
    };
    assert!(matches!(&intro[0], Inline::Text { text, bold: true } if text == "Thank you!"));
    assert!(
        intro
            .iter()
            .any(|r| matches!(r, Inline::Link { text, .. } if text == "my shop"))
    );
    assert_eq!(items.len(), 2);
    assert!(
        items[1]
            .iter()
            .any(|r| matches!(r, Inline::Text { text, .. } if text.contains("Rules"))),
        "the HTML tag is gone, its text stays: {:?}",
        items[1]
    );
    // The banner link and the text links, once each.
    let urls: Vec<&str> = support.links().iter().map(|l| l.url.as_str()).collect();
    assert_eq!(
        urls,
        [
            "https://shop.example.com/cozy",
            "https://discord.example.gg/cozy",
            "https://rules.example.com",
        ]
    );
    assert_eq!(parsed.link_count(), 3);
}

#[test]
fn links_that_are_not_http_or_https_are_dropped() {
    let parsed = parse(fx!("gql_panels")).unwrap();
    let bad = &parsed.panels[1];
    assert_eq!(bad.title.as_deref(), Some("Bad links"));
    assert_eq!(bad.link, None, "javascript: is dropped");
    assert_eq!(bad.image_url, None, "a banner must be https");
    assert!(
        bad.links().is_empty(),
        "user-info and ftp links are dropped"
    );
    assert_eq!(
        bad.body,
        vec![Block::Paragraph(vec![Inline::Text {
            text: "free stuff and ftp".into(),
            bold: false
        }])]
    );
}

#[test]
fn unknown_channel_and_gql_errors() {
    assert_eq!(
        parse(fx!("gql_unknown_channel")).unwrap(),
        Default::default()
    );
    assert_eq!(
        parse(fx!("gql_hash_invalid")),
        Err(PanelsError::GqlHashInvalid)
    );
    assert_eq!(
        parse(fx!("gql_integrity")),
        Err(PanelsError::IntegrityRequired)
    );
    assert_eq!(
        parse(fx!("gql_integrity")).unwrap_err().code(),
        "integrity_required"
    );
    assert!(matches!(
        panels::parse_response(500, b"<html>oops</html>"),
        Err(PanelsError::Gql { status: 500, .. })
    ));
}

#[test]
fn gql_panels_need_flag_full_build_and_a_hash_from_config() {
    let config = config();
    let PanelsGql::On(settings) = PanelsGql::resolve_for(&config, &ctx(), Flavor::Full) else {
        panic!("flag on, hash present");
    };
    assert_eq!(settings.client_id, "test-client-id-not-real");
    assert_eq!(settings.panels_hash, "0".repeat(62) + "37");
    assert_eq!(
        PanelsGql::resolve_for(&config, &ctx(), Flavor::Store),
        PanelsGql::Off(PanelsGqlOff::StoreBuild)
    );

    let mut no_flag = config.clone();
    no_flag.flags.insert(PANELS_FLAG.into(), false);
    assert_eq!(
        PanelsGql::resolve_for(&no_flag, &ctx(), Flavor::Full),
        PanelsGql::Off(PanelsGqlOff::FlagOff)
    );

    let mut no_gql = config.clone();
    no_gql.flags.insert("twitch.gql_playback".into(), false);
    assert_eq!(
        PanelsGql::resolve_for(&no_gql, &ctx(), Flavor::Full),
        PanelsGql::Off(PanelsGqlOff::FlagOff)
    );

    let mut killed = config.clone();
    killed.kill_switches.push(KillSwitch {
        feature: PANELS_FLAG.into(),
        min_app_version: None,
        max_app_version: Some("0.1.0".into()),
        platforms: vec![],
        reason: Some("panels query changed".into()),
    });
    assert_eq!(
        PanelsGql::resolve_for(&killed, &ctx(), Flavor::Full),
        PanelsGql::Off(PanelsGqlOff::FlagOff)
    );

    let mut no_hash = config.clone();
    no_hash.twitch.persisted_queries.remove(PANELS_OPERATION);
    assert_eq!(
        PanelsGql::resolve_for(&no_hash, &ctx(), Flavor::Full),
        PanelsGql::Off(PanelsGqlOff::MissingQueryHash)
    );

    // The built-in default config keeps GQL off.
    assert!(!PanelsGql::resolve_for(&pa_remote_config::builtin(), &ctx(), Flavor::Full).is_on());
}

#[test]
fn the_repo_config_draft_turns_panels_on_for_full_builds() {
    let draft = include_str!("../../../../tools/remote-config/remote-config.next.json");
    let config = RemoteConfig::parse(draft.as_bytes()).unwrap();
    let ctx = ClientContext {
        app_version: "0.2.0".into(),
        platform: "linux".into(),
    };
    assert!(PanelsGql::resolve_for(&config, &ctx, Flavor::Full).is_on());
    assert!(!PanelsGql::resolve_for(&config, &ctx, Flavor::Store).is_on());
}

/// Store builds: not one GQL request, even when the config turns the flag
/// on and has the hash. The app shows the Helix description instead.
#[cfg(not(pa_twitch_extras))]
#[tokio::test]
async fn store_build_never_sends_gql_even_with_the_flag_on() {
    let transport = Arc::new(FixtureTransport::new());
    let clock = Arc::new(ManualClock::at_unix(1_800_000_000));
    // Resolved as if for a full build: the store binary must still refuse.
    let gql = PanelsGql::resolve_for(&config(), &ctx(), Flavor::Full);
    assert!(gql.is_on());
    let c = client(gql, &transport, &clock);
    assert!(!c.uses_gql());
    assert_eq!(
        c.panels(CHANNEL).await,
        Err(PanelsError::Unavailable(PanelsGqlOff::StoreBuild))
    );
    // And the way the app builds it: off for this flavor.
    let c = client(PanelsGql::resolve(&config(), &ctx()), &transport, &clock);
    assert_eq!(
        c.panels(CHANNEL).await,
        Err(PanelsError::Unavailable(PanelsGqlOff::StoreBuild))
    );
    assert!(transport.requests().is_empty(), "no request at all");
}

#[tokio::test]
async fn flag_off_sends_nothing_in_any_build() {
    let transport = Arc::new(FixtureTransport::new());
    let clock = Arc::new(ManualClock::at_unix(1_800_000_000));
    let c = client(PanelsGql::Off(PanelsGqlOff::FlagOff), &transport, &clock);
    assert!(!c.uses_gql());
    assert_eq!(
        c.panels(CHANNEL).await,
        Err(PanelsError::Unavailable(PanelsGqlOff::FlagOff))
    );
    assert!(transport.requests().is_empty());
}

#[cfg(pa_twitch_extras)]
#[tokio::test]
async fn full_build_asks_gql_once_a_day() {
    use std::time::Duration;

    let transport = Arc::new(FixtureTransport::new());
    let clock = Arc::new(ManualClock::at_unix(1_800_000_000));
    let c = client(PanelsGql::resolve(&config(), &ctx()), &transport, &clock);
    assert!(c.uses_gql());
    transport.push_fixture(fx!("gql_panels"));
    transport.push_fixture(fx!("gql_banner"));
    let first = c.panels(CHANNEL).await.unwrap();
    assert_eq!(first.panels.len(), 2);
    assert_eq!(
        first.banner_url.as_deref(),
        Some("https://static.example.com/profile_banner-480.png")
    );

    let requests = transport.requests();
    assert_eq!(requests.len(), 2, "the panels, then the banner");
    let request = &requests[0];
    assert_eq!(request.url, "https://gql.test/gql");
    assert_eq!(request.header("Client-ID"), Some("test-client-id-not-real"));
    assert_eq!(
        request.header("Authorization"),
        None,
        "no user token goes to GQL"
    );
    let body: serde_json::Value = serde_json::from_slice(request.body.as_ref().unwrap()).unwrap();
    assert_eq!(body["operationName"], PANELS_OPERATION);
    assert_eq!(body["variables"]["id"], CHANNEL);
    assert_eq!(
        body["extensions"]["persistedQuery"]["sha256Hash"],
        "0".repeat(62) + "37"
    );

    // Cached for up to 24 hours.
    clock.advance(Duration::from_secs(23 * 3600));
    assert_eq!(c.panels(CHANNEL).await.unwrap(), first);
    assert_eq!(transport.requests().len(), 2);
    clock.advance(Duration::from_secs(2 * 3600));
    transport.push_fixture(fx!("gql_unknown_channel"));
    transport.push_fixture(fx!("gql_unknown_channel"));
    assert!(c.panels(CHANNEL).await.unwrap().panels.is_empty());
    assert_eq!(transport.requests().len(), 4);

    // A stale hash is reported, not cached.
    c.clear_cache();
    transport.push_fixture(fx!("gql_hash_invalid"));
    assert_eq!(c.panels(CHANNEL).await, Err(PanelsError::GqlHashInvalid));

    // Ids that are not numbers never reach GQL.
    assert!(matches!(
        c.panels("7001\"}").await,
        Err(PanelsError::Decode(_))
    ));
    assert_eq!(transport.requests().len(), 5);
}

#[test]
fn the_banner_must_be_an_https_picture() {
    use pa_twitch::panels::parse_banner;

    let with = |url: &str| {
        parse_banner(
            serde_json::json!({"data": {"user": {"bannerImageURL": url}}})
                .to_string()
                .as_bytes(),
        )
    };
    assert_eq!(
        with("https://static.example.com/b.png").as_deref(),
        Some("https://static.example.com/b.png")
    );
    assert_eq!(with("http://static.example.com/b.png"), None);
    assert_eq!(with(""), None);
    assert_eq!(parse_banner(br#"{"data":{"user":null}}"#), None);
    assert_eq!(parse_banner(b"oops"), None);
}
