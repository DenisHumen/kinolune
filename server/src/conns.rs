// SPDX-License-Identifier: MPL-2.0
//! Bounds on open connections (SRV-017 security review).
//!
//! hyper keeps an idle keep-alive or a half-sent request open as long as the
//! peer wants (axum's `serve` sets no header-read timer), and the TLS
//! listener bounded only the handshakes in progress. One LAN device could
//! therefore open connections until the process ran out of file
//! descriptors, and every other client, the owner's TV included, would get
//! `EMFILE`. Now each accepted TCP connection takes a [`Slot`] before TLS
//! or HTTP: at most [`MAX_CONNECTIONS`] in all and [`MAX_PER_ADDRESS`] from
//! one address. Loopback has no per-address cap (a reverse proxy on the
//! same machine carries everybody). Over the limit the socket is closed at
//! once; the slot is freed when the connection closes.

use std::collections::HashMap;
use std::io;
use std::net::IpAddr;
use std::pin::Pin;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::task::{Context, Poll};
use std::time::{SystemTime, UNIX_EPOCH};

use tokio::io::{AsyncRead, AsyncWrite, ReadBuf};

/// Open connections of the whole server. A family with several TVs,
/// phones and a browser needs tens; 4K direct play takes one or two each.
pub const MAX_CONNECTIONS: usize = 1024;
/// Open connections from one address (loopback excepted). A browser opens
/// six per host, a player a few, HLS clients one or two more.
pub const MAX_PER_ADDRESS: usize = 128;

#[derive(Debug, Default)]
struct State {
    total: usize,
    per_address: HashMap<IpAddr, usize>,
}

/// The connection counters; cheap to clone.
#[derive(Debug, Clone)]
pub struct Connections {
    state: Arc<Mutex<State>>,
    total: usize,
    per_address: usize,
    /// Unix seconds of the last "too many connections" warning.
    warned: Arc<AtomicU64>,
}

impl Default for Connections {
    fn default() -> Self {
        Self::new(MAX_CONNECTIONS, MAX_PER_ADDRESS)
    }
}

impl Connections {
    /// Counters with the given limits.
    pub fn new(total: usize, per_address: usize) -> Self {
        Self {
            state: Arc::default(),
            total,
            per_address,
            warned: Arc::default(),
        }
    }

    fn state(&self) -> std::sync::MutexGuard<'_, State> {
        self.state
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    /// A slot for a new connection from `ip`, or `None` over a limit.
    pub fn admit(&self, ip: IpAddr) -> Option<Slot> {
        let ip = ip.to_canonical();
        let mut state = self.state();
        let mine = state.per_address.get(&ip).copied().unwrap_or(0);
        if state.total >= self.total || (!ip.is_loopback() && mine >= self.per_address) {
            drop(state);
            self.warn(ip);
            return None;
        }
        state.total += 1;
        *state.per_address.entry(ip).or_default() += 1;
        Some(Slot {
            conns: self.clone(),
            ip,
        })
    }

    /// Open connections in all and from `ip`.
    pub fn open(&self, ip: IpAddr) -> (usize, usize) {
        let state = self.state();
        let mine = state.per_address.get(&ip.to_canonical()).copied();
        (state.total, mine.unwrap_or(0))
    }

    /// A warning at most once a minute: a flood must not flood the log.
    fn warn(&self, ip: IpAddr) {
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_or(0, |d| d.as_secs());
        let last = self.warned.load(Ordering::Relaxed);
        if now >= last + 60
            && self
                .warned
                .compare_exchange(last, now, Ordering::Relaxed, Ordering::Relaxed)
                .is_ok()
        {
            tracing::warn!(peer = %ip, "too many open connections: refusing new ones");
        } else {
            tracing::debug!(peer = %ip, "too many open connections: refused");
        }
    }
}

/// An admitted connection; dropping it frees the slot.
#[derive(Debug)]
pub struct Slot {
    conns: Connections,
    ip: IpAddr,
}

impl Drop for Slot {
    fn drop(&mut self) {
        let mut state = self.conns.state();
        state.total = state.total.saturating_sub(1);
        if let Some(n) = state.per_address.get_mut(&self.ip) {
            *n -= 1;
            if *n == 0 {
                state.per_address.remove(&self.ip);
            }
        }
    }
}

/// A stream that holds its [`Slot`] while it is open.
#[derive(Debug)]
pub struct Limited<S> {
    inner: S,
    _slot: Slot,
}

impl<S> Limited<S> {
    /// `inner` holding `slot`.
    pub fn new(inner: S, slot: Slot) -> Self {
        Self { inner, _slot: slot }
    }

    /// The wrapped stream.
    pub fn get_ref(&self) -> &S {
        &self.inner
    }
}

impl<S: AsyncRead + Unpin> AsyncRead for Limited<S> {
    fn poll_read(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<io::Result<()>> {
        Pin::new(&mut self.get_mut().inner).poll_read(cx, buf)
    }
}

impl<S: AsyncWrite + Unpin> AsyncWrite for Limited<S> {
    fn poll_write(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &[u8],
    ) -> Poll<io::Result<usize>> {
        Pin::new(&mut self.get_mut().inner).poll_write(cx, buf)
    }

    fn poll_flush(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        Pin::new(&mut self.get_mut().inner).poll_flush(cx)
    }

    fn poll_shutdown(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        Pin::new(&mut self.get_mut().inner).poll_shutdown(cx)
    }

    fn poll_write_vectored(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        bufs: &[io::IoSlice<'_>],
    ) -> Poll<io::Result<usize>> {
        Pin::new(&mut self.get_mut().inner).poll_write_vectored(cx, bufs)
    }

    fn is_write_vectored(&self) -> bool {
        self.inner.is_write_vectored()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ip(s: &str) -> IpAddr {
        s.parse().unwrap()
    }

    #[test]
    fn per_address_and_total_limits() {
        let conns = Connections::new(4, 2);
        let a1 = conns.admit(ip("192.168.1.2")).unwrap();
        let _a2 = conns.admit(ip("192.168.1.2")).unwrap();
        assert!(conns.admit(ip("192.168.1.2")).is_none(), "per address");
        // The IPv4-mapped form is the same address.
        assert!(conns.admit(ip("::ffff:192.168.1.2")).is_none());
        let _b = conns.admit(ip("192.168.1.3")).unwrap();
        let _c = conns.admit(ip("192.168.1.4")).unwrap();
        assert!(conns.admit(ip("192.168.1.5")).is_none(), "total");
        assert!(
            conns.admit(ip("127.0.0.1")).is_none(),
            "total binds loopback too"
        );
        drop(a1);
        assert_eq!(conns.open(ip("192.168.1.2")), (3, 1));
        let _a3 = conns.admit(ip("192.168.1.2")).unwrap();
    }

    #[test]
    fn loopback_has_no_per_address_cap() {
        let conns = Connections::new(10, 2);
        let slots: Vec<_> = (0..10)
            .map(|_| conns.admit(ip("127.0.0.1")).unwrap())
            .collect();
        assert_eq!(conns.open(ip("127.0.0.1")), (10, 10));
        drop(slots);
        assert_eq!(conns.open(ip("127.0.0.1")), (0, 0));
        assert!(conns.state().per_address.is_empty());
    }
}
