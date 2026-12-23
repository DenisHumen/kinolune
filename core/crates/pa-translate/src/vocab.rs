// SPDX-License-Identifier: MPL-2.0
//! The SentencePiece vocabulary of a model (`vocab.*.spm`): the unigram
//! kind with `nmt_nfkc` normalization and byte fallback, which is what
//! every Firefox Translations model ships.

use std::collections::HashMap;

use unicode_normalization::UnicodeNormalization;

use crate::Error;

/// End of sentence.
pub const EOS: u32 = 0;
/// Unknown piece.
pub const UNK: u32 = 1;
/// SentencePiece's space.
const SPACE: char = '▁';
/// How much worse than the rarest piece an unknown character is.
const UNKNOWN_PENALTY: f32 = 10.0;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Kind {
    Normal,
    Byte(u8),
    /// `</s>`, `<unk>` and the control pieces: never read or written.
    Special,
}

/// The pieces, by id and by text.
#[derive(Debug)]
pub struct Vocab {
    pieces: Vec<(String, Kind)>,
    scores: Vec<f32>,
    ids: HashMap<String, u32>,
    bytes: [Option<u32>; 256],
    longest: usize,
    unknown: f32,
}

impl Vocab {
    /// Parses the `ModelProto` of SentencePiece.
    pub fn parse(data: &[u8]) -> Result<Self, Error> {
        let mut v = Self {
            pieces: Vec::new(),
            scores: Vec::new(),
            ids: HashMap::new(),
            bytes: [None; 256],
            longest: 1,
            unknown: 0.0,
        };
        let mut unigram = false;
        for field in Fields(data) {
            match field? {
                (1, Value::Bytes(piece)) => v.push(piece)?,
                (2, Value::Bytes(trainer)) => {
                    for f in Fields(trainer) {
                        if let (3, Value::Int(kind)) = f? {
                            unigram = kind == 1;
                        }
                    }
                }
                _ => {}
            }
        }
        if v.pieces.is_empty() || !unigram {
            return Err(Error::Model("not a unigram SentencePiece vocabulary"));
        }
        v.unknown = v.scores.iter().copied().fold(0.0, f32::min) - UNKNOWN_PENALTY;
        Ok(v)
    }

    fn push(&mut self, piece: &[u8]) -> Result<(), Error> {
        let (mut text, mut score, mut kind) = (String::new(), 0.0, 1);
        for f in Fields(piece) {
            match f? {
                (1, Value::Bytes(b)) => {
                    text = String::from_utf8(b.to_vec())
                        .map_err(|_| Error::Model("a piece is not UTF-8"))?;
                }
                (2, Value::Float(f)) => score = f,
                (3, Value::Int(k)) => kind = k,
                _ => {}
            }
        }
        let id =
            u32::try_from(self.pieces.len()).map_err(|_| Error::Model("too many pieces"))?;
        let kind = match kind {
            1 | 4 if !text.is_empty() && id > UNK && !is_control(&text) => {
                self.longest = self.longest.max(text.chars().count());
                self.ids.insert(text.clone(), id);
                Kind::Normal
            }
            6 => {
                let byte = text
                    .strip_prefix("<0x")
                    .and_then(|t| t.strip_suffix('>'))
                    .and_then(|t| u8::from_str_radix(t, 16).ok())
                    .ok_or(Error::Model("a byte piece without its byte"))?;
                self.bytes[usize::from(byte)] = Some(id);
                Kind::Byte(byte)
            }
            _ => Kind::Special,
        };
        self.pieces.push((text, kind));
        self.scores.push(score);
        Ok(())
    }

    /// How many pieces.
    pub fn len(&self) -> usize {
        self.pieces.len()
    }

    /// Whether a translation may contain piece `id`.
    pub fn speakable(&self, id: usize) -> bool {
        self.pieces
            .get(id)
            .is_some_and(|(_, kind)| *kind != Kind::Special)
    }

    /// The ids of `text`, without the end of sentence.
    pub fn encode(&self, text: &str) -> Vec<u32> {
        let chars = normalize(text);
        // The best split up to each character: score, where its last piece
        // starts, that piece.
        let mut best: Vec<(f32, usize, Option<u32>)> =
            vec![(f32::NEG_INFINITY, 0, None); chars.len() + 1];
        best[0].0 = 0.0;
        let mut piece = String::new();
        for start in 0..chars.len() {
            let so_far = best[start].0;
            piece.clear();
            for (end, c) in chars.iter().enumerate().skip(start).take(self.longest) {
                piece.push(*c);
                let known = self.ids.get(piece.as_str()).copied();
                let score = match known {
                    Some(id) => self.scores[id as usize],
                    None if end == start => self.unknown,
                    None => continue,
                };
                if so_far + score > best[end + 1].0 {
                    best[end + 1] = (so_far + score, start, known);
                }
            }
        }
        let mut ids = Vec::new();
        let mut end = chars.len();
        while end > 0 {
            let (_, start, id) = best[end];
            match id {
                Some(id) => ids.push(id),
                // An unknown character goes as its bytes.
                None => {
                    let text: String = chars[start..end].iter().collect();
                    ids.extend(
                        text.bytes()
                            .rev()
                            .map(|b| self.bytes[usize::from(b)].unwrap_or(UNK)),
                    );
                }
            }
            end = start;
        }
        ids.reverse();
        ids
    }

    /// The text of `ids`.
    pub fn decode(&self, ids: &[u32]) -> String {
        let mut out: Vec<u8> = Vec::new();
        for id in ids {
            match self.pieces.get(*id as usize) {
                Some((text, Kind::Normal)) => out.extend(text.as_bytes()),
                Some((_, Kind::Byte(b))) => out.push(*b),
                _ => {}
            }
        }
        String::from_utf8_lossy(&out)
            .replace(SPACE, " ")
            .trim()
            .to_owned()
    }
}

fn is_control(text: &str) -> bool {
    text.starts_with("__") && text.ends_with("__")
}

/// NFKC, single spaces, one space in front.
fn normalize(text: &str) -> Vec<char> {
    let text: String = text
        .chars()
        .map(|c| if c.is_control() { ' ' } else { c })
        .nfkc()
        .collect();
    text.split_whitespace()
        .flat_map(|word| std::iter::once(SPACE).chain(word.chars()))
        .collect()
}

enum Value<'a> {
    Int(u64),
    Float(f32),
    Bytes(&'a [u8]),
    Other,
}

/// The fields of a protobuf message.
struct Fields<'a>(&'a [u8]);

impl<'a> Fields<'a> {
    fn varint(&mut self) -> Option<u64> {
        let mut value = 0u64;
        for shift in (0..64).step_by(7) {
            let (byte, rest) = self.0.split_first()?;
            self.0 = rest;
            value |= u64::from(byte & 0x7f) << shift;
            if byte & 0x80 == 0 {
                return Some(value);
            }
        }
        None
    }

    fn take(&mut self, n: usize) -> Option<&'a [u8]> {
        let (head, rest) = self.0.split_at_checked(n)?;
        self.0 = rest;
        Some(head)
    }

    fn field(&mut self) -> Option<(u64, Value<'a>)> {
        let tag = self.varint()?;
        let value = match tag & 7 {
            0 => Value::Int(self.varint()?),
            1 => {
                self.take(8)?;
                Value::Other
            }
            2 => {
                let n = usize::try_from(self.varint()?).ok()?;
                Value::Bytes(self.take(n)?)
            }
            5 => Value::Float(f32::from_le_bytes(self.take(4)?.try_into().ok()?)),
            _ => return None,
        };
        Some((tag >> 3, value))
    }
}

impl<'a> Iterator for Fields<'a> {
    type Item = Result<(u64, Value<'a>), Error>;

    fn next(&mut self) -> Option<Self::Item> {
        if self.0.is_empty() {
            return None;
        }
        let field = self.field();
        if field.is_none() {
            self.0 = &[];
        }
        Some(field.ok_or(Error::Model("a broken vocabulary")))
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    fn bytes_field(out: &mut Vec<u8>, number: u8, value: &[u8]) {
        out.push(number << 3 | 2);
        let mut n = value.len();
        while n > 127 {
            out.push((n & 127) as u8 | 128);
            n >>= 7;
        }
        out.push(n as u8);
        out.extend(value);
    }

    /// A vocabulary file of `(piece, score)` after `</s>` and `<unk>`, with
    /// all byte pieces at the end.
    pub(crate) fn spm(pieces: &[(&str, f32)]) -> Vec<u8> {
        let mut out = Vec::new();
        let mut push = |text: &str, score: f32, kind: u8| {
            let mut p = Vec::new();
            bytes_field(&mut p, 1, text.as_bytes());
            p.push(2 << 3 | 5);
            p.extend(score.to_le_bytes());
            p.extend([3 << 3, kind]);
            bytes_field(&mut out, 1, &p);
        };
        push("</s>", 0.0, 3);
        push("<unk>", 0.0, 2);
        for (text, score) in pieces {
            push(text, *score, 1);
        }
        for b in 0..=255u8 {
            push(&format!("<0x{b:02X}>"), 0.0, 6);
        }
        bytes_field(&mut out, 2, &[3 << 3, 1]);
        out
    }

    #[test]
    fn splits_by_the_best_score_and_falls_back_to_bytes() {
        let v = Vocab::parse(&spm(&[
            ("▁", -3.0),
            ("▁ко", -2.0),
            ("▁кот", -4.0),
            ("т", -1.0),
            ("ы", -2.0),
        ]))
        .unwrap();
        let text = |ids: &[u32]| {
            ids.iter()
                .map(|i| v.pieces[*i as usize].0.clone())
                .collect::<Vec<_>>()
        };
        assert_eq!(text(&v.encode("коты")), ["▁ко", "т", "ы"]);
        // Spaces collapse, full-width letters fold (NFKC).
        assert_eq!(v.encode("  кот \t кот "), v.encode("кот кот"));
        assert_eq!(text(&v.encode("ж")), ["▁", "<0xD0>", "<0xB6>"]);
        assert_eq!(v.decode(&v.encode("коты ж")), "коты ж");
        assert!(v.encode("  ").is_empty());
        assert!(!v.speakable(0) && !v.speakable(1) && v.speakable(2));
        assert!(!v.speakable(v.len()));
    }

    #[test]
    fn refuses_what_is_not_a_vocabulary() {
        assert!(Vocab::parse(b"").is_err());
        assert!(Vocab::parse(b"<html>not found</html>").is_err());
        let whole = spm(&[("▁a", -1.0)]);
        assert!(Vocab::parse(&whole[..whole.len() - 9]).is_err());
    }
}
