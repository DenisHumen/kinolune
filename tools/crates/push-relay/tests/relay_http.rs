// SPDX-License-Identifier: MPL-2.0
//! The relay over HTTP with the fake APNs/FCM gateway, and the app's and
//! server's client of `pa-server-notice`: a push goes only to devices of
//! the announcing network, carries no server data, and needs a Kinolune+
//! account to register.

use std::collections::HashSet;
use std::net::SocketAddr;
use std::sync::Arc;
use std::time::Duration;

use kinolune_push_relay::{GatewaySender, Relay, StaticAccounts, fake_gateway};
use pa_server_notice::relay::{HttpRelay, PushRelay, RelayError};

async fn serve(app: axum::Router) -> SocketAddr {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        axum::serve(
            listener,
            app.into_make_service_with_connect_info::<SocketAddr>(),
        )
        .await
        .unwrap();
    });
    addr
}

fn register(relay: SocketAddr, account: Option<&str>, from: Option<&str>, body: &str) -> u16 {
    let agent = ureq::Agent::config_builder()
        .http_status_as_error(false)
        .build()
        .new_agent();
    let mut req = agent
        .post(format!("http://{relay}/v1/devices"))
        .header("content-type", "application/json");
    if let Some(a) = account {
        req = req.header("authorization", format!("Bearer {a}"));
    }
    if let Some(ip) = from {
        req = req.header("x-forwarded-for", ip);
    }
    req.send(body.to_owned()).unwrap().status().as_u16()
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn pushes_only_to_the_same_network() {
    let gateway = serve(fake_gateway()).await;
    let base = format!("http://{gateway}");
    let relay = serve(
        Relay::new(
            Arc::new(GatewaySender::new(&base, &base)),
            Arc::new(StaticAccounts(HashSet::from(["subscriber".to_owned()]))),
            true,
        )
        .router(),
    )
    .await;
    let relay_url = format!("http://{relay}");

    tokio::task::spawn_blocking(move || {
        // No account, or not a subscriber: refused.
        assert_eq!(
            register(relay, None, None, r#"{"platform":"fcm","token":"x"}"#),
            401
        );
        assert_eq!(
            register(
                relay,
                Some("someone"),
                None,
                r#"{"platform":"fcm","token":"x"}"#
            ),
            401
        );
        // A phone at home (127.0.0.1 here) through the app's client, an
        // iPhone at home, and a phone of another network.
        let app = HttpRelay::new(&relay_url, Some("subscriber".into()));
        app.register(&pa_server_notice::relay::DeviceToken {
            platform: pa_server_notice::relay::PushPlatform::Fcm,
            token: "home-android".into(),
        })
        .unwrap();
        assert_eq!(
            register(
                relay,
                Some("subscriber"),
                None,
                r#"{"platform":"apns","token":"home-iphone"}"#
            ),
            204
        );
        assert_eq!(
            register(
                relay,
                Some("subscriber"),
                Some("198.51.100.9"),
                r#"{"platform":"fcm","token":"elsewhere"}"#
            ),
            204
        );
        // An unsubscribed token is removed.
        assert_eq!(
            register(
                relay,
                Some("subscriber"),
                None,
                r#"{"platform":"fcm","token":"gone"}"#
            ),
            204
        );
        app.unregister(&pa_server_notice::relay::DeviceToken {
            platform: pa_server_notice::relay::PushPlatform::Fcm,
            token: "gone".into(),
        })
        .unwrap();

        // A fresh server at home says "I appeared" (no account, no body).
        let server = HttpRelay::new(&relay_url, None);
        server.announce_new_server().unwrap();
        std::thread::sleep(Duration::from_millis(300));

        let deliveries: Vec<serde_json::Value> = serde_json::from_str(
            &ureq::get(format!("http://{gateway}/deliveries"))
                .call()
                .unwrap()
                .body_mut()
                .read_to_string()
                .unwrap(),
        )
        .unwrap();
        let mut tokens: Vec<&str> = deliveries
            .iter()
            .map(|d| d["token"].as_str().unwrap())
            .collect();
        tokens.sort_unstable();
        assert_eq!(tokens, ["home-android", "home-iphone"], "{deliveries:?}");
        // No server data in the push: only the kind.
        for d in &deliveries {
            let text = d["body"].to_string();
            assert!(text.contains("server.new"), "{text}");
            for leak in ["127.0.0.1", "id", "name", "address", "fp"] {
                assert!(
                    !text.contains(&format!("\"{leak}\"")) && !text.contains("127.0.0.1"),
                    "{leak} in {text}"
                );
            }
        }

        // The relay off: the client says so and sends nothing.
        assert!(matches!(
            pa_server_notice::relay::DisabledRelay.announce_new_server(),
            Err(RelayError::Off)
        ));
    })
    .await
    .unwrap();
}
