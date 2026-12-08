// SPDX-License-Identifier: MPL-2.0
//! The desktop agent against a fake new server announced on loopback mDNS
//! (private port, no real network): it notifies while the app is closed,
//! and a click opens the setup link. With `PA_NOTICE_DBUS_TEST=1` (run
//! under `dbus-run-session`) the notification goes through a fake
//! `org.freedesktop.Notifications` on the session bus, as on a desktop.

use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use pa_discovery::{
    Advertiser, Announcement, Discovery, Interfaces, MdnsBackend, MdnsConfig, ServerTxt,
};
use pa_runtime::{Notice, Notifier, NotifyError};
use pa_server_notice::agent::{AgentConfig, Exit, run};
use pa_server_notice::launch::Launcher;

const NEW_ID: &str = "3a1d6b0e-5f2c-4c8e-9d71-0b6f2e4a8c13";

fn private_port() -> u16 {
    static NEXT: AtomicU32 = AtomicU32::new(0);
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .subsec_nanos();
    let n = nanos.wrapping_add(NEXT.fetch_add(7919, Ordering::Relaxed)) ^ std::process::id();
    30_000 + u16::try_from(n % 20_000).unwrap()
}

fn loopback(port: u16) -> MdnsConfig {
    MdnsConfig {
        port: Some(port),
        interfaces: Interfaces::LoopbackOnly,
        multicast_lock: None,
    }
}

/// Announces a fresh server (TXT `setup=1`) and a set-up one.
fn fake_servers(mdns: &MdnsConfig) -> (Advertiser, Vec<pa_discovery::Registration>) {
    let advertiser = Advertiser::with_config(mdns).unwrap();
    let fresh = ServerTxt {
        id: NEW_ID.into(),
        api_version: 1,
        name: Some("Дача".into()),
        fingerprint: Some("sha256:ab".into()),
        needs_setup: true,
        family: None,
    };
    let old = ServerTxt {
        id: "5b2e7c1f-0a3d-4e6b-8c9f-1d2e3f4a5b6c".into(),
        api_version: 1,
        name: Some("Дом".into()),
        fingerprint: None,
        needs_setup: false,
        family: None,
    };
    let regs = vec![
        advertiser
            .announce(&Announcement::server("Дача", 18443, &fresh))
            .unwrap(),
        advertiser
            .announce(&Announcement::server("Дом", 18444, &old))
            .unwrap(),
    ];
    (advertiser, regs)
}

#[derive(Default)]
struct Recorder(Mutex<Vec<String>>);

impl Launcher for Recorder {
    fn open(&self, link: &str) -> std::io::Result<()> {
        self.0.lock().unwrap().push(link.to_owned());
        Ok(())
    }
}

struct Shown(Mutex<Vec<Notice>>);

impl Notifier for Shown {
    fn notify(&self, notice: &Notice) -> Result<(), NotifyError> {
        self.0.lock().unwrap().push(notice.clone());
        Ok(())
    }
}

fn wait_for(what: impl Fn() -> bool, secs: u64) {
    let until = Instant::now() + Duration::from_secs(secs);
    while !what() {
        assert!(Instant::now() < until, "timed out");
        std::thread::sleep(Duration::from_millis(20));
    }
}

fn start_agent(
    dir: &std::path::Path,
    port: u16,
    notifier: Arc<dyn Notifier>,
    stop: Arc<AtomicBool>,
) -> std::thread::JoinHandle<Exit> {
    let config = AgentConfig::new(dir);
    std::thread::spawn(move || {
        let backend = MdnsBackend::with_config(loopback(port)).unwrap();
        let discovery = Discovery::new(backend, Vec::<String>::new());
        run(&config, &discovery, notifier.as_ref(), &stop).unwrap()
    })
}

#[test]
fn notifies_about_a_fresh_server_on_the_lan() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(dir.path().join("preferences.json"), r#"{"ui_locale":"en"}"#).unwrap();
    let port = private_port();
    let (advertiser, regs) = fake_servers(&loopback(port));
    let recorder = Arc::new(Recorder::default());
    let shown = Arc::new(Shown(Mutex::default()));
    let stop = Arc::new(AtomicBool::new(false));
    let agent = start_agent(dir.path(), port, shown.clone(), Arc::clone(&stop));
    wait_for(|| !shown.0.lock().unwrap().is_empty(), 20);
    std::thread::sleep(Duration::from_millis(500));
    let notices = shown.0.lock().unwrap().clone();
    assert_eq!(notices.len(), 1, "{notices:?}");
    assert_eq!(notices[0].title, "New Kinolune server found");
    assert!(notices[0].body.contains("Дача"));
    let link = notices[0].link.clone().unwrap();
    assert_eq!(link, format!("kinolune://setup?server={NEW_ID}"));
    // The "click".
    recorder.open(&link).unwrap();
    stop.store(true, Ordering::Relaxed);
    assert_eq!(agent.join().unwrap(), Exit::Stopped);
    drop(regs);
    advertiser.shutdown();
}

#[cfg(all(target_os = "linux", feature = "desktop"))]
mod freedesktop {
    use super::*;
    use pa_server_notice::linux::FreedesktopNotifier;
    use std::collections::HashMap;
    use zbus::zvariant::OwnedValue;

    type Calls = Arc<Mutex<Vec<(u32, String, String, Vec<String>)>>>;

    /// GNOME Shell, as far as the agent can tell.
    struct FakeShell {
        next: u32,
        calls: Calls,
    }

    #[zbus::interface(name = "org.freedesktop.Notifications")]
    impl FakeShell {
        #[allow(clippy::too_many_arguments)]
        fn notify(
            &mut self,
            _app_name: String,
            replaces_id: u32,
            _app_icon: String,
            summary: String,
            body: String,
            actions: Vec<String>,
            _hints: HashMap<String, OwnedValue>,
            _expire_timeout: i32,
        ) -> u32 {
            let id = if replaces_id == 0 {
                self.next += 1;
                self.next
            } else {
                replaces_id
            };
            self.calls
                .lock()
                .unwrap()
                .push((replaces_id, summary, body, actions));
            id
        }
    }

    #[test]
    fn a_click_on_the_system_notification_opens_the_setup() {
        if std::env::var_os("PA_NOTICE_DBUS_TEST").is_none() {
            eprintln!("skipped: set PA_NOTICE_DBUS_TEST=1 and run under dbus-run-session");
            return;
        }
        let calls: Calls = Arc::default();
        let shell = zbus::blocking::connection::Builder::session()
            .unwrap()
            .name("org.freedesktop.Notifications")
            .unwrap()
            .serve_at(
                "/org/freedesktop/Notifications",
                FakeShell {
                    next: 0,
                    calls: Arc::clone(&calls),
                },
            )
            .unwrap()
            .build()
            .unwrap();
        let client = zbus::blocking::Connection::session().unwrap();
        let recorder = Arc::new(Recorder::default());
        let notifier: Arc<dyn Notifier> = Arc::new(
            FreedesktopNotifier::with_connection(&client, recorder.clone(), "Настроить").unwrap(),
        );

        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("preferences.json"), r#"{"ui_locale":"ru"}"#).unwrap();
        let port = private_port();
        let (advertiser, regs) = fake_servers(&loopback(port));
        let stop = Arc::new(AtomicBool::new(false));
        let agent = start_agent(dir.path(), port, Arc::clone(&notifier), Arc::clone(&stop));
        wait_for(|| !calls.lock().unwrap().is_empty(), 20);
        let (replaces, summary, body, actions) = calls.lock().unwrap()[0].clone();
        assert_eq!(replaces, 0);
        assert_eq!(summary, "Найден новый сервер Kinolune");
        assert_eq!(body, "«Дача» — нажмите, чтобы настроить");
        assert_eq!(actions, ["default", "Настроить"]);

        // The user clicks the notification: GNOME invokes "default".
        shell
            .emit_signal(
                None::<zbus::names::BusName<'_>>,
                "/org/freedesktop/Notifications",
                "org.freedesktop.Notifications",
                "ActionInvoked",
                &(1u32, "default"),
            )
            .unwrap();
        wait_for(|| !recorder.0.lock().unwrap().is_empty(), 10);
        assert_eq!(
            *recorder.0.lock().unwrap(),
            [format!("kinolune://setup?server={NEW_ID}")]
        );
        // A second click on the same (now handled) notification does nothing.
        shell
            .emit_signal(
                None::<zbus::names::BusName<'_>>,
                "/org/freedesktop/Notifications",
                "org.freedesktop.Notifications",
                "ActionInvoked",
                &(1u32, "default"),
            )
            .unwrap();
        std::thread::sleep(Duration::from_millis(300));
        assert_eq!(recorder.0.lock().unwrap().len(), 1);

        stop.store(true, Ordering::Relaxed);
        assert_eq!(agent.join().unwrap(), Exit::Stopped);
        drop(regs);
        advertiser.shutdown();
    }
}
