// SPDX-License-Identifier: MPL-2.0
//! Errors of the engine.

use thiserror::Error;

/// What went wrong.
#[derive(Debug, Error)]
pub enum AudioError {
    /// A track could not be opened or decoded (FFmpeg missing, damaged
    /// file, unreadable source).
    #[error("decoding failed: {0}")]
    Decode(String),
    /// The sample-rate converter refused the rates or the data.
    #[error("resampling failed: {0}")]
    Resample(String),
    /// The audio output could not be opened or started.
    #[error("audio output: {0}")]
    Output(String),
    /// The engine thread is gone.
    #[error("the audio engine has stopped")]
    Stopped,
}

impl From<pa_probe::ProbeError> for AudioError {
    fn from(e: pa_probe::ProbeError) -> Self {
        Self::Decode(e.to_string())
    }
}
