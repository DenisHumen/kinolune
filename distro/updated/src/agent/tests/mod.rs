// SPDX-License-Identifier: MPL-2.0

//! The agent on a fake bootc, with a clock, a media server, a rollout and a
//! /var that the tests set.

mod newer;
mod older;
mod operations;
mod rollout;
mod scheduler;
mod var;

use std::cell::Cell;
use std::collections::VecDeque;
use std::fs;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering::SeqCst};

use jiff::SignedDuration;
use jiff::civil::date;
use tempfile::TempDir;

use super::status::Status;
use super::*;
use crate::log::Format;
use crate::log::tests::Buffer;
use crate::rollout::{Decision, Manifest};
use crate::testing::fakebootc::{FakeBootc, Image, image};

const REF: &str = "ghcr.io/denishumen/alpha-os:stable";
const BETA: &str = "ghcr.io/denishumen/alpha-os:beta";

const V1: Image = image("sha256:v1", "45.20261101.1");
const V2: Image = image("sha256:v2", "45.20261120.1");
const V3: Image = image("sha256:v3", "45.20261122.1");
const V4: Image = image("sha256:v4", "45.20261124.1");

const CHECK: &str = "upgrade --check";
const DOWNLOAD: &str = "upgrade --download-only";
const UNLOCK: &str = "upgrade --from-downloaded";

thread_local!(static NOW: Cell<Timestamp> = Cell::new(day(14, 0)));

fn on(day: jiff::civil::Date, h: i8, m: i8) -> Timestamp {
    day.at(h, m, 0, 0)
        .to_zoned_datetime(TimeZone::system())
        .unwrap()
        .timestamp()
}

/// 2026-11-25 hh:mm, and the same time of the days after it.
fn day(h: i8, m: i8) -> Timestamp {
    on(date(2026, 11, 25), h, m)
}

fn next_day(h: i8, m: i8) -> Timestamp {
    on(date(2026, 11, 26), h, m)
}

fn minutes(n: i64) -> SignedDuration {
    SignedDuration::from_mins(n)
}

/// What the machine does when it restarts.
#[derive(Clone, Copy, PartialEq)]
enum Restart {
    Boots,
    /// The new version fails its checks and the old one comes back.
    ComesBack,
    PowerCut,
}

struct FakeMachine {
    fb: Arc<FakeBootc>,
    reboots: AtomicUsize,
    then: Mutex<Restart>,
    healthy: AtomicBool,
    /// Set by a restart that takes /var back.
    var_goes_back: AtomicBool,
}

#[async_trait]
impl Machine for Arc<FakeMachine> {
    async fn reboot(&self, _: &CancellationToken) -> Result<(), String> {
        self.reboots.fetch_add(1, SeqCst);
        match *self.then.lock().unwrap() {
            Restart::Boots => self.fb.boot(),
            Restart::ComesBack => {
                self.fb.greenboot_rollback();
                self.var_goes_back.store(true, SeqCst);
            }
            Restart::PowerCut => self.fb.power_cut(),
        }
        Ok(())
    }

    async fn healthy(&self, _: &CancellationToken) -> bool {
        self.healthy.load(SeqCst)
    }
}

const FREE: Result<Option<&str>, &str> = Ok(None);
const WATCHING: Result<Option<&str>, &str> = Ok(Some("someone is watching"));

/// Answers from a list; the last answer repeats.
#[derive(Default)]
struct FakeVeto(Mutex<VecDeque<Result<Option<&'static str>, &'static str>>>);

impl FakeVeto {
    fn set(&self, answers: &[Result<Option<&'static str>, &'static str>]) {
        *self.0.lock().unwrap() = answers.iter().copied().collect();
    }
}

#[async_trait]
impl Veto for Arc<FakeVeto> {
    async fn busy(&self, _: &CancellationToken) -> Result<Option<String>, String> {
        let mut answers = self.0.lock().unwrap();
        let answer = if answers.len() > 1 {
            answers.pop_front()
        } else {
            answers.front().copied()
        };
        answer
            .unwrap_or(FREE)
            .map(|r| r.map(str::to_owned))
            .map_err(str::to_owned)
    }
}

/// Answers from a manifest the test changes.
struct FakeRollout {
    manifest: Mutex<Option<Manifest>>,
    machine: String,
}

impl FakeRollout {
    fn set(&self, img: Image, percent: i64, halt: bool) {
        let m = crate::rollout::tests::manifest(img.digest, percent, halt);
        *self.manifest.lock().unwrap() = Some(m);
    }
}

#[async_trait]
impl Rollout for Arc<FakeRollout> {
    async fn decide(&self, channel: &str, digest: &str) -> Decision {
        assert_eq!(channel, "stable");
        match &*self.manifest.lock().unwrap() {
            Some(m) => m.decide(&self.machine, digest),
            None => Decision::no_manifest(&self.machine, digest, String::new()),
        }
    }
}

/// Snapshots of /var, with the state of the agent inside like on a device.
#[derive(Default)]
struct FakeVar {
    st: Mutex<varsnap::State>,
    prepared: Mutex<Vec<varsnap::Update>>,
    confirms: AtomicUsize,
    fails: Mutex<Option<fn() -> varsnap::Error>>,
    state_file: PathBuf,
    saved: Mutex<Vec<u8>>,
}

#[async_trait]
impl VarSnap for Arc<FakeVar> {
    async fn prepare(
        &self,
        _: &CancellationToken,
        update: varsnap::Update,
    ) -> Result<String, varsnap::Error> {
        if let Some(fails) = *self.fails.lock().unwrap() {
            return Err(fails());
        }
        let mut prepared = self.prepared.lock().unwrap();
        prepared.push(update.clone());
        let snapshot = format!("snap-{}", prepared.len());
        *self.saved.lock().unwrap() = fs::read(&self.state_file).unwrap();
        self.st.lock().unwrap().pending = Some(varsnap::Pending {
            snapshot: snapshot.clone(),
            created: Timestamp::now(),
            update,
            to_booted: false,
        });
        Ok(snapshot)
    }

    async fn confirm(&self, _: &CancellationToken) -> Result<(), varsnap::Error> {
        self.confirms.fetch_add(1, SeqCst);
        self.st.lock().unwrap().pending = None;
        Ok(())
    }

    async fn state(&self, _: &CancellationToken) -> Result<varsnap::State, varsnap::Error> {
        match self.fails.lock().unwrap().map(|fails| fails()) {
            Some(e @ varsnap::Error::NoLayout(_)) => Err(e),
            _ => Ok(self.st.lock().unwrap().clone()),
        }
    }
}

impl FakeVar {
    /// alpha-var-restore.service: it runs before the new agent starts. Not at
    /// the restart itself: the old agent still writes its state then.
    fn go_back(&self) {
        fs::write(&self.state_file, &*self.saved.lock().unwrap()).unwrap();
        let mut st = self.st.lock().unwrap();
        let p = st.pending.take().unwrap();
        st.last_restore = Some(varsnap::Restore {
            at: Timestamp::now(),
            snapshot: p.snapshot,
            replaced: String::new(),
            version: p.update.to_version,
        });
    }
}

struct Env {
    dir: TempDir,
    fb: Arc<FakeBootc>,
    machine: Arc<FakeMachine>,
    veto: Arc<FakeVeto>,
    rollout: Option<Arc<FakeRollout>>,
    var: Option<Arc<FakeVar>>,
    default_auto: AutoMode,
    log: Buffer,
    a: Arc<Agent>,
}

impl Env {
    async fn new() -> Env {
        Env::booted_into(REF).await
    }

    async fn booted_into(reference: &str) -> Env {
        NOW.set(day(14, 0));
        let fb = Arc::new(FakeBootc::new(reference, V1));
        let machine = Arc::new(FakeMachine {
            fb: fb.clone(),
            reboots: AtomicUsize::new(0),
            then: Mutex::new(Restart::Boots),
            healthy: AtomicBool::new(false),
            var_goes_back: AtomicBool::new(false),
        });
        let (dir, veto, log) = (
            tempfile::tempdir().unwrap(),
            Arc::new(FakeVeto::default()),
            Buffer::default(),
        );
        let config = config(&dir, &veto, &machine, &log);
        let a = Agent::new(config, client(&fb));
        let mut e = Env {
            dir,
            fb,
            machine,
            veto,
            rollout: None,
            var: None,
            default_auto: AutoMode::Install,
            log,
            a,
        };
        e.restart().await;
        e
    }

    /// With snapshots of /var.
    async fn with_var() -> Env {
        let mut e = Env::new().await;
        e.var = Some(Arc::new(FakeVar {
            state_file: e.dir.path().join("state.json"),
            ..Default::default()
        }));
        e.restart().await;
        e
    }

    /// With a rollout whose first half this device is in, or not.
    async fn with_rollout(inside: bool) -> Env {
        let mut e = Env::new().await;
        let machine = (0..)
            .map(|i| format!("machine-{i}"))
            .find(|id| (crate::rollout::cohort(id, V2.digest) < 50) == inside)
            .unwrap();
        e.rollout = Some(Arc::new(FakeRollout {
            manifest: Mutex::new(None),
            machine,
        }));
        e.restart().await;
        e
    }

    /// A new agent on the same state: the program or the machine restarted.
    async fn restart(&mut self) {
        if let Some(var) = &self.var
            && self.machine.var_goes_back.swap(false, SeqCst)
        {
            var.go_back();
        }
        let config = Config {
            default_auto: self.default_auto,
            var_snap: self.var.clone().map(|v| Box::new(v) as Box<dyn VarSnap>),
            rollout: self
                .rollout
                .clone()
                .map(|r| Box::new(r) as Box<dyn Rollout>),
            ..config(&self.dir, &self.veto, &self.machine, &self.log)
        };
        self.a = Agent::new(config, client(&self.fb));
        self.a.start().await;
    }

    fn rollout(&self) -> &FakeRollout {
        self.rollout.as_ref().unwrap()
    }
    fn var(&self) -> &FakeVar {
        self.var.as_ref().unwrap()
    }
    fn reboots(&self) -> usize {
        self.machine.reboots.load(SeqCst)
    }
    fn at_restart(&self, then: Restart) {
        *self.machine.then.lock().unwrap() = then;
    }

    async fn status(&self) -> Status {
        self.a.status(&CancellationToken::new()).await
    }
    async fn phase(&self) -> Phase {
        self.status().await.update.state
    }
    /// The operation, code and version of the last error.
    async fn last_error(&self) -> (String, String, String) {
        let e = self
            .status()
            .await
            .update
            .last_error
            .expect("no error is shown");
        (e.op, e.code, e.version)
    }

    async fn check(&self) {
        self.a.check().unwrap();
        self.a.wait().await;
    }
    async fn download(&self) {
        self.a.download().unwrap();
        self.a.wait().await;
    }
    /// Presses «install now» and waits for the end.
    async fn install_now(&self) {
        self.a.apply("now").await.unwrap();
        self.a.wait().await;
    }
    async fn install_in_the_window(&self) {
        assert!(
            self.a.apply("maintenance").await.unwrap().is_none(),
            "an operation started"
        );
    }
    async fn set(&self, patch: Patch) {
        self.a.set_settings(&patch).unwrap();
        self.a.wait().await;
    }
    async fn set_auto(&self, auto: &str) {
        self.set(Patch {
            auto: Some(auto.into()),
            ..Patch::default()
        })
        .await;
    }
    async fn tick(&self) {
        self.a.tick(NOW.get()).await;
    }
    async fn tick_at(&self, t: Timestamp) {
        NOW.set(t);
        self.tick().await;
    }

    /// Lets the scheduler work through the next `n` maintenance windows, one
    /// step a minute as on a device, with a check every evening. A restart of
    /// the machine starts the agent anew.
    async fn nights(&mut self, n: usize) {
        for _ in 0..n {
            let evening = on(
                NOW.get().to_zoned_datetime(TimeZone::system()).date(),
                21,
                0,
            );
            let night = (0..120).map(|m| evening + minutes(6 * 60 + m));
            for t in std::iter::once(evening).chain(night) {
                let before = self.reboots();
                self.tick_at(t).await;
                if self.reboots() != before {
                    self.restart().await;
                }
            }
        }
    }

    /// What is offered, in which phase, and what is staged ("" for nothing).
    async fn expect(&self, phase: Phase, offered: Image, staged: &str) {
        let st = self.status().await;
        let digest = |d: &Option<status::Deployment>| {
            d.as_ref().map(|d| d.digest.clone()).unwrap_or_default()
        };
        let got = (
            st.update.state,
            digest(&st.update.available),
            digest(&st.staged),
        );
        assert_eq!(got, (phase, offered.digest.to_owned(), staged.to_owned()));
    }
}

fn client(fb: &Arc<FakeBootc>) -> bootc::Client {
    bootc::Client {
        runner: fb.clone(),
        enforce_signature_policy: false,
    }
}

fn config(dir: &TempDir, veto: &Arc<FakeVeto>, machine: &Arc<FakeMachine>, log: &Buffer) -> Config {
    Config {
        state_dir: dir.path().into(),
        default_auto: AutoMode::Install,
        check_interval: Duration::from_secs(6 * 3600),
        default_repo: "ghcr.io/denishumen/alpha-os".into(),
        os_version: "45.1".into(),
        log: log.log(Format::Json),
        var_snap: None,
        rollout: None,
        veto: Box::new(veto.clone()),
        machine: Box::new(machine.clone()),
        now: || NOW.get(),
        cancel: CancellationToken::new(),
    }
}
