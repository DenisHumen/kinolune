// SPDX-License-Identifier: MPL-2.0
//! Mutual authentication of a sync connection (`hello.nonce` + `auth`).
//!
//! Each side puts a fresh random [`nonce`] into its `hello`. Having the
//! peer's `hello`, a side answers `auth{sig}` with [`prove`]: an Ed25519
//! signature over both device ids and both nonces. The other side checks
//! it with [`verify`] against its roster: an unknown or revoked device, or
//! a bad signature, gets `error{unauthorized}`.
//!
//! This proves who is at the other end of the transport; it does not
//! encrypt the channel. Confidentiality and channel binding come from the
//! transport (TLS of the server, SRV-004; Noise for LAN P2P, SYNC-006).

use crate::codec::{self, Transcript};
use crate::identity::DeviceIdentity;
use crate::roster::{Member, Roster};
use crate::{Error, Result};

/// Length of a nonce in hex characters (32 random bytes).
pub const NONCE_LEN: usize = 64;

/// A fresh nonce for `hello`.
pub fn nonce() -> Result<String> {
    Ok(codec::to_hex(&codec::random::<32>()?))
}

/// The second half of a [`bound_nonce`].
fn commitment(random_hex: &str, fingerprint: &str) -> String {
    let mut t = Transcript::new("kinolune.hub.nonce.v1");
    t.put_str(random_hex).put_str(fingerprint);
    codec::to_hex(&codec::sha256(t.bytes())[..NONCE_LEN / 4])
}

/// A nonce for the `hello` of a server whose TLS certificate has
/// `fingerprint` (`sha256:<hex>`), SYNC-023: 16 random bytes and 16 bytes
/// of a hash over them and the fingerprint. The server signs its nonce, so
/// a device that found the server by itself (mDNS says nothing it could
/// trust) learns that the certificate it sees is the server's own. To
/// anybody else it is a nonce like any other.
pub fn bound_nonce(fingerprint: &str) -> Result<String> {
    let random = codec::to_hex(&codec::random::<16>()?);
    let bound = commitment(&random, fingerprint);
    Ok(random + &bound)
}

/// Whether `nonce` was made by [`bound_nonce`] for `fingerprint`.
#[must_use]
pub fn is_bound(nonce: &str, fingerprint: &str) -> bool {
    nonce.len() == NONCE_LEN
        && nonce
            .split_at_checked(NONCE_LEN / 2)
            .is_some_and(|(random, bound)| commitment(random, fingerprint) == bound)
}

fn transcript(
    prover: &str,
    verifier: &str,
    prover_nonce: &str,
    verifier_nonce: &str,
) -> Transcript {
    let mut t = Transcript::new("kinolune.sync.auth.v1");
    t.put_str(prover)
        .put_str(verifier)
        .put_str(prover_nonce)
        .put_str(verifier_nonce);
    t
}

/// The `auth.sig` of `identity` for a peer `verifier_id` that sent
/// `verifier_nonce`; `own_nonce` is the nonce of our own `hello`.
pub fn prove(
    identity: &DeviceIdentity,
    verifier_id: &str,
    own_nonce: &str,
    verifier_nonce: &str,
) -> String {
    let t = transcript(identity.device_id(), verifier_id, own_nonce, verifier_nonce);
    codec::to_hex(&identity.sign(t.bytes()))
}

/// Checks the `auth.sig` of `prover_id` (whose `hello` had `prover_nonce`)
/// for us (`verifier_id`, nonce `verifier_nonce`). Returns its record.
pub fn verify<'a>(
    roster: &'a Roster,
    prover_id: &str,
    verifier_id: &str,
    prover_nonce: &str,
    verifier_nonce: &str,
    sig: &str,
) -> Result<&'a Member> {
    let records = roster.authorize(prover_id)?;
    if prover_nonce.len() != NONCE_LEN || verifier_nonce.len() != NONCE_LEN {
        return Err(Error::Invalid("nonce"));
    }
    let sig = codec::from_hex_array::<64>(sig)?;
    let t = transcript(prover_id, verifier_id, prover_nonce, verifier_nonce);
    records
        .into_iter()
        .find(|m| m.keys.verify(t.bytes(), &sig, "auth").is_ok())
        .ok_or(Error::BadSignature("auth"))
}

/// Whether `prover_id` was removed from the family and signed as in
/// [`verify`] with the keys it had there: it may be told so (BUG-641).
#[must_use]
pub fn verify_removed(
    roster: &Roster,
    prover_id: &str,
    verifier_id: &str,
    prover_nonce: &str,
    verifier_nonce: &str,
    sig: &str,
) -> bool {
    if !matches!(roster.authorize(prover_id), Err(Error::Revoked(_)))
        || prover_nonce.len() != NONCE_LEN
        || verifier_nonce.len() != NONCE_LEN
    {
        return false;
    }
    let Ok(sig) = codec::from_hex_array::<64>(sig) else {
        return false;
    };
    let t = transcript(prover_id, verifier_id, prover_nonce, verifier_nonce);
    roster
        .records_of(prover_id)
        .any(|m| m.keys.verify(t.bytes(), &sig, "auth").is_ok())
}

/// What a server signs with its challenge (SRV-029): this challenge was
/// made by it, behind the certificate with `fingerprint`.
fn challenge_transcript(server_id: &str, challenge: &str, fingerprint: &str) -> Transcript {
    let mut t = Transcript::new("kinolune.server.challenge.v1");
    t.put_str(server_id).put_str(challenge).put_str(fingerprint);
    t
}

/// The signature a server sends with its sign-in `challenge`: a device sees
/// from it that the certificate it is connected to is this server's own, and
/// not that of a machine in between that passes the challenge on.
pub fn prove_challenge(server: &DeviceIdentity, challenge: &str, fingerprint: &str) -> String {
    let t = challenge_transcript(server.device_id(), challenge, fingerprint);
    codec::to_hex(&server.sign(t.bytes()))
}

/// Checks [`prove_challenge`] of `server_id` for the certificate
/// `fingerprint` that this device sees.
pub fn verify_challenge<'a>(
    roster: &'a Roster,
    server_id: &str,
    challenge: &str,
    fingerprint: &str,
    sig: &str,
) -> Result<&'a Member> {
    let sig = codec::from_hex_array::<64>(sig)?;
    let t = challenge_transcript(server_id, challenge, fingerprint);
    roster
        .authorize(server_id)?
        .into_iter()
        .find(|m| m.keys.verify(t.bytes(), &sig, "auth").is_ok())
        .ok_or(Error::BadSignature("auth"))
}

/// A sign-in to the own server as an account with the device key (SRV-029).
/// Unlike [`prove`] it names the certificate the device is connected to and
/// the account, so it is of no use to a server that passes it on.
#[derive(Debug, Clone, Copy)]
pub struct AccountSignIn<'a> {
    pub device_id: &'a str,
    pub server_id: &'a str,
    /// The device's own fresh nonce.
    pub nonce: &'a str,
    /// The server's.
    pub challenge: &'a str,
    /// Of the server's TLS certificate, `sha256:<hex>`.
    pub fingerprint: &'a str,
    /// The account name as it is sent.
    pub user: &'a str,
}

impl AccountSignIn<'_> {
    fn transcript(&self) -> Transcript {
        let mut t = Transcript::new("kinolune.server.sign-in.v1");
        t.put_str(self.device_id)
            .put_str(self.server_id)
            .put_str(self.nonce)
            .put_str(self.challenge)
            .put_str(self.fingerprint)
            .put_str(self.user);
        t
    }

    /// The signature of the device.
    #[must_use]
    pub fn sign(&self, identity: &DeviceIdentity) -> String {
        codec::to_hex(&identity.sign(self.transcript().bytes()))
    }

    /// Checks it against `roster`. Returns the device's record.
    pub fn verify<'r>(&self, roster: &'r Roster, sig: &str) -> Result<&'r Member> {
        let records = roster.authorize(self.device_id)?;
        if self.nonce.len() != NONCE_LEN || self.challenge.len() != NONCE_LEN {
            return Err(Error::Invalid("nonce"));
        }
        let sig = codec::from_hex_array::<64>(sig)?;
        let t = self.transcript();
        records
            .into_iter()
            .find(|m| m.keys.verify(t.bytes(), &sig, "auth").is_ok())
            .ok_or(Error::BadSignature("auth"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::roster::DeviceKind;

    #[test]
    fn a_bound_nonce_names_one_certificate() {
        let n = bound_nonce("sha256:aa").unwrap();
        assert_eq!(n.len(), NONCE_LEN);
        assert!(is_bound(&n, "sha256:aa"));
        assert!(!is_bound(&n, "sha256:ab"));
        assert!(!is_bound(&nonce().unwrap(), "sha256:aa"));
        assert!(!is_bound("", "sha256:aa"));
        assert_ne!(n, bound_nonce("sha256:aa").unwrap());
    }

    #[test]
    fn an_account_sign_in_names_certificate_and_account() {
        let home = DeviceIdentity::generate("home").unwrap();
        let tv = DeviceIdentity::generate("tv").unwrap();
        let mut roster = Roster::found(&home, "Home", DeviceKind::Server, 1).unwrap();
        roster
            .admit(&home, "tv", "TV", DeviceKind::Tv, tv.public(), 2)
            .unwrap();
        let (own, challenge) = (nonce().unwrap(), nonce().unwrap());
        let vouch = prove_challenge(&home, &challenge, "sha256:aa");
        verify_challenge(&roster, "home", &challenge, "sha256:aa", &vouch).unwrap();
        assert!(verify_challenge(&roster, "home", &challenge, "sha256:bb", &vouch).is_err());
        assert!(verify_challenge(&roster, "home", &own, "sha256:aa", &vouch).is_err());
        assert!(verify_challenge(&roster, "tv", &challenge, "sha256:aa", &vouch).is_err());

        let good = AccountSignIn {
            device_id: "tv",
            server_id: "home",
            nonce: &own,
            challenge: &challenge,
            fingerprint: "sha256:aa",
            user: "Anna",
        };
        let sig = good.sign(&tv);
        good.verify(&roster, &sig).unwrap();
        for bad in [
            AccountSignIn {
                fingerprint: "sha256:bb",
                ..good
            },
            AccountSignIn {
                user: "Ben",
                ..good
            },
            AccountSignIn {
                server_id: "other",
                ..good
            },
        ] {
            assert!(bad.verify(&roster, &sig).is_err());
        }
        // The proof of the sync connection is no sign-in, and the reverse.
        let sync = prove(&tv, "home", &own, &challenge);
        assert!(good.verify(&roster, &sync).is_err());
        assert!(verify(&roster, "tv", "home", &own, &challenge, &sig).is_err());
    }

    #[test]
    fn prove_and_verify() {
        let hub = DeviceIdentity::generate("hub").unwrap();
        let tv = DeviceIdentity::generate("tv").unwrap();
        let stranger = DeviceIdentity::generate("pc").unwrap();
        let mut roster = Roster::found(&hub, "Hub", DeviceKind::Server, 1).unwrap();
        roster
            .admit(&hub, "tv", "TV", DeviceKind::Tv, tv.public(), 2)
            .unwrap();
        let (n_hub, n_tv) = (nonce().unwrap(), nonce().unwrap());
        assert_ne!(n_hub, n_tv);

        let sig = prove(&tv, "hub", &n_tv, &n_hub);
        verify(&roster, "tv", "hub", &n_tv, &n_hub, &sig).unwrap();
        // Replay against a fresh nonce, a swapped role or another verifier fails.
        let fresh = nonce().unwrap();
        assert!(verify(&roster, "tv", "hub", &n_tv, &fresh, &sig).is_err());
        assert!(verify(&roster, "tv", "other", &n_tv, &n_hub, &sig).is_err());
        // The hub proves itself the same way.
        let sig = prove(&hub, "tv", &n_hub, &n_tv);
        verify(&roster, "hub", "tv", &n_hub, &n_tv, &sig).unwrap();

        let sig = prove(&stranger, "hub", &n_tv, &n_hub);
        assert!(matches!(
            verify(&roster, "pc", "hub", &n_tv, &n_hub, &sig),
            Err(Error::Unknown(_))
        ));
        // A stranger claiming the TV's id has the wrong key.
        let forged = DeviceIdentity::generate("tv").unwrap();
        let sig = prove(&forged, "hub", &n_tv, &n_hub);
        assert!(matches!(
            verify(&roster, "tv", "hub", &n_tv, &n_hub, &sig),
            Err(Error::BadSignature(_))
        ));

        roster.revoke(&hub, "tv", 3).unwrap();
        let sig = prove(&tv, "hub", &n_tv, &n_hub);
        assert!(matches!(
            verify(&roster, "tv", "hub", &n_tv, &n_hub, &sig),
            Err(Error::Revoked(_))
        ));
    }
}
