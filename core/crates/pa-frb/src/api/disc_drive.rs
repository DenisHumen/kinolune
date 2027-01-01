// SPDX-License-Identifier: MPL-2.0
//! The disc in a drive of this computer or of the own server, for Dart
//! (PLAY-020, ADR-0139). It is there while it is in the drive and plays like
//! a disc folder; the position on it belongs to the active profile. Methods
//! of [`CoreLibrary`].

use std::sync::{Arc, mpsc};

use flutter_rust_bridge::frb;
use pa_catalog::drive as d;
use pa_catalog::pa_disc_drive::{STEP, SystemDrives};

use crate::api::disc::CoreDiscPlayback;
use crate::api::library::{CoreLibrary, LibraryError};
use crate::frb_generated::StreamSink;

type Result<T> = std::result::Result<T, LibraryError>;

/// A disc in a drive.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreDriveDisc {
    /// The same every time the disc is put in, on every device.
    pub id: String,
    /// Name of the volume (`MY_MOVIE`); may be empty.
    pub name: String,
    /// `bluray`, `dvd` or `audio_cd`.
    pub kind: String,
    /// `aacs`, `bdplus` or `css`: the disc is protected and is not played.
    pub protection: Option<String>,
    /// The source its files are under at the stream proxy: the server's, or
    /// `-1` for a drive of this computer.
    pub source_id: i64,
    /// `None` for an audio CD and a protected disc.
    pub playback: Option<CoreDiscPlayback>,
}

fn disc(source_id: i64, x: d::DriveDisc) -> CoreDriveDisc {
    CoreDriveDisc {
        kind: x.kind.code().to_owned(),
        protection: x.protection.map(|p| p.code().to_owned()),
        id: x.id,
        name: x.name,
        source_id,
        playback: x.playback.map(Into::into),
    }
}

/// Where the viewer was on a disc.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CoreDiscPosition {
    pub position_ms: i64,
    /// 0 if unknown.
    pub duration_ms: i64,
    pub watched: bool,
    pub updated_at_ms: i64,
}

impl CoreLibrary {
    /// Follows the drives of this computer until the stream is closed: the
    /// discs in them, at once if there are any, then after every change. `id`
    /// comes from `core_stream_next_id`; in Dart use
    /// `CoreLibrary.driveDiscs()` of pa_core. One stream at a time: a new one
    /// takes the place of the old.
    #[frb(sync)]
    pub fn drive_discs_listen(&self, id: i64, sink: StreamSink<Vec<CoreDriveDisc>>) {
        let (tx, rx) = mpsc::channel();
        let sink = crate::streams::Closable::open(id, sink);
        let shelf = Arc::new(d::DiscShelf::new(Arc::new(SystemDrives::new())));
        self.opener().set_discs(Arc::clone(&shelf));
        let started = shelf.start(STEP, move |discs| {
            let _ = tx.send(discs.to_vec());
        });
        if let Err(e) = started {
            tracing::warn!(target: "pa_frb::disc_drive", error = %e, "the drives are not followed");
            return;
        }
        let feeder = std::thread::Builder::new()
            .name("pa-drive-discs".into())
            .spawn(move || {
                while let Some(discs) = sink.recv(&rx) {
                    let discs = discs
                        .into_iter()
                        .map(|x| disc(d::DRIVE_SOURCE, x))
                        .collect();
                    if !sink.send(|s| s.add(discs).is_ok()) {
                        break;
                    }
                }
                shelf.stop();
            });
        if let Err(e) = feeder {
            tracing::warn!(target: "pa_frb::disc_drive", error = %e, "the drives are not followed");
        }
    }

    /// The discs in the drives of the own server `source_id`; none for any
    /// other source. Asks the server.
    pub fn server_discs(&self, source_id: i64) -> Result<Vec<CoreDriveDisc>> {
        Ok(self
            .catalog()
            .server_discs(source_id)?
            .into_iter()
            .map(|x| disc(source_id, x))
            .collect())
    }

    /// Where the active profile was on the disc `id`; `None`: never seen.
    pub fn disc_position(&self, id: String) -> Result<Option<CoreDiscPosition>> {
        Ok(self
            .catalog()
            .disc_progress(&id)?
            .map(|p| CoreDiscPosition {
                position_ms: i64::try_from(p.position_ms).unwrap_or(i64::MAX),
                duration_ms: p
                    .duration_ms
                    .map_or(0, |v| i64::try_from(v).unwrap_or(i64::MAX)),
                watched: p.watched,
                updated_at_ms: p.updated_at_ms,
            }))
    }

    /// Records where the active profile is on the disc `id`.
    pub fn save_disc_position(
        &self,
        id: String,
        position_ms: i64,
        duration_ms: i64,
        updated_at_ms: i64,
    ) -> Result<()> {
        self.catalog()
            .save_disc_progress(&id, position_ms, duration_ms, updated_at_ms)?;
        // The other devices know it at once, as with a film (SYNC-014).
        if let Some(sync) = self.sync_service() {
            sync.flush();
        }
        Ok(())
    }
}
