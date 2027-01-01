// SPDX-License-Identifier: MPL-2.0
//! DSD music for the app's player (MUS-010). libmpv gets an address where a
//! DSF or DSDIFF file is a WAV file made while it is read (`pa-dsd`): PCM
//! for any device, or DoP for a DAC that takes DSD.

use flutter_rust_bridge::frb;

/// What a DSD file is played as.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DsdStream {
    /// 2 822 400 is DSD64.
    pub dsd_rate_hz: u32,
    /// Rate of the PCM it became, or of the PCM that carries the DSD.
    pub pcm_rate_hz: u32,
    /// The DAC gets the DSD itself.
    pub dop: bool,
}

/// An address for the DSD file at `uri` (anything the player opens). Nothing
/// is opened yet. The file goes out as DoP if it is mono or stereo and the
/// rate it needs for that is among `dop_rates`, else as PCM; one that only
/// FFmpeg reads (DSDIFF packed with DST) goes out as it is. `None` if the
/// loopback server does not start.
#[frb(sync)]
pub fn dsd_stream_url(uri: String, dop_rates: Vec<u32>) -> Option<String> {
    crate::dsd_streams::url(uri, dop_rates)
}

/// What became of the file behind an address of [`dsd_stream_url`]; `None`
/// until the player has opened it, and for a file that goes out as it is.
#[frb(sync)]
pub fn dsd_stream_info(url: String) -> Option<DsdStream> {
    crate::dsd_streams::info(&url)
}

/// What the default output takes for one program alone.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ExclusiveRates {
    /// The id Windows gives the device (`{0.0.0.00000000}.{…}`): the answer
    /// is about this one, and another may be the default a moment later.
    pub device: String,
    /// Hz.
    pub rates: Vec<u32>,
}

/// Those of `wanted` (Hz) that the default output of Windows takes for one
/// program alone, in stereo with 24 bits or more. Empty on other systems.
pub fn exclusive_output_rates(wanted: Vec<u32>) -> ExclusiveRates {
    crate::exclusive_rates::exclusive_rates(&wanted)
}
