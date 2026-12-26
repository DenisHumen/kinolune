// SPDX-License-Identifier: MPL-2.0
//! SRV-029: a server from before API 1.20. It has none of the new routes and
//! refuses a sign-in body it does not know; the app must be left with what
//! it had, not with an error.

use std::io::{BufRead, BufReader, Read, Write};
use std::net::TcpListener;
use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};

use pa_remote::away::DeviceProof;
use pa_remote::{Client, Config, Error, Trust};

/// Answers as a server of API 1.19; counts the device sign-ins.
fn old_server() -> (String, Arc<AtomicUsize>) {
    let l = TcpListener::bind("127.0.0.1:0").unwrap();
    let address = format!("http://{}", l.local_addr().unwrap());
    let tried = Arc::new(AtomicUsize::new(0));
    let count = Arc::clone(&tried);
    std::thread::spawn(move || {
        for s in l.incoming() {
            let mut s = s.unwrap();
            let mut r = BufReader::new(s.try_clone().unwrap());
            let mut first = String::new();
            r.read_line(&mut first).unwrap();
            let mut len = 0;
            loop {
                let mut h = String::new();
                r.read_line(&mut h).unwrap();
                let h = h.trim_end().to_ascii_lowercase();
                if h.is_empty() {
                    break;
                }
                if let Some(v) = h.strip_prefix("content-length:") {
                    len = v.trim().parse().unwrap();
                }
            }
            let mut body = vec![0; len];
            r.read_exact(&mut body).unwrap();
            let (status, answer) = if first.starts_with("POST /api/v1/auth/login") {
                (
                    200,
                    r#"{"access_token":"a","token_type":"Bearer","expires_in":900,"refresh_token":"r","refresh_expires_in":9,"scope":"admin"}"#,
                )
            } else if first.starts_with("POST /api/v1/auth/challenge") {
                (
                    200,
                    r#"{"challenge":"00","server_id":"srv","expires_ms":1}"#,
                )
            } else if first.starts_with("POST /api/v1/auth/device") {
                count.fetch_add(1, Ordering::SeqCst);
                (400, r#"{"error":"request body: unknown field `family`"}"#)
            } else {
                (404, "")
            };
            write!(
                s,
                "HTTP/1.1 {status} X\r\ncontent-length: {}\r\nconnection: close\r\n\r\n{answer}",
                answer.len()
            )
            .unwrap();
        }
    });
    (address, tried)
}

#[test]
fn an_old_server_leaves_everything_as_it_was() {
    let (address, tried) = old_server();
    let config = Config::new(&address, Trust::System).unwrap();
    let owner = Client::new(&config).unwrap();
    owner.login("Admin", "a long password").unwrap();
    assert_eq!(owner.remote_settings().unwrap(), None);
    assert_eq!(owner.set_remote_settings(Some(true), None).unwrap(), None);
    assert!(!owner.plus_relay_granted().unwrap());
    assert!(!owner.plus_relay_ended().unwrap());
    assert!(!owner.set_family_devices(true).unwrap());

    // No password here: the app asks for it, and does not knock again with
    // every request.
    let tv = Client::new(&config).unwrap().with_device_sign_in(
        "Admin",
        Arc::new(|server, challenge| {
            assert_eq!((server, challenge), ("srv", "00"));
            Some(DeviceProof {
                device_id: "tv".into(),
                nonce: "11".into(),
                sig: "22".into(),
                family: "{}".into(),
            })
        }),
    );
    for _ in 0..3 {
        assert!(matches!(tv.libraries(), Err(Error::Unauthorized(_))));
    }
    assert_eq!(tried.load(Ordering::SeqCst), 1);
}
