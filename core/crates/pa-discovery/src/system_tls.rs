// SPDX-License-Identifier: MPL-2.0
//! TLS to servers with a certificate of a public authority: one client
//! config for every HTTP and WebSocket client of the core (BUG-478).
//!
//! Desktop and Apple ask the system, so an authority the user installed
//! counts. On Android the system answers only through a Java class and a JVM
//! handle; without them `rustls-platform-verifier`, the default of reqwest,
//! panics on the first certificate. There the authorities of Mozilla decide,
//! as for the metadata providers. An app is not told of authorities the user
//! adds on Android anyway; the certificate of an own server can be pinned.

use std::sync::Arc;

use rustls::ClientConfig;
use rustls::client::WantsClientCert;
use rustls::{ConfigBuilder, WantsVerifier};

/// ALPN of clients that speak HTTP/1.1 only.
pub const HTTP1: &[&[u8]] = &[b"http/1.1"];
/// ALPN of clients that speak HTTP/2 too.
pub const HTTP2: &[&[u8]] = &[b"h2", b"http/1.1"];

/// A client config (`ring` provider, no client certificate) that trusts
/// public authorities; `alpn` are the protocols offered, best first.
pub fn system_client_config(alpn: &[&[u8]]) -> Result<ClientConfig, rustls::Error> {
    let provider = Arc::new(crate::pin::ring_provider());
    let builder =
        ClientConfig::builder_with_provider(provider).with_safe_default_protocol_versions()?;
    let mut config = trusted(builder)?.with_no_client_auth();
    config.alpn_protocols = alpn.iter().map(|p| p.to_vec()).collect();
    Ok(config)
}

type Verified = ConfigBuilder<ClientConfig, WantsClientCert>;

#[cfg(not(target_os = "android"))]
fn trusted(builder: ConfigBuilder<ClientConfig, WantsVerifier>) -> Result<Verified, rustls::Error> {
    use rustls_platform_verifier::BuilderVerifierExt as _;
    builder.with_platform_verifier()
}

#[cfg(target_os = "android")]
fn trusted(builder: ConfigBuilder<ClientConfig, WantsVerifier>) -> Result<Verified, rustls::Error> {
    Ok(mozilla(builder))
}

/// The authorities built into the core.
#[cfg(any(target_os = "android", test))]
fn mozilla(builder: ConfigBuilder<ClientConfig, WantsVerifier>) -> Verified {
    let mut roots = rustls::RootCertStore::empty();
    roots.extend(webpki_roots::TLS_SERVER_ROOTS.iter().cloned());
    builder.with_root_certificates(roots)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_config_for_every_system() {
        let config = system_client_config(HTTP2).unwrap();
        assert_eq!(
            config.alpn_protocols,
            [b"h2".to_vec(), b"http/1.1".to_vec()]
        );
        let provider = Arc::new(crate::pin::ring_provider());
        let builder = ClientConfig::builder_with_provider(provider)
            .with_safe_default_protocol_versions()
            .unwrap();
        let _ = mozilla(builder).with_no_client_auth();
    }
}
