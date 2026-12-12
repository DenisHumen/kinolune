// SPDX-License-Identifier: MPL-2.0
//! Twitch canary (TWI-020, research 06 §2.7 item 5): the nightly check that
//! the undocumented Twitch endpoints the native player depends on still
//! answer the way the app expects. Run by `.github/workflows/twitch-canary.yml`;
//! `tools/ci/twitch_canary_issue.py` turns a failure into an issue with the
//! error type and a draft of the remote-config edit
//! (`docs/dev/twitch-canary.md`).
//!
//! What it checks, with the client id and persisted-query hashes of the
//! published `config/remote-config.json` (all Twitch flags forced on, kill
//! switches ignored, so a feature that is off today is still watched):
//!
//! - `live`: `PlaybackAccessToken` → usher master playlist of a live channel;
//! - `vod`: the same for a public VOD;
//! - `chapters`: `VideoPlayer_ChapterSelectButtonVideo` (moments) of the VOD;
//! - `video_metadata`: `VideoMetadata` of the VOD;
//! - `chat_replay`: `VideoCommentsByOffsetOrCursor` around 0:30 of the VOD;
//! - `panels`: `ChannelPanels` of the channel.
//!
//! Targets: `--live <login>` / `--vod <id>`, else found through a plain GQL
//! query for the top live streams and their latest archives. A target that is
//! offline, gone or restricted (`unavailable`, `not_found`, `usher_403`) is
//! retried with the next candidate; an error that does not depend on the
//! target (`gql_hash_invalid`, `integrity_required`, other GQL errors,
//! decode) fails at once. A network error is retried once.
//!
//! `--break-hash <operation>` replaces that operation's hash with a made-up
//! one: the drill of the ROADMAP «done when» (the canary must fail with
//! `gql_hash_invalid`, and the workflow opens an issue).
//!
//! Output: a JSON report (`--out`, else stdout) with one entry per check:
//! name, operation, `ok` / `fail` / `skip`, error code and a short detail.
//! Never tokens, signatures or media URLs. Read only: no sign-in, no Helix,
//! no secret; the same requests as the app. Exit code 0 when the report was
//! written (failures are in the report), 2 on a usage or config error.
//!
//! ```sh
//! cargo run -p pa-twitch --example twitch_canary --features pa-flavor/full -- \
//!   --config config/remote-config.json --out /tmp/canary.json [--break-hash PlaybackAccessToken]
//! ```

#[cfg(not(pa_twitch_native))]
fn main() {
    eprintln!("twitch_canary needs a full build: --features pa-flavor/full");
    std::process::exit(2);
}

#[cfg(pa_twitch_native)]
#[tokio::main(flavor = "current_thread")]
async fn main() {
    canary::main().await;
}

#[cfg(pa_twitch_native)]
mod canary {
    use std::sync::Arc;
    use std::time::Duration;

    use pa_remote_config::{ClientContext, RemoteConfig};
    use pa_twitch::chapters::{
        CHAPTERS_OPERATION, ChapterResolver, ChaptersGql, VIDEO_METADATA_OPERATION,
        VodChaptersRequest,
    };
    use pa_twitch::chat_replay::{COMMENTS_OPERATION, ChatReplayGql, OnlineReplay};
    use pa_twitch::panels::{PANELS_OPERATION, PanelsClient, PanelsGql};
    use pa_twitch::playback::{
        CLIP_ACCESS_TOKEN_OPERATION, ClipDecision, DeviceCodecs, Flavor,
        PLAYBACK_ACCESS_TOKEN_OPERATION, PlaybackDecision, PlaybackTarget, TwitchFeatures,
        TwitchPlayback, clip_query_hash,
    };
    use pa_twitch::{HttpRequest, Method, ReqwestTransport, Transport, Video};
    use serde_json::{Value, json};

    const GQL_URL: &str = "https://gql.twitch.tv/gql";
    /// A well-formed sha256 that no persisted query has.
    const BROKEN_HASH: &str = "0000000000000000000000000000000000000000000000000000000000000000";
    /// Candidates tried per check before a target-dependent error counts.
    const MAX_CANDIDATES: usize = 3;
    /// Shortest VOD worth checking (the chat replay asks at 0:30).
    const MIN_VOD_SECS: u64 = 120;

    /// Codes that depend on the chosen channel or VOD, not on Twitch's API.
    const TARGET_CODES: &[&str] = &["unavailable", "not_found", "usher_403"];

    struct Args {
        config: String,
        out: Option<String>,
        break_hash: Option<String>,
        live: Vec<String>,
        vod: Vec<String>,
    }

    fn usage(msg: &str) -> ! {
        eprintln!("twitch_canary: {msg}");
        eprintln!(
            "usage: twitch_canary [--config PATH] [--out PATH] [--break-hash OPERATION] \
             [--live LOGIN]... [--vod ID]..."
        );
        std::process::exit(2);
    }

    fn parse_args() -> Args {
        let mut args = Args {
            config: "config/remote-config.json".into(),
            out: None,
            break_hash: None,
            live: Vec::new(),
            vod: Vec::new(),
        };
        let mut it = std::env::args().skip(1);
        while let Some(a) = it.next() {
            let mut value = || {
                it.next()
                    .unwrap_or_else(|| usage(&format!("{a} needs a value")))
            };
            match a.as_str() {
                "--config" => args.config = value(),
                "--out" => args.out = Some(value()),
                "--break-hash" => {
                    let v = value();
                    // The workflow passes an empty input when not drilling.
                    if !v.trim().is_empty() {
                        args.break_hash = Some(v.trim().to_owned());
                    }
                }
                "--live" => args.live.push(value()),
                "--vod" => args.vod.push(value()),
                "-h" | "--help" => usage("help"),
                other => usage(&format!("unknown argument {other}")),
            }
        }
        args
    }

    /// One line of the report.
    struct Check {
        name: &'static str,
        operation: &'static str,
        status: &'static str,
        code: Option<String>,
        detail: String,
        target: Option<String>,
    }

    impl Check {
        fn ok(name: &'static str, operation: &'static str, target: &str, detail: String) -> Self {
            Self {
                name,
                operation,
                status: "ok",
                code: None,
                detail,
                target: Some(target.to_owned()),
            }
        }

        fn fail(
            name: &'static str,
            operation: &'static str,
            target: Option<&str>,
            code: &str,
            detail: String,
        ) -> Self {
            Self {
                name,
                operation,
                status: "fail",
                code: Some(code.to_owned()),
                detail,
                target: target.map(str::to_owned),
            }
        }

        fn skip(name: &'static str, operation: &'static str, detail: String) -> Self {
            Self {
                name,
                operation,
                status: "skip",
                code: None,
                detail,
                target: None,
            }
        }

        fn to_json(&self) -> Value {
            json!({
                "name": self.name,
                "operation": self.operation,
                "status": self.status,
                "code": self.code,
                "detail": self.detail,
                "target": self.target,
            })
        }
    }

    /// The published config with every Twitch flag on and no kill switch;
    /// `break_hash` replaces one persisted-query hash.
    fn canary_config(raw: &[u8], break_hash: Option<&str>) -> Result<(RemoteConfig, u64), String> {
        let mut doc: Value =
            serde_json::from_slice(raw).map_err(|e| format!("config is not JSON: {e}"))?;
        let serial = doc["serial"].as_u64().unwrap_or(0);
        let flags = doc["flags"]
            .as_object_mut()
            .ok_or("config has no flags object")?;
        for flag in [
            "twitch.gql_playback",
            "twitch.chapters_gql",
            "twitch.chat_replay",
            "twitch.panels_gql",
        ] {
            flags.insert(flag.into(), Value::Bool(true));
        }
        doc["kill_switches"] = json!([]);
        doc["twitch"]["player"] = json!("native");
        if let Some(op) = break_hash {
            let queries = doc["twitch"]["persisted_queries"]
                .as_object_mut()
                .ok_or("config has no twitch.persisted_queries")?;
            if !queries.contains_key(op) {
                return Err(format!(
                    "--break-hash {op}: not in twitch.persisted_queries ({})",
                    queries.keys().cloned().collect::<Vec<_>>().join(", ")
                ));
            }
            queries.insert(op.into(), json!(BROKEN_HASH));
        }
        let config = RemoteConfig::parse(doc.to_string().as_bytes())
            .map_err(|e| format!("config does not parse: {e}"))?;
        Ok((config, serial))
    }

    fn ctx() -> ClientContext {
        ClientContext {
            app_version: "999.0.0".into(),
            platform: "linux".into(),
        }
    }

    /// A live channel and its latest archive, from the plain GQL query.
    #[derive(Clone, Debug)]
    struct Candidate {
        login: String,
        user_id: String,
        display_name: String,
        vod: Option<(String, String, u64)>, // id, createdAt, lengthSeconds
        /// A clip of the last week (BUG-065: native clips).
        clip: Option<String>,
    }

    async fn discover(
        transport: &dyn Transport,
        client_id: &str,
    ) -> Result<Vec<Candidate>, String> {
        let query = "query { streams(first: 10) { edges { node { broadcaster { id login displayName \
            videos(first: 1, type: ARCHIVE, sort: TIME) { edges { node { id createdAt lengthSeconds } } } \
            clips(first: 1, criteria: { period: LAST_WEEK }) { edges { node { slug } } } \
            } } } } }";
        let body = json!({ "query": query });
        let response = transport
            .send(HttpRequest {
                method: Method::Post,
                url: GQL_URL.into(),
                headers: vec![
                    ("Client-ID".into(), client_id.into()),
                    ("Content-Type".into(), "application/json".into()),
                ],
                body: Some(body.to_string().into_bytes()),
            })
            .await
            .map_err(|e| format!("network: {e}"))?;
        let doc: Value = serde_json::from_slice(&response.body)
            .map_err(|e| format!("status {}: not JSON: {e}", response.status))?;
        let edges = doc["data"]["streams"]["edges"]
            .as_array()
            .ok_or_else(|| format!("status {}: no streams in the answer", response.status))?;
        Ok(edges
            .iter()
            .filter_map(|e| {
                let b = &e["node"]["broadcaster"];
                let vod = b["videos"]["edges"][0]["node"].as_object().and_then(|v| {
                    Some((
                        v.get("id")?.as_str()?.to_owned(),
                        v.get("createdAt")?.as_str()?.to_owned(),
                        v.get("lengthSeconds")?.as_u64()?,
                    ))
                });
                let clip = b["clips"]["edges"][0]["node"]["slug"]
                    .as_str()
                    .map(str::to_owned);
                Some(Candidate {
                    login: b["login"].as_str()?.to_owned(),
                    user_id: b["id"].as_str()?.to_owned(),
                    display_name: b["displayName"].as_str().unwrap_or_default().to_owned(),
                    vod,
                    clip,
                })
            })
            .collect())
    }

    /// Runs `attempt` on each target until one succeeds or an error that
    /// does not depend on the target; a network error is retried once.
    async fn over_targets<F, Fut>(
        name: &'static str,
        operation: &'static str,
        targets: &[String],
        mut attempt: F,
    ) -> Check
    where
        F: FnMut(String) -> Fut,
        Fut: std::future::Future<Output = Result<String, (String, String)>>,
    {
        if targets.is_empty() {
            return Check::skip(name, operation, "no target found".into());
        }
        let mut last = None;
        for target in targets.iter().take(MAX_CANDIDATES) {
            let mut result = attempt(target.clone()).await;
            if matches!(&result, Err((code, _)) if code == "network") {
                tokio::time::sleep(Duration::from_secs(5)).await;
                result = attempt(target.clone()).await;
            }
            match result {
                Ok(detail) => return Check::ok(name, operation, target, detail),
                Err((code, detail)) if TARGET_CODES.contains(&code.as_str()) => {
                    eprintln!("{name}: {target}: {code} ({detail}), next candidate");
                    last = Some((target.clone(), code, detail));
                }
                Err((code, detail)) => {
                    return Check::fail(name, operation, Some(target), &code, detail);
                }
            }
        }
        let (target, code, detail) = last.expect("at least one target");
        Check::fail(
            name,
            operation,
            Some(&target),
            &code,
            format!("{detail} (every candidate)"),
        )
    }

    fn video(c: &Candidate) -> Option<Video> {
        let (id, created, secs) = c.vod.as_ref()?;
        serde_json::from_value(json!({
            "id": id,
            "user_id": c.user_id,
            "user_login": c.login,
            "user_name": c.display_name,
            "created_at": created,
            "type": "archive",
            "duration": format!("{}h{}m{}s", secs / 3600, secs / 60 % 60, secs % 60),
        }))
        .ok()
    }

    /// A persisted query sent as the app sends it; errors mapped like the
    /// crate maps them (06 §2.7).
    async fn persisted(
        transport: &dyn Transport,
        client_id: &str,
        operation: &str,
        hash: &str,
        variables: Value,
    ) -> Result<Value, (String, String)> {
        let body = json!({
            "operationName": operation,
            "variables": variables,
            "extensions": { "persistedQuery": { "version": 1, "sha256Hash": hash } },
        });
        let response = transport
            .send(HttpRequest {
                method: Method::Post,
                url: GQL_URL.into(),
                headers: vec![
                    ("Client-ID".into(), client_id.into()),
                    ("Content-Type".into(), "application/json".into()),
                ],
                body: Some(body.to_string().into_bytes()),
            })
            .await
            .map_err(|e| ("network".to_owned(), e.to_string()))?;
        let doc: Value = serde_json::from_slice(&response.body).map_err(|e| {
            let code = if (200..300).contains(&response.status) {
                "decode"
            } else {
                "gql_error"
            };
            (code.to_owned(), format!("status {}: {e}", response.status))
        })?;
        if let Some(message) = doc["errors"][0]["message"].as_str() {
            let lower = message.to_ascii_lowercase();
            let code = if lower.contains("persistedquerynotfound") {
                "gql_hash_invalid"
            } else if lower.contains("integrity") {
                "integrity_required"
            } else {
                "gql_error"
            };
            return Err((code.to_owned(), short(message)));
        }
        if !(200..300).contains(&response.status) {
            return Err(("gql_error".into(), format!("status {}", response.status)));
        }
        Ok(doc)
    }

    fn short(s: &str) -> String {
        s.chars().take(160).collect()
    }

    pub(super) async fn main() {
        let args = parse_args();
        let raw = std::fs::read(&args.config)
            .unwrap_or_else(|e| usage(&format!("cannot read {}: {e}", args.config)));
        let (config, serial) =
            canary_config(&raw, args.break_hash.as_deref()).unwrap_or_else(|e| usage(&e));
        let twitch = config.twitch_flags(&ctx());
        let client_id = twitch
            .gql_client_id
            .clone()
            .filter(|c| !c.is_empty())
            .unwrap_or_else(|| usage("config has no twitch.gql_client_id"));
        let hash = |op: &str| twitch.persisted_queries.get(op).cloned();
        let transport: Arc<dyn Transport> = Arc::new(
            ReqwestTransport::new(Duration::from_secs(20))
                .unwrap_or_else(|e| usage(&format!("transport: {e}"))),
        );

        let mut discovery_error = None;
        let candidates = match discover(&*transport, &client_id).await {
            Ok(c) => c,
            Err(e) => {
                eprintln!("discovery: {e}");
                discovery_error = Some(e);
                Vec::new()
            }
        };
        let live_targets: Vec<String> = if args.live.is_empty() {
            candidates.iter().map(|c| c.login.clone()).collect()
        } else {
            args.live.clone()
        };
        let with_vod: Vec<&Candidate> = candidates
            .iter()
            .filter(|c| c.vod.as_ref().is_some_and(|v| v.2 >= MIN_VOD_SECS))
            .collect();
        let vod_targets: Vec<String> = if args.vod.is_empty() {
            with_vod
                .iter()
                .filter_map(|c| c.vod.as_ref().map(|v| v.0.clone()))
                .collect()
        } else {
            args.vod.clone()
        };

        let mut checks = Vec::new();
        let features = TwitchFeatures::resolve_for(&config, &ctx(), Flavor::Full);
        let playback = Arc::new(TwitchPlayback::new(features, transport.clone()));

        for (name, targets, live) in [("live", &live_targets, true), ("vod", &vod_targets, false)] {
            let p = playback.clone();
            let check = over_targets(
                name,
                PLAYBACK_ACCESS_TOKEN_OPERATION,
                targets,
                move |t: String| {
                    let p = p.clone();
                    async move {
                        let target = if live {
                            PlaybackTarget::live(&t)
                        } else {
                            PlaybackTarget::vod(&t)
                        }
                        .map_err(|e| (e.code().to_owned(), e.to_string()))?;
                        match p.resolve(&target, DeviceCodecs::H264_ONLY).await {
                            Ok(PlaybackDecision::Native(n)) => {
                                let video = n.playlist.variants.iter().filter(|v| !v.audio_only);
                                let count = video.count();
                                if count == 0 {
                                    return Err((
                                        "decode".to_owned(),
                                        "master playlist without video variants".to_owned(),
                                    ));
                                }
                                Ok(format!(
                                    "{count} video variants, audio_only={}",
                                    n.playlist.audio_only().is_some()
                                ))
                            }
                            Ok(other) => Err((
                                "embed".to_owned(),
                                format!("expected the native player, got {other:?}"),
                            )),
                            Err(e) => Err((e.code().to_owned(), short(&e.to_string()))),
                        }
                    }
                },
            )
            .await;
            checks.push(check);
        }

        // VOD-based GQL checks run on the discovered archives (they need
        // the channel too), or on --vod ids with what VideoMetadata says.
        let vod_candidates: Vec<Candidate> = if args.vod.is_empty() {
            with_vod.into_iter().cloned().collect()
        } else {
            Vec::new()
        };
        let by_id = |id: &str| {
            vod_candidates
                .iter()
                .find(|c| c.vod.as_ref().is_some_and(|v| v.0 == id))
                .cloned()
        };

        // Chapters: the moments query alone (VideoMetadata is checked below).
        let chapters_targets: Vec<String> = vod_candidates
            .iter()
            .filter_map(|c| c.vod.as_ref().map(|v| v.0.clone()))
            .collect();
        if hash(CHAPTERS_OPERATION).is_none() {
            checks.push(Check::skip(
                "chapters",
                CHAPTERS_OPERATION,
                "no hash in the config".into(),
            ));
        } else {
            let mut moments_only = config.clone();
            moments_only
                .twitch
                .persisted_queries
                .remove(VIDEO_METADATA_OPERATION);
            let gql = ChaptersGql::resolve_for(&moments_only, &ctx(), Flavor::Full);
            let resolver = Arc::new(ChapterResolver::new(gql, transport.clone()));
            let check = over_targets("chapters", CHAPTERS_OPERATION, &chapters_targets, |id| {
                let resolver = resolver.clone();
                let c = by_id(&id);
                async move {
                    let video = c
                        .as_ref()
                        .and_then(video)
                        .ok_or_else(|| ("not_found".to_owned(), "no VOD description".to_owned()))?;
                    let now_ms = std::time::SystemTime::now()
                        .duration_since(std::time::UNIX_EPOCH)
                        .map_or(0, |d| d.as_millis() as i64);
                    let resolved = resolver
                        .resolve_without_helix(VodChaptersRequest {
                            video: &video,
                            timeline: None,
                            stored: None,
                            now_ms,
                        })
                        .await;
                    match resolved.gql_failure {
                        Some(code) => Err((code.to_owned(), "moments query failed".to_owned())),
                        None => Ok(format!(
                            "{} chapters",
                            resolved.chapters.as_ref().map_or(0, Vec::len)
                        )),
                    }
                }
            })
            .await;
            checks.push(check);
        }

        match hash(VIDEO_METADATA_OPERATION) {
            None => checks.push(Check::skip(
                "video_metadata",
                VIDEO_METADATA_OPERATION,
                "no hash in the config".into(),
            )),
            Some(h) => {
                let t = transport.clone();
                let cid = client_id.clone();
                let check = over_targets(
                    "video_metadata",
                    VIDEO_METADATA_OPERATION,
                    &vod_targets,
                    |id| {
                        let (t, cid, h) = (t.clone(), cid.clone(), h.clone());
                        async move {
                            let doc = persisted(
                                &*t,
                                &cid,
                                VIDEO_METADATA_OPERATION,
                                &h,
                                json!({ "channelLogin": "", "videoID": id }),
                            )
                            .await?;
                            let v = &doc["data"]["video"];
                            match v["lengthSeconds"].as_u64() {
                                Some(secs) => Ok(format!("length {secs} s")),
                                None if v.is_null() => {
                                    Err(("not_found".to_owned(), "video is null".to_owned()))
                                }
                                None => Err((
                                    "decode".to_owned(),
                                    "no lengthSeconds in the answer".to_owned(),
                                )),
                            }
                        }
                    },
                )
                .await;
                checks.push(check);
            }
        }

        // BUG-065: native clips (`VideoAccessToken_Clip` → signed MP4 URLs).
        match clip_query_hash(&config, &ctx()) {
            None => checks.push(Check::skip(
                "clip",
                CLIP_ACCESS_TOKEN_OPERATION,
                "no hash in the config".into(),
            )),
            Some(hash) => {
                let clips = Arc::new(
                    TwitchPlayback::new(
                        TwitchFeatures::resolve_for(&config, &ctx(), Flavor::Full),
                        transport.clone(),
                    )
                    .with_clip_query_hash(Some(hash)),
                );
                let slugs: Vec<String> = candidates.iter().filter_map(|c| c.clip.clone()).collect();
                let check = over_targets("clip", CLIP_ACCESS_TOKEN_OPERATION, &slugs, |slug| {
                    let clips = clips.clone();
                    async move {
                        match clips
                            .resolve_clip(&slug)
                            .await
                            .map_err(|e| (e.code().to_owned(), short(&e.to_string())))?
                        {
                            ClipDecision::Native(c) if !c.qualities.is_empty() => {
                                Ok(format!("{} qualities", c.qualities.len()))
                            }
                            ClipDecision::Native(_) => {
                                Err(("no_qualities".to_owned(), "clip without files".to_owned()))
                            }
                            ClipDecision::Embed(reason) => Err((
                                "embed".to_owned(),
                                short(&format!("fell back to the embed: {reason:?}")),
                            )),
                        }
                    }
                })
                .await;
                checks.push(check);
            }
        }

        let gql = ChatReplayGql::resolve_for(&config, &ctx(), Flavor::Full);
        if !gql.is_on() {
            checks.push(Check::skip(
                "chat_replay",
                COMMENTS_OPERATION,
                "no hash in the config".into(),
            ));
        } else {
            let t = transport.clone();
            let check = over_targets("chat_replay", COMMENTS_OPERATION, &vod_targets, |id| {
                let t = t.clone();
                let gql = gql.clone();
                async move {
                    let replay = OnlineReplay::new(&gql, &id, t)
                        .map_err(|e| (e.code().to_owned(), short(&e.to_string())))?;
                    let coverage = replay
                        .ensure(30_000)
                        .await
                        .map_err(|e| (e.code().to_owned(), short(&e.to_string())))?;
                    let stats = replay.stats();
                    Ok(format!(
                        "{} pages, {} comments, covered {}..{:?} ms",
                        stats.pages, stats.comments, coverage.from_ms, coverage.to_ms
                    ))
                }
            })
            .await;
            checks.push(check);
        }

        let gql = PanelsGql::resolve_for(&config, &ctx(), Flavor::Full);
        if !gql.is_on() {
            checks.push(Check::skip(
                "panels",
                PANELS_OPERATION,
                "no hash in the config".into(),
            ));
        } else {
            let client = Arc::new(PanelsClient::new(gql, transport.clone()));
            let ids: Vec<String> = candidates.iter().map(|c| c.user_id.clone()).collect();
            let check = over_targets("panels", PANELS_OPERATION, &ids, |id| {
                let client = client.clone();
                async move {
                    let panels = client
                        .panels(&id)
                        .await
                        .map_err(|e| (e.code().to_owned(), short(&e.to_string())))?;
                    Ok(format!("{} panels", panels.panels.len()))
                }
            })
            .await;
            checks.push(check);
        }

        // Discovery failing is itself a canary signal: without it every
        // check is skipped and the night would look green.
        if let Some(e) = discovery_error
            && args.live.is_empty()
            && args.vod.is_empty()
        {
            checks.insert(
                0,
                Check::fail(
                    "discovery",
                    "streams (plain GQL)",
                    None,
                    "discovery",
                    short(&e),
                ),
            );
        }

        let failed = checks.iter().filter(|c| c.status == "fail").count();
        let report = json!({
            "schema": 1,
            "task": "TWI-020",
            "config_serial": serial,
            "break_hash": args.break_hash,
            "failed": failed,
            "checks": checks.iter().map(Check::to_json).collect::<Vec<_>>(),
        });
        let text = serde_json::to_string_pretty(&report).expect("report");
        for c in &checks {
            eprintln!(
                "{:<15} {:<4} {:<20} {}",
                c.name,
                c.status,
                c.code.as_deref().unwrap_or("-"),
                c.detail
            );
        }
        match &args.out {
            Some(path) => std::fs::write(path, text + "\n")
                .unwrap_or_else(|e| usage(&format!("cannot write {path}: {e}"))),
            None => println!("{text}"),
        }
    }
}
