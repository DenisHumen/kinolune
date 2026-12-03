// SPDX-License-Identifier: MPL-2.0
//! The family's keys for sync through a shared folder (BUG-040): the
//! folder transport signs and checks op lines with an
//! [`OpSigner`](pa_pairing::opsig::OpSigner), like a LAN link checks its
//! peer against the roster ([`pa_pairing::auth`]).

use pa_pairing::Error;
use pa_pairing::opsig::OpSigner;

use crate::folder::{FolderTrust, Refusal};

fn refusal(e: &Error) -> Refusal {
    match e {
        Error::Unknown(_) => Refusal::Unknown,
        Error::Revoked(_) => Refusal::Revoked,
        _ => Refusal::BadSignature,
    }
}

impl FolderTrust for OpSigner {
    fn device_id(&self) -> &str {
        OpSigner::device_id(self)
    }

    fn sign(&self, text: &str) -> String {
        OpSigner::sign(self, text)
    }

    fn check_device(&self, device: &str) -> Result<(), Refusal> {
        OpSigner::check_device(self, device).map_err(|e| refusal(&e))
    }

    fn verify(&self, device: &str, text: &str, sig: &str) -> Result<(), Refusal> {
        OpSigner::verify(self, device, text, sig).map_err(|e| refusal(&e))
    }
}
