// SPDX-License-Identifier: MPL-2.0
//! META-011: the AniDB UDP client against the UDP server emulator
//! (`pa_metadata::anidb::emulator`, a real socket on 127.0.0.1).
//! The emulator bans any two packets closer than four seconds, so every
//! passing test also proves the client keeps AniDB's limit.

use std::collections::HashMap;
use std::sync::Arc;
use std::time::Duration;

use pa_metadata::anidb::emulator::{Emulator, EmulatorSetup};
use pa_metadata::anidb::udp::{
    AnidbError, AnidbFileLookup, AnidbUdp, BAN_PAUSE, PACKET_INTERVAL, StdUdpTransport, UdpConfig,
};
use pa_metadata::anidb::{AnidbAccount, ClientId};
use pa_metadata::clock::{Clock, ManualClock};

const ED2K: &str = "0123456789abcdef0123456789abcdef";
const SIZE: u64 = 734_003_200;
const LINE: &str = "312498|17617|271400|9090||28|2023-2024|TV Series|Sousou no Frieren|葬送のフリーレン|Frieren|05|Phantoms of the Dead";

fn setup() -> EmulatorSetup {
    EmulatorSetup {
        username: "viewer".into(),
        password: "p&ss word".into(),
        client: ClientId::default(),
        files: HashMap::from([((SIZE, ED2K.to_owned()), LINE.to_owned())]),
    }
}

struct Rig {
    clock: Arc<ManualClock>,
    emu: Emulator,
    client: AnidbUdp,
}

fn rig_with(setup: EmulatorSetup, account: AnidbAccount, client: ClientId) -> Rig {
    let clock = Arc::new(ManualClock::at_unix(1_700_000_000));
    let emu = Emulator::start(setup, clock.clone()).unwrap();
    let transport = StdUdpTransport::connect(&emu.addr().to_string(), 0).unwrap();
    let config = UdpConfig {
        client,
        reply_timeout: Duration::from_millis(400),
        ..UdpConfig::default()
    };
    let client = AnidbUdp::new(account, config, Box::new(transport), clock.clone());
    Rig { clock, emu, client }
}

fn rig() -> Rig {
    rig_with(
        setup(),
        AnidbAccount::new("viewer", "p&ss word").unwrap(),
        ClientId::default(),
    )
}

fn commands(emu: &Emulator) -> Vec<String> {
    emu.received().into_iter().map(|r| r.command).collect()
}

#[test]
fn file_by_ed2k_logs_in_once_and_keeps_four_seconds() {
    let r = rig();
    let f = r.client.file(SIZE, ED2K).unwrap().expect("known file");
    assert_eq!((f.aid, f.eid, f.gid), (17617, 271400, 9090));
    assert_eq!(f.title(), "Frieren");
    assert_eq!(f.episode().unwrap().number, 5);
    // Unknown file and an uppercase hash of the known one.
    assert_eq!(r.client.file(SIZE + 1, ED2K).unwrap(), None);
    assert!(r.client.file(SIZE, &ED2K.to_uppercase()).unwrap().is_some());
    r.client.logout();

    let got = r.emu.received();
    assert_eq!(commands(&r.emu), ["AUTH", "FILE", "FILE", "FILE", "LOGOUT"]);
    assert!(!r.emu.flood_banned(), "the client flooded the emulator");
    for pair in got.windows(2) {
        assert!(pair[1].at - pair[0].at >= PACKET_INTERVAL);
    }
    // The password went (escaped, decoded by the server) only into AUTH.
    assert_eq!(got[0].param("pass"), Some("p&ss word"));
    assert_eq!(got[0].param("protover"), Some("3"));
    assert!(got[1..].iter().all(|p| p.param("pass").is_none()));
    // FILE carries the session and our masks.
    assert_eq!(got[1].param("s"), Some("k0001"));
    assert_eq!(got[1].param("ed2k"), Some(ED2K));
    assert_eq!(got[1].param("fmask"), Some("7400000000"));
}

#[test]
fn many_callers_share_one_queue() {
    let r = Arc::new(rig());
    let threads: Vec<_> = (0..4)
        .map(|_| {
            let r = Arc::clone(&r);
            std::thread::spawn(move || r.client.file(SIZE, ED2K).unwrap().is_some())
        })
        .collect();
    assert!(threads.into_iter().all(|t| t.join().unwrap()));
    assert!(!r.emu.flood_banned());
    assert_eq!(commands(&r.emu), ["AUTH", "FILE", "FILE", "FILE", "FILE"]);
}

#[test]
fn an_expired_session_logs_in_again() {
    let r = rig();
    r.client.file(SIZE, ED2K).unwrap();
    r.emu.expire_sessions();
    assert!(r.client.file(SIZE, ED2K).unwrap().is_some());
    assert_eq!(commands(&r.emu), ["AUTH", "FILE", "FILE", "AUTH", "FILE"]);
    assert_eq!(r.emu.received()[4].param("s"), Some("k0002"));
}

#[test]
fn a_ban_stops_every_packet_until_it_is_over() {
    let r = rig();
    r.client.file(SIZE, ED2K).unwrap();
    r.emu.ban_next("too many requests");
    let err = r.client.file(SIZE, ED2K).unwrap_err();
    let AnidbError::Paused {
        until_unix, banned, ..
    } = err
    else {
        panic!("expected a pause, got {err:?}");
    };
    assert!(banned);
    assert_eq!(until_unix, r.clock.unix_secs() + BAN_PAUSE.as_secs());
    assert_eq!(r.client.paused_until(), Some(until_unix));
    let sent = r.emu.received().len();
    // Nothing is sent during the ban, whoever asks.
    for _ in 0..3 {
        assert!(matches!(
            r.client.file(SIZE, ED2K),
            Err(AnidbError::Paused { banned: true, .. })
        ));
    }
    assert_eq!(r.emu.received().len(), sent);
    // After it, the client logs in again (a ban ends the session).
    r.clock.advance(BAN_PAUSE);
    assert!(r.client.file(SIZE, ED2K).unwrap().is_some());
    assert_eq!(
        commands(&r.emu)[sent..],
        ["AUTH".to_owned(), "FILE".to_owned()]
    );
    assert!(!r.emu.flood_banned());
}

#[test]
fn a_second_ban_pauses_twice_as_long() {
    let r = rig();
    r.emu.ban_next("1");
    let first = r.client.file(SIZE, ED2K).unwrap_err();
    r.clock.advance(BAN_PAUSE);
    r.emu.ban_next("2");
    let second = r.client.file(SIZE, ED2K).unwrap_err();
    let now = r.clock.unix_secs();
    match (first, second) {
        (AnidbError::Paused { .. }, AnidbError::Paused { until_unix, .. }) => {
            assert_eq!(until_unix, now + 2 * BAN_PAUSE.as_secs());
        }
        other => panic!("{other:?}"),
    }
}

#[test]
fn a_restored_pause_holds_after_a_restart() {
    let r = rig();
    r.client
        .restore_pause(r.clock.unix_secs() + 600, true);
    assert!(matches!(
        r.client.file(SIZE, ED2K),
        Err(AnidbError::Paused { banned: true, .. })
    ));
    assert!(r.emu.received().is_empty());
}

#[test]
fn server_busy_pauses_the_client() {
    let r = rig();
    r.client.file(SIZE, ED2K).unwrap();
    r.emu.busy_next();
    assert!(matches!(
        r.client.file(SIZE, ED2K),
        Err(AnidbError::Paused { banned: false, .. })
    ));
    assert!(r.client.paused_until().is_some());
}

#[test]
fn a_lost_reply_is_resent_once() {
    let r = rig();
    r.client.file(SIZE, ED2K).unwrap();
    r.emu.drop_next();
    assert!(r.client.file(SIZE, ED2K).unwrap().is_some());
    assert_eq!(commands(&r.emu), ["AUTH", "FILE", "FILE", "FILE"]);
    assert!(!r.emu.flood_banned());
}

#[test]
fn two_lost_replies_pause_the_client() {
    let r = rig();
    r.client.file(SIZE, ED2K).unwrap();
    r.emu.drop_next();
    r.emu.drop_next();
    assert_eq!(r.client.file(SIZE, ED2K), Err(AnidbError::Timeout));
    assert!(r.client.paused_until().is_some());
}

#[test]
fn wrong_password_stops_for_good() {
    let r = rig_with(
        setup(),
        AnidbAccount::new("viewer", "wrong").unwrap(),
        ClientId::default(),
    );
    assert_eq!(r.client.file(SIZE, ED2K), Err(AnidbError::BadCredentials));
    r.clock.advance(Duration::from_secs(3600));
    assert_eq!(r.client.file(SIZE, ED2K), Err(AnidbError::BadCredentials));
    assert_eq!(commands(&r.emu), ["AUTH"]);
}

#[test]
fn an_unregistered_client_is_refused() {
    let r = rig_with(
        setup(),
        AnidbAccount::new("viewer", "p&ss word").unwrap(),
        ClientId {
            name: "someoneelse".into(),
            version: 9,
        },
    );
    assert!(matches!(
        r.client.file(SIZE, ED2K),
        Err(AnidbError::ClientRejected(_))
    ));
}

#[test]
fn malformed_hashes_never_reach_the_network() {
    let r = rig();
    assert!(matches!(
        r.client.file(SIZE, "nothex"),
        Err(AnidbError::Protocol(_))
    ));
    assert!(r.emu.received().is_empty());
}
