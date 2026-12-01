// SPDX-License-Identifier: MPL-2.0
//! `Notifier`: one interface for delivering a notification to the user
//! (SUB-005, ADR-0136 §2).
//!
//! The local implementations (system notifications of the desktop, the
//! Android notification of a background check) live next to the platform
//! code; push (SUB-013) will be another implementation behind the same
//! trait. This is the minimal seam SRV-023 needs; SUB-005 moves the other
//! notifications (TWI-009, downloads) onto it.

/// One notification.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Notice {
    /// Stable key: showing a notice with the same key again replaces it.
    pub key: String,
    /// First line.
    pub title: String,
    /// Second line.
    pub body: String,
    /// `kinolune://` link opened by a click or tap, if any.
    pub link: Option<String>,
}

/// Why a notification was not shown.
#[derive(Debug, thiserror::Error)]
pub enum NotifyError {
    /// The system has no notification service (no session bus, a headless
    /// machine) or it is not supported on this platform.
    #[error("notifications unavailable: {0}")]
    Unavailable(String),
    /// The notification service refused it.
    #[error("notification failed: {0}")]
    Failed(String),
}

/// Delivers notifications.
pub trait Notifier: Send + Sync {
    /// Shows `notice`. A click opens `notice.link`; how is the
    /// implementation's business.
    fn notify(&self, notice: &Notice) -> Result<(), NotifyError>;
}

/// Shows nothing (no notification service).
#[derive(Debug, Clone, Copy, Default)]
pub struct NoNotifier;

impl Notifier for NoNotifier {
    fn notify(&self, _notice: &Notice) -> Result<(), NotifyError> {
        Err(NotifyError::Unavailable("no notifier".to_owned()))
    }
}
