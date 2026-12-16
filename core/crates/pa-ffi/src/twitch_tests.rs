// SPDX-License-Identifier: MPL-2.0
//! TV-012: the Twitch section on recorded answers (`pa_twitch::testing`),
//! never on the network.

use pa_twitch::testing::FixtureTransport;

use super::*;

struct Fixture {
    dir: tempfile::TempDir,
    net: Arc<FixtureTransport>,
}

impl Fixture {
    fn new() -> Self {
        Self {
            dir: tempfile::tempdir().unwrap(),
            net: Arc::new(FixtureTransport::new()),
        }
    }

    /// Signed in with a fixed token, or signed out.
    fn open(&self, signed_in: bool) -> Arc<TwitchService> {
        let db = self.dir.path().join("kinolune-core.db");
        let dir = self.dir.path().to_string_lossy().into_owned();
        let opened =
            TwitchService::open(db.to_string_lossy().into_owned(), dir, None, "9.9.9".into());
        let mut s = Arc::into_inner(opened.unwrap()).unwrap();
        s.transport = self.net.clone();
        if signed_in {
            let id = tw::ClientId::new("testclientid").unwrap();
            let helix = tw::HelixClient::new(tw::HelixConfig::new(id), self.net.clone());
            helix.set_access_token(tw::AccessToken::new("made-up"));
            s.api = Some(Api::Plain(Arc::new(helix)));
        }
        Arc::new(s)
    }

    fn answer(&self, data: &str) {
        self.net
            .push_fixture(&format!(r#"{{"status":200,"body":{{"data":{data}}}}}"#));
    }
}

fn user(id: u32, login: &str) -> String {
    format!(
        r#"{{"id":"{id}","login":"{login}","display_name":"{}","type":"","broadcaster_type":"partner",
            "description":"About {login}","profile_image_url":"https://img.example/{login}.png",
            "offline_image_url":"","view_count":0,"created_at":"2020-01-01T00:00:00Z"}}"#,
        login.to_uppercase()
    )
}

fn stream(id: u32, login: &str, viewers: u32) -> String {
    format!(
        r#"{{"id":"9{id}","user_id":"{id}","user_login":"{login}","user_name":"{login}","game_id":"1",
            "game_name":"Sample Game","type":"live","title":"Live {login}","tags":[],
            "viewer_count":{viewers},"started_at":"2026-01-01T00:00:00Z","language":"en",
            "thumbnail_url":"https://img.example/{login}-{{width}}x{{height}}.jpg","is_mature":false}}"#
    )
}

fn favorite(s: &TwitchService, id: u32, login: &str) {
    let channel = TwitchChannel {
        user_id: id.to_string(),
        login: login.into(),
        name: login.into(),
        avatar_url: None,
        about: None,
        favorite: false,
        stream: None,
    };
    s.set_favorite(channel, true).unwrap();
}

fn names(channels: &[TwitchChannel]) -> Vec<&str> {
    channels.iter().map(|c| c.login.as_str()).collect()
}

#[test]
fn live_favorites_come_first_by_viewers() {
    let f = Fixture::new();
    let s = f.open(true);
    for (id, login) in [(1, "amber"), (2, "birch"), (3, "cedar")] {
        favorite(&s, id, login);
    }
    f.answer(&format!(
        "[{},{}]",
        stream(3, "cedar", 10),
        stream(2, "birch", 500)
    ));
    let home = s.home().unwrap();
    assert!(home.live_known);
    assert_eq!(names(&home.channels), ["birch", "cedar", "amber"]);
    let live = home.channels[0].stream.as_ref().unwrap();
    assert_eq!(live.category.as_deref(), Some("Sample Game"));
    assert_eq!(
        live.preview_url.as_deref(),
        Some("https://img.example/birch-640x360.jpg")
    );
    assert!(home.channels.iter().all(|c| c.favorite));
    assert_eq!(home.channels[2].stream, None);
}

#[test]
fn signed_out_the_favorites_stay_and_nothing_is_asked() {
    let f = Fixture::new();
    let s = f.open(false);
    favorite(&s, 1, "amber");
    let home = s.home().unwrap();
    // `twitch.public_gql` is off in the signed config (ADR-0215 §4).
    assert!(!home.live_known);
    assert_eq!(names(&home.channels), ["amber"]);
    let by_name = s.channel("https://www.twitch.tv/Some_Name/videos".into());
    let by_name = by_name.unwrap().unwrap();
    assert_eq!(
        (by_name.login.as_str(), by_name.user_id.as_str()),
        ("some_name", "")
    );
    assert!(!by_name.favorite);
    assert_eq!(s.set_favorite(by_name, true), Err(TwitchError::SignedOut));
    assert_eq!(s.channel("not a name!".into()).unwrap(), None);
    assert_eq!(names(&s.search("@Amber".into()).unwrap()), ["amber"]);
    assert!(f.net.requests().is_empty());
    assert_eq!(s.account(), None);
    assert!(!s.can_sign_in());
    assert_eq!(s.start_login(), Err(TwitchError::NotConfigured));
}

#[test]
fn a_channel_has_its_stream_and_becomes_a_favorite() {
    let f = Fixture::new();
    let s = f.open(true);
    f.answer(&format!("[{}]", user(7, "dune")));
    f.answer(&format!("[{}]", stream(7, "dune", 3)));
    let c = s.channel("dune".into()).unwrap().unwrap();
    assert_eq!(c.name, "DUNE");
    assert_eq!(c.about.as_deref(), Some("About dune"));
    assert_eq!(c.stream.as_ref().unwrap().viewers, 3);
    assert!(!c.favorite);
    s.set_favorite(c.clone(), true).unwrap();
    assert!(s.is_favorite("7").unwrap());
    s.set_favorite(c, false).unwrap();
    assert!(!s.is_favorite("7").unwrap());
    f.answer("[]");
    assert_eq!(s.channel("nobody_here".into()).unwrap(), None);
}

#[test]
fn recordings_keep_the_place() {
    let f = Fixture::new();
    let s = f.open(true);
    f.answer(&format!("[{}]", user(7, "dune")));
    f.answer("[]");
    s.channel("dune".into()).unwrap();
    let video = r#"[{"id":"555","stream_id":null,"user_id":"7","user_login":"dune","user_name":"Dune",
        "title":"Long evening","description":"","created_at":"2026-01-01T00:00:00Z",
        "published_at":"2026-01-01T00:00:00Z","url":"","viewable":"public","view_count":12,
        "thumbnail_url":"https://img.example/v-%{width}x%{height}.jpg","language":"en",
        "type":"archive","duration":"2h0m0s","muted_segments":null}]"#;
    f.answer(video);
    let first = s.videos("7".into()).unwrap();
    assert_eq!(first[0].duration_ms, 7_200_000);
    assert_eq!(first[0].position_ms, 0);
    assert_eq!(
        first[0].thumbnail_url.as_deref(),
        Some("https://img.example/v-640x360.jpg")
    );
    s.save_video_progress("555".into(), 600_000, 7_200_000)
        .unwrap();
    f.answer(video);
    assert_eq!(s.videos("7".into()).unwrap()[0].position_ms, 600_000);
    s.save_video_progress("555".into(), 7_190_000, 7_200_000)
        .unwrap();
    f.answer(video);
    let done = &s.videos("7".into()).unwrap()[0];
    assert!(done.watched);
    assert_eq!(done.position_ms, 0);
}

#[test]
fn a_lost_answer_is_a_network_error() {
    let f = Fixture::new();
    let s = f.open(true);
    favorite(&s, 1, "amber");
    f.net.push_error("no route");
    assert!(matches!(s.home(), Err(TwitchError::Network { .. })));
}

#[cfg(not(pa_twitch_native))]
#[test]
fn a_store_build_does_not_play() {
    let f = Fixture::new();
    let s = f.open(true);
    assert!(!s.can_play());
    let code = |r: Result<Vec<TwitchQuality>>| match r {
        Err(TwitchError::Unavailable { code, .. }) => code,
        other => panic!("{other:?}"),
    };
    assert_eq!(code(s.play_live("amber".into())), "store_build");
    assert_eq!(code(s.play_video("555".into())), "store_build");
    assert!(f.net.requests().is_empty());
}

#[cfg(pa_twitch_native)]
#[test]
fn a_build_with_native_playback_plays_what_the_config_allows() {
    let f = Fixture::new();
    let mut s = f.open(true);
    // The copy built into the app keeps it off; the signed one turns it on.
    assert!(!s.can_play());
    assert!(matches!(
        s.play_live("amber".into()),
        Err(TwitchError::Unavailable { code, .. }) if code == "embed"
    ));
    let signed = include_bytes!("../../../../config/remote-config.json");
    let signed = rc::RemoteConfig::parse(signed).unwrap();
    Arc::get_mut(&mut s).unwrap().config = rc::RemoteConfigClient::open_with_builtin(
        None,
        rc::ClientOptions::new(f.dir.path().join("signed")),
        Arc::new(rc::UreqFetcher::new(USER_AGENT)),
        signed,
    );
    assert!(s.can_play());
    f.net.push(tw::HttpResponse {
        status: 200,
        headers: Default::default(),
        body: br#"{"data":{"streamPlaybackAccessToken":{"value":"{}","signature":"sig"}}}"#
            .to_vec(),
    });
    f.net.push(tw::HttpResponse {
        status: 200,
        headers: Default::default(),
        body: b"#EXTM3U\n#EXT-X-MEDIA:TYPE=VIDEO,GROUP-ID=\"chunked\",NAME=\"1080p60 (source)\",AUTOSELECT=YES,DEFAULT=YES\n#EXT-X-STREAM-INF:BANDWIDTH=6000000,RESOLUTION=1920x1080,CODECS=\"avc1.64002A,mp4a.40.2\",VIDEO=\"chunked\",FRAME-RATE=60.000\nhttps://video.example/source.m3u8\n".to_vec(),
    });
    let qualities = s.play_live("amber".into()).unwrap();
    assert_eq!(qualities.len(), 1);
    assert!(qualities[0].is_source);
    assert_eq!(qualities[0].url, "https://video.example/source.m3u8");
}

#[test]
fn the_made_up_chat_talks() {
    use std::sync::mpsc;

    use crate::{TwitchChat, TwitchChatEvent, TwitchChatListener};

    struct Sink(Mutex<mpsc::Sender<TwitchChatEvent>>);
    impl TwitchChatListener for Sink {
        fn on_events(&self, events: Vec<TwitchChatEvent>) {
            for e in events {
                let _ = lock(&self.0).send(e);
            }
        }
    }
    let (tx, rx) = mpsc::channel();
    let chat = TwitchChat::demo(50, Arc::new(Sink(Mutex::new(tx)))).unwrap();
    let said = std::iter::from_fn(|| rx.recv_timeout(Duration::from_secs(10)).ok())
        .find_map(|e| match e {
            TwitchChatEvent::Line { line } if !line.parts.is_empty() => Some(line),
            _ => None,
        })
        .expect("a line");
    assert!(!said.name.is_empty());
    chat.close();
}

/// ADR-0246: the Apple TV store build plays streams and recordings; the
/// other GQL features stay out of it.
#[cfg(all(pa_twitch_native, pa_flavor = "store"))]
#[test]
fn the_tvos_store_build_only_plays() {
    use tw::playback::{PlayerChoice, TwitchFeatures};

    let mut config =
        rc::RemoteConfig::parse(include_bytes!("../../../../config/remote-config.json")).unwrap();
    for flag in ["chat_replay", "archive", "public_gql", "chapters_gql"] {
        config.flags.insert(format!("twitch.{flag}"), true);
    }
    let context = rc::ClientContext {
        app_version: "9.9.9".into(),
        platform: "tvos".into(),
    };
    let features = TwitchFeatures::resolve(&config, &context);
    assert!(matches!(features.player, PlayerChoice::Native(_)));
    assert!(!features.chapters_gql && !features.chat_replay && !features.archive);
    assert!(!PublicGql::resolve(&config, &context).is_on());
    assert_eq!(crate::build_flavor(), "store");
    assert_eq!(crate::build_capabilities(), ["twitch-native"]);
    let f = Fixture::new();
    assert!(matches!(
        crate::TwitchVideoChat::open(f.open(true), "555".into()),
        Err(TwitchError::Unavailable { code, .. }) if code == "store_build"
    ));
}
