// SPDX-License-Identifier: MPL-2.0
//! Joining the family over the LAN without a code (SYNC-015, ADR-0159 in
//! `docs/adr/0159-family-join-lan.md`), sans-IO.
//!
//! A new device sees the family's devices on mDNS (`_alpha-sync._tcp`,
//! TXT `fam`) and asks to join in three steps, each a `_alpha-pair._tcp`
//! announcement (BUG-043):
//!
//! 1. **Request.** The new device announces a [`JoinAsk`] with the TXT key
//!    [`TXT_JOIN`] (the family it asks for), its device id, name, kind,
//!    signing key and a commitment [`TXT_COMMIT`] to all of that and a
//!    secret nonce.
//! 2. **Answer.** Every trusted device of that family answers with a
//!    [`JoinAck`]: the commitment and a member nonce [`TXT_MEMBER_NONCE`],
//!    a keyed hash of the commitment under the family key (all members
//!    answer the same; nobody outside the family can predict it).
//! 3. **Reveal.** The new device adds its nonce [`TXT_REVEAL`] and the
//!    member nonce it took to the request. Now both sides show the same
//!    [`short code`](JoinAsk::short_code): 40 bits of a hash of the key,
//!    the family, both nonces.
//!
//! The commitment is published before the member nonce exists, so a
//! lookalike request cannot be ground offline to the victim's code: each
//! request is one try at 2^-40, and a member keeps at most
//! [`MAX_KNOWN`] requests. A forged answer to the new device does not help
//! either: its nonce is still secret then, so its code stays random to the
//! forger (and the member drops a reveal with a foreign member nonce).
//!
//! One "Allow" on any trusted device opens an ordinary pairing invitation
//! (`pa_pairing`, ADR-0026) for that device only (TXT [`TXT_FOR`]) with the
//! code [`JoinAsk::code`], and the new device joins it. That code is
//! derived from public data, so here SPAKE2 is no secret: what
//! authenticates both sides is the device keys that each side signs the
//! pairing transcript with. The member admits only the key it showed
//! (pinned from the request the user allowed): a stranger on the LAN that
//! races to the invitation cannot sign as that key and gets `pair.denied`.
//! The new device keeps only a family with the id it asked for: the id is
//! the hash of the founder's key, and a roster of that id must be signed
//! by the founder's chain, so nobody can push another family onto it.
//!
//! ```
//! use pa_pairing::{DeviceIdentity, DeviceKind};
//! use pa_sync::lan::join::{JoinAck, JoinAsk};
//!
//! let tv = DeviceIdentity::generate("ktv").unwrap();
//! let mut ask = JoinAsk::new(&tv, "TV", DeviceKind::Tv, "0123456789abcdef0123456789abcdef").unwrap();
//! let find = |txt: &[(String, String)], k: &str| -> Option<String> {
//!     txt.iter().find(|(n, _)| n == k).map(|(_, v)| v.clone())
//! };
//! // 1. The member sees the request: no code yet, the nonce is secret.
//! let txt = ask.to_txt();
//! let seen = JoinAsk::from_txt(|k| find(&txt, k)).unwrap();
//! assert_eq!(seen.short_code(), None);
//! // 2. It answers; 3. the new device reveals.
//! let ack = JoinAck::new(&[7; 32], &seen);
//! assert!(ask.take_ack(&ack));
//! let txt = ask.to_txt();
//! let seen = JoinAsk::from_txt(|k| find(&txt, k)).unwrap();
//! assert_eq!(seen.short_code(), ask.short_code());
//! assert_eq!(seen.code().unwrap().expose(), ask.code().unwrap().expose());
//! ```

use pa_pairing::pair::PairingCode;
use pa_pairing::{DeviceIdentity, DeviceKind, check_name};
use sha2::{Digest, Sha256};

/// TXT key of a join request: the family id it asks for.
pub const TXT_JOIN: &str = "join";
/// TXT key of an invitation opened for one requesting device: its id.
pub const TXT_FOR: &str = "for";
/// TXT key: the requesting device's signing key (hex).
pub const TXT_KEY: &str = "pk";
/// TXT key: the request's commitment (hex), see [`JoinAsk::commitment`].
pub const TXT_COMMIT: &str = "c";
/// TXT key: the request's nonce (hex), revealed after a member answered.
pub const TXT_REVEAL: &str = "rn";
/// TXT key: the member nonce (hex) of an answer, and of a revealed request.
pub const TXT_MEMBER_NONCE: &str = "mn";
/// TXT key of a member's answer to a request: the request's commitment.
pub const TXT_ACK: &str = "ack";
/// TXT key: the requesting device's kind.
pub const TXT_KIND: &str = "kind";
/// TXT key of a sync peer: its family id.
pub const TXT_FAMILY: &str = "fam";

/// How long a request stays shown (on the member, from when it was first
/// seen) and announced (on the new device).
pub const ASK_TTL_MS: u64 = 2 * 60 * 1000;
/// A declined device is not shown again for this long.
pub const DECLINE_COOLDOWN_MS: u64 = 10 * 60 * 1000;
/// Most requests a member shows at once. A shown request stays until it
/// runs out, goes, or the user answers it; the others wait in a queue.
pub const MAX_PENDING: usize = 4;
/// Most requests a member knows (shown, answered or queued) at once.
pub const MAX_KNOWN: usize = 16;
/// Most known requests from one address: a flood from one host cannot
/// take the queue.
pub const MAX_PER_ORIGIN: usize = 2;
/// Bits of the short code both screens show.
pub const SHORT_CODE_BITS: u32 = 40;
/// Port in the request's SRV record: nothing listens there (the new device
/// dials the member), DNS-SD only needs one. 9 is the discard port.
pub const ANNOUNCE_PORT: u16 = 9;

/// Why a request in a TXT record is not taken.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum JoinAskError {
    #[error("join request without {0}")]
    Missing(&'static str),
    #[error("join request with a bad {0}")]
    Invalid(&'static str),
}

/// A new device's request to join a family.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct JoinAsk {
    pub device_id: String,
    pub name: String,
    pub kind: DeviceKind,
    /// Its signing key: the member admits only this key.
    pub key: [u8; 32],
    /// The family it asks for.
    pub family_id: String,
    /// Commits to all of the above and [`nonce`](Self::nonce).
    pub commitment: [u8; 32],
    /// Fresh per request: a new request gets a new code. Only the asking
    /// device knows it until it reveals it.
    pub nonce: Option<[u8; 16]>,
    /// The member nonce of the answer it took: set once revealed.
    pub member_nonce: Option<[u8; 16]>,
}

/// A trusted device's answer to a request: its member nonce.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct JoinAck {
    pub commitment: [u8; 32],
    pub member_nonce: [u8; 16],
}

pub(crate) fn to_hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

fn from_hex<const N: usize>(text: &str) -> Option<[u8; N]> {
    if text.len() != N * 2 || !text.is_ascii() {
        return None;
    }
    let mut out = [0u8; N];
    for (i, byte) in out.iter_mut().enumerate() {
        *byte = u8::from_str_radix(&text[i * 2..i * 2 + 2], 16).ok()?;
    }
    Some(out)
}

fn is_family_id(id: &str) -> bool {
    id.len() == 32
        && id
            .bytes()
            .all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase())
}

fn kind_of(text: &str) -> DeviceKind {
    match text {
        "phone" => DeviceKind::Phone,
        "tablet" => DeviceKind::Tablet,
        "tv" => DeviceKind::Tv,
        "desktop" => DeviceKind::Desktop,
        "server" => DeviceKind::Server,
        _ => DeviceKind::Other,
    }
}

fn digest(parts: &[&[u8]]) -> [u8; 32] {
    let mut h = Sha256::new();
    for part in parts {
        h.update((part.len() as u64).to_be_bytes());
        h.update(part);
    }
    h.finalize().into()
}

/// Crockford base32: no I, L, O, U.
const BASE32: &[u8; 32] = b"0123456789ABCDEFGHJKMNPQRSTVWXYZ";

/// `XXXX-XXXX` of the first 40 bits of `bytes`.
fn short_text(bytes: &[u8; 32]) -> String {
    let mut bits = bytes[..5]
        .iter()
        .fold(0u64, |acc, b| (acc << 8) | u64::from(*b));
    let mut out = [0u8; 8];
    for c in out.iter_mut().rev() {
        *c = BASE32[(bits & 31) as usize];
        bits >>= 5;
    }
    let text = String::from_utf8_lossy(&out).into_owned();
    format!("{}-{}", &text[..4], &text[4..])
}

/// The short code both screens show: `XXXX-XXXX`, [`SHORT_CODE_BITS`] of a
/// hash of the device's key, the family, the request's commitment and both
/// nonces.
pub fn short_code(
    key: &[u8; 32],
    family_id: &str,
    commitment: &[u8; 32],
    nonce: &[u8; 16],
    member_nonce: &[u8; 16],
) -> String {
    short_text(&digest(&[
        b"kinolune.join.short.v2",
        key,
        family_id.as_bytes(),
        commitment,
        nonce,
        member_nonce,
    ]))
}

/// What a request commits to.
fn commit(
    device_id: &str,
    name: &str,
    kind: &str,
    key: &[u8; 32],
    family_id: &str,
    nonce: &[u8; 16],
) -> [u8; 32] {
    digest(&[
        b"kinolune.join.commit.v2",
        device_id.as_bytes(),
        name.as_bytes(),
        kind.as_bytes(),
        key,
        family_id.as_bytes(),
        nonce,
    ])
}

impl JoinAsk {
    /// A fresh request of `identity` to join `family_id`.
    pub fn new(
        identity: &DeviceIdentity,
        name: &str,
        kind: DeviceKind,
        family_id: &str,
    ) -> Result<Self, JoinAskError> {
        check_name(name).map_err(|_| JoinAskError::Invalid("name"))?;
        if !is_family_id(family_id) {
            return Err(JoinAskError::Invalid("family"));
        }
        let mut nonce = [0u8; 16];
        getrandom::fill(&mut nonce).map_err(|_| JoinAskError::Invalid("nonce"))?;
        let key = identity.public().sign;
        let device_id = identity.device_id().to_owned();
        Ok(Self {
            commitment: commit(&device_id, name, kind.as_str(), &key, family_id, &nonce),
            device_id,
            name: name.to_owned(),
            kind,
            key,
            family_id: family_id.to_owned(),
            nonce: Some(nonce),
            member_nonce: None,
        })
    }

    /// TXT entries of the request's announcement: the nonce and the member
    /// nonce only once it took an answer ([`take_ack`](Self::take_ack)).
    pub fn to_txt(&self) -> Vec<(String, String)> {
        let mut txt = vec![
            ("txtvers".into(), "2".into()),
            ("id".into(), self.device_id.clone()),
            ("name".into(), self.name.clone()),
            (TXT_KIND.into(), self.kind.as_str().into()),
            (TXT_JOIN.into(), self.family_id.clone()),
            (TXT_KEY.into(), to_hex(&self.key)),
            (TXT_COMMIT.into(), to_hex(&self.commitment)),
        ];
        if let (Some(nonce), Some(member)) = (self.nonce, self.member_nonce) {
            txt.push((TXT_REVEAL.into(), to_hex(&nonce)));
            txt.push((TXT_MEMBER_NONCE.into(), to_hex(&member)));
        }
        txt
    }

    /// A request from a TXT record (`get` looks a key up). A request of
    /// the first version (a public nonce, no commitment) is refused.
    pub fn from_txt<S: AsRef<str>>(get: impl Fn(&str) -> Option<S>) -> Result<Self, JoinAskError> {
        let need = |k: &'static str| {
            get(k)
                .filter(|v| !v.as_ref().is_empty())
                .ok_or(JoinAskError::Missing(k))
        };
        let device_id = need("id")?;
        let device_id = device_id.as_ref();
        if !pa_pairing::is_valid_device_id(device_id) {
            return Err(JoinAskError::Invalid("id"));
        }
        let name = need("name")?;
        let name = name.as_ref();
        check_name(name).map_err(|_| JoinAskError::Invalid("name"))?;
        let family_id = need(TXT_JOIN)?;
        let family_id = family_id.as_ref();
        if !is_family_id(family_id) {
            return Err(JoinAskError::Invalid("family"));
        }
        // The kind as sent is committed to (a newer device may send a kind
        // this build does not know: shown as Other).
        let kind_text = get(TXT_KIND);
        let kind_text = kind_text.as_ref().map_or("", AsRef::as_ref);
        let kind = kind_of(kind_text);
        let key = from_hex(need(TXT_KEY)?.as_ref()).ok_or(JoinAskError::Invalid("key"))?;
        let commitment =
            from_hex(need(TXT_COMMIT)?.as_ref()).ok_or(JoinAskError::Invalid("commitment"))?;
        let hex16 = |k: &'static str| -> Result<Option<[u8; 16]>, JoinAskError> {
            match get(k).filter(|v| !v.as_ref().is_empty()) {
                None => Ok(None),
                Some(v) => from_hex(v.as_ref())
                    .map(Some)
                    .ok_or(JoinAskError::Invalid(k)),
            }
        };
        let (nonce, member_nonce) = match (hex16(TXT_REVEAL)?, hex16(TXT_MEMBER_NONCE)?) {
            (Some(n), Some(m)) => {
                if commit(device_id, name, kind_text, &key, family_id, &n) != commitment {
                    return Err(JoinAskError::Invalid("reveal"));
                }
                (Some(n), Some(m))
            }
            (None, None) => (None, None),
            _ => return Err(JoinAskError::Invalid("reveal")),
        };
        Ok(Self {
            device_id: device_id.to_owned(),
            name: name.to_owned(),
            kind,
            key,
            family_id: family_id.to_owned(),
            commitment,
            nonce,
            member_nonce,
        })
    }

    /// Whether the nonce is revealed (with the member nonce it took).
    pub fn is_revealed(&self) -> bool {
        self.nonce.is_some() && self.member_nonce.is_some()
    }

    /// Takes a member's answer to this request (the first one only):
    /// `true` if it did, and then [`to_txt`](Self::to_txt) reveals.
    pub fn take_ack(&mut self, ack: &JoinAck) -> bool {
        if self.member_nonce.is_some() || ack.commitment != self.commitment {
            return false;
        }
        self.member_nonce = Some(ack.member_nonce);
        true
    }

    /// The short code to compare on both screens, once revealed.
    pub fn short_code(&self) -> Option<String> {
        Some(short_code(
            &self.key,
            &self.family_id,
            &self.commitment,
            self.nonce.as_ref()?,
            self.member_nonce.as_ref()?,
        ))
    }

    /// The pairing code of the invitation for this request, once its nonce
    /// is known. Not secret (see the module docs): the keys authenticate,
    /// not the code.
    pub fn code(&self) -> Option<PairingCode> {
        let h = digest(&[
            b"kinolune.join.code.v2",
            &self.key,
            self.family_id.as_bytes(),
            self.nonce.as_ref()?,
        ]);
        Some(PairingCode::parse(&to_hex(&h[..16])).expect("32 hex characters are a pairing code"))
    }
}

impl JoinAck {
    /// The answer to `ask` of a member holding `secret` (the family key;
    /// a device alone uses its own random secret). Every member of one
    /// family answers the same.
    pub fn new(secret: &[u8; 32], ask: &JoinAsk) -> Self {
        let h = digest(&[b"kinolune.join.member.v2", secret, &ask.commitment]);
        let mut member_nonce = [0u8; 16];
        member_nonce.copy_from_slice(&h[..16]);
        Self {
            commitment: ask.commitment,
            member_nonce,
        }
    }

    /// TXT entries of the answer's announcement.
    pub fn to_txt(&self) -> Vec<(String, String)> {
        vec![
            ("txtvers".into(), "2".into()),
            (TXT_ACK.into(), to_hex(&self.commitment)),
            (TXT_MEMBER_NONCE.into(), to_hex(&self.member_nonce)),
        ]
    }

    /// An answer from a TXT record, `None` if it is not one.
    pub fn from_txt<S: AsRef<str>>(get: impl Fn(&str) -> Option<S>) -> Option<Self> {
        Some(Self {
            commitment: from_hex(get(TXT_ACK)?.as_ref())?,
            member_nonce: from_hex(get(TXT_MEMBER_NONCE)?.as_ref())?,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const FAM: &str = "00112233445566778899aabbccddeeff";

    fn parse(txt: &[(String, String)]) -> Result<JoinAsk, JoinAskError> {
        JoinAsk::from_txt(|k| txt.iter().find(|(n, _)| n == k).map(|(_, v)| v.as_str()))
    }

    fn with(txt: &[(String, String)], key: &str, value: &str) -> Vec<(String, String)> {
        txt.iter()
            .map(|(k, v)| {
                if k == key {
                    (k.clone(), value.to_owned())
                } else {
                    (k.clone(), v.clone())
                }
            })
            .collect()
    }

    /// Request, answer, reveal: both sides end with the same codes.
    fn answered(ask: &mut JoinAsk, secret: &[u8; 32]) -> JoinAsk {
        let seen = parse(&ask.to_txt()).unwrap();
        assert!(ask.take_ack(&JoinAck::new(secret, &seen)));
        parse(&ask.to_txt()).unwrap()
    }

    #[test]
    fn request_round_trips_and_codes_match() {
        let tv = DeviceIdentity::generate("ktv").unwrap();
        let mut ask = JoinAsk::new(&tv, "Living room TV", DeviceKind::Tv, FAM).unwrap();
        // Before an answer the nonce stays on the TV: no code anywhere.
        let first = parse(&ask.to_txt()).unwrap();
        assert_eq!(first.nonce, None);
        assert_eq!(first.short_code(), None);
        assert!(first.code().is_none());
        assert_eq!(ask.short_code(), None);
        let back = answered(&mut ask, &[1; 32]);
        assert_eq!(back, ask);
        assert_eq!(back.code().unwrap().expose(), ask.code().unwrap().expose());
        let code = ask.short_code().unwrap();
        assert_eq!(code.len(), 9);
        assert_eq!(&code[4..5], "-");
        assert!(code.bytes().all(|b| b == b'-' || BASE32.contains(&b)));
        // A second answer is not taken.
        assert!(!ask.take_ack(&JoinAck::new(&[2; 32], &first)));
        assert_eq!(ask.short_code().unwrap(), code);
    }

    /// BUG-043: another nonce (a new request of the same device, or
    /// another member nonce) gives another code.
    #[test]
    fn the_code_changes_with_either_nonce() {
        let tv = DeviceIdentity::generate("ktv").unwrap();
        let mut ask = JoinAsk::new(&tv, "TV", DeviceKind::Tv, FAM).unwrap();
        answered(&mut ask, &[1; 32]);
        let mut again = JoinAsk::new(&tv, "TV", DeviceKind::Tv, FAM).unwrap();
        answered(&mut again, &[1; 32]);
        assert_ne!(again.commitment, ask.commitment);
        assert_ne!(again.short_code(), ask.short_code());
        assert_ne!(again.code().unwrap().expose(), ask.code().unwrap().expose());
        let mut other_member = ask.clone();
        other_member.member_nonce = None;
        let seen = parse(&other_member.to_txt()).unwrap();
        assert!(other_member.take_ack(&JoinAck::new(&[2; 32], &seen)));
        assert_ne!(other_member.short_code(), ask.short_code());
        // Same nonces, same code: the code is a function of them only.
        let mut a = ask.clone();
        a.member_nonce = None;
        assert!(a.take_ack(&JoinAck::new(&[1; 32], &seen)));
        assert_eq!(a.short_code(), ask.short_code());
        // Another device or another family: another code.
        let pc = DeviceIdentity::generate("kpc").unwrap();
        let mut other = JoinAsk::new(&pc, "PC", DeviceKind::Desktop, FAM).unwrap();
        answered(&mut other, &[1; 32]);
        assert_ne!(other.short_code(), ask.short_code());
        let n = ask.nonce.unwrap();
        let m = ask.member_nonce.unwrap();
        assert_ne!(
            short_code(
                &ask.key,
                "ffeeddccbbaa99887766554433221100",
                &ask.commitment,
                &n,
                &m
            ),
            ask.short_code().unwrap()
        );
    }

    /// The short code carries 40 bits: 8 base32 characters, each value
    /// reachable.
    #[test]
    fn the_short_code_has_40_bits() {
        assert_eq!(SHORT_CODE_BITS, 40);
        let mut ones = [0u8; 32];
        ones[..5].fill(0xff);
        assert_eq!(short_text(&ones), "ZZZZ-ZZZZ");
        assert_eq!(short_text(&[0; 32]), "0000-0000");
        let mut low = [0u8; 32];
        low[4] = 1;
        assert_eq!(short_text(&low), "0000-0001");
        // Bytes past the fifth do not count.
        let mut tail = [0u8; 32];
        tail[5..].fill(0xff);
        assert_eq!(short_text(&tail), "0000-0000");
    }

    /// A reveal must open the commitment: the nonce cannot be picked after
    /// the member nonce is known, nor the name or key swapped.
    #[test]
    fn a_reveal_must_match_the_commitment() {
        let tv = DeviceIdentity::generate("ktv").unwrap();
        let mut ask = JoinAsk::new(&tv, "TV", DeviceKind::Tv, FAM).unwrap();
        answered(&mut ask, &[1; 32]);
        let txt = ask.to_txt();
        assert!(parse(&txt).is_ok());
        let forged = with(&txt, TXT_REVEAL, &to_hex(&[9u8; 16]));
        assert_eq!(parse(&forged), Err(JoinAskError::Invalid("reveal")));
        let renamed = with(&txt, "name", "Phone");
        assert_eq!(parse(&renamed), Err(JoinAskError::Invalid("reveal")));
        let other = DeviceIdentity::generate("kx").unwrap();
        let rekeyed = with(&txt, TXT_KEY, &to_hex(&other.public().sign));
        assert_eq!(parse(&rekeyed), Err(JoinAskError::Invalid("reveal")));
        // Half a reveal is refused.
        let half: Vec<_> = txt
            .iter()
            .filter(|(k, _)| k != TXT_MEMBER_NONCE)
            .cloned()
            .collect();
        assert_eq!(parse(&half), Err(JoinAskError::Invalid("reveal")));
        // A member nonce in the reveal is the requester's word only: the
        // member compares it with its own (service).
        let other_mn = with(&txt, TXT_MEMBER_NONCE, &to_hex(&[3u8; 16]));
        assert_eq!(parse(&other_mn).unwrap().member_nonce, Some([3u8; 16]));
    }

    #[test]
    fn members_of_one_family_answer_alike() {
        let tv = DeviceIdentity::generate("ktv").unwrap();
        let ask = JoinAsk::new(&tv, "TV", DeviceKind::Tv, FAM).unwrap();
        let seen = parse(&ask.to_txt()).unwrap();
        let a = JoinAck::new(&[5; 32], &seen);
        assert_eq!(a, JoinAck::new(&[5; 32], &seen));
        assert_ne!(a, JoinAck::new(&[6; 32], &seen));
        let txt = a.to_txt();
        let back = JoinAck::from_txt(|k| txt.iter().find(|(n, _)| n == k).map(|(_, v)| v.as_str()));
        assert_eq!(back, Some(a));
        assert_eq!(JoinAck::from_txt(|_| None::<&str>), None);
        // An answer to another request is not taken.
        let mut other = JoinAsk::new(&tv, "TV", DeviceKind::Tv, FAM).unwrap();
        assert!(!other.take_ack(&back.unwrap()));
    }

    #[test]
    fn bad_requests_are_refused() {
        let tv = DeviceIdentity::generate("ktv").unwrap();
        assert!(JoinAsk::new(&tv, "TV", DeviceKind::Tv, "not-a-family").is_err());
        assert!(JoinAsk::new(&tv, "", DeviceKind::Tv, FAM).is_err());
        let ask = JoinAsk::new(&tv, "TV", DeviceKind::Tv, FAM).unwrap();
        let txt = ask.to_txt();
        for (key, value) in [
            ("pk", "zz"),
            ("c", "00"),
            ("join", "ABC"),
            ("name", ""),
            ("id", "bad id with spaces"),
            ("rn", "00"),
        ] {
            let mut bad = with(&txt, key, value);
            if !bad.iter().any(|(k, _)| k == key) {
                bad.push((key.to_owned(), value.to_owned()));
            }
            assert!(parse(&bad).is_err(), "{key}");
        }
        // A request of the first version (public nonce, no commitment).
        let v1: Vec<_> = txt
            .iter()
            .filter(|(k, _)| k != TXT_COMMIT)
            .cloned()
            .chain([("n".to_owned(), to_hex(&[0u8; 16]))])
            .collect();
        assert_eq!(parse(&v1), Err(JoinAskError::Missing("c")));
        let unknown_kind = with(&txt, "kind", "toaster");
        assert_eq!(parse(&unknown_kind).unwrap().kind, DeviceKind::Other);
    }
}
