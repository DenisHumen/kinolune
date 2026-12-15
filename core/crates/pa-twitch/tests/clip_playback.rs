// SPDX-License-Identifier: MPL-2.0
//! BUG-065: clips through GQL `VideoAccessToken_Clip` in full builds, the
//! embed otherwise. Hand-written fixtures with made-up slugs and URLs; no
//! network.

use std::sync::Arc;

use pa_remote_config::{ClientContext, RemoteConfig};
use pa_twitch::playback::{
    CLIP_ACCESS_TOKEN_OPERATION, ClipDecision, TwitchFeatures, TwitchPlayback, clip_query_hash,
    valid_clip_slug,
};
use pa_twitch::testing::FixtureTransport;

const GQL_ON: &str = include_str!("fixtures/playback/remote-config-gql-on.json");
const CLIP_HASH: &str = "0000000000000000000000000000000000000000000000000000000000000002";
const SLUG: &str = "MadeUpClipSlug-abc_123";

fn ctx() -> ClientContext {
    ClientContext {
        app_version: "0.1.0".into(),
        platform: "linux".into(),
    }
}

fn config(with_clip_hash: bool) -> RemoteConfig {
    let mut c = RemoteConfig::parse(GQL_ON.as_bytes()).unwrap();
    if with_clip_hash {
        c.twitch
            .persisted_queries
            .insert(CLIP_ACCESS_TOKEN_OPERATION.into(), CLIP_HASH.into());
    }
    c
}

fn playback(transport: &Arc<FixtureTransport>, config: &RemoteConfig) -> TwitchPlayback {
    TwitchPlayback::new(TwitchFeatures::resolve(config, &ctx()), transport.clone())
        .with_clip_query_hash(clip_query_hash(config, &ctx()))
}

#[test]
fn clip_slugs_are_checked() {
    assert!(valid_clip_slug(SLUG));
    assert!(!valid_clip_slug(""));
    assert!(!valid_clip_slug("a/b"));
    assert!(!valid_clip_slug("a?b=c"));
    assert!(!valid_clip_slug(&"x".repeat(101)));
}

#[test]
fn clip_hash_comes_only_from_the_config() {
    assert_eq!(clip_query_hash(&config(false), &ctx()), None);
    assert_eq!(
        clip_query_hash(&config(true), &ctx()).as_deref(),
        Some(CLIP_HASH)
    );
    assert_eq!(clip_query_hash(&pa_remote_config::builtin(), &ctx()), None);
}

#[test]
fn draft_config_carries_the_clip_hash() {
    // The next serial (signed by the owner) turns native clips on.
    let draft = include_str!("../../../../tools/remote-config/remote-config.next.json");
    let c = RemoteConfig::parse(draft.as_bytes()).unwrap();
    let hash = c.twitch.persisted_queries.get(CLIP_ACCESS_TOKEN_OPERATION);
    assert!(hash.is_some_and(|h| h.len() == 64), "{hash:?}");
}

#[tokio::test(flavor = "current_thread")]
async fn without_clip_hash_or_gql_the_embed_is_used_without_requests() {
    let transport = Arc::new(FixtureTransport::new());
    let builtin = pa_remote_config::builtin();
    for c in [builtin, config(false)] {
        let decision = playback(&transport, &c).resolve_clip(SLUG).await.unwrap();
        assert!(matches!(decision, ClipDecision::Embed(_)), "{decision:?}");
    }
    assert!(transport.requests().is_empty());
    let e = playback(&transport, &config(true))
        .resolve_clip("../etc")
        .await
        .unwrap_err();
    assert_eq!(e.code(), "invalid_target");
}

#[cfg(not(pa_twitch_native))]
#[tokio::test(flavor = "current_thread")]
async fn store_build_never_asks_gql_for_clips() {
    let transport = Arc::new(FixtureTransport::new());
    let decision = playback(&transport, &config(true))
        .resolve_clip(SLUG)
        .await
        .unwrap();
    assert_eq!(
        decision,
        ClipDecision::Embed(pa_twitch::playback::EmbedReason::StoreBuild)
    );
    assert!(transport.requests().is_empty());
}

#[cfg(pa_twitch_native)]
mod native {
    use super::*;
    use pa_twitch::Method;
    use pa_twitch::playback::ClipPlayback;

    async fn native(transport: &Arc<FixtureTransport>) -> Result<ClipPlayback, String> {
        match playback(transport, &config(true)).resolve_clip(SLUG).await {
            Ok(ClipDecision::Native(c)) => Ok(c),
            Ok(other) => Err(format!("{other:?}")),
            Err(e) => Err(e.code().to_owned()),
        }
    }

    #[tokio::test(flavor = "current_thread")]
    async fn clip_qualities_best_first_signed_and_on_twitch_hosts_only() {
        let transport = Arc::new(FixtureTransport::new());
        transport.push_fixture(include_str!("fixtures/playback/gql_clip.json"));
        let clip = native(&transport).await.unwrap();
        assert_eq!(clip.slug, SLUG);
        let labels: Vec<_> = clip
            .qualities
            .iter()
            .map(|q| (q.height, q.frame_rate.map(|f| f as u32)))
            .collect();
        // 1080p60, 720p60, 720p30, 360p30; the foreign 480p host is dropped.
        assert_eq!(
            labels,
            [
                (Some(1080), Some(60)),
                (Some(720), Some(60)),
                (Some(720), Some(30)),
                (Some(360), Some(30)),
            ]
        );
        let best = &clip.qualities[0].url;
        assert!(best.starts_with(
            "https://production.assets.clips.twitchcdn.net/made-up/1080.mp4?sig=aaaa1111bbbb2222cccc3333dddd4444eeee5555&token=%7B"
        ));
        assert!(clip.qualities.iter().all(|q| !q.url.contains("example")));

        let requests = transport.requests();
        assert_eq!(requests.len(), 1);
        let r = &requests[0];
        assert_eq!(r.method, Method::Post);
        assert_eq!(r.url, "https://gql.twitch.tv/gql");
        let body: serde_json::Value = serde_json::from_slice(r.body.as_ref().unwrap()).unwrap();
        assert_eq!(body["operationName"], CLIP_ACCESS_TOKEN_OPERATION);
        assert_eq!(body["variables"]["slug"], SLUG);
        assert_eq!(
            body["extensions"]["persistedQuery"]["sha256Hash"],
            CLIP_HASH
        );
        assert!(
            r.headers
                .iter()
                .any(|(k, v)| k == "Client-ID" && v == "test-client-id-not-real")
        );
    }

    #[tokio::test(flavor = "current_thread")]
    async fn qualities_of_assets_are_read_when_the_list_is_empty() {
        let transport = Arc::new(FixtureTransport::new());
        transport.push_fixture(include_str!("fixtures/playback/gql_clip_assets.json"));
        let clip = native(&transport).await.unwrap();
        assert_eq!(clip.qualities.len(), 1);
        assert_eq!(clip.qualities[0].quality, "480");
    }

    #[tokio::test(flavor = "current_thread")]
    async fn missing_clip_stale_hash_and_network_errors() {
        let transport = Arc::new(FixtureTransport::new());
        transport.push_fixture(include_str!("fixtures/playback/gql_clip_null.json"));
        assert_eq!(native(&transport).await.unwrap_err(), "not_found");

        transport.push_fixture(include_str!(
            "fixtures/playback/gql_persisted_query_not_found.json"
        ));
        assert_eq!(native(&transport).await.unwrap_err(), "gql_hash_invalid");

        transport.push_error("dns");
        assert_eq!(native(&transport).await.unwrap_err(), "network");
    }
}
