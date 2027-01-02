// SPDX-License-Identifier: MPL-2.0

//! Encrypted connections to the mail service and to ntfy. One list says whom
//! to believe: that of the system, to which the owner may add a certificate.

use std::{
    fmt,
    io::{Read, Write},
    sync::Arc,
};

use rustls::{
    CertificateError, ClientConfig, ClientConnection, DigitallySignedStruct, Error, RootCertStore,
    SignatureScheme, StreamOwned,
    client::{
        WebPkiServerVerifier,
        danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier},
        verify_server_name,
    },
    crypto::{CryptoProvider, verify_tls12_signature, verify_tls13_signature},
    pki_types::{CertificateDer, ServerName, UnixTime},
    server::ParsedCertificate,
};
use ureq::{
    Error as HttpError,
    unversioned::transport::{
        Buffers, ConnectionDetails, Connector, Either, LazyBuffers, NextTimeout, Transport,
        TransportAdapter,
        time::{Duration, Instant},
    },
};
use x509_parser::prelude::{FromDer, X509Certificate, X509Error, X509Extension, X509Version};

/// The certificates the system trusts.
pub fn system_roots() -> Vec<CertificateDer<'static>> {
    rustls_native_certs::load_native_certs().certs
}

/// BUG-116: rustls deprecated its ring provider; the whole workspace keeps it
/// until aws-lc-rs builds on every platform.
#[allow(deprecated)]
fn ring() -> CryptoProvider {
    rustls::crypto::ring::default_provider()
}

pub fn config(roots: &[CertificateDer<'static>]) -> Result<Arc<ClientConfig>, Error> {
    let provider = Arc::new(ring());
    let listed = Listed {
        list: roots.to_vec(),
        provider: Arc::clone(&provider),
    };
    let config = ClientConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()?
        // Every check is made, see `Listed`.
        .dangerous()
        .with_custom_certificate_verifier(Arc::new(listed))
        .with_no_client_auth();
    Ok(Arc::new(config))
}

/// Believes whom the list vouches for: as rustls does, and also a server whose
/// certificate is in the list itself. Such is the one that `openssl req -x509`
/// makes for a server at home: it calls itself an authority, and rustls takes
/// no authority for a server.
#[derive(Debug)]
struct Listed {
    list: Vec<CertificateDer<'static>>,
    provider: Arc<CryptoProvider>,
}

fn bad(_: X509Error) -> Error {
    CertificateError::BadEncoding.into()
}

fn read<'a>(cert: &'a CertificateDer) -> Result<X509Certificate<'a>, Error> {
    let (_, x) = X509Certificate::from_der(cert).map_err(|e| bad(e.into()))?;
    Ok(x)
}

/// Its dates, and that it is for servers.
fn in_use(x: &X509Certificate, now: UnixTime) -> Result<(), Error> {
    let now = i64::try_from(now.as_secs()).unwrap_or(i64::MAX);
    if now < x.validity().not_before.timestamp() {
        return Err(CertificateError::NotValidYet.into());
    }
    if now > x.validity().not_after.timestamp() {
        return Err(CertificateError::Expired.into());
    }
    match x.extended_key_usage().map_err(bad)? {
        Some(use_) if !use_.value.any && !use_.value.server_auth => {
            Err(CertificateError::InvalidPurpose.into())
        }
        _ => Ok(()),
    }
}

/// A certificate of the list vouches for others: rustls asks no more of it than
/// a name and a key. One that is out of date does not, nor one that is only
/// that of a server.
fn vouches(cert: &CertificateDer, now: UnixTime) -> Result<bool, Error> {
    let x = read(cert)?;
    in_use(&x, now)?;
    let strange = |e: &X509Extension| e.critical && e.parsed_extension().unsupported();
    if x.extensions().iter().any(strange) {
        return Err(CertificateError::UnhandledCriticalExtension.into());
    }
    // Before version 3 there was nowhere to say it.
    let authority = x.version() != X509Version::V3
        || x.basic_constraints()
            .map_err(bad)?
            .is_some_and(|b| b.value.ca);
    let signs = x.key_usage().map_err(bad)?;
    Ok(authority && signs.is_none_or(|u| u.value.key_cert_sign()))
}

impl ServerCertVerifier for Listed {
    fn verify_server_cert(
        &self,
        cert: &CertificateDer<'_>,
        between: &[CertificateDer<'_>],
        name: &ServerName<'_>,
        ocsp: &[u8],
        now: UnixTime,
    ) -> Result<ServerCertVerified, Error> {
        if self.list.iter().any(|c| c == cert) {
            verify_server_name(&ParsedCertificate::try_from(cert)?, name)?;
            in_use(&read(cert)?, now)?;
            return Ok(ServerCertVerified::assertion());
        }
        let mut roots = RootCertStore::empty();
        let list = self.list.iter();
        let list = list.filter(|c| vouches(c, now).unwrap_or(false));
        roots.add_parsable_certificates(list.cloned());
        if roots.is_empty() {
            return Err(CertificateError::UnknownIssuer.into());
        }
        let provider = Arc::clone(&self.provider);
        WebPkiServerVerifier::builder_with_provider(Arc::new(roots), provider)
            .build()
            .map_err(|e| Error::General(e.to_string()))?
            .verify_server_cert(cert, between, name, ocsp, now)
    }

    // That the server has the key of its certificate.

    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, Error> {
        let known = &self.provider.signature_verification_algorithms;
        verify_tls12_signature(message, cert, dss, known)
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, Error> {
        let known = &self.provider.signature_verification_algorithms;
        verify_tls13_signature(message, cert, dss, known)
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        let known = &self.provider.signature_verification_algorithms;
        known.supported_schemes()
    }
}

/// TLS for ureq with a config of [`config`]: ureq's own takes only a list. The
/// rest is as in `ureq::unversioned::transport::RustlsConnector`.
#[derive(Debug)]
pub struct Https(pub Arc<ClientConfig>);

impl<In: Transport> Connector<In> for Https {
    type Out = Either<In, Encrypted>;

    fn connect(
        &self,
        details: &ConnectionDetails,
        chained: Option<In>,
    ) -> Result<Option<Self::Out>, HttpError> {
        let Some(open) = chained else {
            return Ok(None);
        };
        if !details.needs_tls() || open.is_tls() {
            return Ok(Some(Either::A(open)));
        }
        let host = details.uri.host().unwrap_or_default();
        let name = ServerName::try_from(host.trim_matches(['[', ']']).to_string())
            .map_err(|_| HttpError::Tls("not a name of a server"))?;
        let mut conn = ClientConnection::new(Arc::clone(&self.0), name)?;
        let mut sock = TransportAdapter::new(open.boxed(), Arc::clone(&details.current_time));
        // The time began before the connection was there.
        let mut timeout = details.timeout;
        if let (Duration::Exact(left), Instant::Exact(start)) = (&mut timeout.after, &details.now) {
            *left = left.saturating_sub(start.elapsed());
        }
        sock.set_timeout(timeout);
        conn.complete_io(&mut sock)?;
        Ok(Some(Either::B(Encrypted {
            buffers: LazyBuffers::new(
                details.config.input_buffer_size(),
                details.config.output_buffer_size(),
            ),
            stream: StreamOwned::new(conn, sock),
        })))
    }
}

pub struct Encrypted {
    buffers: LazyBuffers,
    stream: StreamOwned<ClientConnection, TransportAdapter>,
}

impl fmt::Debug for Encrypted {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("Encrypted")
    }
}

impl Transport for Encrypted {
    fn buffers(&mut self) -> &mut dyn Buffers {
        &mut self.buffers
    }

    fn transmit_output(&mut self, amount: usize, timeout: NextTimeout) -> Result<(), HttpError> {
        self.stream.get_mut().set_timeout(timeout);
        let output = &self.buffers.output()[..amount];
        self.stream.write_all(output)?;
        Ok(())
    }

    fn await_input(&mut self, timeout: NextTimeout) -> Result<bool, HttpError> {
        self.stream.get_mut().set_timeout(timeout);
        let n = self.stream.read(self.buffers.input_append_buf())?;
        self.buffers.input_appended(n);
        Ok(n > 0)
    }

    fn is_open(&mut self) -> bool {
        self.stream.get_mut().get_mut().is_open()
    }

    fn is_tls(&self) -> bool {
        true
    }
}

#[cfg(test)]
pub mod tests {
    use rcgen::{
        BasicConstraints, CertificateParams, CertifiedIssuer, CustomExtension,
        ExtendedKeyUsagePurpose, IsCa, KeyPair, KeyUsagePurpose, date_time_ymd,
    };
    use rustls::{ServerConfig, pki_types::PrivatePkcs8KeyDer};

    use super::*;

    /// A certificate for 127.0.0.1; `ca`: it calls itself an authority.
    pub fn params(ca: bool) -> CertificateParams {
        let mut p = CertificateParams::new(["127.0.0.1".to_string()]).unwrap();
        if ca {
            p.is_ca = IsCa::Ca(BasicConstraints::Unconstrained);
        }
        p
    }

    /// What a server with a certificate of its own needs, and the certificate.
    pub fn server(params: &CertificateParams) -> (Arc<ServerConfig>, CertificateDer<'static>) {
        let key = KeyPair::generate().unwrap();
        let cert = params.self_signed(&key).unwrap().der().clone();
        let key = PrivatePkcs8KeyDer::from(key.serialize_der());
        let config = ServerConfig::builder_with_provider(Arc::new(ring()))
            .with_safe_default_protocol_versions()
            .unwrap()
            .with_no_client_auth()
            .with_single_cert(vec![cert.clone()], key.into())
            .unwrap();
        (Arc::new(config), cert)
    }

    /// The list is the only way in, and being in it is not enough.
    #[test]
    fn whom_to_believe() {
        let now = UnixTime::since_unix_epoch(std::time::Duration::from_secs(1_800_000_000));
        let ask = |list: &[&CertificateDer<'static>], cert: &CertificateDer, name: &str| {
            let list: Vec<_> = list.iter().map(|c| (*c).clone()).collect();
            let name = ServerName::try_from(name.to_string()).unwrap();
            let provider = Arc::new(ring());
            let all = Listed { list, provider };
            match all.verify_server_cert(cert, &[], &name, &[], now) {
                Ok(_) => "yes".to_string(),
                Err(Error::InvalidCertificate(e)) => {
                    let e = format!("{e:?}");
                    e.split([' ', '(', '{']).next().unwrap().into()
                }
                Err(e) => panic!("{e}"),
            }
        };
        let own = |p: &CertificateParams| server(p).1;
        const HERE: &str = "127.0.0.1";
        for ca in [true, false] {
            let (cert, other) = (own(&params(ca)), own(&params(ca)));
            assert_eq!(ask(&[&other, &cert], &cert, HERE), "yes", "{ca}");
            // Another one with the same name and another key.
            assert_ne!(ask(&[&other], &cert, HERE), "yes", "{ca}");
            assert_eq!(ask(&[], &cert, HERE), "UnknownIssuer", "{ca}");
            let strange = ask(&[&cert], &cert, "127.0.0.2");
            assert!(strange.starts_with("NotValidForName"), "{strange}");

            let with = |change: fn(&mut CertificateParams)| {
                let mut p = params(ca);
                change(&mut p);
                let cert = own(&p);
                ask(&[&cert], &cert, HERE)
            };
            let old = with(|p| p.not_after = date_time_ymd(2026, 12, 31));
            assert!(old.starts_with("Expired"), "{old}");
            let early = with(|p| p.not_before = date_time_ymd(2050, 1, 1));
            assert!(early.starts_with("NotValidYet"), "{early}");
            let client =
                with(|p| p.extended_key_usages = vec![ExtendedKeyUsagePurpose::ClientAuth]);
            assert!(client.starts_with("InvalidPurpose"), "{client}");
            for purpose in [
                ExtendedKeyUsagePurpose::ServerAuth,
                ExtendedKeyUsagePurpose::Any,
            ] {
                let mut p = params(ca);
                p.extended_key_usages = vec![ExtendedKeyUsagePurpose::ClientAuth, purpose];
                let cert = own(&p);
                assert_eq!(ask(&[&cert], &cert, HERE), "yes");
            }
        }

        // An authority of one's own, and what it signed.
        let mut p = params(true);
        p.subject_alt_names.clear();
        let home = CertifiedIssuer::self_signed(p, KeyPair::generate().unwrap()).unwrap();
        let sign = |ca| {
            let key = KeyPair::generate().unwrap();
            let cert = params(ca).signed_by(&key, &home).unwrap();
            cert.der().clone()
        };
        let (leaf, below, home) = (sign(false), sign(true), home.der().clone());
        assert_eq!(ask(&[&home], &leaf, HERE), "yes");
        assert_eq!(ask(&[&leaf], &leaf, HERE), "yes");
        // An authority that is not in the list is no server.
        assert_ne!(ask(&[&home], &below, HERE), "yes");
        assert!(ask(&[&home], &home, HERE).starts_with("NotValidForName"));

        // What the list has is not enough to vouch for others.
        let signed = |change: fn(&mut CertificateParams)| {
            let mut p = params(true);
            change(&mut p);
            let home = CertifiedIssuer::self_signed(p, KeyPair::generate().unwrap()).unwrap();
            let key = KeyPair::generate().unwrap();
            let leaf = params(false).signed_by(&key, &home).unwrap();
            ask(&[home.der()], leaf.der(), HERE)
        };
        assert_eq!(signed(|_| {}), "yes");
        assert_eq!(
            signed(|p| p.key_usages = vec![KeyUsagePurpose::KeyCertSign]),
            "yes"
        );
        for (why, change) in [
            (
                "out of date",
                (|p| p.not_after = date_time_ymd(2026, 12, 31)) as fn(&mut CertificateParams),
            ),
            ("too early", |p| p.not_before = date_time_ymd(2050, 1, 1)),
            ("no authority", |p| p.is_ca = IsCa::ExplicitNoCa),
            ("not said", |p| p.is_ca = IsCa::NoCa),
            ("signs no certificates", |p| {
                p.key_usages = vec![KeyUsagePurpose::DigitalSignature];
            }),
            ("for clients", |p| {
                p.extended_key_usages = vec![ExtendedKeyUsagePurpose::ClientAuth];
            }),
            ("a rule that is not known here", |p| {
                let mut rule = CustomExtension::from_oid_content(&[1, 2, 3, 4], vec![5, 0]);
                rule.set_criticality(true);
                p.custom_extensions = vec![rule];
            }),
        ] {
            assert_eq!(signed(change), "UnknownIssuer", "{why}");
        }
    }
}
