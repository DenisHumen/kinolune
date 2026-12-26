// SPDX-License-Identifier: MPL-2.0
//! Joining the family away from home (SUB-043, ADR-0263 §3), sans-IO: the
//! request of [`super::join`] through the mailbox of the account
//! (`docs/api/join-away.md`), for a new device that shares no network with
//! the others.
//!
//! The mailbox belongs to our backend and is not trusted. It carries
//! [`Frame`]s:
//!
//! 1. **ask** (new device → everybody): a commitment to its name, keys and a
//!    secret nonce, and a one-time X25519 key;
//! 2. **answer** (each open device of the family): a one-time key of the
//!    family, and in a box its id, its name and a nonce. All devices of one
//!    family derive the same key and nonce, so they answer as one;
//! 3. **reveal** (new device): in a box what it committed to. Now both sides
//!    show the same pictures ([`JoinAsk::picture_ids`]); both one-time keys
//!    are part of them;
//! 4. after a tap on both sides, **pair**: the messages of
//!    [`pa_pairing::pair`], in boxes. The family key goes only there, to the
//!    key the user allowed;
//! 5. **no** instead: the user did not let the device in.
//!
//! A mailbox that puts keys of its own in the middle must commit to them
//! before it sees the nonce of the other side: it gets one guess of 2^-24
//! per request, and requests are counted ([`super::join::MAX_TRIES`]).

use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD as B64;
use pa_pairing::channel::{Channel, ChannelKey, Side};
use pa_pairing::pair::PairMessage;
use pa_pairing::{DeviceIdentity, DeviceKind, check_name};
use serde::{Deserialize, Serialize};
use zeroize::Zeroizing;

use super::join::{JoinAsk, digest, from_hex, is_family_id, kind_of, to_hex};

/// Version of the frames.
pub const VERSION: u8 = 1;
/// Longest box of a frame, in characters: the backend takes 64 KiB.
pub const MAX_BOX: usize = 60 * 1024;

/// What a frame is.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Step {
    Ask,
    Answer,
    Reveal,
    Pair,
    No,
}

impl Step {
    fn as_str(self) -> &'static str {
        match self {
            Self::Ask => "ask",
            Self::Answer => "answer",
            Self::Reveal => "reveal",
            Self::Pair => "pair",
            Self::No => "no",
        }
    }
}

/// One frame; nothing readable but the step and the ids of the request.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Frame {
    pub v: u8,
    pub step: Step,
    /// The request: the first half of its commitment, hex.
    pub id: String,
    /// `ask`: the commitment, hex.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub commit: Option<String>,
    /// `ask`, `answer`: a one-time X25519 key, hex.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub key: Option<String>,
    /// All but `ask`: the box, base64url without padding.
    #[serde(default, rename = "box", skip_serializing_if = "Option::is_none")]
    pub sealed: Option<String>,
}

impl Frame {
    fn sealed(channel: &Channel, id: &str, step: Step, plain: &[u8]) -> Option<Self> {
        let sealed = B64.encode(channel.seal(step.as_str(), plain).ok()?);
        (sealed.len() <= MAX_BOX).then(|| Self {
            v: VERSION,
            step,
            id: id.to_owned(),
            commit: None,
            key: None,
            sealed: Some(sealed),
        })
    }

    fn open(&self, channel: &Channel) -> Option<Zeroizing<Vec<u8>>> {
        let sealed = self.sealed.as_ref().filter(|s| s.len() <= MAX_BOX)?;
        channel
            .unseal(self.step.as_str(), &B64.decode(sealed).ok()?)
            .ok()
    }

    /// Whether this build can read it at all.
    pub fn is_known(&self) -> bool {
        self.v == VERSION && self.id.len() == 32
    }
}

#[derive(Serialize, Deserialize)]
struct Answer {
    family: String,
    name: String,
    nonce: String,
}

#[derive(Serialize, Deserialize)]
struct Reveal {
    device: String,
    name: String,
    kind: String,
    sign: String,
    nonce: String,
}

fn commit(r: &Reveal, sign: &[u8; 32], channel: &[u8; 32], nonce: &[u8; 16]) -> [u8; 32] {
    digest(&[
        b"kinolune.join-away.commit.v1",
        r.device.as_bytes(),
        r.name.as_bytes(),
        r.kind.as_bytes(),
        sign,
        channel,
        nonce,
    ])
}

/// The family's nonce with both one-time keys in it: they reach the
/// pictures and the pairing code through it.
fn bound(nonce: &[u8; 16], asker: &[u8; 32], member: &[u8; 32]) -> [u8; 16] {
    first16(&digest(&[
        b"kinolune.join-away.nonce.v1",
        nonce,
        asker,
        member,
    ]))
}

fn first16(h: &[u8; 32]) -> [u8; 16] {
    let mut out = [0u8; 16];
    out.copy_from_slice(&h[..16]);
    out
}

fn messages(channel: &Channel, id: &str, list: &[PairMessage]) -> Option<Frame> {
    let list: Vec<String> = list.iter().map(PairMessage::encode).collect();
    let text = Zeroizing::new(serde_json::to_vec(&list).ok()?);
    Frame::sealed(channel, id, Step::Pair, &text)
}

fn open_messages(channel: &Channel, frame: &Frame) -> Option<Vec<PairMessage>> {
    let list: Vec<String> = serde_json::from_slice(&frame.open(channel)?).ok()?;
    list.iter().map(|m| PairMessage::decode(m).ok()).collect()
}

/// The new device's request.
pub struct Asker {
    key: ChannelKey,
    says: Reveal,
    sign: [u8; 32],
    kind: DeviceKind,
    nonce: [u8; 16],
    commitment: [u8; 32],
    id: String,
}

/// A family that answered: the new device's side from then on.
pub struct Answered {
    pub family_id: String,
    /// The device that answered, as the family calls it.
    pub name: String,
    /// The request as both screens show it.
    pub ask: JoinAsk,
    id: String,
    channel: Channel,
    reveal: Frame,
}

impl Asker {
    /// A fresh request of `identity`.
    pub fn new(
        identity: &DeviceIdentity,
        name: &str,
        kind: DeviceKind,
    ) -> Result<Self, pa_pairing::Error> {
        check_name(name)?;
        let key = ChannelKey::generate()?;
        let mut nonce = [0u8; 16];
        getrandom::fill(&mut nonce).map_err(|e| pa_pairing::Error::Random(e.to_string()))?;
        let sign = identity.public().sign;
        let says = Reveal {
            device: identity.device_id().to_owned(),
            name: name.to_owned(),
            kind: kind.as_str().to_owned(),
            sign: to_hex(&sign),
            nonce: to_hex(&nonce),
        };
        let commitment = commit(&says, &sign, &key.public(), &nonce);
        Ok(Self {
            id: to_hex(&commitment[..16]),
            key,
            says,
            sign,
            kind,
            nonce,
            commitment,
        })
    }

    pub fn id(&self) -> &str {
        &self.id
    }

    /// The frame for everybody.
    pub fn ask(&self) -> Frame {
        Frame {
            v: VERSION,
            step: Step::Ask,
            id: self.id.clone(),
            commit: Some(to_hex(&self.commitment)),
            key: Some(to_hex(&self.key.public())),
            sealed: None,
        }
    }

    /// Takes an answer to this request; `None` if it is none.
    pub fn answered(&self, frame: &Frame) -> Option<Answered> {
        if !frame.is_known() || frame.step != Step::Answer || frame.id != self.id {
            return None;
        }
        let theirs: [u8; 32] = from_hex(frame.key.as_deref()?)?;
        let channel = self.key.open(Side::Asker, &theirs, &self.commitment).ok()?;
        let answer: Answer = serde_json::from_slice(&frame.open(&channel)?).ok()?;
        if !is_family_id(&answer.family) || check_name(&answer.name).is_err() {
            return None;
        }
        let nonce = from_hex(&answer.nonce)?;
        let says = serde_json::to_vec(&self.says).ok()?;
        let reveal = Frame::sealed(&channel, &self.id, Step::Reveal, &says)?;
        Some(Answered {
            ask: JoinAsk {
                device_id: self.says.device.clone(),
                name: self.says.name.clone(),
                kind: self.kind,
                key: self.sign,
                family_id: answer.family.clone(),
                commitment: self.commitment,
                nonce: Some(self.nonce),
                member_nonce: Some(bound(&nonce, &self.key.public(), &theirs)),
                pictures: true,
            },
            family_id: answer.family,
            name: answer.name,
            id: self.id.clone(),
            channel,
            reveal,
        })
    }
}

impl Answered {
    /// What to send to the family the user joins; to nobody else.
    pub fn reveal(&self) -> Frame {
        self.reveal.clone()
    }

    pub fn pair(&self, list: &[PairMessage]) -> Option<Frame> {
        messages(&self.channel, &self.id, list)
    }

    pub fn open_pair(&self, frame: &Frame) -> Option<Vec<PairMessage>> {
        open_messages(&self.channel, frame)
    }

    /// Whether the family said no, not the service in between.
    pub fn is_no(&self, frame: &Frame) -> bool {
        frame.step == Step::No && frame.open(&self.channel).is_some()
    }
}

/// A device of the family about one request.
pub struct Member {
    commitment: [u8; 32],
    asker: [u8; 32],
    nonce: [u8; 16],
    id: String,
    channel: Channel,
    answer: Frame,
}

impl Member {
    /// Answers `frame` for the family `family_id` with `secret` (the family
    /// key; a device alone uses its own random secret, as in
    /// [`super::join::JoinAck::new`]). `name`: this device.
    pub fn new(secret: &[u8; 32], frame: &Frame, family_id: &str, name: &str) -> Option<Self> {
        if !frame.is_known() || frame.step != Step::Ask {
            return None;
        }
        let commitment: [u8; 32] = from_hex(frame.commit.as_deref()?)?;
        if frame.id != to_hex(&commitment[..16]) {
            return None;
        }
        let asker: [u8; 32] = from_hex(frame.key.as_deref()?)?;
        let key = ChannelKey::derive(secret, &[&commitment, &asker]);
        let channel = key.open(Side::Answerer, &asker, &commitment).ok()?;
        let nonce = first16(&digest(&[
            b"kinolune.join-away.member.v1",
            secret,
            &commitment,
            &asker,
        ]));
        let says = serde_json::to_vec(&Answer {
            family: family_id.to_owned(),
            name: name.to_owned(),
            nonce: to_hex(&nonce),
        })
        .ok()?;
        let mut answer = Frame::sealed(&channel, &frame.id, Step::Answer, &says)?;
        answer.key = Some(to_hex(&key.public()));
        Some(Self {
            nonce: bound(&nonce, &asker, &key.public()),
            commitment,
            asker,
            id: frame.id.clone(),
            channel,
            answer,
        })
    }

    pub fn answer(&self) -> Frame {
        self.answer.clone()
    }

    /// Takes the reveal: what the new device committed to, and nothing else.
    pub fn revealed(&self, frame: &Frame, family_id: &str) -> Option<JoinAsk> {
        if frame.step != Step::Reveal {
            return None;
        }
        let says: Reveal = serde_json::from_slice(&frame.open(&self.channel)?).ok()?;
        let sign: [u8; 32] = from_hex(&says.sign)?;
        let nonce: [u8; 16] = from_hex(&says.nonce)?;
        if commit(&says, &sign, &self.asker, &nonce) != self.commitment
            || !pa_pairing::is_valid_device_id(&says.device)
            || check_name(&says.name).is_err()
        {
            return None;
        }
        Some(JoinAsk {
            kind: kind_of(&says.kind),
            device_id: says.device,
            name: says.name,
            key: sign,
            family_id: family_id.to_owned(),
            commitment: self.commitment,
            nonce: Some(nonce),
            member_nonce: Some(self.nonce),
            pictures: true,
        })
    }

    pub fn pair(&self, list: &[PairMessage]) -> Option<Frame> {
        messages(&self.channel, &self.id, list)
    }

    pub fn open_pair(&self, frame: &Frame) -> Option<Vec<PairMessage>> {
        open_messages(&self.channel, frame)
    }

    /// The device was not let in.
    pub fn no(&self) -> Option<Frame> {
        Frame::sealed(&self.channel, &self.id, Step::No, b"")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const FAM: &str = "00112233445566778899aabbccddeeff";

    fn asker() -> Asker {
        let mac = DeviceIdentity::generate("kmac").unwrap();
        Asker::new(&mac, "MacBook Air", DeviceKind::Desktop).unwrap()
    }

    fn wire(frame: &Frame) -> Frame {
        serde_json::from_str(&serde_json::to_string(frame).unwrap()).unwrap()
    }

    #[test]
    fn both_screens_show_the_same_and_the_wire_shows_nothing() {
        let new = asker();
        let (pc, tv) = (
            Member::new(&[7; 32], &wire(&new.ask()), FAM, "Office computer").unwrap(),
            Member::new(&[7; 32], &wire(&new.ask()), FAM, "TV").unwrap(),
        );
        let answered = new.answered(&wire(&pc.answer())).unwrap();
        assert_eq!(
            (answered.name.as_str(), answered.family_id.as_str()),
            ("Office computer", FAM)
        );
        let at_pc = pc.revealed(&wire(&answered.reveal()), FAM).unwrap();
        assert_eq!(at_pc, answered.ask);
        assert!(at_pc.picture_ids().is_some());
        // Every device of the family answers as one, whoever was first.
        assert_eq!(tv.revealed(&answered.reveal(), FAM), Some(at_pc.clone()));
        assert_eq!(at_pc.name, "MacBook Air");
        for frame in [new.ask(), pc.answer(), answered.reveal(), pc.no().unwrap()] {
            let text = serde_json::to_string(&frame).unwrap();
            // No short word: two letters turn up in base64 by chance.
            for word in ["MacBook", "Office", FAM, &to_hex(&at_pc.key)] {
                assert!(!text.contains(word), "{word} in {text}");
            }
        }
        assert!(answered.is_no(&pc.no().unwrap()));
        let mut forged = pc.no().unwrap();
        forged.sealed = Some(B64.encode([0u8; 40]));
        assert!(!answered.is_no(&forged), "said by the service");
    }

    /// The service answers itself and asks the family itself: the two
    /// screens differ, whatever it relays.
    #[test]
    fn a_service_in_the_middle_shows_in_the_pictures() {
        let new = asker();
        let fake = Member::new(&[9; 32], &new.ask(), FAM, "PC").unwrap();
        let at_new = new.answered(&fake.answer()).unwrap();
        // It knows everything the new device said and asks with it.
        let says = fake.revealed(&at_new.reveal(), FAM).unwrap();
        assert_eq!(
            says.picture_ids(),
            at_new.ask.picture_ids(),
            "it reads its own"
        );
        let evil = DeviceIdentity::generate("kmac").unwrap();
        let relay = Asker::new(&evil, "MacBook Air", DeviceKind::Desktop).unwrap();
        let pc = Member::new(&[7; 32], &relay.ask(), FAM, "PC").unwrap();
        let through = relay.answered(&pc.answer()).unwrap();
        let at_pc = pc.revealed(&through.reveal(), FAM).unwrap();
        assert_ne!(at_pc.picture_ids(), at_new.ask.picture_ids());
        // The key of the new device under its own request opens nothing.
        let mut swapped = new.ask();
        swapped.key = relay.ask().key;
        let pc = Member::new(&[7; 32], &swapped, FAM, "PC").unwrap();
        assert!(new.answered(&pc.answer()).is_none());
        assert!(pc.revealed(&at_new.reveal(), FAM).is_none());
    }

    #[test]
    fn a_reveal_must_match_the_commitment() {
        let (new, other) = (asker(), asker());
        let pc = Member::new(&[7; 32], &new.ask(), FAM, "PC").unwrap();
        // The commitment of another request with the own key.
        let mut mixed = other.ask();
        mixed.key = new.ask().key;
        let fooled = Member::new(&[7; 32], &mixed, FAM, "PC").unwrap();
        let mut answer = fooled.answer();
        answer.id = new.ask().id;
        assert!(new.answered(&answer).is_none());
        let answered = new.answered(&pc.answer()).unwrap();
        assert!(fooled.revealed(&answered.reveal(), FAM).is_none());
        // Frames that are not what they say.
        let mut bad = new.ask();
        bad.id = other.ask().id;
        assert!(Member::new(&[7; 32], &bad, FAM, "PC").is_none());
        bad = new.ask();
        bad.v = 2;
        assert!(Member::new(&[7; 32], &bad, FAM, "PC").is_none());
        assert!(
            serde_json::from_str::<Frame>(r#"{"v":1,"step":"ask","id":"a","name":"Mac"}"#).is_err()
        );
    }
}
