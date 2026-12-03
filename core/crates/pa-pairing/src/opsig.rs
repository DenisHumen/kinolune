// SPDX-License-Identifier: MPL-2.0
//! Signatures of sync ops kept where others can write (BUG-040).
//!
//! On the LAN a link proves who is at the other end ([`crate::auth`]), so
//! the ops it carries come from the family. A shared folder has no other
//! end: anyone who can write to the share can put a journal there. So every
//! op line a device writes into a folder carries an Ed25519 signature by
//! its device key over the family id, the device id and the exact op text,
//! and a reader applies the line only if the signature checks out against
//! an active record of that device in its roster.
//!
//! The family id binds a line to one family; the device id binds it to the
//! journal it came from. Replaying a genuine line elsewhere gives nothing:
//! ops are idempotent and ordered by their own clock.

use std::fmt;

use ed25519_dalek::{Signer, SigningKey};

use crate::codec::{self, Transcript};
use crate::family::Family;
use crate::roster::{Member, Roster};
use crate::{Error, Result};

/// Length of a signature in hex characters.
pub const SIG_LEN: usize = 128;

fn transcript(family: &str, device: &str, body: &str) -> Transcript {
    let mut t = Transcript::new("kinolune.sync.op.v1");
    t.put_str(family).put_str(device).put_str(body);
    t
}

/// Checks a signature of `device` over `body` against `roster`: the device
/// must have an active record whose key made it. Returns that record.
pub fn verify<'a>(roster: &'a Roster, device: &str, body: &str, sig: &str) -> Result<&'a Member> {
    let records = roster.authorize(device)?;
    if sig.len() != SIG_LEN {
        return Err(Error::Invalid("signature"));
    }
    let sig = codec::from_hex_array::<64>(sig)?;
    let t = transcript(roster.family_id(), device, body);
    records
        .into_iter()
        .find(|m| m.keys.verify(t.bytes(), &sig, "op").is_ok())
        .ok_or(Error::BadSignature("op"))
}

/// Signs this device's ops and checks the others' with a snapshot of the
/// roster. Holds a copy of the device's signing key (zeroed on drop);
/// `Debug` shows no key.
#[derive(Clone)]
pub struct OpSigner {
    device_id: String,
    key: SigningKey,
    roster: Roster,
}

impl OpSigner {
    /// The signer of `family`'s own device, with its current roster. Make a
    /// new one when the roster changes (a device joins or is removed).
    pub fn new(family: &Family) -> Self {
        Self {
            device_id: family.identity().device_id().to_owned(),
            key: family.identity().signing_key(),
            roster: family.roster().clone(),
        }
    }

    /// The device that signs.
    pub fn device_id(&self) -> &str {
        &self.device_id
    }

    /// The family the signatures are for.
    pub fn family_id(&self) -> &str {
        self.roster.family_id()
    }

    /// The roster the checks use.
    pub fn roster(&self) -> &Roster {
        &self.roster
    }

    /// Signature of this device over `body`, in hex.
    pub fn sign(&self, body: &str) -> String {
        let t = transcript(self.roster.family_id(), &self.device_id, body);
        codec::to_hex(&self.key.sign(t.bytes()).to_bytes())
    }

    /// Whether `device` has an active record: [`Error::Unknown`] for a
    /// device this roster does not know (yet), [`Error::Revoked`] for one
    /// removed from the family.
    pub fn check_device(&self, device: &str) -> Result<()> {
        self.roster.authorize(device).map(|_| ())
    }

    /// Checks a signature of `device` over `body`, see [`verify`].
    pub fn verify(&self, device: &str, body: &str, sig: &str) -> Result<()> {
        verify(&self.roster, device, body, sig).map(|_| ())
    }
}

impl fmt::Debug for OpSigner {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("OpSigner")
            .field("device_id", &self.device_id)
            .field("family_id", &self.roster.family_id())
            .finish_non_exhaustive()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::identity::DeviceIdentity;
    use crate::roster::DeviceKind;

    fn family() -> (Family, Family) {
        let hub = DeviceIdentity::generate("hub").unwrap();
        let tv = DeviceIdentity::generate("tv").unwrap();
        let tv_keys = tv.public();
        let mut hub = Family::found(hub, "Hub", DeviceKind::Server, 1).unwrap();
        hub.admit("tv", "TV", DeviceKind::Tv, tv_keys, 2).unwrap();
        let tv = Family::new(tv, hub.roster().clone(), hub.key().clone()).unwrap();
        (hub, tv)
    }

    #[test]
    fn sign_and_verify() {
        let (hub, tv) = family();
        let (hub, tv) = (OpSigner::new(&hub), OpSigner::new(&tv));
        let body = r#"{"schema_version":1,"data":{}}"#;
        let sig = tv.sign(body);
        assert_eq!(sig.len(), SIG_LEN);
        hub.verify("tv", body, &sig).unwrap();
        tv.verify("tv", body, &sig).unwrap();
        // Another text, another device id, a broken signature: refused.
        assert!(matches!(
            hub.verify("tv", "{}", &sig),
            Err(Error::BadSignature(_))
        ));
        assert!(matches!(
            hub.verify("hub", body, &sig),
            Err(Error::BadSignature(_))
        ));
        assert!(hub.verify("tv", body, &sig[2..]).is_err());
        assert!(matches!(
            hub.verify("pc", body, &sig),
            Err(Error::Unknown(_))
        ));
        assert!(format!("{hub:?}").contains("hub"));
    }

    #[test]
    fn a_stranger_with_a_member_id_or_another_family_is_refused() {
        let (hub, tv) = family();
        let hub = OpSigner::new(&hub);
        // A key that is not the TV's, claiming the TV's id.
        let fake = Family::found(
            DeviceIdentity::generate("tv").unwrap(),
            "TV",
            DeviceKind::Tv,
            1,
        )
        .unwrap();
        let body = "{}";
        let forged = OpSigner::new(&fake).sign(body);
        assert!(matches!(
            hub.verify("tv", body, &forged),
            Err(Error::BadSignature(_))
        ));
        // The TV's real key, but signing for another family.
        let tv = OpSigner::new(&tv);
        let mut other = tv.clone();
        other.roster = fake.roster().clone();
        assert!(hub.verify("tv", body, &other.sign(body)).is_err());
        hub.verify("tv", body, &tv.sign(body)).unwrap();
    }

    #[test]
    fn a_removed_device_is_refused() {
        let (mut hub, tv) = family();
        let tv = OpSigner::new(&tv);
        let sig = tv.sign("{}");
        hub.revoke("tv", 3).unwrap();
        let hub = OpSigner::new(&hub);
        assert!(matches!(hub.check_device("tv"), Err(Error::Revoked(_))));
        assert!(matches!(
            hub.verify("tv", "{}", &sig),
            Err(Error::Revoked(_))
        ));
    }
}
