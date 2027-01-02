// SPDX-License-Identifier: MPL-2.0

//! What the agent remembers, and what follows from it: which version is
//! offered, which one waits, what the agent may install by itself. Nothing
//! here waits for anything; the caller holds the lock.

use std::collections::HashMap;
use std::io;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use jiff::Timestamp;
use serde::{Deserialize, Serialize};

use super::{Error, Kind, Operation, Other};
use crate::bootc::{BootEntry, Host, ImageStatus, split_reference};
use crate::log;
use crate::log::Log;
use crate::rollout::Decision;
use crate::settings::{CHANNELS, Settings, Store};
use crate::{json, time, varsnap};

/// state.json. Its form is shared with the versions of the agent before and
/// after this one: an update and a rollback read each other's file. A field
/// that is not there never costs the rest of it.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct State {
    #[serde(skip_serializing_if = "Option::is_none", with = "time::maybe_local")]
    pub last_check: Option<Timestamp>,
    #[serde(skip_serializing_if = "Option::is_none", with = "time::maybe_local")]
    pub last_attempt: Option<Timestamp>,
    /// The person asked to install in the next maintenance window.
    pub pending_apply: bool,
    /// The version that request was made for: another one is not installed in
    /// its name (BUG-380).
    #[serde(skip_serializing_if = "String::is_empty")]
    pub pending_digest: String,
    /// The digest whose rollout was last seen stopped. A version that waits
    /// here and was halted gives way to a newer one.
    #[serde(skip_serializing_if = "String::is_empty")]
    pub halted: String,
    /// The digests that were installed here and left again, by the health
    /// checks or by a person. The agent does not install them by itself; a
    /// person can (BUG-392).
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub failed: Vec<String>,
    /// The build a person chose although it is older than the running one
    /// (BUG-387).
    #[serde(skip_serializing_if = "String::is_empty")]
    pub older_asked: String,
    /// The digest staged with --download-only and not yet unlocked (for bootc
    /// versions that do not report downloadOnly).
    #[serde(skip_serializing_if = "String::is_empty")]
    pub downloaded: String,
    /// The version a person left with the rollback button.
    #[serde(skip_serializing_if = "String::is_empty")]
    pub left_by_hand: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub last_apply: Option<ApplyRecord>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub last_error: Option<OpError>,
}

/// The last applied update, remembered across the restart.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct ApplyRecord {
    pub digest: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub version: String,
    #[serde(with = "time::local")]
    pub at: Timestamp,
    /// The digest that ran before.
    #[serde(skip_serializing_if = "String::is_empty")]
    pub from: String,
    pub result: Outcome,
    /// The snapshot of /var taken right before the restart.
    #[serde(skip_serializing_if = "String::is_empty")]
    pub var_snapshot: String,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum Outcome {
    /// The machine is restarting.
    Pending,
    Booted,
    /// It worked, and a person asked for the version before it.
    RolledBack,
    /// The old deployment came back: greenboot, or a choice in the boot menu.
    #[default]
    #[serde(other)]
    NotBooted,
}

/// The last failed operation.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct OpError {
    pub op: String,
    pub message: String,
    /// See `Error::code`; empty for the words of bootc.
    #[serde(skip_serializing_if = "String::is_empty")]
    pub code: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub version: String,
    #[serde(with = "time::local")]
    pub at: Timestamp,
}

impl OpError {
    pub fn new(op: Kind, e: &Error, at: Timestamp) -> Self {
        let (code, version) = e.code();
        OpError {
            op: op.name().into(),
            message: e.to_string(),
            code: code.into(),
            version: version.into(),
            at,
        }
    }
}

/// Where the update stands (`update.state` of the status).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "kebab-case")]
pub enum Phase {
    UpToDate,
    Available,
    Downloaded,
    Staged,
    RollbackQueued,
    Unknown,
}

/// The list of versions that did not hold is not longer.
const MAX_FAILED: usize = 10;

pub struct Inner {
    pub settings: Settings,
    /// settings.json exists.
    pub have_settings: bool,
    pub st: State,
    file: PathBuf,
    log: Log,
    pub op: Option<Operation>,
    pub host: Option<Arc<Host>>,
    pub host_error: String,
    /// When an automatic operation failed last.
    pub failed_at: HashMap<Kind, Timestamp>,
    /// A check found this digest, but the registry no longer serves it (the
    /// tag moved back). bootc keeps naming it; the next check asks again.
    pub gone: String,
    /// This newer digest could not be downloaded; what is downloaded already
    /// is offered meanwhile.
    pub undelivered: String,
    pub last_postpone: Option<Timestamp>,
    pub var: Option<varsnap::State>,
    pub last_rollout: Option<Decision>,
}

impl Inner {
    /// Reads settings.json and state.json; what cannot be read is replaced by
    /// the defaults.
    pub fn load(dir: &Path, store: &Store, log: Log) -> Inner {
        let settings = store.load().unwrap_or_else(|e| {
            log!(log, Warn, "settings unreadable, using defaults", "err" = e);
            store.defaults()
        });
        let file = dir.join("state.json");
        let st = json::read(&file).unwrap_or_else(|e| {
            if e.kind() == io::ErrorKind::InvalidData {
                log!(
                    log,
                    Warn,
                    "state unreadable, starting fresh",
                    "err" = e.to_string()
                );
            }
            State::default()
        });
        Inner {
            settings,
            have_settings: store.path.exists(),
            st,
            file,
            log,
            op: None,
            host: None,
            host_error: String::new(),
            failed_at: HashMap::new(),
            gone: String::new(),
            undelivered: String::new(),
            last_postpone: None,
            var: None,
            last_rollout: None,
        }
    }

    pub fn save(&self) {
        if let Err(e) = json::write_atomic(&self.file, &self.st) {
            log!(self.log, Error, "cannot save state", "err" = e.to_string());
        }
    }

    /// Drops the request «install in the window», if there is one.
    pub fn forget_request(&mut self) {
        self.st.pending_apply = false;
        self.st.pending_digest.clear();
    }

    /// The restart into an update does not happen after all: what was known
    /// `before` it was prepared counts again.
    pub fn not_applied(&mut self, before: State) {
        self.st.pending_apply = before.pending_apply;
        self.st.pending_digest = before.pending_digest;
        self.st.downloaded = before.downloaded;
        self.st.last_apply = before.last_apply;
        self.st.left_by_hand = before.left_by_hand;
        self.save();
    }

    /// A fresh device follows the channel it was installed from.
    pub fn follow_installed_channel(&mut self, h: &Host) {
        let (_, tag) = split_reference(&h.tracking);
        if !self.have_settings && CHANNELS.contains(&tag) {
            self.settings.channel = tag.to_owned();
        }
    }

    /// The image to switch to for `channel`; `None` when the system follows it
    /// already, or it is not known what it follows.
    pub fn channel_image(&self, channel: &str, default_repo: &str) -> Option<String> {
        let current = self.host.as_ref()?.tracking.as_str();
        let repo = if current.is_empty() {
            default_repo
        } else {
            split_reference(current).0
        };
        let want = format!("{repo}:{channel}");
        (!repo.is_empty() && want != current).then_some(want)
    }

    /// Compares the last applied update with what runs now.
    pub fn reconcile(&mut self, h: &Host) {
        let booted = h.booted.digest();
        let mut changed = false;
        if !self.st.older_asked.is_empty() && self.st.older_asked == booted {
            self.st.older_asked.clear();
            changed = true;
        }
        let failed = self.st.failed.len();
        self.st.failed.retain(|d| d != booted);
        changed |= failed != self.st.failed.len();
        let back = self
            .st
            .last_apply
            .as_ref()
            .is_some_and(|la| self.came_back(h, la));
        if let Some(la) = &mut self.st.last_apply {
            if booted == la.digest {
                if la.result == Outcome::Pending {
                    la.result = Outcome::Booted;
                    changed = true;
                    log!(
                        self.log,
                        Info,
                        "update booted",
                        "digest" = la.digest,
                        "version" = la.version
                    );
                }
            } else if back {
                // It started here and the machine is back on the version
                // before it.
                log!(
                    self.log,
                    Warn,
                    "the update did not hold, it is not installed again by itself",
                    "digest" = la.digest,
                    "version" = la.version,
                    "booted" = booted
                );
                la.result = if self.st.left_by_hand == la.digest {
                    Outcome::RolledBack // it did start (BUG-893)
                } else {
                    Outcome::NotBooted
                };
                // Found again at every start: named once.
                self.st.failed.retain(|d| *d != la.digest);
                self.st.failed.push(la.digest.clone());
                let extra = self.st.failed.len().saturating_sub(MAX_FAILED);
                self.st.failed.drain(..extra);
                changed = true;
            } else if la.result == Outcome::Pending {
                // Never written, e.g. the power went away: it may be tried
                // again.
                la.result = Outcome::NotBooted;
                changed = true;
                log!(
                    self.log,
                    Warn,
                    "applied update did not boot, running the previous deployment",
                    "wanted" = la.digest,
                    "booted" = booted
                );
            }
        }
        if !self.st.downloaded.is_empty() && h.staged_digest() != self.st.downloaded {
            self.st.downloaded.clear(); // the staged download is gone (applied or discarded)
            changed = true;
        }
        if changed {
            self.save();
        }
    }

    /// The version `la` installed is behind the running one, which is the one
    /// it was installed from; or /var was put back to its snapshot.
    fn came_back(&self, h: &Host, la: &ApplyRecord) -> bool {
        if la.from.is_empty() || la.from != h.booted.digest() {
            return false;
        }
        let restored = self.var.as_ref().and_then(|v| v.last_restore.as_ref());
        h.rollback_digest() == la.digest
            || (!la.var_snapshot.is_empty()
                && restored.is_some_and(|r| r.snapshot == la.var_snapshot))
    }

    /// The version to download; `None` when there is none, or when the staged
    /// one stays because it is already on its way.
    pub fn newer<'h>(&self, h: &'h Host) -> Option<&'h ImageStatus> {
        let found = h.available()?;
        if found.image_digest == self.gone || self.refused_older(h, found) {
            return None;
        }
        let Some(staged) = &h.staged else {
            return Some(found);
        };
        let digest = staged.digest();
        let halted = digest == self.st.halted;
        let locked = self.locked(staged);
        if halted
            || (locked
                && staged
                    .image
                    .as_ref()
                    .is_some_and(|i| self.refused_older(h, i)))
        {
            return Some(found);
        }
        // Unlocked: the next restart installs it. Asked for in the window: the
        // person chose this version, a newer one comes after it.
        let chosen = self.st.pending_apply && self.st.pending_digest == digest;
        (locked && !chosen).then_some(found)
    }

    /// The version the status shows and an apply installs.
    pub fn offered<'h>(&self, h: &'h Host) -> Option<&'h ImageStatus> {
        if let Some(newer) = self.newer(h) {
            let asked = self.st.pending_apply && self.st.pending_digest == newer.image_digest;
            if h.staged.is_none() || asked || newer.image_digest != self.undelivered {
                return Some(newer);
            }
        }
        let staged = h.staged.as_ref()?;
        let image = staged.image.as_ref()?;
        (!self.locked(staged) || !self.refused_older(h, image)).then_some(image)
    }

    /// Older than the running one, and nobody asked for it.
    pub fn refused_older(&self, h: &Host, image: &ImageStatus) -> bool {
        older(h, image) && image.image_digest != self.st.older_asked
    }

    /// Whether the agent may install `image` without a person asking for it:
    /// only a build that is known not to be older than the running one and
    /// that did not fail here before.
    pub fn by_itself(&self, h: &Host, image: Option<&ImageStatus>) -> bool {
        let Some(image) = image else { return false };
        let (Some(runs), Some(comes)) = (running_built(h), image.built()) else {
            return false;
        };
        comes >= runs && !self.st.failed.contains(&image.image_digest)
    }

    /// Downloaded, and a restart does not install it.
    pub fn locked(&self, staged: &BootEntry) -> bool {
        staged.download_only
            || (!self.st.downloaded.is_empty() && self.st.downloaded == staged.digest())
    }

    pub fn phase(&self, h: &Host) -> Phase {
        if h.rollback_queued {
            return Phase::RollbackQueued;
        }
        match (self.offered(h), &h.staged) {
            (Some(offered), _) if offered.image_digest != h.staged_digest() => Phase::Available,
            (Some(_), Some(staged)) if self.locked(staged) => Phase::Downloaded,
            (Some(_), Some(_)) => Phase::Staged,
            _ => Phase::UpToDate,
        }
    }

    /// Keeps «install in the window» about the version it was made for. When
    /// that version can no longer be installed (a newer one took its place
    /// before the download, or it was halted and a newer one is out), the
    /// request is dropped and the person is told: another version is not
    /// installed in its name.
    pub fn bind_request(&mut self, h: &Host, now: Timestamp) {
        let Some(offered) = self.offered(h) else {
            return;
        };
        if !self.st.pending_apply || offered.image_digest == self.st.pending_digest {
            return;
        }
        if self.st.pending_digest.is_empty() {
            // Asked before a check.
            self.st.pending_digest.clone_from(&offered.image_digest);
            self.save();
            return;
        }
        let asked = std::mem::take(&mut self.st.pending_digest);
        self.st.pending_apply = false;
        log!(
            self.log,
            Warn,
            "the version asked for in the window was replaced, the request is dropped",
            "asked" = asked,
            "now" = offered.image_digest,
            "version" = offered.version
        );
        let why = match h.available() {
            Some(found) if found.image_digest == asked && asked == self.gone => {
                Error::Version(Other::Withdrawn, found.version.clone())
            }
            _ => Error::Version(Other::Replaced, offered.version.clone()),
        };
        self.st.last_error = Some(OpError::new(Kind::Apply, &why, now));
        self.save();
    }
}

fn running_built(h: &Host) -> Option<Timestamp> {
    h.booted.image.as_ref()?.built()
}

/// Built before the running image. The tag of a channel can point back in
/// time: moved by hand, or left behind while the installer went on.
pub fn older(h: &Host, image: &ImageStatus) -> bool {
    matches!((running_built(h), image.built()), (Some(runs), Some(comes)) if comes < runs)
}

/// The build of the channel when it is older than the running one.
pub fn older_in_channel(h: &Host) -> Option<&ImageStatus> {
    let staged = h.staged.as_ref().and_then(|s| s.image.as_ref());
    [h.available(), staged]
        .into_iter()
        .flatten()
        .find(|i| older(h, i))
}
