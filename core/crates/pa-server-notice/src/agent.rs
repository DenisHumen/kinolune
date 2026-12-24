// SPDX-License-Identifier: MPL-2.0
//! The light desktop agent (SRV-023): the app's own executable started
//! with `--notice-agent --data-dir <dir>` at login. The runner calls
//! [`main`] before Flutter starts, so there is no engine and no window:
//! an mDNS browser, one thread and a system notification for each new,
//! not yet set up server. A click starts the app with
//! `kinolune://setup?server=<id>`.
//!
//! While the app is closed it also tells once about each of the user's
//! devices this one is not joined with yet (BUG-072, [`crate::family`]).
//!
//! The app owns the switch ("Settings → Server", on by default): it writes
//! `server_notice_agent = "false"` to its `preferences.json`, and the agent
//! reads it at start and every [`AgentConfig::settings_every`] and quits.
//! One agent per data directory (`notice-agent.lock`).
//!
//! An update of the app replaces its file while the agent runs: the agent
//! then starts the new version of itself and quits; without the file it
//! just quits (BUG-285, [`crate::program`]).

use std::collections::BTreeMap;
use std::fs::File;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::RecvTimeoutError;
use std::time::{Duration, Instant};

use pa_discovery::{Discovery, DiscoveryError, ServiceKind};
use pa_runtime::{Notice, Notifier, NotifyError};

use crate::family::{self, Alone};
use crate::launch::{ExeLauncher, Launcher};
use crate::link::setup_link;
use crate::program::{self, Change};
use crate::seen::SeenStore;
use crate::texts;
use crate::watch::NewServerWatcher;

/// The app's preferences (`FilePreferences`: a flat JSON map of strings).
pub const PREFS_FILE: &str = "preferences.json";
/// Preference key of the switch; `"false"` turns the agent off.
pub const PREF_ENABLED: &str = "server_notice_agent";
/// Preference key of the UI language (`ru`, `en`, `uk`).
pub const PREF_LOCALE: &str = "ui_locale";
/// Preference key: until when (unix ms) the user does not want to hear of
/// other devices ("Not now" on the card of Home).
pub const PREF_SNOOZED: &str = "family_offer_snoozed_until";
/// Lock file: one agent per data directory.
pub const LOCK_FILE: &str = "notice-agent.lock";
/// Command-line switch that makes the app executable the agent.
pub const SWITCH: &str = "--notice-agent";

/// Settings of [`run`].
#[derive(Debug, Clone)]
pub struct AgentConfig {
    /// The app's data directory (preferences, `server-notices.json`).
    pub data_dir: PathBuf,
    /// How often the switch is read again and other devices are looked for.
    pub settings_every: Duration,
    /// Whether the app runs: then it tells about other devices itself.
    pub app_running: fn() -> bool,
    /// The file the agent was started from, watched for updates.
    pub program: Option<PathBuf>,
}

impl AgentConfig {
    /// Defaults for `data_dir`.
    pub fn new(data_dir: impl Into<PathBuf>) -> Self {
        Self {
            data_dir: data_dir.into(),
            settings_every: Duration::from_secs(60),
            app_running,
            program: None,
        }
    }
}

fn app_running() -> bool {
    #[cfg(all(target_os = "linux", feature = "desktop"))]
    {
        crate::linux::app_running()
    }
    #[cfg(not(all(target_os = "linux", feature = "desktop")))]
    {
        false
    }
}

/// Why [`run`] returned.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Exit {
    /// `stop` was set.
    Stopped,
    /// The user turned the agent off.
    TurnedOff,
    /// Another agent runs for this data directory.
    AlreadyRunning,
    /// The app was updated: the new version takes over.
    Replaced,
    /// The app was removed.
    Removed,
}

/// Agent failure.
#[derive(Debug, thiserror::Error)]
pub enum AgentError {
    /// mDNS could not start.
    #[error(transparent)]
    Discovery(#[from] DiscoveryError),
    /// No notification service.
    #[error(transparent)]
    Notify(#[from] NotifyError),
    /// The data directory or the lock file.
    #[error("{0}")]
    Io(#[from] std::io::Error),
    /// The discovery facade stopped.
    #[error("discovery stopped")]
    DiscoveryStopped,
}

/// Watches `discovery` for new servers and notifies through `notifier`
/// until `stop` is set or the user turns the agent off.
pub fn run(
    config: &AgentConfig,
    discovery: &Discovery,
    notifier: &dyn Notifier,
    stop: &AtomicBool,
) -> Result<Exit, AgentError> {
    let prefs = Prefs::in_dir(&config.data_dir);
    if !prefs.enabled() {
        return Ok(Exit::TurnedOff);
    }
    std::fs::create_dir_all(&config.data_dir)?;
    let Some(_lock) = try_lock(&config.data_dir.join(LOCK_FILE))? else {
        return Ok(Exit::AlreadyRunning);
    };
    let seen = SeenStore::in_dir(&config.data_dir);
    let events = discovery.subscribe();
    discovery.browse([ServiceKind::Server])?;
    let mut watcher = NewServerWatcher::new(Vec::<String>::new());
    let mut program = config.program.as_ref().map(program::Watch::new);
    let mut next_check = Instant::now() + config.settings_every;
    loop {
        if stop.load(Ordering::Relaxed) {
            return Ok(Exit::Stopped);
        }
        match events.recv_timeout(Duration::from_millis(250)) {
            Ok(event) => {
                if let Some(server) = watcher.on_event(&event)
                    && !seen.is_seen(&server.id)
                {
                    let (title, body) = texts::new_server(&prefs.locale(), &server.name);
                    let notice = Notice {
                        key: format!("server-new:{}", server.id),
                        title,
                        body,
                        link: Some(setup_link(&server.id)),
                    };
                    match notifier.notify(&notice) {
                        Ok(()) => {
                            if let Err(e) = seen.mark(&server.id) {
                                eprintln!("notice agent: cannot save {}: {e}", FILE_NAME);
                            }
                        }
                        Err(e) => {
                            eprintln!("notice agent: {e}");
                            // Try again when it is announced again.
                            watcher.forget(&server.id);
                        }
                    }
                }
            }
            Err(RecvTimeoutError::Timeout) => {}
            Err(RecvTimeoutError::Disconnected) => return Err(AgentError::DiscoveryStopped),
        }
        if Instant::now() >= next_check {
            if !prefs.enabled() {
                return Ok(Exit::TurnedOff);
            }
            match program.as_mut().and_then(program::Watch::look) {
                Some(Change::Replaced) => return Ok(Exit::Replaced),
                Some(Change::Removed) => return Ok(Exit::Removed),
                None => {}
            }
            tell_of_devices(config, &prefs, discovery, notifier, &seen)?;
            next_check = Instant::now() + config.settings_every;
        }
    }
}

/// One look for the user's other devices (BUG-072): at most one notice.
fn tell_of_devices(
    config: &AgentConfig,
    prefs: &Prefs,
    discovery: &Discovery,
    notifier: &dyn Notifier,
    seen: &SeenStore,
) -> Result<(), AgentError> {
    let Some(alone) = Alone::read(&config.data_dir) else {
        return Ok(());
    };
    // Answers arrive until the next look.
    discovery.browse(family::KINDS)?;
    let Some(device) = family::nearby(discovery, &alone)
        .into_iter()
        .find(|d| !seen.is_seen(&d.seen_key()))
    else {
        return Ok(());
    };
    if prefs.snoozed() || (config.app_running)() {
        return Ok(());
    }
    let (title, body) = texts::found_device(&prefs.locale(), &device.name, device.same_source);
    let shown = notifier.notify(&Notice {
        key: device.seen_key(),
        title,
        body,
        link: Some(family::JOIN_LINK.to_owned()),
    });
    match shown {
        Ok(()) => {
            if let Err(e) = seen.mark(&device.seen_key()) {
                eprintln!("notice agent: cannot save {FILE_NAME}: {e}");
            }
        }
        // Tried again at the next look.
        Err(e) => eprintln!("notice agent: {e}"),
    }
    Ok(())
}

const FILE_NAME: &str = crate::seen::FILE;

/// The entry point of `<app> --notice-agent --data-dir <dir>`; returns the
/// process exit code. Called by the runners through `pa-frb`.
pub fn main() -> i32 {
    let args: Vec<String> = std::env::args().collect();
    let Some(data_dir) = arg_value(&args, "--data-dir") else {
        eprintln!("notice agent: --data-dir is missing");
        return 2;
    };
    let mut config = AgentConfig::new(data_dir);
    let prefs = Prefs::in_dir(&config.data_dir);
    if !prefs.enabled() {
        return 0;
    }
    #[cfg(target_os = "linux")]
    program::keep_files_private();
    let exe = match program::current() {
        Ok(exe) => exe,
        Err(e) => {
            eprintln!("notice agent: {e}");
            return 1;
        }
    };
    config.program = Some(exe.clone());
    let launcher: Arc<dyn Launcher> = Arc::new(ExeLauncher::new(&exe));
    let notifier = match system_notifier(launcher, &prefs.locale()) {
        Ok(n) => n,
        Err(e) => {
            eprintln!("notice agent: {e}");
            return 3;
        }
    };
    let backend = match pa_discovery::MdnsBackend::new() {
        Ok(b) => b,
        Err(e) => {
            eprintln!("notice agent: {e}");
            return 1;
        }
    };
    let discovery = Discovery::new(backend, Vec::<String>::new());
    let stop = AtomicBool::new(false);
    match run(&config, &discovery, notifier.as_ref(), &stop) {
        // The lock is free again: the new version takes it.
        Ok(Exit::Replaced) => match program::command(&exe).args(&args[1..]).spawn() {
            Ok(_) => 0,
            Err(e) => {
                eprintln!("notice agent: cannot start the updated app: {e}");
                1
            }
        },
        Ok(_) => 0,
        Err(e) => {
            eprintln!("notice agent: {e}");
            1
        }
    }
}

/// The system's notifications: freedesktop on Linux. Windows and macOS have
/// none yet (the app has no registered notification identity there), so
/// the agent does not run on them.
pub fn system_notifier(
    launcher: Arc<dyn Launcher>,
    locale: &str,
) -> Result<Box<dyn Notifier>, NotifyError> {
    #[cfg(all(target_os = "linux", feature = "desktop"))]
    {
        Ok(Box::new(
            crate::linux::FreedesktopNotifier::connect(launcher, texts::set_up(locale))?
                .open_label(texts::open(locale)),
        ))
    }
    #[cfg(not(all(target_os = "linux", feature = "desktop")))]
    {
        let _ = (launcher, locale);
        Err(NotifyError::Unavailable(
            "no notice agent on this platform yet".to_owned(),
        ))
    }
}

fn arg_value(args: &[String], name: &str) -> Option<PathBuf> {
    let prefix = format!("{name}=");
    args.iter().enumerate().find_map(|(i, a)| {
        if a == name {
            args.get(i + 1).map(PathBuf::from)
        } else {
            a.strip_prefix(&prefix).map(PathBuf::from)
        }
    })
}

/// Locks `path` for this process; `None` if another process holds it.
fn try_lock(path: &Path) -> std::io::Result<Option<File>> {
    let file = File::options()
        .create(true)
        .truncate(false)
        .write(true)
        .open(path)?;
    match file.try_lock() {
        Ok(()) => Ok(Some(file)),
        Err(std::fs::TryLockError::WouldBlock) => Ok(None),
        Err(std::fs::TryLockError::Error(e)) => Err(e),
    }
}

/// The app's `preferences.json`, read on demand.
struct Prefs {
    path: PathBuf,
}

impl Prefs {
    fn in_dir(dir: &Path) -> Self {
        Self {
            path: dir.join(PREFS_FILE),
        }
    }

    fn read(&self) -> BTreeMap<String, serde_json::Value> {
        std::fs::read(&self.path)
            .ok()
            .and_then(|b| serde_json::from_slice(&b).ok())
            .unwrap_or_default()
    }

    fn enabled(&self) -> bool {
        self.read().get(PREF_ENABLED).and_then(|v| v.as_str()) != Some("false")
    }

    fn snoozed(&self) -> bool {
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_or(0, |d| d.as_millis());
        self.read()
            .get(PREF_SNOOZED)
            .and_then(|v| v.as_str())
            .and_then(|v| v.parse::<u128>().ok())
            .is_some_and(|until| until > now)
    }

    fn locale(&self) -> String {
        self.read()
            .get(PREF_LOCALE)
            .and_then(|v| v.as_str())
            .filter(|l| !l.is_empty())
            .map_or_else(texts::system_locale, str::to_owned)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::watch::tests::server;
    use pa_discovery::{Backend, EventSink};
    use std::sync::Mutex;

    /// The network, played by the test.
    #[derive(Clone, Default)]
    struct Lan(Arc<Mutex<Vec<(ServiceKind, EventSink)>>>);

    impl Backend for Lan {
        fn start(&self, kind: ServiceKind, sink: EventSink) -> Result<(), DiscoveryError> {
            self.0.lock().unwrap().push((kind, sink));
            Ok(())
        }
        fn stop(&self, _kind: ServiceKind) {}
    }

    impl Lan {
        fn announce(&self, svc: pa_discovery::DiscoveredService) {
            for (kind, sink) in self.0.lock().unwrap().iter() {
                if *kind == svc.kind {
                    sink.resolved(svc.clone());
                }
            }
        }
        fn started(&self) -> bool {
            self.browses(ServiceKind::Server)
        }
        fn browses(&self, kind: ServiceKind) -> bool {
            self.0.lock().unwrap().iter().any(|(k, _)| *k == kind)
        }
    }

    /// The system's notifications, played by the test: a click opens the
    /// link through the launcher, as the real ones do.
    struct Shell {
        shown: Mutex<Vec<Notice>>,
        launcher: Arc<Recorder>,
    }

    impl Notifier for Shell {
        fn notify(&self, notice: &Notice) -> Result<(), NotifyError> {
            self.shown.lock().unwrap().push(notice.clone());
            Ok(())
        }
    }

    impl Shell {
        fn click(&self, i: usize) {
            let link = self.shown.lock().unwrap()[i].link.clone().unwrap();
            self.launcher.open(&link).unwrap();
        }
    }

    #[derive(Default)]
    struct Recorder(Mutex<Vec<String>>);

    impl Launcher for Recorder {
        fn open(&self, link: &str) -> std::io::Result<()> {
            self.0.lock().unwrap().push(link.to_owned());
            Ok(())
        }
    }

    fn wait(what: impl Fn() -> bool) {
        let until = Instant::now() + Duration::from_secs(5);
        while !what() {
            assert!(Instant::now() < until, "timed out");
            std::thread::sleep(Duration::from_millis(10));
        }
    }

    #[test]
    fn notifies_once_per_new_server_and_a_click_opens_the_setup() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join(PREFS_FILE), r#"{"ui_locale":"ru"}"#).unwrap();
        let lan = Lan::default();
        let discovery = Discovery::new(lan.clone(), Vec::<String>::new());
        let recorder = Arc::new(Recorder::default());
        let shell = Arc::new(Shell {
            shown: Mutex::default(),
            launcher: Arc::clone(&recorder),
        });
        let stop = Arc::new(AtomicBool::new(false));
        let config = AgentConfig::new(dir.path());
        let agent = {
            let (shell, stop) = (Arc::clone(&shell), Arc::clone(&stop));
            std::thread::spawn(move || run(&config, &discovery, shell.as_ref(), &stop))
        };
        wait(|| lan.started());
        // A set-up server and a new one appear; the new one is announced
        // twice (TTL refresh).
        lan.announce(server("Old", "old-1", false));
        lan.announce(server("Дача", "new-1", true));
        lan.announce(server("Дача", "new-1", true));
        wait(|| !shell.shown.lock().unwrap().is_empty());
        std::thread::sleep(Duration::from_millis(300));
        {
            let shown = shell.shown.lock().unwrap();
            assert_eq!(shown.len(), 1);
            assert_eq!(shown[0].title, "Найден новый сервер Kinolune");
            assert!(shown[0].body.contains("«Дача»"), "{}", shown[0].body);
            assert_eq!(
                shown[0].link.as_deref(),
                Some("kinolune://setup?server=new-1")
            );
        }
        shell.click(0);
        assert_eq!(
            *recorder.0.lock().unwrap(),
            ["kinolune://setup?server=new-1"]
        );
        stop.store(true, Ordering::Relaxed);
        assert_eq!(agent.join().unwrap().unwrap(), Exit::Stopped);
        assert!(SeenStore::in_dir(dir.path()).is_seen("new-1"));

        // A restarted agent does not show it again.
        let lan = Lan::default();
        let discovery = Discovery::new(lan.clone(), Vec::<String>::new());
        stop.store(false, Ordering::Relaxed);
        let config = AgentConfig::new(dir.path());
        let agent = {
            let (shell, stop) = (Arc::clone(&shell), Arc::clone(&stop));
            std::thread::spawn(move || run(&config, &discovery, shell.as_ref(), &stop))
        };
        wait(|| lan.started());
        lan.announce(server("Дача", "new-1", true));
        std::thread::sleep(Duration::from_millis(300));
        assert_eq!(shell.shown.lock().unwrap().len(), 1);
        stop.store(true, Ordering::Relaxed);
        assert_eq!(agent.join().unwrap().unwrap(), Exit::Stopped);
    }

    /// A `_alpha-pair._tcp` offer (SYNC-015).
    fn offer(name: &str, id: &str, more: &[(&str, &str)]) -> pa_discovery::DiscoveredService {
        let mut txt = vec![
            ("txtvers".to_owned(), "1".to_owned()),
            ("id".to_owned(), id.to_owned()),
            ("name".to_owned(), name.to_owned()),
        ];
        txt.extend(more.iter().map(|(k, v)| ((*k).to_owned(), (*v).to_owned())));
        pa_discovery::DiscoveredService::new(
            ServiceKind::Pairing,
            name,
            "tv.local.",
            9,
            ["192.168.1.30".parse().unwrap()],
            pa_discovery::Txt::from_pairs(txt),
        )
    }

    /// BUG-072: the user's other device is told about once, and only while
    /// the app is closed, this device is alone and "Not now" is over.
    #[test]
    fn tells_of_another_device_once_while_the_app_is_closed() {
        static RUNS: AtomicBool = AtomicBool::new(true);
        let dir = tempfile::tempdir().unwrap();
        let prefs = |snoozed: &str| {
            std::fs::write(
                dir.path().join(PREFS_FILE),
                format!(r#"{{"ui_locale":"ru","{PREF_SNOOZED}":"{snoozed}"}}"#),
            )
            .unwrap();
        };
        prefs("9999999999999");
        let lan = Lan::default();
        let discovery = Discovery::new(lan.clone(), Vec::<String>::new());
        let shell = Arc::new(Shell {
            shown: Mutex::default(),
            launcher: Arc::default(),
        });
        let stop = Arc::new(AtomicBool::new(false));
        let config = AgentConfig {
            settings_every: Duration::from_millis(30),
            app_running: || RUNS.load(Ordering::Relaxed),
            ..AgentConfig::new(dir.path())
        };
        let agent = {
            let (shell, stop) = (Arc::clone(&shell), Arc::clone(&stop));
            std::thread::spawn(move || run(&config, &discovery, shell.as_ref(), &stop))
        };
        let count = || shell.shown.lock().unwrap().len();
        let quiet = || {
            std::thread::sleep(Duration::from_millis(200));
            count()
        };
        wait(|| lan.started());
        // Joined, or sync never ran: it does not even look.
        assert_eq!(quiet(), 0);
        assert!(!lan.browses(ServiceKind::Pairing));

        std::fs::create_dir_all(dir.path().join("sync")).unwrap();
        std::fs::write(
            dir.path().join(family::ALONE_FILE),
            r#"{"v":1,"device_id":"me","marks":["0a1b2c3d"]}"#,
        )
        .unwrap();
        wait(|| lan.browses(ServiceKind::Pairing) && lan.browses(ServiceKind::SyncPeer));
        // This device itself, as the network remembers it, and a join under way.
        lan.announce(offer("Me", "me", &[("fam", "f-me")]));
        lan.announce(offer("Joining", "j", &[("fam", "f-j"), ("join", "f-tv")]));
        lan.announce(offer(
            "ТВ",
            "tv",
            &[("fam", "f-tv"), ("src", "ffffffff,0a1b2c3d")],
        ));
        assert_eq!(quiet(), 0, "snoozed, and the app runs");
        prefs("1");
        assert_eq!(quiet(), 0, "the app runs");
        RUNS.store(false, Ordering::Relaxed);
        wait(|| count() == 1);
        {
            let shown = shell.shown.lock().unwrap();
            assert_eq!(shown[0].title, "Найдено ваше устройство «ТВ»");
            assert!(shown[0].body.starts_with("На нём тот же источник."));
            assert_eq!(shown[0].link.as_deref(), Some(family::JOIN_LINK));
        }
        assert_eq!(quiet(), 1, "once");
        assert!(SeenStore::in_dir(dir.path()).is_seen("fam-f-tv"));
        // Joined meanwhile: nothing about a third device.
        std::fs::remove_file(dir.path().join(family::ALONE_FILE)).unwrap();
        lan.announce(offer("Phone", "p", &[("fam", "f-p")]));
        assert_eq!(quiet(), 1);
        stop.store(true, Ordering::Relaxed);
        assert_eq!(agent.join().unwrap().unwrap(), Exit::Stopped);
    }

    #[test]
    fn turned_off_agent_quits_and_one_agent_per_directory() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(
            dir.path().join(PREFS_FILE),
            r#"{"server_notice_agent":"false"}"#,
        )
        .unwrap();
        let discovery = Discovery::new(Lan::default(), Vec::<String>::new());
        let stop = AtomicBool::new(false);
        let shell = pa_runtime::NoNotifier;
        assert_eq!(
            run(&AgentConfig::new(dir.path()), &discovery, &shell, &stop).unwrap(),
            Exit::TurnedOff
        );

        // On: a second agent finds the lock taken.
        std::fs::write(dir.path().join(PREFS_FILE), "{}").unwrap();
        let held = try_lock(&dir.path().join(LOCK_FILE)).unwrap().unwrap();
        assert_eq!(
            run(&AgentConfig::new(dir.path()), &discovery, &shell, &stop).unwrap(),
            Exit::AlreadyRunning
        );
        drop(held);

        // Turned off while running: it quits at the next settings check.
        let lan = Lan::default();
        let discovery = Discovery::new(lan.clone(), Vec::<String>::new());
        let config = AgentConfig {
            settings_every: Duration::from_millis(50),
            ..AgentConfig::new(dir.path())
        };
        let agent = std::thread::spawn(move || {
            run(
                &config,
                &discovery,
                &pa_runtime::NoNotifier,
                &AtomicBool::new(false),
            )
        });
        wait(|| lan.started());
        std::fs::write(
            dir.path().join(PREFS_FILE),
            r#"{"server_notice_agent":"false"}"#,
        )
        .unwrap();
        assert_eq!(agent.join().unwrap().unwrap(), Exit::TurnedOff);
    }

    /// BUG-285: an updated or removed app does not leave the old agent.
    #[test]
    fn quits_when_its_program_is_replaced_or_removed() {
        let dir = tempfile::tempdir().unwrap();
        let app = dir.path().join("kinolune");
        let start = || {
            let lan = Lan::default();
            let discovery = Discovery::new(lan.clone(), Vec::<String>::new());
            let config = AgentConfig {
                settings_every: Duration::from_millis(30),
                program: Some(app.clone()),
                ..AgentConfig::new(dir.path())
            };
            let agent = std::thread::spawn(move || {
                run(
                    &config,
                    &discovery,
                    &pa_runtime::NoNotifier,
                    &AtomicBool::new(false),
                )
            });
            wait(|| lan.started());
            // The first look is over: the file as it was is remembered.
            std::thread::sleep(Duration::from_millis(400));
            assert!(!agent.is_finished());
            agent
        };
        std::fs::write(&app, "1").unwrap();
        let agent = start();
        std::fs::write(dir.path().join("new"), "2").unwrap();
        std::fs::rename(dir.path().join("new"), &app).unwrap();
        assert_eq!(agent.join().unwrap().unwrap(), Exit::Replaced);
        // The lock is free for the new version.
        let agent = start();
        std::fs::remove_file(&app).unwrap();
        assert_eq!(agent.join().unwrap().unwrap(), Exit::Removed);
    }

    #[test]
    fn data_dir_argument() {
        let args: Vec<String> = ["kinolune", SWITCH, "--data-dir", "/d"]
            .map(String::from)
            .to_vec();
        assert_eq!(arg_value(&args, "--data-dir"), Some(PathBuf::from("/d")));
        let args: Vec<String> = ["kinolune", SWITCH, "--data-dir=/e"]
            .map(String::from)
            .to_vec();
        assert_eq!(arg_value(&args, "--data-dir"), Some(PathBuf::from("/e")));
        assert_eq!(arg_value(&args[..2], "--data-dir"), None);
    }
}
