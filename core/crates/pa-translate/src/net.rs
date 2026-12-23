// SPDX-License-Identifier: MPL-2.0
//! The network of the Firefox Translations models: a transformer encoder
//! and a small decoder with SSRU cells, as Marian builds it. Titles are a
//! handful of words, so it runs in plain `f32` on one thread: no assembly,
//! no per-platform library.

use crate::Error;
use crate::model::{Matrix, Weights};
use crate::vocab::EOS;

const LN_EPS: f32 = 1e-9;

/// `x · W + b`.
struct Linear {
    /// By outputs.
    w: Matrix,
    b: Vec<f32>,
}

impl Linear {
    fn new(m: &Weights, w: &str, b: Option<&str>, from: usize, to: usize) -> Result<Self, Error> {
        let matrix = m.layer(w)?;
        if (matrix.cols, matrix.rows) != (from, to) {
            return Err(Error::Tensor(w.to_owned()));
        }
        Ok(Self {
            w: matrix,
            b: b.map_or_else(|| Ok(vec![0.0; to]), |b| m.vector(b, to))?,
        })
    }

    fn apply(&self, x: &[f32]) -> Vec<f32> {
        self.b
            .iter()
            .enumerate()
            .map(|(i, b)| dot_i8(x, self.w.row(i)) * self.w.step + b)
            .collect()
    }
}

/// Layer normalization over `x + y`: how every step here ends.
struct Norm {
    scale: Vec<f32>,
    bias: Vec<f32>,
}

impl Norm {
    fn new(m: &Weights, prefix: &str, dim: usize) -> Result<Self, Error> {
        Ok(Self {
            scale: m.vector(&format!("{prefix}_ln_scale"), dim)?,
            bias: m.vector(&format!("{prefix}_ln_bias"), dim)?,
        })
    }

    #[allow(clippy::cast_precision_loss)]
    fn add(&self, x: &mut [f32], y: &[f32]) {
        for (x, y) in x.iter_mut().zip(y) {
            *x += y;
        }
        let n = x.len() as f32;
        let mean = x.iter().sum::<f32>() / n;
        let var = x.iter().map(|v| (v - mean) * (v - mean)).sum::<f32>() / n;
        let sigma = (var + LN_EPS).sqrt();
        for ((x, s), b) in x.iter_mut().zip(&self.scale).zip(&self.bias) {
            *x = (*x - mean) / sigma * s + b;
        }
    }
}

/// Keys and values of the words attended to, by word.
struct Memory {
    keys: Vec<Vec<f32>>,
    values: Vec<Vec<f32>>,
}

struct Attention {
    q: Linear,
    k: Linear,
    v: Linear,
    o: Linear,
    norm: Norm,
    heads: usize,
}

impl Attention {
    fn new(m: &Weights, prefix: &str, dim: usize, heads: usize) -> Result<Self, Error> {
        let linear = |n: &str| {
            Linear::new(
                m,
                &format!("{prefix}_W{n}"),
                Some(&format!("{prefix}_b{n}")),
                dim,
                dim,
            )
        };
        Ok(Self {
            q: linear("q")?,
            k: linear("k")?,
            v: linear("v")?,
            o: linear("o")?,
            norm: Norm::new(m, &format!("{prefix}_Wo"), dim)?,
            heads,
        })
    }

    fn memory(&self, words: &[Vec<f32>]) -> Memory {
        Memory {
            keys: words.iter().map(|w| self.k.apply(w)).collect(),
            values: words.iter().map(|w| self.v.apply(w)).collect(),
        }
    }

    #[allow(clippy::cast_precision_loss)]
    fn attend(&self, x: &mut [f32], memory: &Memory) {
        let q = self.q.apply(x);
        let size = q.len() / self.heads;
        let scale = 1.0 / (size as f32).sqrt();
        let mut mixed = vec![0.0; q.len()];
        for (h, out) in mixed.chunks_exact_mut(size).enumerate() {
            let part = h * size..(h + 1) * size;
            let mut weights: Vec<f32> = memory
                .keys
                .iter()
                .map(|k| dot(&q[part.clone()], &k[part.clone()]) * scale)
                .collect();
            softmax(&mut weights);
            for (w, v) in weights.iter().zip(&memory.values) {
                for (o, v) in out.iter_mut().zip(&v[part.clone()]) {
                    *o += w * v;
                }
            }
        }
        self.norm.add(x, &self.o.apply(&mixed));
    }
}

struct Ffn {
    inner: Linear,
    outer: Linear,
    norm: Norm,
}

impl Ffn {
    fn new(m: &Weights, prefix: &str, dim: usize) -> Result<Self, Error> {
        let (w1, b1) = (format!("{prefix}_W1"), format!("{prefix}_b1"));
        let inner = m.layer(&w1)?.rows;
        Ok(Self {
            inner: Linear::new(m, &w1, Some(&b1), dim, inner)?,
            outer: Linear::new(
                m,
                &format!("{prefix}_W2"),
                Some(&format!("{prefix}_b2")),
                inner,
                dim,
            )?,
            norm: Norm::new(m, &format!("{prefix}_ffn"), dim)?,
        })
    }

    fn apply(&self, x: &mut [f32]) {
        let mut h = self.inner.apply(x);
        relu(&mut h);
        self.norm.add(x, &self.outer.apply(&h));
    }
}

/// The recurrent cell of the decoder (SSRU): a forget gate and no state
/// besides the running mix.
struct Ssru {
    input: Linear,
    forget: Linear,
    norm: Norm,
}

impl Ssru {
    fn new(m: &Weights, prefix: &str, dim: usize) -> Result<Self, Error> {
        Ok(Self {
            input: Linear::new(m, &format!("{prefix}_W"), None, dim, dim)?,
            forget: Linear::new(
                m,
                &format!("{prefix}_Wf"),
                Some(&format!("{prefix}_bf")),
                dim,
                dim,
            )?,
            norm: Norm::new(m, &format!("{prefix}_ffn"), dim)?,
        })
    }

    fn step(&self, x: &mut [f32], cell: &mut [f32]) {
        let input = self.input.apply(x);
        let forget = self.forget.apply(x);
        for ((c, i), f) in cell.iter_mut().zip(input).zip(forget) {
            let f = 1.0 / (1.0 + (-f).exp());
            *c = f * *c + (1.0 - f) * i;
        }
        let mut out = cell.to_vec();
        relu(&mut out);
        self.norm.add(x, &out);
    }
}

struct EncoderLayer {
    attention: Attention,
    ffn: Ffn,
}

struct DecoderLayer {
    cell: Ssru,
    context: Attention,
    ffn: Ffn,
}

/// The whole network of one language pair.
pub struct Network {
    words: Matrix,
    bias: Vec<f32>,
    encoder: Vec<EncoderLayer>,
    decoder: Vec<DecoderLayer>,
}

/// An encoded sentence, as each decoder layer looks at it.
pub struct Encoded(Vec<Memory>);

/// The decoder after some words: one cell per layer.
#[derive(Clone)]
pub struct State {
    cells: Vec<Vec<f32>>,
    position: usize,
}

impl Network {
    pub fn new(m: &Weights) -> Result<Self, Error> {
        for (key, value) in [
            ("type", "transformer"),
            ("dec-cell", "ssru"),
            ("transformer-decoder-autoreg", "rnn"),
            ("transformer-postprocess", "dan"),
            ("transformer-preprocess", "\"\""),
            ("transformer-ffn-activation", "relu"),
            ("tied-embeddings-all", "true"),
        ] {
            if m.setting(key) != Some(value) {
                return Err(Error::Model("a kind of model this code does not run"));
            }
        }
        let words = m.matrix("Wemb")?;
        let dim = words.cols;
        let heads: usize = m
            .setting("transformer-heads")
            .and_then(|v| v.parse().ok())
            .filter(|h| *h > 0 && dim % h == 0)
            .ok_or(Error::Model("no number of attention heads"))?;
        let layers = |side: &str| {
            (1..)
                .map(|n| format!("{side}_l{n}"))
                .take_while(|p| m.has(&format!("{p}_ffn_W1")))
                .collect::<Vec<_>>()
        };
        let encoder = layers("encoder")
            .iter()
            .map(|p| {
                Ok(EncoderLayer {
                    attention: Attention::new(m, &format!("{p}_self"), dim, heads)?,
                    ffn: Ffn::new(m, &format!("{p}_ffn"), dim)?,
                })
            })
            .collect::<Result<Vec<_>, Error>>()?;
        let decoder = layers("decoder")
            .iter()
            .map(|p| {
                Ok(DecoderLayer {
                    cell: Ssru::new(m, &format!("{p}_rnn"), dim)?,
                    context: Attention::new(m, &format!("{p}_context"), dim, heads)?,
                    ffn: Ffn::new(m, &format!("{p}_ffn"), dim)?,
                })
            })
            .collect::<Result<Vec<_>, Error>>()?;
        if encoder.is_empty() || decoder.is_empty() {
            return Err(Error::Model("no layers"));
        }
        Ok(Self {
            bias: m.vector("decoder_ff_logit_out_b", words.rows)?,
            words,
            encoder,
            decoder,
        })
    }

    /// How many pieces the network knows.
    pub fn vocabulary(&self) -> usize {
        self.words.rows
    }

    /// The input of piece `id` (none before the first word) at `position`.
    #[allow(clippy::cast_precision_loss)]
    fn embed(&self, id: Option<u32>, position: usize) -> Vec<f32> {
        let half = self.words.cols / 2;
        let step = 10_000f32.ln() / (half as f32 - 1.0).max(1.0);
        let mut out = vec![0.0; self.words.cols];
        for i in 0..half {
            let v = position as f32 * (i as f32 * -step).exp();
            out[i] = v.sin();
            out[half + i] = v.cos();
        }
        if let Some(id) = id {
            let scale = (self.words.cols as f32).sqrt() * self.words.step;
            for (o, w) in out.iter_mut().zip(self.words.row(id as usize)) {
                *o += f32::from(*w) * scale;
            }
        }
        out
    }

    /// Reads a sentence; `ids` without its end.
    pub fn encode(&self, ids: &[u32]) -> Encoded {
        let mut words: Vec<Vec<f32>> = ids
            .iter()
            .chain([&EOS])
            .enumerate()
            .map(|(at, id)| self.embed(Some(*id), at))
            .collect();
        for layer in &self.encoder {
            let memory = layer.attention.memory(&words);
            for word in &mut words {
                layer.attention.attend(word, &memory);
                layer.ffn.apply(word);
            }
        }
        Encoded(
            self.decoder
                .iter()
                .map(|l| l.context.memory(&words))
                .collect(),
        )
    }

    /// The decoder before the first word.
    pub fn start(&self) -> State {
        State {
            cells: vec![vec![0.0; self.words.cols]; self.decoder.len()],
            position: 0,
        }
    }

    /// Goes on after piece `last`: the logarithm of the probability of every
    /// piece to be the next.
    pub fn next(&self, encoded: &Encoded, state: &mut State, last: Option<u32>) -> Vec<f32> {
        let mut x = self.embed(last, state.position);
        state.position += 1;
        for ((layer, memory), cell) in self.decoder.iter().zip(&encoded.0).zip(&mut state.cells) {
            layer.cell.step(&mut x, cell);
            layer.context.attend(&mut x, memory);
            layer.ffn.apply(&mut x);
        }
        let mut out: Vec<f32> = (0..self.words.rows)
            .map(|i| {
                let sum = dot_i8(&x, self.words.row(i));
                sum * self.words.step + self.bias[i]
            })
            .collect();
        let max = out.iter().copied().fold(f32::NEG_INFINITY, f32::max);
        let log = out.iter().map(|v| (v - max).exp()).sum::<f32>().ln() + max;
        for v in &mut out {
            *v -= log;
        }
        out
    }
}

fn relu(x: &mut [f32]) {
    for x in x {
        *x = x.max(0.0);
    }
}

fn softmax(x: &mut [f32]) {
    let max = x.iter().copied().fold(f32::NEG_INFINITY, f32::max);
    let mut sum = 0.0;
    for x in x.iter_mut() {
        *x = (*x - max).exp();
        sum += *x;
    }
    for x in x {
        *x /= sum;
    }
}

fn dot(a: &[f32], b: &[f32]) -> f32 {
    a.iter().zip(b).map(|(a, b)| a * b).sum()
}

/// Eight sums side by side, which the compiler turns into vector code.
fn dot_i8(a: &[f32], b: &[i8]) -> f32 {
    let mut sums = [0.0f32; 8];
    let (a8, a_rest) = a.as_chunks::<8>();
    let (b8, b_rest) = b.as_chunks::<8>();
    for (a, b) in a8.iter().zip(b8) {
        for i in 0..8 {
            sums[i] += a[i] * f32::from(b[i]);
        }
    }
    let rest: f32 = a_rest
        .iter()
        .zip(b_rest)
        .map(|(a, b)| a * f32::from(*b))
        .sum();
    sums.iter().sum::<f32>() + rest
}
