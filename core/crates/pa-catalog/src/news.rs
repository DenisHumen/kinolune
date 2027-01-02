// SPDX-License-Identifier: MPL-2.0
//! News of the user's own server (SRV-028): a folder added from one device
//! and films the server has just found show up on the others at once, not
//! with the next round of the timer.
//!
//! The [change watcher](crate::watch) keeps a line open to every followed
//! source whose [`Connector`] has one ([`Connector::news`]) and rescans the
//! source when something comes. A lost line is opened again, at growing
//! pauses; what was missed meanwhile is looked for once it is back. The
//! timer stays: it is what remains when the line cannot be opened.

use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

use pa_sources::pa_remote::ServerFs;
use pa_sources::pa_remote::jobs::{Event, EventStream, Waited};

use crate::connect::Connector;
use crate::{Error, Source};

/// What a server said.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Heard {
    /// Nothing that matters here.
    Nothing,
    /// The source has something new.
    Library,
    /// A disc was put into a drive of the server or taken out (PLAY-020).
    Discs,
    /// Something was missed: it may be any of these.
    Anything,
}

/// An open line to a server that says when it has something new.
pub trait News: Send {
    /// Waits a moment, a second or so. An error: the line is lost, or the
    /// server closed it.
    fn wait(&mut self) -> Result<Heard, Error>;
}

/// How long [`News::wait`] of a server waits: how soon a stopped watcher
/// lets go of the line.
const STEP: Duration = Duration::from_secs(1);

/// The events of a Kinolune server.
pub(crate) struct ServerNews {
    events: EventStream,
    /// Keeps the client, and the tunnel it may go through, open.
    _server: Arc<ServerFs>,
}

impl ServerNews {
    pub(crate) fn new(events: EventStream, server: Arc<ServerFs>) -> Self {
        Self {
            events,
            _server: server,
        }
    }
}

impl News for ServerNews {
    fn wait(&mut self) -> Result<Heard, Error> {
        match self.events.wait(STEP) {
            Ok(Waited::Event(e)) => Ok(match *e {
                Event::LibraryUpdated { .. } => Heard::Library,
                Event::DiscsChanged { .. } => Heard::Discs,
                Event::Lagged { .. } => Heard::Anything,
                _ => Heard::Nothing,
            }),
            Ok(Waited::Quiet) => Ok(Heard::Nothing),
            Ok(Waited::Closed) => Err(Error::Io("the server closed the stream".into())),
            Err(e) => Err(Error::Io(e.to_string())),
        }
    }
}

/// Pauses between two attempts to open the line.
#[derive(Debug, Clone, Copy)]
pub(crate) struct Pauses {
    pub first: Duration,
    pub longest: Duration,
}

impl Default for Pauses {
    fn default() -> Self {
        Self {
            first: Duration::from_secs(2),
            longest: Duration::from_secs(120),
        }
    }
}

/// Calls `heard` whenever the server of `source` has something new, until
/// `stop`. Returns at once for a source without news. A line that opens asks
/// for the discs too: one may have been in the drive all along.
pub(crate) fn follow(
    connector: &dyn Connector,
    source: &Source,
    stop: &AtomicBool,
    pauses: Pauses,
    heard: &dyn Fn(Heard),
) {
    let stopped = || stop.load(Ordering::Relaxed);
    let mut pause = pauses.first;
    // Something may have come while nobody listened.
    let mut missed = false;
    while !stopped() {
        let Some(line) = connector.news(source) else {
            return;
        };
        let opened = Instant::now();
        if let Ok(mut line) = line {
            heard(if missed {
                Heard::Anything
            } else {
                Heard::Discs
            });
            while !stopped() {
                match line.wait() {
                    Ok(Heard::Nothing) => {}
                    Ok(news) => heard(news),
                    Err(_) => break,
                }
            }
        }
        missed = true;
        // A server that drops every line at once is not asked every moment.
        if opened.elapsed() > pauses.longest {
            pause = pauses.first;
        }
        let until = Instant::now() + pause;
        while !stopped() {
            let left = until.saturating_duration_since(Instant::now());
            if left.is_zero() {
                break;
            }
            std::thread::sleep(left.min(Duration::from_millis(250)));
        }
        pause = (pause * 2).min(pauses.longest);
    }
}

/// [`follow`] for an app that has no [change watcher](crate::watch): the
/// Apple TV reads its sources itself (BUG-905). Blocks until `stop`, or
/// returns at once for a source whose server has no news.
pub fn follow_source(
    catalog: &crate::Catalog,
    source: &Source,
    stop: &AtomicBool,
    heard: &dyn Fn(Heard),
) {
    follow(
        &*catalog.connector(),
        source,
        stop,
        Pauses::default(),
        heard,
    );
}

#[cfg(test)]
mod tests {
    use std::collections::VecDeque;
    use std::sync::Mutex;
    use std::sync::atomic::AtomicUsize;

    use pa_vfs::Vfs;

    use super::*;

    /// One attempt after another: `None` is a server that does not answer,
    /// a list is what its line says before it breaks.
    #[derive(Debug)]
    struct Server(Mutex<VecDeque<Option<Vec<bool>>>>);

    struct Line(VecDeque<bool>);

    impl News for Line {
        fn wait(&mut self) -> Result<Heard, Error> {
            let new = self.0.pop_front().ok_or_else(|| Error::Io("lost".into()))?;
            Ok(if new { Heard::Library } else { Heard::Nothing })
        }
    }

    impl Connector for Server {
        fn connect(&self, _source: &Source) -> Result<Arc<dyn Vfs>, Error> {
            Err(Error::Io("not needed".into()))
        }

        fn news(&self, _source: &Source) -> Option<Result<Box<dyn News>, Error>> {
            Some(match self.0.lock().unwrap().pop_front()? {
                Some(says) => Ok(Box::new(Line(says.into()))),
                None => Err(Error::Io("no answer".into())),
            })
        }
    }

    fn own_server() -> Source {
        Source {
            id: 1,
            kind: "kinolune".into(),
            name: "Home".into(),
            uri: "https://nas:8487".into(),
            username: None,
            local_root: None,
            auto_scan: true,
        }
    }

    /// How often the source is looked at while the server does `script`.
    fn looks(script: Vec<Option<Vec<bool>>>) -> usize {
        let pauses = Pauses {
            first: Duration::from_millis(1),
            longest: Duration::from_millis(4),
        };
        let looks = AtomicUsize::new(0);
        follow(
            &Server(Mutex::new(script.into())),
            &own_server(),
            &AtomicBool::new(false),
            pauses,
            &|heard| {
                if heard != Heard::Discs {
                    looks.fetch_add(1, Ordering::Relaxed);
                }
            },
        );
        looks.into_inner()
    }

    #[test]
    fn a_quiet_line_asks_for_nothing() {
        assert_eq!(looks(vec![Some(vec![false, false])]), 0);
        assert_eq!(looks(vec![None, None]), 0);
    }

    #[test]
    fn news_are_looked_at() {
        assert_eq!(looks(vec![Some(vec![false, true, false, true])]), 2);
    }

    #[test]
    fn what_a_lost_line_missed_is_looked_for() {
        // The line comes back after a break, or for the first time after a
        // start without the server.
        assert_eq!(looks(vec![Some(vec![false]), None, Some(vec![false])]), 1);
        assert_eq!(looks(vec![None, Some(vec![false])]), 1);
    }

    #[test]
    fn a_stopped_watcher_opens_no_line() {
        let server = Server(Mutex::new(vec![Some(vec![true])].into()));
        follow(
            &server,
            &own_server(),
            &AtomicBool::new(true),
            Pauses::default(),
            &|_| panic!("stopped"),
        );
        assert_eq!(server.0.lock().unwrap().len(), 1);
    }
}
