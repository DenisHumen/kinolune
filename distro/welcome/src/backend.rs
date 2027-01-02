// SPDX-License-Identifier: MPL-2.0
//! Installing of programs behind a small interface, and the thread that does it.

use std::collections::BTreeSet;
use std::rc::Rc;
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, Sender};
use std::time::Duration;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Failure {
    Network,
    Space,
    Missing,
    Other,
}

impl Failure {
    pub fn key(self) -> &'static str {
        match self {
            Self::Network => "install.failed.network",
            Self::Space => "install.failed.space",
            Self::Missing => "install.failed.missing",
            Self::Other => "install.failed.other",
        }
    }
}

pub trait Backend {
    /// The source of programs is connected on this computer.
    fn has_source(&mut self) -> bool;
    fn installed(&mut self) -> BTreeSet<String>;
    fn online(&mut self) -> bool;
    /// Installs one program for this user; `report` gets the part that is done, 0 to 1.
    fn install(&mut self, id: &str, report: Rc<dyn Fn(f32)>) -> Result<(), Failure>;
}

#[derive(Clone, Debug, PartialEq)]
pub enum Event {
    State {
        source: bool,
        online: bool,
        installed: BTreeSet<String>,
    },
    Started(String),
    Progress(String, f32),
    /// The internet is gone; the program goes on by itself when it is back.
    Offline(String),
    Done(String),
    Failed(String, Failure),
}

/// The thread that talks to the backend: the window never waits for it.
pub struct Worker {
    orders: Sender<Vec<String>>,
    events: Receiver<Event>,
}

/// How often the source and the internet are looked at.
const LOOK: Duration = Duration::from_secs(4);
/// Tries of one program while the computer itself is online.
const TRIES: u32 = 4;

impl Worker {
    /// `make` runs on the new thread: a backend need not be `Send`. `wake` is called after every event.
    pub fn start<B: Backend>(
        make: impl FnOnce() -> B + Send + 'static,
        look: Option<Duration>,
        wake: impl Fn() + Send + 'static,
    ) -> Self {
        let (orders, inbox) = mpsc::channel::<Vec<String>>();
        let (outbox, events) = mpsc::channel();
        let look = look.unwrap_or(LOOK);
        std::thread::spawn(move || {
            let wake = Rc::new(wake);
            let send: Rc<dyn Fn(Event)> = Rc::new(move |event| {
                // Nobody listens any more: the window is closed.
                let _ = outbox.send(event);
                wake();
            });
            let mut backend = make();
            let mut last = None;
            loop {
                let now = Event::State {
                    source: backend.has_source(),
                    online: backend.online(),
                    installed: backend.installed(),
                };
                if last.as_ref() != Some(&now) {
                    last = Some(now.clone());
                    send(now);
                }
                match inbox.recv_timeout(look) {
                    Ok(ids) => {
                        for id in ids {
                            install(&mut backend, &id, &send, look);
                        }
                    }
                    Err(RecvTimeoutError::Timeout) => {}
                    Err(RecvTimeoutError::Disconnected) => return,
                }
            }
        });
        Self { orders, events }
    }

    pub fn install(&self, ids: Vec<String>) {
        let _ = self.orders.send(ids);
    }

    pub fn event(&self) -> Option<Event> {
        self.events.try_recv().ok()
    }
}

fn install(backend: &mut impl Backend, id: &str, send: &Rc<dyn Fn(Event)>, look: Duration) {
    let mut tries = 0;
    loop {
        if !backend.online() {
            send(Event::Offline(id.to_owned()));
            while !backend.online() {
                std::thread::sleep(look);
            }
        }
        send(Event::Started(id.to_owned()));
        let report = {
            let (send, id) = (send.clone(), id.to_owned());
            Rc::new(move |part| send(Event::Progress(id.clone(), part)))
        };
        match backend.install(id, report) {
            Ok(()) => return send(Event::Done(id.to_owned())),
            // What was downloaded stays, the next try goes on from there.
            Err(Failure::Network) if tries < TRIES => {
                tries += u32::from(backend.online());
                std::thread::sleep(look.min(Duration::from_secs(1)) * tries);
            }
            Err(failure) => return send(Event::Failed(id.to_owned(), failure)),
        }
    }
}
