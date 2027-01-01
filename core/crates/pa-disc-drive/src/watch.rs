// SPDX-License-Identifier: MPL-2.0
//! Says when a disc was put in or taken out.

use std::sync::Arc;
use std::sync::mpsc::{self, RecvTimeoutError, Sender};
use std::thread::JoinHandle;
use std::time::Duration;

use crate::{DiscDrives, Loaded};

/// A thread that asks the drives until it is dropped.
#[derive(Debug)]
pub struct Watch {
    stop: Option<Sender<()>>,
    thread: Option<JoinHandle<()>>,
}

impl Watch {
    /// Calls `changed` with the drives that hold a disc: at once, then after
    /// every change. It runs on the thread of the watch, so it may
    /// take the time to read the new disc.
    ///
    /// # Errors
    ///
    /// No thread can be started.
    pub fn start(
        drives: Arc<dyn DiscDrives>,
        step: Duration,
        mut changed: impl FnMut(Vec<Loaded>) + Send + 'static,
    ) -> std::io::Result<Self> {
        let (stop, stopped) = mpsc::channel::<()>();
        let thread = std::thread::Builder::new()
            .name("pa-disc-drive".into())
            .spawn(move || {
                let mut known = None;
                loop {
                    let now = drives.loaded();
                    if known.as_ref() != Some(&now) {
                        changed(now.clone());
                        known = Some(now);
                    }
                    if stopped.recv_timeout(step) != Err(RecvTimeoutError::Timeout) {
                        return;
                    }
                }
            })?;
        Ok(Self {
            stop: Some(stop),
            thread: Some(thread),
        })
    }
}

impl Drop for Watch {
    fn drop(&mut self) {
        self.stop.take();
        // Dropped by its own callback: there is nothing to wait for.
        if let Some(t) = self.thread.take()
            && t.thread().id() != std::thread::current().id()
        {
            let _ = t.join();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::VirtualDrive;

    #[test]
    fn says_what_changed_and_nothing_else() {
        let drive = Arc::new(VirtualDrive::new());
        let dir = tempfile::tempdir().unwrap();
        let (tx, rx) = mpsc::channel();
        let watch = Watch::start(
            Arc::clone(&drive) as Arc<dyn DiscDrives>,
            Duration::from_millis(5),
            move |now| {
                let _ = tx.send(now);
            },
        )
        .unwrap();
        let next = || rx.recv_timeout(Duration::from_secs(5)).unwrap();

        assert!(next().is_empty(), "the empty drive at the start");
        drive.insert("ONE", dir.path());
        assert_eq!(next().len(), 1);
        // The same drive with another disc.
        drive.insert("TWO", dir.path());
        assert_eq!(next()[0].change, 2);
        drive.eject();
        assert!(next().is_empty());
        assert!(rx.recv_timeout(Duration::from_millis(50)).is_err());
        drop(watch);
        drive.insert("THREE", dir.path());
        assert!(rx.recv_timeout(Duration::from_millis(50)).is_err());
    }
}
