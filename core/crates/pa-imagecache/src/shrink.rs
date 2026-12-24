// SPDX-License-Identifier: MPL-2.0
//! A smaller copy of a downloaded original (BUG-260).

use jpeg_encoder::{ColorType, Encoder, SamplingFactor};
use zune_jpeg::JpegDecoder;
use zune_jpeg::zune_core::bytestream::ZCursor;
use zune_jpeg::zune_core::colorspace::ColorSpace;
use zune_jpeg::zune_core::options::DecoderOptions;

/// JPEG quality of the copy.
const QUALITY: u8 = 90;

/// Larger pictures are not decoded here (memory): twice a 4K frame.
const MAX_PIXELS: usize = 2 * 3840 * 2160;

/// A JPEG of the picture in `body`, `width` pixels wide, with its colour
/// profile and orientation. `None` when it is not wider than that, not a JPEG
/// we can decode, or too large: the caller keeps the original.
pub(crate) fn jpeg(body: &[u8], width: u32) -> Option<Vec<u8>> {
    let width = width as usize;
    let options = DecoderOptions::default().jpeg_set_out_colorspace(ColorSpace::RGB);
    let mut decoder = JpegDecoder::new_with_options(ZCursor::new(body), options);
    decoder.decode_headers().ok()?;
    let (w, h) = decoder.dimensions()?;
    if w <= width || w.checked_mul(h)? > MAX_PIXELS {
        return None;
    }
    let pixels = decoder.decode().ok()?;
    if pixels.len() != w * h * 3 {
        return None;
    }
    let height = ((h * width + w / 2) / w).max(1);
    let small = resize(&pixels, (w, h), (width, height));
    drop(pixels);

    let mut out = Vec::new();
    let mut encoder = Encoder::new(&mut out, QUALITY);
    encoder.set_sampling_factor(SamplingFactor::F_2_2);
    if let Some(icc) = decoder.icc_profile() {
        encoder.add_icc_profile(&icc).ok()?;
    }
    if let Some(exif) = decoder.exif() {
        let segment = [b"Exif\0\0", exif.as_slice()].concat();
        encoder.add_app_segment(1, segment).ok()?;
    }
    encoder
        .encode(
            &small,
            u16::try_from(width).ok()?,
            u16::try_from(height).ok()?,
            ColorType::Rgb,
        )
        .ok()?;
    Some(out)
}

/// Which source pixels make each of `to` pixels, and their shares (they add
/// up to 1): every source pixel counts by the part of it that is covered.
fn shares(from: usize, to: usize) -> Vec<(usize, Vec<f32>)> {
    let scale = from as f64 / to as f64;
    (0..to)
        .map(|i| {
            let (start, end) = (i as f64 * scale, (i + 1) as f64 * scale);
            let first = start as usize;
            let last = (end.ceil() as usize).min(from).max(first + 1);
            let part = |p: usize| (end.min((p + 1) as f64) - start.max(p as f64)).max(0.0);
            let shares = (first..last).map(|p| (part(p) / scale) as f32).collect();
            (first, shares)
        })
        .collect()
}

/// RGB `pixels` of size `from` averaged down to `to`, row by row.
fn resize(pixels: &[u8], from: (usize, usize), to: (usize, usize)) -> Vec<u8> {
    let columns = shares(from.0, to.0);
    let mut out = Vec::with_capacity(to.0 * to.1 * 3);
    let mut row = vec![0f32; from.0 * 3];
    for (first, rows) in shares(from.1, to.1) {
        row.fill(0.0);
        for (k, share) in rows.iter().enumerate() {
            let line = &pixels[(first + k) * from.0 * 3..][..from.0 * 3];
            for (sum, &v) in row.iter_mut().zip(line) {
                *sum += f32::from(v) * share;
            }
        }
        for (first, cols) in &columns {
            let mut rgb = [0f32; 3];
            for (pixel, share) in row[first * 3..].as_chunks::<3>().0.iter().zip(cols) {
                for (sum, v) in rgb.iter_mut().zip(pixel) {
                    *sum += v * share;
                }
            }
            out.extend(rgb.map(|v| v.round() as u8));
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn averages_the_covered_pixels() {
        // 3 → 2 pixels: the middle one is shared.
        let pixels = [0, 0, 0, 90, 90, 90, 240, 240, 240];
        assert_eq!(resize(&pixels, (3, 1), (2, 1)), [30, 30, 30, 190, 190, 190]);
        let flat = vec![77; 7 * 5 * 3];
        assert_eq!(resize(&flat, (7, 5), (3, 2)), vec![77; 3 * 2 * 3]);
    }

    #[test]
    fn not_a_jpeg_or_small_enough_is_left_alone() {
        assert_eq!(jpeg(b"\x89PNG\r\n\x1a\n....", 10), None);
        assert_eq!(jpeg(&[0xFF, 0xD8, 0xFF, 0xE0, 0, 0], 10), None);
        let mut small = Vec::new();
        Encoder::new(&mut small, 90)
            .encode(&[9; 8 * 4 * 3], 8, 4, ColorType::Rgb)
            .unwrap();
        assert_eq!(jpeg(&small, 8), None);
        assert!(jpeg(&small, 4).is_some());
    }

    /// Time and weight of the copies of a real picture:
    /// `KINOLUNE_PICTURE=<file>.jpg cargo test --release -p pa-imagecache
    /// measure -- --ignored --nocapture`.
    #[test]
    #[ignore = "a measurement, needs a picture"]
    fn measure() {
        let body = std::fs::read(std::env::var("KINOLUNE_PICTURE").unwrap()).unwrap();
        println!("original: {} kB", body.len() / 1000);
        for width in [2560, 1920] {
            let start = std::time::Instant::now();
            let copy = jpeg(&body, width).unwrap();
            let ms = start.elapsed().as_millis();
            println!("copy {width}: {} kB in {ms} ms", copy.len() / 1000);
        }
    }
}
