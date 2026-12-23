// SPDX-License-Identifier: MPL-2.0
//! System notifications on Linux: `org.freedesktop.Notifications` on the
//! session bus (GNOME Shell, KDE Plasma and the others; also under
//! Wayland). A click (action `default`) or the "Set up" button opens the
//! notice's link through the [`Launcher`].

use std::collections::HashMap;
use std::sync::{Arc, Mutex, PoisonError};

use pa_runtime::{Notice, Notifier, NotifyError};
use zbus::blocking::Connection;
use zbus::zvariant::Value;

use crate::launch::Launcher;

/// Desktop entry of the app (`app.kinolune.desktop`): the shell shows its
/// name and icon on the notification.
pub const DESKTOP_ENTRY: &str = "app.kinolune";

#[zbus::proxy(
    interface = "org.freedesktop.Notifications",
    default_service = "org.freedesktop.Notifications",
    default_path = "/org/freedesktop/Notifications",
    gen_async = false,
    blocking_name = "NotificationsProxy"
)]
trait Notifications {
    #[allow(clippy::too_many_arguments)]
    fn notify(
        &self,
        app_name: &str,
        replaces_id: u32,
        app_icon: &str,
        summary: &str,
        body: &str,
        actions: &[&str],
        hints: HashMap<&str, Value<'_>>,
        expire_timeout: i32,
    ) -> zbus::Result<u32>;

    #[zbus(signal)]
    fn action_invoked(&self, id: u32, action_key: &str) -> zbus::Result<()>;

    #[zbus(signal)]
    fn notification_closed(&self, id: u32, reason: u32) -> zbus::Result<()>;
}

/// Whether the app runs: it owns its D-Bus name then (GApplication).
pub fn app_running() -> bool {
    Connection::session()
        .and_then(|c| {
            let name = zbus::names::BusName::try_from(DESKTOP_ENTRY)?;
            Ok(zbus::blocking::fdo::DBusProxy::new(&c)?.name_has_owner(name)?)
        })
        .unwrap_or(false)
}

type Links = Arc<Mutex<HashMap<u32, String>>>;

/// [`Notifier`] over the freedesktop notification service.
pub struct FreedesktopNotifier {
    proxy: NotificationsProxy<'static>,
    links: Links,
    /// Notice key → notification id, so the same notice replaces itself.
    shown: Mutex<HashMap<String, u32>>,
    action_label: String,
    /// The button of a found device (BUG-072).
    open_label: String,
}

impl FreedesktopNotifier {
    /// Connects to the session bus. `action_label`: the button text
    /// ("Set up").
    pub fn connect(launcher: Arc<dyn Launcher>, action_label: &str) -> Result<Self, NotifyError> {
        let conn = Connection::session().map_err(unavailable)?;
        Self::with_connection(&conn, launcher, action_label)
    }

    /// Uses `conn` (tests: a private bus).
    pub fn with_connection(
        conn: &Connection,
        launcher: Arc<dyn Launcher>,
        action_label: &str,
    ) -> Result<Self, NotifyError> {
        let proxy = NotificationsProxy::new(conn).map_err(unavailable)?;
        // Subscribe before the first notification, so no click is missed.
        let invoked = proxy.receive_action_invoked().map_err(unavailable)?;
        let closed = proxy.receive_notification_closed().map_err(unavailable)?;
        let links: Links = Arc::default();
        {
            let links = Arc::clone(&links);
            std::thread::Builder::new()
                .name("notice-clicks".into())
                .spawn(move || {
                    for signal in invoked {
                        let Ok(args) = signal.args() else { continue };
                        let link = lock(&links).remove(&args.id);
                        if let Some(link) = link
                            && let Err(e) = launcher.open(&link)
                        {
                            eprintln!("notice agent: cannot open the app: {e}");
                        }
                    }
                })
                .map_err(|e| NotifyError::Unavailable(e.to_string()))?;
        }
        {
            let links = Arc::clone(&links);
            std::thread::Builder::new()
                .name("notice-closed".into())
                .spawn(move || {
                    for signal in closed {
                        if let Ok(args) = signal.args() {
                            // Dismissed (reason 2) or closed by us: forget
                            // it; expired ones (1) may stay in the tray.
                            if args.reason != 1 {
                                lock(&links).remove(&args.id);
                            }
                        }
                    }
                })
                .map_err(|e| NotifyError::Unavailable(e.to_string()))?;
        }
        Ok(Self {
            proxy,
            links,
            shown: Mutex::default(),
            action_label: action_label.to_owned(),
            open_label: action_label.to_owned(),
        })
    }

    /// The button text of a found device ("Open").
    #[must_use]
    pub fn open_label(mut self, label: &str) -> Self {
        label.clone_into(&mut self.open_label);
        self
    }
}

impl Notifier for FreedesktopNotifier {
    fn notify(&self, notice: &Notice) -> Result<(), NotifyError> {
        let replaces = lock(&self.shown).get(&notice.key).copied().unwrap_or(0);
        let actions: Vec<&str> = match notice.link.as_deref() {
            Some(crate::family::JOIN_LINK) => vec!["default", self.open_label.as_str()],
            Some(_) => vec!["default", self.action_label.as_str()],
            None => Vec::new(),
        };
        let mut hints: HashMap<&str, Value<'_>> = HashMap::new();
        hints.insert("desktop-entry", Value::from(DESKTOP_ENTRY));
        hints.insert("category", Value::from("network"));
        // Keep it in the notification list until the user acts.
        hints.insert("urgency", Value::from(1u8));
        let id = self
            .proxy
            .notify(
                "Kinolune",
                replaces,
                DESKTOP_ENTRY,
                &notice.title,
                &notice.body,
                &actions,
                hints,
                -1,
            )
            .map_err(|e| NotifyError::Failed(e.to_string()))?;
        lock(&self.shown).insert(notice.key.clone(), id);
        if let Some(link) = &notice.link {
            lock(&self.links).insert(id, link.clone());
        }
        Ok(())
    }
}

fn unavailable(e: zbus::Error) -> NotifyError {
    NotifyError::Unavailable(e.to_string())
}

fn lock<T>(m: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}
