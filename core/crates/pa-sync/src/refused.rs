// SPDX-License-Identifier: MPL-2.0
//! Devices the user did not let in (SUB-043, ADR-0263 §6): the answer «Нет,
//! не я» on one device closes the question on every device of the family and
//! stays until the user takes it back.
//!
//! It travels as a `setting.set` op with the key
//! `family/refused/<signing key, hex>`: one last-writer-wins register per
//! device, and an older build passes it on like any setting it does not know.

use serde::{Deserialize, Serialize};

use crate::Error;
use crate::op::OpBody;

/// Prefix of the keys.
pub const PREFIX: &str = "family/refused/";

/// A device that was not let in.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RefusedDevice {
    /// Its signing key, hex: the id of its join request.
    #[serde(skip)]
    pub key: String,
    /// The name it gave itself.
    pub name: String,
    /// `phone`, `tablet`, `tv`, `desktop`, `server`, `other`.
    pub kind: String,
    /// When it was refused, Unix ms.
    pub at_ms: u64,
}

/// Whether `key` is a signing key in hex.
pub fn is_key(key: &str) -> bool {
    key.len() == 64 && key.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

/// The op that refuses `key`, or (`None`) takes that back.
pub fn set_op(key: &str, device: Option<&RefusedDevice>) -> Result<OpBody, Error> {
    if !is_key(key) {
        return Err(Error::Invalid("device key"));
    }
    Ok(OpBody::Setting {
        key: format!("{PREFIX}{key}"),
        value: device
            .map(serde_json::to_string)
            .transpose()
            .map_err(|_| Error::Invalid("refused device"))?,
    })
}

/// `(device key, value)` of an op about a refused device; `None` for others.
pub fn parse(body: &OpBody) -> Option<(&str, Option<RefusedDevice>)> {
    let OpBody::Setting { key, value } = body else {
        return None;
    };
    let key = key.strip_prefix(PREFIX).filter(|k| is_key(k))?;
    match value {
        None => Some((key, None)),
        Some(value) => Some((key, Some(decode(key, value)?))),
    }
}

/// A stored value.
pub fn decode(key: &str, value: &str) -> Option<RefusedDevice> {
    let device: RefusedDevice = serde_json::from_str(value).ok()?;
    let short = |s: &str, max| s.len() <= max && !s.chars().any(char::is_control);
    (short(&device.name, 64) && short(&device.kind, 16)).then(|| RefusedDevice {
        key: key.to_owned(),
        ..device
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_answer_round_trips_and_is_a_setting_for_older_builds() {
        let key = "ab".repeat(32);
        let device = RefusedDevice {
            key: key.clone(),
            name: "MacBook Air".into(),
            kind: "desktop".into(),
            at_ms: 7,
        };
        let op = set_op(&key, Some(&device)).unwrap();
        assert!(op.validate().is_ok());
        assert!(!op.is_tombstone());
        assert_eq!(parse(&op), Some((key.as_str(), Some(device))));
        let back = set_op(&key, None).unwrap();
        assert!(back.validate().is_ok() && back.is_tombstone());
        assert_eq!(parse(&back), Some((key.as_str(), None)));
        assert_eq!(back.register(), op.register());
        assert!(set_op("ab", None).is_err());
        let other = OpBody::Setting {
            key: "ui/default/ui_locale".into(),
            value: None,
        };
        assert_eq!(parse(&other), None);
    }
}
