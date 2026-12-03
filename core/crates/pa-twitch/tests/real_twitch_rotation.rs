// SPDX-License-Identifier: MPL-2.0
//! Manual check against real Twitch for BUG-045: after a rotation
//! ([`TwitchAuth::rotate`]) the old refresh token must be refused, so a
//! device removed from the family cannot refresh the pair it has opened.
//! Never run in CI: `#[ignore]` and also returns early unless
//! `PA_TWITCH_LIVE_TEST=1`.
//!
//! Needs a refresh token of a **test** account signed in with the app's
//! public client id (Device Code Flow), only from the environment:
//!
//! - `PA_TWITCH_CLIENT_ID`: the app's public client id;
//! - `PA_TWITCH_REFRESH_TOKEN`: the refresh token of the test sign-in;
//! - `PA_TWITCH_USER_ID`: its Twitch user id (digits);
//! - optional `PA_TWITCH_ROTATED_OUT`: a file to write the new pair to
//!   (mode 0600, the secret-store JSON), so the next run can go on. Without
//!   it the test account has to sign in again afterwards.
//!
//! Read only: one refresh (the rotation), one refresh with the old token
//! (the check), `GET /validate`. No Helix call, nothing published. Output
//! is the check result, never a token.
//!
//! ```sh
//! PA_TWITCH_LIVE_TEST=1 PA_TWITCH_CLIENT_ID=… PA_TWITCH_REFRESH_TOKEN=… \
//!   PA_TWITCH_USER_ID=… cargo test -p pa-twitch --test real_twitch_rotation \
//!   -- --ignored --nocapture
//! ```
#![cfg(feature = "reqwest")]

use std::sync::Arc;

use pa_secrets::MemoryStore;
use pa_twitch::{AuthConfig, ClientId, OldRefresh, SharedTokens, TwitchAuth};

fn env(name: &str) -> String {
    std::env::var(name).unwrap_or_else(|_| panic!("{name} is not set"))
}

#[tokio::test]
#[ignore = "real Twitch; PA_TWITCH_LIVE_TEST=1 and a test account's refresh token"]
async fn real_rotation_spends_the_old_refresh_token() {
    if std::env::var("PA_TWITCH_LIVE_TEST").as_deref() != Ok("1") {
        eprintln!("skipped: set PA_TWITCH_LIVE_TEST=1 (see the module docs)");
        return;
    }
    let client_id = ClientId::new(env("PA_TWITCH_CLIENT_ID")).expect("client id");
    let payload = serde_json::json!({
        "v": 1,
        // Unknown on purpose: the rotation only needs the refresh token.
        "access_token": "unknownaccesstoken0000000000000",
        "refresh_token": env("PA_TWITCH_REFRESH_TOKEN"),
        "expires_at": 0,
        "scopes": [],
        "user_id": env("PA_TWITCH_USER_ID"),
        "login": "",
    })
    .to_string();
    let shared = SharedTokens::from_payload(payload.as_bytes()).expect("payload");
    let auth = TwitchAuth::with_default_transport(
        AuthConfig::new(client_id),
        Arc::new(MemoryStore::new()),
    )
    .expect("transport");
    auth.adopt(shared).await.expect("adopt");

    let rotation = auth.rotate().await.expect("rotate");
    eprintln!(
        "old refresh token after the rotation: {:?}",
        rotation.old_refresh
    );
    let validation = auth.validate().await.expect("the new pair works");
    eprintln!("new pair valid, expires in {} s", validation.expires_in);

    if let Ok(path) = std::env::var("PA_TWITCH_ROTATED_OUT")
        && let Some(pair) = auth.export()
    {
        write_private(&path, pair.to_payload().expect("payload").expose());
        eprintln!("new pair written to PA_TWITCH_ROTATED_OUT");
    }
    assert_eq!(
        rotation.old_refresh,
        OldRefresh::Spent,
        "Twitch still accepts the old refresh token (BUG-045)"
    );
}

#[cfg(unix)]
fn write_private(path: &str, content: &str) {
    use std::io::Write;
    use std::os::unix::fs::OpenOptionsExt;
    let mut file = std::fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(path)
        .expect("PA_TWITCH_ROTATED_OUT");
    file.write_all(content.as_bytes()).expect("write");
}

#[cfg(not(unix))]
fn write_private(path: &str, content: &str) {
    std::fs::write(path, content).expect("PA_TWITCH_ROTATED_OUT");
}
