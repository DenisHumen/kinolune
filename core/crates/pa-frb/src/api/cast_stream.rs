// SPDX-License-Identifier: MPL-2.0
//! A film as an HLS stream for AirPlay (BUG-081) for Dart: the app's relay
//! gives the receiver what these calls return. The picture is copied and
//! nothing is written to disk (`pa_probe::HlsRemux`).

use std::sync::Arc;

use flutter_rust_bridge::frb;
use pa_probe::{CastRefusal, Ffmpeg, HlsRemux, ProbeError, ProbeErrorKind};
use pa_vfs::{ByteSource, LocalFs, Vfs, VfsPath};

/// Why there is no stream; Dart receives it as an exception.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CastStreamError {
    /// Stable code (CORE-009): `video` or `audio` (the receiver does not
    /// play what is in the file; `detail` is the codec), `no_index` (the
    /// file cannot be cut), `unavailable` (no FFmpeg, or not a file this
    /// device reads itself) or `source` (the file cannot be read now).
    pub code: String,
    pub detail: String,
}

fn err(code: &str, detail: impl std::fmt::Display) -> CastStreamError {
    CastStreamError {
        code: code.into(),
        detail: detail.to_string(),
    }
}

impl From<ProbeError> for CastStreamError {
    fn from(e: ProbeError) -> Self {
        let code = match e.kind() {
            ProbeErrorKind::LibraryUnavailable => "unavailable",
            _ => "source",
        };
        err(code, e)
    }
}

/// An open film.
#[frb(opaque)]
pub struct CoreCastStream {
    remux: HlsRemux,
}

/// Opens what the player would play: a path, a `file://` URL or a URL of
/// this app's loopback proxy (a network source).
pub fn cast_stream_open(url: String) -> Result<CoreCastStream, CastStreamError> {
    let ff = Ffmpeg::shared()?;
    match HlsRemux::open(ff, source(&url)?)? {
        Ok(remux) => Ok(CoreCastStream { remux }),
        Err(CastRefusal::Video(codec)) => Err(err("video", codec)),
        Err(CastRefusal::Audio(codec)) => Err(err("audio", codec)),
        Err(CastRefusal::NoIndex) => Err(err("no_index", "")),
    }
}

fn source(url: &str) -> Result<Arc<dyn ByteSource>, CastStreamError> {
    if let Some(opened) = pa_proxy::open_local(url) {
        return opened.map_err(|e| err("source", e));
    }
    let path = match url.strip_prefix("file://") {
        Some(p) => pa_proxy::decode_path(p).ok_or_else(|| err("unavailable", "a broken URL"))?,
        None if url.contains("://") => return Err(err("unavailable", "not a file of this device")),
        None => url.to_owned(),
    };
    let path = std::path::Path::new(&path);
    let (Some(dir), Some(name)) = (path.parent(), path.file_name().and_then(|n| n.to_str())) else {
        return Err(err("unavailable", "not a file"));
    };
    let open = || {
        let vfs = LocalFs::new(dir)?;
        vfs.open(&VfsPath::parse(&format!("/{name}"))?)
    };
    open().map(Arc::from).map_err(|e| err("source", e))
}

impl CoreCastStream {
    /// The playlist the receiver opens (`master.m3u8`).
    #[frb(sync)]
    pub fn master(&self) -> String {
        self.remux.master().to_owned()
    }

    /// `index.m3u8`, named by the master playlist.
    #[frb(sync)]
    pub fn playlist(&self) -> String {
        self.remux.playlist()
    }

    /// `init.mp4`.
    pub fn init_segment(&self) -> Result<Vec<u8>, CastStreamError> {
        Ok(self.remux.init()?.to_vec())
    }

    /// `<n>.m4s`.
    pub fn segment(&self, n: u32) -> Result<Vec<u8>, CastStreamError> {
        Ok(self.remux.segment(n as usize)?.to_vec())
    }
}
