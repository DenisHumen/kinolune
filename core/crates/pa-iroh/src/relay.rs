// SPDX-License-Identifier: MPL-2.0
//! The relay built into the server (optional, off by default).
//!
//! The free way out of the home (ADR-NNNN) for owners who can open one
//! TCP port of their router: the server runs an iroh relay on that port and
//! uses it as its home relay; apps get its URL in `/health`, and the
//! endpoints still switch to a direct path where the networks allow. Plain HTTP: what passes
//! through is end-to-end encrypted QUIC, and the relay handshake proves
//! each endpoint's key.

use std::net::SocketAddr;

use iroh_relay::server::{RelayConfig, RelayUrls, Server, ServerConfig};

use crate::{Error, parse_relay};

/// A running built-in relay; stops when dropped or [shut down](Self::shutdown).
pub struct BuiltinRelay {
    server: Server,
    url: String,
}

impl BuiltinRelay {
    /// Starts a relay on `listen`; apps reach it at `public_url`
    /// (`http://host:port` as seen from outside the home).
    ///
    /// # Errors
    ///
    /// [`Error::Invalid`] for a bad URL, [`Error::Bind`] if it cannot start.
    pub async fn spawn(listen: SocketAddr, public_url: &str) -> Result<Self, Error> {
        let listener = std::net::TcpListener::bind(listen)
            .map_err(|e| Error::Bind(format!("relay {listen}: {e}")))?;
        Self::from_listener(listener, public_url).await
    }

    /// Like [`Self::spawn`] on a socket already bound (tests: port 0).
    ///
    /// # Errors
    ///
    /// As [`Self::spawn`].
    pub async fn from_listener(
        listener: std::net::TcpListener,
        public_url: &str,
    ) -> Result<Self, Error> {
        let url = parse_relay(public_url)?;
        listener.set_nonblocking(true)?;
        let mut relay = RelayConfig::from_http_listener(listener)
            .map_err(|e| Error::Bind(format!("relay: {e}")))?;
        relay.relay_urls = Some(RelayUrls::new([url]).map_err(|e| Error::Invalid {
            what: "relay URL",
            why: e.to_string(),
        })?);
        let mut config = ServerConfig::default();
        config.relay = Some(relay);
        let server = Server::spawn(config)
            .await
            .map_err(|e| Error::Bind(format!("relay: {e}")))?;
        Ok(Self {
            server,
            url: public_url.trim().to_owned(),
        })
    }

    /// The URL apps use.
    #[must_use]
    pub fn url(&self) -> &str {
        &self.url
    }

    /// Where it listens.
    #[must_use]
    pub fn local_addr(&self) -> Option<SocketAddr> {
        self.server.http_addr()
    }

    /// Stops it.
    pub async fn shutdown(self) {
        if let Err(e) = self.server.shutdown().await {
            tracing::debug!(error = %e, "relay: shutdown");
        }
    }
}
