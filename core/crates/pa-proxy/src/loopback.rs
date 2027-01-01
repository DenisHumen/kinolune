// SPDX-License-Identifier: MPL-2.0
//! A loopback listener that stays on its port (BUG-726).
//!
//! iOS may take the sockets of a suspended app. The listener is then dead,
//! with or without an error, while the addresses given out still name its
//! port. So [`Loopback`] looks after itself: when the time jumped, and now
//! and then, it connects to its own port, and listens there anew when nobody
//! answers.

use std::io;
use std::net::{Ipv4Addr, SocketAddr};
use std::time::{Duration, Instant, SystemTime};

use tokio::net::{TcpListener, TcpStream};
use tokio::time::{sleep, timeout};

/// How often the clock is looked at, and the longest wait for an own
/// connection to arrive.
const LOOK: Duration = Duration::from_secs(1);
/// The own port is tried this often also when the time did not jump.
const CHECK: Duration = Duration::from_secs(30);
/// Before the next try after an error.
const PAUSE: Duration = Duration::from_millis(100);
/// This many errors in a row: the listener is dead.
const ERRORS: u32 = 3;

/// See the module.
#[derive(Debug)]
pub struct Loopback {
    addr: SocketAddr,
    /// `None`: dead, and the port could not be taken again yet.
    listener: Option<TcpListener>,
    errors: u32,
    /// An own connection that was not accepted yet.
    probe: Option<TcpStream>,
    /// The last look, on the clock that may stand still while the device
    /// sleeps and on the one that does not.
    looked: (Instant, SystemTime),
    checked: Instant,
}

fn bind(addr: SocketAddr) -> io::Result<TcpListener> {
    let listener = std::net::TcpListener::bind(addr)?;
    listener.set_nonblocking(true)?;
    TcpListener::from_std(listener)
}

impl Loopback {
    /// Listens on `127.0.0.1` on a free port. Call it inside a Tokio runtime
    /// with IO and time.
    ///
    /// # Errors
    ///
    /// No port could be taken.
    pub fn bind() -> io::Result<Self> {
        let listener = bind((Ipv4Addr::LOCALHOST, 0).into())?;
        Ok(Self {
            addr: listener.local_addr()?,
            listener: Some(listener),
            errors: 0,
            probe: None,
            looked: (Instant::now(), SystemTime::now()),
            checked: Instant::now(),
        })
    }

    /// The listening address; it never changes.
    #[must_use]
    pub fn local_addr(&self) -> SocketAddr {
        self.addr
    }

    /// The next connection. Errors are dealt with here.
    pub async fn accept(&mut self) -> TcpStream {
        loop {
            let Some(listener) = &self.listener else {
                sleep(PAUSE).await;
                self.listener = bind(self.addr).ok();
                continue;
            };
            let accepted = timeout(LOOK, listener.accept()).await;
            match accepted {
                Ok(Ok((stream, from))) => {
                    self.errors = 0;
                    let own = |p: &TcpStream| p.local_addr().is_ok_and(|a| a == from);
                    if self.probe.as_ref().is_some_and(own) {
                        self.probe = None;
                        continue;
                    }
                    return stream;
                }
                Ok(Err(_)) => {
                    self.errors += 1;
                    if self.errors >= ERRORS {
                        self.open_again();
                    } else {
                        sleep(PAUSE).await;
                    }
                }
                Err(_) => self.look().await,
            }
        }
    }

    /// Nobody came for [`LOOK`]: is the listener still alive?
    async fn look(&mut self) {
        if self.probe.take().is_some() {
            // The own connection did not arrive either.
            self.open_again();
            return;
        }
        if !self.due() {
            return;
        }
        match timeout(LOOK, TcpStream::connect(self.addr)).await {
            Ok(Ok(probe)) => self.probe = Some(probe),
            Ok(Err(_)) | Err(_) => self.open_again(),
        }
    }

    fn due(&mut self) -> bool {
        let now = (Instant::now(), SystemTime::now());
        let (awake, wall) = std::mem::replace(&mut self.looked, now);
        let jumped = now.0.duration_since(awake) > LOOK * 3
            || now.1.duration_since(wall).is_ok_and(|d| d > LOOK * 3);
        let due = jumped || now.0.duration_since(self.checked) >= CHECK;
        if due {
            self.checked = now.0;
        }
        due
    }

    /// A new listener on the same port; [`accept`](Self::accept) goes on
    /// trying when the port is not free yet.
    fn open_again(&mut self) {
        self.errors = 0;
        self.probe = None;
        // The dead one first: it may still hold the port.
        self.listener = None;
        self.listener = bind(self.addr).ok();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn run(test: impl Future<Output = ()>) {
        tokio::runtime::Builder::new_current_thread()
            .enable_io()
            .enable_time()
            .build()
            .unwrap()
            .block_on(test);
    }

    /// As after a minute of sleep.
    fn slept(lo: &mut Loopback) {
        lo.looked.1 -= Duration::from_secs(60);
    }

    fn elsewhere() -> TcpListener {
        bind((Ipv4Addr::LOCALHOST, 0).into()).unwrap()
    }

    /// A player that tries until it gets through is served on the old port.
    async fn is_served(lo: &mut Loopback) {
        let addr = lo.local_addr();
        let player = tokio::spawn(async move {
            loop {
                if let Ok(s) = TcpStream::connect(addr).await {
                    return s;
                }
                sleep(Duration::from_millis(100)).await;
            }
        });
        let served = timeout(Duration::from_secs(10), lo.accept())
            .await
            .expect("nobody listens");
        let player = player.await.unwrap();
        assert_eq!(served.local_addr().unwrap(), addr);
        assert_eq!(served.peer_addr().unwrap(), player.local_addr().unwrap());
    }

    #[test]
    fn a_listener_taken_by_the_system_comes_back_on_its_port() {
        run(async {
            let mut lo = Loopback::bind().unwrap();
            // Its port is closed, and its accept says nothing.
            lo.listener = Some(elsewhere());
            assert!(TcpStream::connect(lo.local_addr()).await.is_err());
            slept(&mut lo);
            is_served(&mut lo).await;
        });
    }

    #[test]
    fn a_listener_that_hands_nobody_over_is_replaced() {
        run(async {
            let mut lo = Loopback::bind().unwrap();
            // Connections to the port succeed and never arrive.
            let hung = lo.listener.replace(elsewhere());
            slept(&mut lo);
            assert!(
                timeout(Duration::from_secs(5), lo.accept()).await.is_err(),
                "the own connection is not a player"
            );
            assert!(lo.listener.is_none(), "the port is not free yet");
            drop(hung);
            is_served(&mut lo).await;
        });
    }

    #[test]
    fn a_check_of_a_living_listener_is_not_seen() {
        run(async {
            let mut lo = Loopback::bind().unwrap();
            let checked = lo.checked;
            slept(&mut lo);
            assert!(timeout(LOOK * 3, lo.accept()).await.is_err());
            assert!(lo.checked > checked, "it was checked");
            assert!(lo.probe.is_none() && lo.listener.is_some());
            is_served(&mut lo).await;
        });
    }
}
