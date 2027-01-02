// SPDX-License-Identifier: MPL-2.0

//! The status as the API shows it (distro/updated/README.md).

use jiff::Timestamp;
use jiff::tz::TimeZone;
use serde::Serialize;
use tokio_util::sync::CancellationToken;

use super::state::{ApplyRecord, Inner, OpError, Phase, older_in_channel};
use super::{Agent, Operation};
use crate::bootc::{BootEntry, ImageStatus};
use crate::rollout::Decision;
use crate::settings::{AutoMode, Settings, Window};
use crate::{time, varsnap};

/// GET /v1/status.
#[derive(Clone, Debug, Serialize)]
pub struct Status {
    #[serde(skip_serializing_if = "String::is_empty")]
    pub os_version: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub tracking: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub booted: Option<Deployment>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub staged: Option<Deployment>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub rollback: Option<Deployment>,
    pub rollback_queued: bool,
    pub update: Update,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub last_apply: Option<ApplyRecord>,
    pub settings: Settings,
    #[serde(skip_serializing_if = "Option::is_none", with = "time::maybe_local")]
    pub next_window: Option<Timestamp>,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub bootc_error: String,
    /// The snapshots of /var, the marker of an update being tried and the
    /// last restore (DIST-010); absent without the @var layout.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub var_snapshots: Option<varsnap::State>,
}

/// GET /v1/update.
#[derive(Clone, Debug, Serialize)]
pub struct Update {
    pub state: Phase,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub current_version: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub available: Option<Deployment>,
    /// The offered version was installed here before and did not hold. The
    /// agent leaves it alone, a person may try again (BUG-392).
    #[serde(skip_serializing_if = "is_false")]
    pub failed: bool,
    /// The build of the channel when it is older than the running one. It is
    /// not an update and is not installed unless asked for with
    /// `{"older": true}` (BUG-387).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub older: Option<Deployment>,
    pub pending_apply: bool,
    #[serde(skip_serializing_if = "Option::is_none", with = "time::maybe_local")]
    pub last_check: Option<Timestamp>,
    pub operation: Option<Operation>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub last_error: Option<OpError>,
    /// The last decision of the staged rollout about the available update;
    /// absent when the rollout is off (DIST-012).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub rollout: Option<Decision>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Deployment {
    #[serde(skip_serializing_if = "String::is_empty")]
    pub image: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub version: String,
    pub digest: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub timestamp: String,
    #[serde(skip_serializing_if = "is_false")]
    pub download_only: bool,
    #[serde(skip_serializing_if = "is_false")]
    pub pinned: bool,
}

fn is_false(b: &bool) -> bool {
    !b
}

impl From<&ImageStatus> for Deployment {
    fn from(i: &ImageStatus) -> Self {
        Deployment {
            image: i.image.image.clone(),
            version: i.version.clone(),
            digest: i.image_digest.clone(),
            timestamp: i.timestamp.clone(),
            download_only: false,
            pinned: false,
        }
    }
}

fn deployment(e: &BootEntry) -> Option<Deployment> {
    let image = e.image.as_ref()?;
    Some(Deployment {
        download_only: e.download_only,
        pinned: e.pinned,
        ..image.into()
    })
}

impl Agent {
    /// Asks bootc anew, unless an operation runs: bootc may hold its lock
    /// then, and the last answer is shown.
    /// `gone`: nobody waits for the answer any more. A stop of the agent is no
    /// reason: the last questions get an answer.
    pub async fn status(&self, gone: &CancellationToken) -> Status {
        let running = self.lock().op.is_some();
        if !running {
            self.refresh(gone).await;
        }
        self.lock().status(&self.cfg.os_version, (self.cfg.now)())
    }
}

impl Inner {
    fn status(&self, os_version: &str, now: Timestamp) -> Status {
        let h = self.host.as_deref();
        let state = h.map_or(Phase::Unknown, |h| self.phase(h));
        let booted = h.and_then(|h| deployment(&h.booted));
        let staged = h.and_then(|h| h.staged.as_ref()).and_then(deployment);
        let available = h
            .and_then(|h| self.offered(h))
            .map(|offered| match &staged {
                Some(s) if s.digest == offered.image_digest => s.clone(),
                _ => offered.into(),
            });
        let window_counts = self.settings.auto == AutoMode::Install || self.st.pending_apply;
        Status {
            os_version: os_version.to_owned(),
            tracking: h.map(|h| h.tracking.clone()).unwrap_or_default(),
            update: Update {
                state,
                current_version: booted
                    .as_ref()
                    .map(|b| b.version.clone())
                    .unwrap_or_default(),
                failed: available
                    .as_ref()
                    .is_some_and(|a| self.st.failed.contains(&a.digest)),
                available,
                older: h.and_then(older_in_channel).map(Deployment::from),
                pending_apply: self.st.pending_apply,
                last_check: self.st.last_check,
                operation: self.op.clone(),
                last_error: self.st.last_error.clone(),
                rollout: self
                    .last_rollout
                    .clone()
                    .filter(|_| state != Phase::UpToDate),
            },
            booted,
            staged,
            rollback: h.and_then(|h| h.rollback.as_ref()).and_then(deployment),
            rollback_queued: h.is_some_and(|h| h.rollback_queued),
            last_apply: self.st.last_apply.clone(),
            settings: self.settings.clone(),
            next_window: Window::parse(&self.settings.window)
                .ok()
                .filter(|_| window_counts)
                .map(|w| {
                    w.next_start(&now.to_zoned_datetime(TimeZone::system()))
                        .timestamp()
                }),
            bootc_error: self.host_error.clone(),
            var_snapshots: self.var.clone(),
        }
    }
}
