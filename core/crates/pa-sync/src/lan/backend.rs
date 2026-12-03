// SPDX-License-Identifier: MPL-2.0
//! The LAN P2P transport as a [`SyncBackend`] (SUB-004): `send` publishes
//! ops on the [`LanNode`], `receive` drains its events. Free: it never asks
//! `Entitlements`.
//!
//! The LAN keeps its own cursors (the hub's journal, acks and pulls), so the
//! [`Cursors`] of `receive` stay as they are. Events other than ops and acks
//! (playback, input, music, uploads, family changes) are kept for the app:
//! [`LanBackend::take_events`].

use tokio::sync::mpsc::UnboundedReceiver;
use tokio::sync::mpsc::error::TryRecvError;

use super::{LanConfig, LanEvent, LanNode};
use crate::Op;
use crate::backend::{
    Apply, BackendError, BackendKind, BackendStatus, Cursors, Health, Received, Sent, SyncBackend,
};

/// One device's LAN path: the node and its events.
pub struct LanBackend {
    node: LanNode,
    rx: UnboundedReceiver<LanEvent>,
    events: Vec<LanEvent>,
    revoked: bool,
    closed: bool,
    last_ok_ms: Option<u64>,
    skipped: usize,
}

impl std::fmt::Debug for LanBackend {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("LanBackend")
            .field("device", &self.node.device_id())
            .field("revoked", &self.revoked)
            .finish_non_exhaustive()
    }
}

impl LanBackend {
    /// The backend over a started node and its event receiver.
    pub fn new(node: LanNode, rx: UnboundedReceiver<LanEvent>) -> Self {
        Self {
            node,
            rx,
            events: Vec::new(),
            revoked: false,
            closed: false,
            last_ok_ms: None,
            skipped: 0,
        }
    }

    /// Starts a node ([`LanNode::start`]) and wraps it.
    pub async fn start(config: LanConfig, family: pa_pairing::Family) -> std::io::Result<Self> {
        let (node, rx) = LanNode::start(config, family).await?;
        Ok(Self::new(node, rx))
    }

    /// The node (peers, hub, playback and the other LAN messages).
    pub fn node(&self) -> &LanNode {
        &self.node
    }

    /// Events of the last `receive`s other than ops and acks, oldest first.
    pub fn take_events(&mut self) -> Vec<LanEvent> {
        std::mem::take(&mut self.events)
    }
}

impl SyncBackend for LanBackend {
    fn kind(&self) -> BackendKind {
        BackendKind::Lan
    }

    fn send(&mut self, _me: &str, ops: &[Op], now_ms: u64) -> Result<Sent, BackendError> {
        if self.revoked {
            return Err(BackendError::Unpaired);
        }
        for op in ops {
            self.node.publish(op)?;
        }
        self.last_ok_ms = Some(now_ms);
        Ok(Sent {
            ops: ops.len(),
            ..Sent::default()
        })
    }

    fn receive(
        &mut self,
        _me: &str,
        _cursors: &mut Cursors,
        now_ms: u64,
        apply: &mut Apply<'_>,
    ) -> Result<Received, BackendError> {
        let mut received = Received::default();
        loop {
            match self.rx.try_recv() {
                Ok(LanEvent::Op(op)) => {
                    received.ops += 1;
                    match apply(&op) {
                        Ok(true) => received.changed += 1,
                        Ok(false) => {}
                        Err(_) => received.skipped += 1,
                    }
                }
                Ok(LanEvent::Acked(id)) => received.acked.push(id),
                Ok(event) => {
                    if event == LanEvent::Revoked {
                        self.revoked = true;
                    }
                    self.events.push(event);
                }
                Err(TryRecvError::Empty) => break,
                Err(TryRecvError::Disconnected) => {
                    self.closed = true;
                    break;
                }
            }
        }
        received.peers = self.node.links();
        received.peers.sort();
        self.skipped = received.skipped;
        self.last_ok_ms = Some(now_ms);
        Ok(received)
    }

    fn status(&self) -> BackendStatus {
        let mut peers = self.node.links();
        peers.sort();
        let health = if self.revoked {
            Health::Unpaired
        } else if self.closed {
            Health::Failed
        } else if peers.is_empty() {
            Health::Idle
        } else {
            Health::Online
        };
        BackendStatus {
            kind: Some(BackendKind::Lan),
            health,
            peers,
            last_ok_ms: self.last_ok_ms,
            error: match health {
                Health::Unpaired => Some(crate::backend::codes::UNPAIRED),
                Health::Failed => Some(crate::backend::codes::UNAVAILABLE),
                _ => None,
            },
            skipped: self.skipped,
        }
    }
}
