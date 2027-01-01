// SPDX-License-Identifier: MPL-2.0
//! DSD music (MUS-010): one bit per sample at 2.8 MHz and more, in DSF and
//! DSDIFF (`.dff`) files.
//!
//! - [`DsdHeader`] is what such a file says about itself, [`DsdFile`] its
//!   bits, whatever their order in the file.
//! - [`Decimator`] makes PCM of them: 176.4 kHz (192 kHz for the rare files
//!   of the 48 kHz family) behind a low-pass that takes the noise DSD keeps
//!   above the audible band away. Full modulation is full scale.
//! - [`DsdWav`] is the file as WAV, 24 bit, made while it is read: as PCM,
//!   or as DoP (DSD over PCM), which a DAC that knows it turns back into
//!   the very same bits. Every offset can be read at once, so a player seeks
//!   in it as in any WAV.
//!
//! DST, the packed form of DSDIFF, is not read here ([`DsdError::Packed`]);
//! FFmpeg decodes it.

mod file;
mod fir;
mod header;
mod wav;

pub use file::DsdFile;
pub use fir::Decimator;
pub use header::{BitOrder, DsdHeader, Layout};
pub use wav::{DsdWav, Form};

/// The silence of DSD: as many ones as zeros, and the tone they make is far
/// above hearing. Zeros would be a full-scale constant voltage.
pub const SILENCE: u8 = 0x69;

/// Why a file is not read.
#[derive(Debug, thiserror::Error)]
pub enum DsdError {
    /// Neither DSF nor DSDIFF.
    #[error("not a DSD file")]
    NotDsd,
    /// DSDIFF with DST compression.
    #[error("the DSD is packed (DST)")]
    Packed,
    /// The header makes no sense, or asks for something unheard of.
    #[error("a broken DSD file: {0}")]
    Broken(&'static str),
    /// The source failed.
    #[error(transparent)]
    Source(#[from] pa_vfs::VfsError),
}

/// Whether the name of a file, or the path of a link to it, ends as the name
/// of a DSD file does.
#[must_use]
pub fn is_dsd_name(name: &str) -> bool {
    name.rsplit_once('.')
        .is_some_and(|(_, e)| e.eq_ignore_ascii_case("dsf") || e.eq_ignore_ascii_case("dff"))
}
