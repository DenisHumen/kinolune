// SPDX-License-Identifier: MPL-2.0

//! The core of the agent: one operation at a time on top of bootc (check,
//! download, apply, switch the channel, roll back), and the scheduler, which
//! never restarts the machine while it is in use.

mod error;
mod state;
mod status;

use std::path::PathBuf;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::Duration;

use async_trait::async_trait;
use jiff::Timestamp;
use serde::Serialize;
use tokio_util::sync::CancellationToken;
use tokio_util::task::TaskTracker;

pub use self::error::{Error, Other};
use self::state::{ApplyRecord, Inner, OpError, Outcome, Phase, older, older_in_channel};
use crate::bootc::{self, BootEntry, Host, ImageStatus};
use crate::log;
use crate::log::Log;
use crate::rollout::{Reason, Rollout};
use crate::settings::{AutoMode, Patch, Settings, Store, Window};
use crate::time;
use crate::varsnap::{self, VarSnap};
use crate::veto::Veto;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Kind {
    Check,
    Download,
    Apply,
    Switch,
    Rollback,
}

impl Kind {
    pub fn name(self) -> &'static str {
        match self {
            Kind::Check => "check",
            Kind::Download => "download",
            Kind::Apply => "apply",
            Kind::Switch => "switch",
            Kind::Rollback => "rollback",
        }
    }
}

/// A running operation.
#[derive(Clone, Debug, Serialize)]
pub struct Operation {
    pub kind: Kind,
    #[serde(with = "time::local")]
    pub started_at: Timestamp,
    /// Started by the scheduler.
    pub auto: bool,
}

/// The machine under the agent.
#[async_trait]
pub trait Machine: Send + Sync {
    async fn reboot(&self, cancel: &CancellationToken) -> Result<(), String>;

    /// The booted deployment passed its health checks (boot-complete.target).
    async fn healthy(&self, cancel: &CancellationToken) -> bool;
}

pub struct Config {
    /// Holds settings.json and state.json (/var/lib/alpha/updated).
    pub state_dir: PathBuf,
    /// The automatic mode until a person chooses one.
    pub default_auto: AutoMode,
    /// Time between automatic checks.
    pub check_interval: Duration,
    /// Used for a change of the channel when the booted deployment has no
    /// image reference (ALPHA_IMAGE_REPO of the image).
    pub default_repo: String,
    /// Shown in the status (ALPHA_OS_VERSION).
    pub os_version: String,
    pub log: Log,
    /// Takes a snapshot of /var before an update (DIST-010); `None`: none.
    pub var_snap: Option<Box<dyn VarSnap>>,
    /// Gates automatic updates (DIST-012); `None`: every update is installed
    /// as soon as it is found.
    pub rollout: Option<Box<dyn Rollout>>,
    pub veto: Box<dyn Veto>,
    pub machine: Box<dyn Machine>,
    pub now: fn() -> Timestamp,
    /// Ends the background operations.
    pub cancel: CancellationToken,
}

/// The pause after a failed automatic operation.
const RETRY_AFTER: Duration = Duration::from_secs(30 * 60);

pub struct Agent {
    cfg: Config,
    bootc: bootc::Client,
    store: Store,
    inner: Mutex<Inner>,
    tasks: TaskTracker,
}

impl Agent {
    /// Loads the settings and the state from `cfg.state_dir`.
    pub fn new(cfg: Config, bootc: bootc::Client) -> Arc<Agent> {
        let store = Store {
            path: cfg.state_dir.join("settings.json"),
            auto: cfg.default_auto,
        };
        let inner = Inner::load(&cfg.state_dir, &store, cfg.log.clone());
        let tasks = TaskTracker::new();
        tasks.close(); // wait() ends when nothing runs; new tasks are still taken
        Arc::new(Agent {
            cfg,
            bootc,
            store,
            inner: Mutex::new(inner),
            tasks,
        })
    }

    /// Compares the last applied update with what actually booted.
    pub async fn start(&self) {
        self.load_var().await;
        if let Some(last) = self
            .lock()
            .var
            .as_ref()
            .and_then(|v| v.last_restore.as_ref())
        {
            log!(
                self.cfg.log,
                Info,
                "last /var restore",
                "snapshot" = last.snapshot,
                "at" = last.at,
                "update_that_did_not_hold" = last.version
            );
        }
        if let Some(h) = self.refresh(&self.cfg.cancel).await {
            let mut inner = self.lock();
            inner.follow_installed_channel(&h);
            inner.reconcile(&h);
        }
    }

    /// Returns when no background operation runs.
    pub async fn wait(&self) {
        self.tasks.wait().await;
    }

    fn lock(&self) -> MutexGuard<'_, Inner> {
        self.inner.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn now(&self) -> Timestamp {
        (self.cfg.now)()
    }

    // --- /var ------------------------------------------------------------

    async fn load_var(&self) {
        let Some(snaps) = &self.cfg.var_snap else {
            return;
        };
        let state = snaps.state(&self.cfg.cancel).await;
        if let Err(e @ varsnap::Error::Failed(_)) = &state {
            log!(
                self.cfg.log,
                Warn,
                "cannot read /var snapshots",
                "err" = e.to_string()
            );
        }
        self.lock().var = state.ok();
    }

    /// Drops the marker of /var once the update booted and is healthy.
    async fn confirm_var(&self, h: &Host) {
        let Some(snaps) = &self.cfg.var_snap else {
            return;
        };
        let Some(pending) = self.lock().var.as_ref().and_then(|v| v.pending.clone()) else {
            return;
        };
        let booted = h.booted.checksum();
        if booted.is_empty()
            || booted != pending.to_checksum
            || !self.cfg.machine.healthy(&self.cfg.cancel).await
        {
            return;
        }
        if let Err(e) = snaps.confirm(&self.cfg.cancel).await {
            log!(
                self.cfg.log,
                Warn,
                "cannot drop the /var snapshot marker",
                "err" = e.to_string()
            );
            return;
        }
        log!(
            self.cfg.log,
            Info,
            "update is healthy, /var is kept",
            "version" = pending.to_version,
            "snapshot" = pending.snapshot
        );
        self.load_var().await;
    }

    /// The snapshot is taken and the update is not: this start of the machine
    /// is not a try of it.
    async fn take_mark_back(&self) {
        let Some(snaps) = &self.cfg.var_snap else {
            return;
        };
        if let Err(e) = snaps.confirm(&self.cfg.cancel).await {
            log!(
                self.cfg.log,
                Warn,
                "the mark of the update stays",
                "err" = e.to_string()
            );
        }
        self.load_var().await;
    }

    /// Takes the snapshot of /var right before the restart into `staged`;
    /// returns its name, "" when there is none to take.
    async fn snapshot_var(&self, h: &Host, staged: &BootEntry) -> Result<String, Error> {
        let Some(snaps) = &self.cfg.var_snap else {
            return Ok(String::new());
        };
        if h.booted.checksum().is_empty() || staged.checksum().is_empty() {
            log!(
                self.cfg.log,
                Warn,
                "bootc status has no ostree checksums, /var snapshot skipped"
            );
            return Ok(String::new());
        }
        let update = varsnap::Update {
            from_checksum: h.booted.checksum().into(),
            from_version: h.booted.version().into(),
            to_checksum: staged.checksum().into(),
            to_digest: staged.digest().into(),
            to_version: staged.version().into(),
        };
        match snaps.prepare(&self.cfg.cancel, update).await {
            Ok(name) => {
                self.load_var().await;
                Ok(name)
            }
            Err(e @ varsnap::Error::NoLayout(_)) => {
                let err = e.to_string();
                log!(
                    self.cfg.log,
                    Warn,
                    "no @var subvolume, update without a /var snapshot",
                    "err" = err
                );
                Ok(String::new())
            }
            Err(e) => Err(Error::Failed(format!(
                "snapshot of /var before the update: {e}"
            ))),
        }
    }

    // --- bootc and operations ----------------------------------------------

    /// Asks bootc for the status and remembers it; `None` when it failed.
    async fn refresh(&self, cancel: &CancellationToken) -> Option<Arc<Host>> {
        let answer = self.bootc.status(cancel).await;
        let mut inner = self.lock();
        match answer {
            Ok(h) => {
                let h = Arc::new(h);
                inner.host = Some(h.clone());
                inner.host_error.clear();
                Some(h)
            }
            Err(e) => {
                inner.host_error = e.to_string();
                log!(
                    self.cfg.log,
                    Error,
                    "bootc status failed",
                    "err" = inner.host_error
                );
                None
            }
        }
    }

    async fn host(&self) -> Result<Host, Error> {
        Ok(self.bootc.status(&self.cfg.cancel).await?)
    }

    /// Marks an operation as running; `Busy` when another one runs.
    fn begin(&self, kind: Kind, auto: bool) -> Result<Operation, Error> {
        let mut inner = self.lock();
        if let Some(running) = &inner.op {
            return Err(Error::Busy(running.clone()));
        }
        let op = Operation {
            kind,
            started_at: self.now(),
            auto,
        };
        inner.op = Some(op.clone());
        drop(inner);
        log!(
            self.cfg.log,
            Info,
            "operation started",
            "op" = kind,
            "auto" = auto
        );
        Ok(op)
    }

    /// Does the work of a marked operation and records how it went.
    async fn carry_out(
        &self,
        op: &Operation,
        work: impl Future<Output = Result<(), Error>>,
    ) -> Result<(), Error> {
        let result = work.await;
        self.refresh(&self.cfg.cancel).await;
        let now = self.now();
        let duration =
            i64::try_from(now.duration_since(op.started_at).as_nanos()).unwrap_or_default();
        let mut inner = self.lock();
        inner.op = None;
        match &result {
            Ok(()) => {
                if inner
                    .st
                    .last_error
                    .as_ref()
                    .is_some_and(|e| e.op == op.kind.name())
                {
                    inner.st.last_error = None;
                }
                inner.failed_at.remove(&op.kind);
                log!(
                    self.cfg.log,
                    Info,
                    "operation done",
                    "op" = op.kind,
                    "auto" = op.auto,
                    "duration" = duration
                );
            }
            Err(e) => {
                inner.st.last_error = Some(OpError::new(op.kind, e, now));
                if op.auto {
                    inner.failed_at.insert(op.kind, now);
                }
                log!(
                    self.cfg.log,
                    Error,
                    "operation failed",
                    "op" = op.kind,
                    "auto" = op.auto,
                    "duration" = duration,
                    "err" = e.to_string()
                );
            }
        }
        inner.save();
        result
    }

    /// An operation of the scheduler: it waits for the end.
    async fn run_auto(
        &self,
        kind: Kind,
        work: impl Future<Output = Result<(), Error>>,
    ) -> Result<(), Error> {
        let op = self.begin(kind, true)?;
        self.carry_out(&op, work).await
    }

    /// An operation a person asked for: it goes on in the background.
    fn spawn<W, F>(self: &Arc<Self>, kind: Kind, work: W) -> Result<Operation, Error>
    where
        W: FnOnce(Arc<Self>) -> F + Send + 'static,
        F: Future<Output = Result<(), Error>> + Send,
    {
        let op = self.begin(kind, false)?;
        let (agent, running) = (self.clone(), op.clone());
        self.tasks.spawn(async move {
            let _ = agent.carry_out(&running, work(agent.clone())).await;
        });
        Ok(op)
    }

    async fn do_check(&self) -> Result<(), Error> {
        self.lock().st.last_attempt = Some(self.now());
        self.bootc.check(&self.cfg.cancel).await?;
        {
            let mut inner = self.lock();
            inner.st.last_check = Some(self.now());
            inner.gone.clear();
            inner.undelivered.clear();
        }
        let log = &self.cfg.log;
        if let Ok(h) = self.host().await {
            match h.available() {
                Some(i) if older(&h, i) => log!(
                    log,
                    Warn,
                    "the channel holds an older build, staying on this one",
                    "channel_version" = i.version,
                    "digest" = i.image_digest,
                    "built" = i.timestamp
                ),
                Some(i) => log!(
                    log,
                    Info,
                    "update available",
                    "version" = i.version,
                    "digest" = i.image_digest
                ),
                None => log!(log, Info, "no update available"),
            }
        }
        Ok(())
    }

    fn newer(&self, h: &Host) -> Option<ImageStatus> {
        self.lock().newer(h).cloned()
    }

    async fn do_download(&self) -> Result<(), Error> {
        let mut h = self.host().await?;
        let mut want = self.newer(&h);
        if want.is_none() {
            if h.staged.is_some() {
                return Ok(()); // downloaded or staged, nothing newer to take its place
            }
            self.do_check().await?;
            h = self.host().await?;
            want = self.newer(&h);
        }
        self.fetch(&h, &want.ok_or(Error::NoUpdate)?)
            .await
            .map(drop)
    }

    /// Downloads `want`, the version newer than `h` has, behind the lock: no
    /// restart installs anything until it is unlocked. Returns what waits now,
    /// which is another version when the tag has moved meanwhile, and the old
    /// one (or none) when the registry took `want` back.
    async fn fetch(&self, h: &Host, want: &ImageStatus) -> Result<Option<BootEntry>, Error> {
        let old = h.staged_digest();
        if let Err(e) = self.bootc.download(&self.cfg.cancel).await {
            self.lock().undelivered.clone_from(&want.image_digest);
            return Err(e.into());
        }
        let h = self.host().await?;
        let got = h.staged_digest();
        {
            let mut inner = self.lock();
            inner.st.downloaded = got.to_owned();
            inner.undelivered.clear();
            if got == old {
                inner.gone.clone_from(&want.image_digest);
            }
            if let Some(image) = h.staged.as_ref().and_then(|s| s.image.as_ref())
                && inner.refused_older(&h, image)
            {
                // The tag moved back between the check and the download. It is
                // locked: a restart does not install it.
                return Err(Error::Version(Other::Older, image.version.clone()));
            }
        }
        if got == old {
            log!(
                self.cfg.log,
                Warn,
                "the registry no longer has this version",
                "digest" = want.image_digest,
                "staged" = got
            );
        } else {
            log!(
                self.cfg.log,
                Info,
                "update downloaded",
                "digest" = got,
                "instead_of" = old
            );
        }
        Ok(h.staged)
    }

    /// Makes the update the next boot and restarts the machine.
    async fn do_apply(&self, auto: bool) -> Result<(), Error> {
        let h = self.host().await?;
        let phase = self.lock().phase(&h);
        match phase {
            // It is here. A downloaded one stays locked until there is a
            // snapshot.
            Phase::Downloaded | Phase::Staged => {}
            Phase::Available => self.fetch_chosen(&h, auto).await?,
            Phase::UpToDate => {
                self.do_check().await?;
                self.fetch_chosen(&self.host().await?, auto).await?;
            }
            Phase::RollbackQueued | Phase::Unknown => {
                let state = serde_json::json!(phase);
                let state = state.as_str().unwrap_or_default();
                return Err(Error::Invalid(format!("update state is {state}")));
            }
        }
        let h = self.host().await?;
        let Some(staged) = &h.staged else {
            return Err(Error::Failed("bootc did not stage a deployment".into()));
        };
        // The last look right before the restart: a film may have started
        // during the download.
        if auto && let Some(reason) = self.in_use().await {
            log!(
                self.cfg.log,
                Info,
                "reboot postponed: the machine is in use",
                "reason" = reason
            );
            return Ok(()); // the next step in the window tries again
        }
        // Written before the snapshot, so that it is in it. When the update
        // does not hold, /var goes back to that snapshot and state.json with
        // it: a note made later would be gone, and the same version, or a
        // request «in the window», would be installed again and again
        // (BUG-392).
        let (before, locked) = {
            let mut inner = self.lock();
            let before = (inner.st.clone(), inner.locked(staged));
            inner.forget_request();
            inner.st.downloaded.clear();
            // From here on a way back is not the button of last time (BUG-937).
            inner.st.left_by_hand.clear();
            inner.st.last_apply = Some(ApplyRecord {
                digest: staged.digest().into(),
                version: staged.version().into(),
                at: self.now(),
                from: h.booted.digest().into(),
                result: Outcome::Pending,
                var_snapshot: String::new(),
            });
            inner.save();
            before
        };
        let snapshot = match self.snapshot_var(&h, staged).await {
            Ok(name) => name,
            Err(e) => {
                self.lock().not_applied(before);
                return Err(e); // nothing restarts without the snapshot
            }
        };
        {
            let mut inner = self.lock();
            if let Some(record) = &mut inner.st.last_apply {
                record.var_snapshot.clone_from(&snapshot);
            }
            inner.save();
        }
        // The last step: any restart installs an unlocked version, also one
        // that somebody asks for while there is no snapshot yet (BUG-892).
        if locked && let Err(e) = self.bootc.unlock(&self.cfg.cancel).await {
            if !snapshot.is_empty() {
                self.take_mark_back().await;
            }
            self.lock().not_applied(before);
            return Err(e.into());
        }
        log!(
            self.cfg.log,
            Info,
            "rebooting into the update",
            "digest" = staged.digest(),
            "version" = staged.version(),
            "auto" = auto
        );
        self.cfg
            .machine
            .reboot(&self.cfg.cancel)
            .await
            .map_err(Error::Failed)
    }

    /// Downloads the version an apply is about, and only that one.
    ///
    /// Not a plain `bootc upgrade`: when the registry has nothing newer than
    /// the version that waits here, that unlocks it, and the next restart
    /// installs what nobody agreed to.
    async fn fetch_chosen(&self, h: &Host, auto: bool) -> Result<(), Error> {
        let Some(want) = self.newer(h) else {
            return Err(match older_in_channel(h) {
                Some(old) => Error::Version(Other::Older, old.version.clone()),
                None => Error::NoUpdate,
            });
        };
        let got = match self.fetch(h, &want).await {
            Ok(got) => got.unwrap_or_default(),
            Err(e) => {
                let mut inner = self.lock();
                // «Install now» was pressed for the version asked for in the
                // window. The press took the place of that request, so the
                // version that is here already can be offered.
                if !auto && h.staged.is_some() && inner.st.pending_digest == want.image_digest {
                    inner.forget_request();
                }
                return Err(e);
            }
        };
        if got.digest() == want.image_digest {
            Ok(())
        } else if got.digest() == h.staged_digest() {
            Err(Error::Version(Other::Withdrawn, want.version))
        } else {
            Err(Error::Version(Other::Replaced, got.version().into()))
        }
    }

    // --- what a person asks for --------------------------------------------

    /// Starts `bootc upgrade --check`.
    pub fn check(self: &Arc<Self>) -> Result<Operation, Error> {
        self.spawn(Kind::Check, |a| async move { a.do_check().await })
    }

    /// Starts `bootc upgrade --download-only`.
    pub fn download(self: &Arc<Self>) -> Result<Operation, Error> {
        self.spawn(Kind::Download, |a| async move { a.do_download().await })
    }

    /// "now" (or "") installs and restarts at once: what a person asks for is
    /// not vetoed. "maintenance" marks the update for the next window, and no
    /// operation starts.
    pub async fn apply(self: &Arc<Self>, when: &str) -> Result<Option<Operation>, Error> {
        match when {
            "" | "now" => {
                if self.halted().await {
                    return Err(Error::Halted);
                }
                self.spawn(Kind::Apply, |a| async move { a.do_apply(false).await })
                    .map(Some)
            }
            "maintenance" => {
                let mut inner = self.lock();
                inner.st.pending_apply = true;
                inner.st.pending_digest.clear(); // an older request chooses nothing now
                let offered = inner.host.as_deref().and_then(|h| inner.offered(h));
                let digest = offered.map(|i| i.image_digest.clone()).unwrap_or_default();
                inner.st.pending_digest = digest;
                inner.save();
                log!(
                    self.cfg.log,
                    Info,
                    "update will be applied in the maintenance window"
                );
                Ok(None)
            }
            _ => Err(Error::Invalid(
                "when must be \"now\" or \"maintenance\"".into(),
            )),
        }
    }

    /// A person wants the build of the channel although it is older than the
    /// running one. Without such a build nothing changes.
    pub async fn allow_older(&self) -> Result<(), Error> {
        let h = self
            .refresh(&self.cfg.cancel)
            .await
            .ok_or(Error::NoUpdate)?;
        let old = older_in_channel(&h).ok_or(Error::NoUpdate)?;
        let mut inner = self.lock();
        inner.st.older_asked.clone_from(&old.image_digest);
        inner.save();
        log!(
            self.cfg.log,
            Warn,
            "a person asked for the older build of the channel",
            "version" = old.version,
            "digest" = old.image_digest
        );
        Ok(())
    }

    /// The update an explicit apply would install has its rollout stopped. A
    /// failed status or manifest does not stop the person.
    async fn halted(&self) -> bool {
        if self.cfg.rollout.is_none() {
            return false;
        }
        let Some(h) = self.refresh(&self.cfg.cancel).await else {
            return false;
        };
        let (digest, channel) = {
            let inner = self.lock();
            let Some(offered) = inner.offered(&h) else {
                return false;
            };
            (offered.image_digest.clone(), inner.settings.channel.clone())
        };
        !self.released(&channel, &digest, true).await
    }

    /// Drops a request «install in the window».
    pub fn cancel_pending(&self) {
        let mut inner = self.lock();
        inner.forget_request();
        inner.save();
    }

    /// Queues the previous deployment for the next boot and, with `reboot`,
    /// restarts into it.
    pub fn rollback(self: &Arc<Self>, reboot: bool) -> Result<Operation, Error> {
        self.spawn(Kind::Rollback, move |a| async move {
            let h = a.host().await?;
            if !h.rollback_queued {
                let previous = h.rollback.as_ref().ok_or(Error::NoRollback)?;
                a.bootc.rollback(&a.cfg.cancel).await?;
                log!(a.cfg.log, Info, "rollback queued", "to" = previous.digest());
            }
            {
                let mut inner = a.lock();
                inner.forget_request();
                inner.st.downloaded.clear();
                inner.st.left_by_hand = h.booted.digest().into();
                inner.save();
            }
            if reboot {
                log!(a.cfg.log, Info, "rebooting into the previous deployment");
                a.cfg
                    .machine
                    .reboot(&a.cfg.cancel)
                    .await
                    .map_err(Error::Failed)?;
            }
            Ok(())
        })
    }

    pub fn settings(&self) -> Settings {
        self.lock().settings.clone()
    }

    /// Checks and stores a change. Another channel starts `bootc switch`.
    pub fn set_settings(
        self: &Arc<Self>,
        patch: &Patch,
    ) -> Result<(Settings, Option<Operation>), Error> {
        let (before, next, image) = {
            let mut inner = self.lock();
            let next = inner.settings.with(patch).map_err(Error::Invalid)?;
            let image = patch
                .channel
                .as_ref()
                .and_then(|c| inner.channel_image(c, &self.cfg.default_repo));
            if let (Some(_), Some(running)) = (&image, &inner.op) {
                return Err(Error::Busy(running.clone()));
            }
            self.store
                .save(&next)
                .map_err(|e| Error::Failed(e.to_string()))?;
            inner.have_settings = true;
            (
                std::mem::replace(&mut inner.settings, next.clone()),
                next,
                image,
            )
        };
        log!(
            self.cfg.log,
            Info,
            "settings changed",
            "channel" = next.channel,
            "auto" = next.auto,
            "window" = next.window
        );
        let Some(image) = image else {
            return Ok((next, None));
        };
        let to = next.channel.clone();
        let op = self.spawn(Kind::Switch, move |a| async move {
            log!(a.cfg.log, Info, "switching channel", "image" = image);
            if let Err(e) = a.bootc.switch(&a.cfg.cancel, &image).await {
                a.back_to_channel(&to, before.channel);
                return Err(if e.no_such_image() {
                    Error::Version(Other::Empty, to)
                } else {
                    e.into()
                });
            }
            let mut inner = a.lock();
            inner.st.downloaded.clear();
            inner.st.pending_digest.clear(); // «in the window» now means the new channel
            Ok(())
        })?;
        Ok((next, Some(op)))
    }

    /// Takes back the choice of a channel the system could not go to: what the
    /// settings say is what the system follows (BUG-776).
    fn back_to_channel(&self, from: &str, to: String) {
        let mut inner = self.lock();
        if inner.settings.channel != from {
            return; // changed again meanwhile
        }
        let next = Settings {
            channel: to,
            ..inner.settings.clone()
        };
        match self.store.save(&next) {
            Ok(()) => inner.settings = next,
            Err(e) => {
                log!(
                    self.cfg.log,
                    Warn,
                    "the channel in the settings could not be set back",
                    "err" = e.to_string()
                );
            }
        }
    }

    // --- scheduler -----------------------------------------------------------

    /// Steps every `every` until the agent stops, after a first `delay`.
    pub async fn run(&self, delay: Duration, every: Duration) {
        let mut pause = delay;
        while self
            .cfg
            .cancel
            .run_until_cancelled(tokio::time::sleep(pause))
            .await
            .is_some()
        {
            self.tick(self.now()).await;
            pause = every;
        }
    }

    /// One step: the periodic check, the download in the background, the
    /// installation in the maintenance window.
    async fn tick(&self, now: Timestamp) {
        let (settings, last_check, last_attempt) = {
            let inner = self.lock();
            if inner.op.is_some() {
                return;
            }
            (
                inner.settings.clone(),
                inner.st.last_check,
                inner.st.last_attempt,
            )
        };
        if passed(now, last_check, self.cfg.check_interval)
            && passed(now, last_attempt, RETRY_AFTER)
        {
            let _ = self.run_auto(Kind::Check, self.do_check()).await;
        }

        let Some(mut h) = self.refresh(&self.cfg.cancel).await else {
            return;
        };
        self.confirm_var(&h).await;
        let (next, wanted) = {
            let mut inner = self.lock();
            inner.bind_request(&h, self.now());
            let next = inner.newer(&h).map(|i| i.image_digest.clone());
            let itself = settings.auto != AutoMode::Off && inner.by_itself(&h, inner.newer(&h));
            (
                next,
                Wanted {
                    itself,
                    asked: inner.st.pending_apply,
                },
            )
        };
        // Also with an older version downloaded: the newer one takes its place.
        if let Some(digest) = next
            && !h.rollback_queued
            && wanted.any()
            && self.may_retry(Kind::Download, now)
            && self
                .released(&settings.channel, &digest, wanted.asked)
                .await
        {
            if self
                .run_auto(Kind::Download, self.do_download())
                .await
                .is_err()
            {
                return;
            }
            let Some(after) = self.refresh(&self.cfg.cancel).await else {
                return;
            };
            h = after;
        }

        // The decision above may have stopped the version that waits, and the
        // download may have brought another one than was asked for.
        let (phase, wanted) = {
            let mut inner = self.lock();
            inner.bind_request(&h, self.now());
            let staged = h.staged.as_ref().and_then(|s| s.image.as_ref());
            let itself = settings.auto == AutoMode::Install && inner.by_itself(&h, staged);
            (
                inner.phase(&h),
                Wanted {
                    itself,
                    asked: inner.st.pending_apply,
                },
            )
        };
        if !wanted.any() || !matches!(phase, Phase::Downloaded | Phase::Staged) {
            return;
        }
        // The manifest may have halted it since the download; a downloaded
        // update also waits for its share. A staged one was let through before
        // (or the person staged it): only a halt stops it.
        let let_through = wanted.asked || phase == Phase::Staged;
        if !self
            .released(&settings.channel, h.staged_digest(), let_through)
            .await
        {
            return;
        }
        if !Window::parse(&settings.window)
            .is_ok_and(|w| w.contains(&now.to_zoned_datetime(time::zone())))
        {
            return;
        }
        if let Some(reason) = self.in_use().await {
            let mut inner = self.lock();
            if passed(now, inner.last_postpone, Duration::from_secs(15 * 60)) {
                inner.last_postpone = Some(now);
                log!(
                    self.cfg.log,
                    Info,
                    "update postponed: the machine is in use",
                    "reason" = reason
                );
            }
            return;
        }
        if self.may_retry(Kind::Apply, now) {
            let _ = self.run_auto(Kind::Apply, self.do_apply(true)).await;
        }
    }

    fn may_retry(&self, kind: Kind, now: Timestamp) -> bool {
        passed(now, self.lock().failed_at.get(&kind).copied(), RETRY_AFTER)
    }

    /// Asks the rollout whether the update `digest` is for this device now.
    /// When a person asked for it, only a halt says no.
    async fn released(&self, channel: &str, digest: &str, asked: bool) -> bool {
        let Some(rollout) = &self.cfg.rollout else {
            return true;
        };
        if digest.is_empty() {
            return true;
        }
        let d = rollout.decide(channel, digest).await;
        let halted = d.reason == Some(Reason::Halted);
        let before = {
            let mut inner = self.lock();
            if !d.digest.is_empty() {
                if halted {
                    inner.st.halted.clone_from(&d.digest);
                } else if inner.st.halted == d.digest {
                    inner.st.halted.clear(); // the same release goes on
                }
            }
            inner.last_rollout.replace(d.clone())
        };
        let ok = d.allowed || (asked && !halted);
        if before
            .is_none_or(|b| (b.reason, b.percent, b.allowed) != (d.reason, d.percent, d.allowed))
        {
            if ok {
                log!(
                    self.cfg.log,
                    Info,
                    "update released for this device",
                    "digest" = digest,
                    "cohort" = d.cohort,
                    "percent" = d.percent,
                    "by_user" = asked && !d.allowed
                );
            } else {
                log!(
                    self.cfg.log,
                    Info,
                    "update held by the rollout",
                    "digest" = digest,
                    "reason" = d.reason,
                    "cohort" = d.cohort,
                    "percent" = d.percent,
                    "note" = d.note,
                    "err" = d.error
                );
            }
        }
        ok
    }

    /// Why the machine must not restart by itself now. No answer counts as in
    /// use: never restart blindly.
    async fn in_use(&self) -> Option<String> {
        self.cfg
            .veto
            .busy(&self.cfg.cancel)
            .await
            .unwrap_or_else(|e| {
                log!(
                    self.cfg.log,
                    Warn,
                    "cannot ask the media server about playback, postponing",
                    "err" = e
                );
                Some(format!("media server did not answer: {e}"))
            })
    }
}

/// Who wants the update.
struct Wanted {
    /// The automatic mode, and the version is fit for it.
    itself: bool,
    /// A person, in the window.
    asked: bool,
}

impl Wanted {
    fn any(&self) -> bool {
        self.itself || self.asked
    }
}

/// Whether `pause` has passed since `since`. Yes as well when that lies in the
/// future: the clock was set back, and nobody knows how long ago it was.
fn passed(now: Timestamp, since: Option<Timestamp>, pause: Duration) -> bool {
    since.is_none_or(|since| {
        Duration::try_from(now.duration_since(since)).is_ok_and(|d| d >= pause) || since > now
    })
}

#[cfg(test)]
mod tests;
