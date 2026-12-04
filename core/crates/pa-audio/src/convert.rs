// SPDX-License-Identifier: MPL-2.0
//! Channel mapping to the output's channel count.
//!
//! Same count: copied as is (bit-exact). Mono: the same signal on the
//! front left and right. Surround: folded to stereo with the usual
//! −3 dB centre and surround coefficients (LFE dropped), normalised so a
//! full-scale signal stays at full scale; the channel order is FFmpeg's
//! default layout for the count. Stereo to more channels fills front left
//! and right only.

/// −3 dB.
const MINUS_3DB: f32 = std::f32::consts::FRAC_1_SQRT_2;

/// Maps interleaved `input` with `from` channels to `to` channels and
/// appends to `out`.
pub fn map_channels(input: &[f32], from: usize, to: usize, out: &mut Vec<f32>) {
    if from == 0 || to == 0 {
        return;
    }
    if from == to {
        out.extend_from_slice(input);
        return;
    }
    out.reserve(input.len() / from * to);
    for frame in input.chunks_exact(from) {
        let (l, r) = to_stereo(frame);
        match to {
            1 => out.push(if from == 1 { frame[0] } else { 0.5 * (l + r) }),
            _ => {
                out.push(l);
                out.push(r);
                out.extend(std::iter::repeat_n(0.0, to - 2));
            }
        }
    }
}

/// One frame folded to (left, right).
fn to_stereo(f: &[f32]) -> (f32, f32) {
    let c = MINUS_3DB;
    // (left, right, normaliser) per FFmpeg default layout.
    let (l, r, norm) = match f.len() {
        1 => (f[0], f[0], 1.0),
        2 => (f[0], f[1], 1.0),
        // 3.0: FL FR FC
        3 => (f[0] + c * f[2], f[1] + c * f[2], 1.0 + c),
        // quad: FL FR BL BR
        4 => (f[0] + c * f[2], f[1] + c * f[3], 1.0 + c),
        // 5.0: FL FR FC BL BR
        5 => (
            f[0] + c * f[2] + c * f[3],
            f[1] + c * f[2] + c * f[4],
            1.0 + 2.0 * c,
        ),
        // 5.1: FL FR FC LFE BL BR
        6 => (
            f[0] + c * f[2] + c * f[4],
            f[1] + c * f[2] + c * f[5],
            1.0 + 2.0 * c,
        ),
        // 6.1: FL FR FC LFE BC SL SR
        7 => (
            f[0] + c * f[2] + c * f[5] + 0.5 * f[4],
            f[1] + c * f[2] + c * f[6] + 0.5 * f[4],
            1.0 + 2.0 * c + 0.5,
        ),
        // 7.1: FL FR FC LFE BL BR SL SR
        8 => (
            f[0] + c * f[2] + c * f[4] + c * f[6],
            f[1] + c * f[2] + c * f[5] + c * f[7],
            1.0 + 3.0 * c,
        ),
        // Anything else: the first two channels.
        _ => (f[0], f[1], 1.0),
    };
    (l / norm, r / norm)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn same_count_is_copied() {
        let mut out = Vec::new();
        map_channels(&[0.1, -0.2, 0.3, -0.4], 2, 2, &mut out);
        assert_eq!(out, [0.1, -0.2, 0.3, -0.4]);
    }

    #[test]
    fn mono_and_down_mixes() {
        let mut out = Vec::new();
        map_channels(&[0.5, -0.25], 1, 2, &mut out);
        assert_eq!(out, [0.5, 0.5, -0.25, -0.25]);
        out.clear();
        map_channels(&[0.5, 0.25], 2, 1, &mut out);
        assert_eq!(out, [0.375]);
        out.clear();
        // 5.1 at full scale on every channel stays at full scale.
        map_channels(&[1.0; 6], 6, 2, &mut out);
        assert!((out[0] - 1.0).abs() < 1e-6 && (out[1] - 1.0).abs() < 1e-6);
        out.clear();
        map_channels(&[0.2, 0.4], 2, 4, &mut out);
        assert_eq!(out, [0.2, 0.4, 0.0, 0.0]);
    }
}
