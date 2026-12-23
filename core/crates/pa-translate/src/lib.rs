// SPDX-License-Identifier: MPL-2.0
//! Offline translation of Russian and Ukrainian titles to English
//! (META-041, ADR-0238): one more way to find a work no database knows by
//! the name of its file. The title never leaves the device.
//!
//! The models are the "tiny" ones Firefox translates pages with (MPL-2.0).
//! [`Translator`] runs them in plain Rust: [`vocab`] splits the text,
//! [`net`] computes the network from the weights [`model`] reads. A title is
//! a few words, so there is no need for the C++ engine and its build for
//! every platform, and none for its lexical shortlist, which only makes long
//! pages faster. [`Store`] downloads and keeps the models.

mod model;
mod net;
mod store;
mod vocab;

pub use store::{Asset, Files, Pair, Store, StoreError};

use crate::net::{Network, State};
use crate::vocab::{EOS, Vocab};

/// Longer texts are not titles.
pub const MAX_CHARS: usize = 200;
/// How many translations are followed at once.
const BEAM: usize = 4;

/// Why a model cannot be used.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum Error {
    /// Not a model file, or not a kind this code runs.
    #[error("translation model: {0}")]
    Model(&'static str),
    /// A tensor is missing or has another shape.
    #[error("translation model: tensor {0}")]
    Tensor(String),
}

/// A loaded language pair.
pub struct Translator {
    vocab: Vocab,
    network: Network,
}

impl std::fmt::Debug for Translator {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Translator")
            .field("pieces", &self.vocab.len())
            .finish_non_exhaustive()
    }
}

struct Hypothesis {
    ids: Vec<u32>,
    score: f32,
    state: State,
}

impl Translator {
    /// From the contents of `model.*.bin` and `vocab.*.spm`.
    pub fn new(model: Vec<u8>, vocab: &[u8]) -> Result<Self, Error> {
        let vocab = Vocab::parse(vocab)?;
        let network = Network::new(&model::Weights::parse(model)?)?;
        if network.vocabulary() != vocab.len() {
            return Err(Error::Model("the vocabulary is of another model"));
        }
        Ok(Self { vocab, network })
    }

    /// The best translations of `text`, the surest first, each once; at most
    /// `count`. Empty for an empty or overlong text.
    pub fn translate(&self, text: &str, count: usize) -> Vec<String> {
        if text.chars().count() > MAX_CHARS {
            return Vec::new();
        }
        let ids = self.vocab.encode(text);
        if ids.is_empty() || count == 0 {
            return Vec::new();
        }
        let mut out: Vec<String> = Vec::new();
        for ids in self.search(&ids) {
            let text = self.vocab.decode(&ids);
            if !text.is_empty() && !out.contains(&text) {
                out.push(text);
            }
        }
        out.truncate(count);
        out
    }

    /// Beam search; scores are per word, so a short one does not win for
    /// being short.
    #[allow(clippy::cast_precision_loss)]
    fn search(&self, source: &[u32]) -> Vec<Vec<u32>> {
        let encoded = self.network.encode(source);
        let longest = source.len() * 3 + 8;
        let mut open = vec![Hypothesis {
            ids: Vec::new(),
            score: 0.0,
            state: self.network.start(),
        }];
        let mut done: Vec<(f32, Vec<u32>)> = Vec::new();
        for length in 1..=longest {
            let mut next: Vec<(f32, usize, u32)> = Vec::new();
            for (at, h) in open.iter_mut().enumerate() {
                let last = h.ids.last().copied();
                let scores = self.network.next(&encoded, &mut h.state, last);
                let mut best: Vec<(f32, u32)> = Vec::with_capacity(BEAM + 1);
                for (id, score) in (0u32..).zip(scores) {
                    if best.len() == BEAM && score <= best[BEAM - 1].0
                        || id != EOS && !self.vocab.speakable(id as usize)
                    {
                        continue;
                    }
                    let place = best.partition_point(|b| b.0 >= score);
                    best.insert(place, (score, id));
                    best.truncate(BEAM);
                }
                next.extend(best.into_iter().map(|(s, id)| (h.score + s, at, id)));
            }
            next.sort_by(|a, b| b.0.total_cmp(&a.0));
            next.truncate(BEAM - done.len());
            let mut following = Vec::new();
            for (score, from, id) in next {
                let ids = &open[from].ids;
                if id == EOS {
                    done.push((score / length as f32, ids.clone()));
                } else {
                    following.push(Hypothesis {
                        ids: ids.iter().copied().chain([id]).collect(),
                        score,
                        state: open[from].state.clone(),
                    });
                }
            }
            open = following;
            if open.is_empty() {
                break;
            }
        }
        done.sort_by(|a, b| b.0.total_cmp(&a.0));
        done.into_iter().map(|(_, ids)| ids).collect()
    }
}
