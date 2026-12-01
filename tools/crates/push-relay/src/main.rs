// SPDX-License-Identifier: MPL-2.0
//! `kinolune-push-relay`: the relay prototype, or with `--fake-gateway`
//! the fake APNs/FCM of the test container. Not for production: real APNs
//! and FCM need the owner's accounts.
//!
//! ```text
//! kinolune-push-relay --listen 0.0.0.0:8080 --apns http://gw:9000 --fcm http://gw:9000 \
//!     --accounts test-subscriber [--trust-forwarded]
//! kinolune-push-relay --fake-gateway --listen 0.0.0.0:9000
//! kinolune-push-relay --get http://gw:9000/deliveries
//! ```

use std::collections::HashSet;
use std::net::SocketAddr;
use std::sync::Arc;

use kinolune_push_relay::{GatewaySender, Relay, StaticAccounts, fake_gateway};

fn value(args: &[String], name: &str) -> Option<String> {
    args.iter()
        .position(|a| a == name)
        .and_then(|i| args.get(i + 1).cloned())
}

#[tokio::main]
async fn main() {
    let args: Vec<String> = std::env::args().collect();
    // `--get <url>`: print a GET response (the test reads the fake
    // gateway's log from inside the container network).
    if let Some(url) = value(&args, "--get") {
        let body = tokio::task::spawn_blocking(move || {
            ureq::get(&url)
                .call()
                .and_then(|mut r| r.body_mut().read_to_string())
        })
        .await
        .expect("join")
        .expect("GET");
        println!("{body}");
        return;
    }
    let listen: SocketAddr = value(&args, "--listen")
        .unwrap_or_else(|| "127.0.0.1:8080".to_owned())
        .parse()
        .expect("--listen address");
    let app = if args.iter().any(|a| a == "--fake-gateway") {
        fake_gateway()
    } else {
        let apns = value(&args, "--apns").expect("--apns URL");
        let fcm = value(&args, "--fcm").expect("--fcm URL");
        let accounts: HashSet<String> = value(&args, "--accounts")
            .unwrap_or_default()
            .split(',')
            .filter(|s| !s.is_empty())
            .map(str::to_owned)
            .collect();
        Relay::new(
            Arc::new(GatewaySender::new(&apns, &fcm)),
            Arc::new(StaticAccounts(accounts)),
            args.iter().any(|a| a == "--trust-forwarded"),
        )
        .router()
    };
    let listener = tokio::net::TcpListener::bind(listen)
        .await
        .expect("bind --listen");
    println!("listening on {listen}");
    axum::serve(
        listener,
        app.into_make_service_with_connect_info::<SocketAddr>(),
    )
    .with_graceful_shutdown(async {
        let _ = tokio::signal::ctrl_c().await;
    })
    .await
    .expect("serve");
}
