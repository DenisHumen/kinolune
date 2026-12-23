// SPDX-License-Identifier: MPL-2.0
//! The weights of a model (`model.*.intgemm.alphas.bin`): Marian's binary
//! format, version 1. Matrices are 8-bit integers by rows with one
//! multiplier at the end; everything else is `f32`. The matrices of the
//! layers are written transposed, for the multiplication by columns intgemm
//! does; only the embeddings are not.

use std::collections::HashMap;

use crate::Error;

const VERSION: u64 = 1;
const FLOAT32: u64 = 0x404;
const INTGEMM8: u64 = 0x4101;
/// More tensors than any model has: a broken header is not an allocation.
const MAX_TENSORS: u64 = 4096;

#[derive(Debug, Clone, Copy)]
struct Tensor {
    kind: u64,
    rows: usize,
    cols: usize,
    start: usize,
}

/// The file and where its tensors are.
#[derive(Debug)]
pub struct Weights {
    data: Vec<u8>,
    tensors: HashMap<String, Tensor>,
}

/// An 8-bit matrix, `rows` × `cols`.
#[derive(Debug)]
pub struct Matrix {
    values: Vec<i8>,
    pub rows: usize,
    pub cols: usize,
    /// What one step of a value is worth.
    pub step: f32,
}

impl Matrix {
    pub fn row(&self, i: usize) -> &[i8] {
        &self.values[i * self.cols..(i + 1) * self.cols]
    }
}

struct Reader<'a> {
    data: &'a [u8],
    at: usize,
}

impl<'a> Reader<'a> {
    fn take(&mut self, n: usize) -> Result<&'a [u8], Error> {
        let end = self.at.checked_add(n).ok_or(TRUNCATED)?;
        let out = self.data.get(self.at..end).ok_or(TRUNCATED)?;
        self.at = end;
        Ok(out)
    }

    fn u64(&mut self) -> Result<u64, Error> {
        let b = self.take(8)?;
        Ok(u64::from_le_bytes(b.try_into().map_err(|_| TRUNCATED)?))
    }

    fn size(&mut self) -> Result<usize, Error> {
        usize::try_from(self.u64()?).map_err(|_| TRUNCATED)
    }
}

const TRUNCATED: Error = Error::Model("the model file is cut short");

impl Weights {
    pub fn parse(data: Vec<u8>) -> Result<Self, Error> {
        let mut r = Reader { data: &data, at: 0 };
        if r.u64()? != VERSION {
            return Err(Error::Model("an unknown version of the model file"));
        }
        let count = r.u64()?;
        if count > MAX_TENSORS {
            return Err(Error::Model("too many tensors"));
        }
        let mut heads = Vec::new();
        for _ in 0..count {
            // Length of the name, type, number of dimensions, bytes.
            heads.push((r.size()?, r.u64()?, r.size()?, r.size()?));
        }
        let mut names = Vec::new();
        for (len, ..) in &heads {
            let name = r.take(*len)?;
            let name = name.strip_suffix(b"\0").unwrap_or(name);
            names.push(String::from_utf8_lossy(name).into_owned());
        }
        let mut shapes = Vec::new();
        for (_, _, dims, _) in &heads {
            let bytes = r.take(dims.checked_mul(4).ok_or(TRUNCATED)?)?;
            let dims: Vec<usize> = bytes
                .as_chunks::<4>()
                .0
                .iter()
                .map(|b| u32::from_le_bytes(*b) as usize)
                .collect();
            shapes.push(match dims[..] {
                [rows, cols] => (rows, cols),
                [n] => (1, n),
                _ => (0, 0),
            });
        }
        let padding = r.size()?;
        r.take(padding)?;
        let mut tensors = HashMap::new();
        for (((_, kind, _, bytes), name), (rows, cols)) in heads.iter().zip(names).zip(shapes) {
            let start = r.at;
            r.take(*bytes)?;
            let need = match *kind {
                FLOAT32 => rows.checked_mul(cols).and_then(|n| n.checked_mul(4)),
                INTGEMM8 => rows.checked_mul(cols).and_then(|n| n.checked_add(4)),
                _ => Some(0),
            };
            if need.is_none_or(|n| n > *bytes) {
                return Err(TRUNCATED);
            }
            tensors.insert(
                name,
                Tensor {
                    kind: *kind,
                    rows,
                    cols,
                    start,
                },
            );
        }
        Ok(Self { data, tensors })
    }

    fn find(&self, name: &str, kind: u64) -> Result<Tensor, Error> {
        self.tensors
            .get(name)
            .copied()
            .filter(|t| t.kind == kind)
            .ok_or_else(|| Error::Tensor(name.to_owned()))
    }

    pub fn has(&self, name: &str) -> bool {
        self.tensors.contains_key(name)
    }

    /// An 8-bit matrix as its shape says.
    pub fn matrix(&self, name: &str) -> Result<Matrix, Error> {
        let t = self.find(name, INTGEMM8)?;
        let n = t.rows * t.cols;
        let values = &self.data[t.start..t.start + n];
        let multiplier = self.data[t.start + n..]
            .first_chunk()
            .map_or(f32::NAN, f32_at);
        if !multiplier.is_finite() || multiplier <= 0.0 || n == 0 {
            return Err(Error::Tensor(name.to_owned()));
        }
        Ok(Matrix {
            values: values.iter().map(|b| b.cast_signed()).collect(),
            rows: t.rows,
            cols: t.cols,
            step: 1.0 / multiplier,
        })
    }

    /// The matrix of a layer: one row per output, one column per input.
    pub fn layer(&self, name: &str) -> Result<Matrix, Error> {
        let m = self.matrix(name)?;
        Ok(Matrix {
            rows: m.cols,
            cols: m.rows,
            ..m
        })
    }

    /// A vector of `n` numbers.
    pub fn vector(&self, name: &str, n: usize) -> Result<Vec<f32>, Error> {
        let t = self.find(name, FLOAT32)?;
        if t.rows * t.cols != n {
            return Err(Error::Tensor(name.to_owned()));
        }
        Ok(self.data[t.start..t.start + n * 4]
            .as_chunks::<4>()
            .0
            .iter()
            .map(f32_at)
            .collect())
    }

    /// A number of the model's own settings (`special:model.yml`).
    pub fn setting(&self, key: &str) -> Option<&str> {
        let t = self.tensors.get("special:model.yml")?;
        let text = self.data.get(t.start..t.start + t.cols)?;
        std::str::from_utf8(text)
            .ok()?
            .lines()
            .find_map(|l| l.strip_prefix(key)?.strip_prefix(':').map(str::trim))
    }
}

fn f32_at(b: &[u8; 4]) -> f32 {
    f32::from_le_bytes(*b)
}
