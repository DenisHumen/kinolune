// SPDX-License-Identifier: MPL-2.0
//! SYNC-020: the library shows what the journal holds.
//!
//! Every member of a server family has the same ops, but they arrive in a
//! different order everywhere. So the progress of a title is never the
//! result of applying ops one after another: it is written from the ops
//! that won its two registers, position and "watched" (`pa_sync::state`),
//! and is the same on every server that holds the same ops.
//!
//! An op is journaled first, then the library is written. If that fails (a
//! full disk) or the server dies in between, the journal is right and the
//! title is written again: later ([`Hub::catch_up_library`]) or at the next
//! start.
//!
//! Locks: the journal first, then the library.

use std::collections::BTreeSet;
use std::time::Duration;

use pa_library::progress::{
    MergedPosition, ProgressChange, ProgressSink, SinkError, Stamped, write_merged,
};
use pa_library::rusqlite::{self, Connection};
use pa_model::MediaKey;
use pa_sync::OpId;
use pa_sync::hlc::Hlc;
use pa_sync::op::{Op, OpBody};
use pa_sync::proto::{ENC_PLAIN, Message, OpFrame};

use super::journal::SqliteJournal;
use super::{Hub, OWN, encode, now_ms};

/// How often titles that could not be written are tried again.
pub(super) const RETRY: Duration = Duration::from_secs(10);

/// A title: profile and media key.
type Title = (String, MediaKey);

/// Titles the library does not show as the journal has them.
#[derive(Debug, Default)]
pub(super) struct Behind {
    all: bool,
    titles: BTreeSet<Title>,
}

fn title_of(body: &OpBody) -> Option<Title> {
    match body {
        OpBody::ProgressUpsert { profile, key, .. }
        | OpBody::Watched { profile, key }
        | OpBody::Unwatch { profile, key } => Some((profile.clone(), key.clone())),
        _ => None,
    }
}

/// SRV-022: progress of an account of the server family reaches this
/// server before the person ever signed in here; keep it.
pub(super) fn ensure_profile(conn: &Connection, profile: &str, at_ms: i64) {
    if profile.starts_with(crate::media::PROFILE_PREFIX)
        && let Err(e) = conn.execute(
            "INSERT INTO profiles (sync_id, name, position, created_at_ms, updated_at_ms)
             VALUES (?1, ?1, (SELECT coalesce(max(position), -1) + 1 FROM profiles), ?2, ?2)
             ON CONFLICT (sync_id) DO NOTHING",
            rusqlite::params![profile, at_ms],
        )
    {
        tracing::warn!(error = %e, "sync: profile of a family account not created");
    }
}

fn stamped<T>(value: T, hlc: Hlc) -> Stamped<T> {
    Stamped {
        value,
        at_ms: i64::try_from(hlc.wall_ms).unwrap_or(i64::MAX),
        device_id: hlc.device,
    }
}

/// Writes one title from the ops that won it.
fn write_title(
    conn: &Connection,
    j: &SqliteJournal,
    (profile, key): &Title,
    keep_newer: bool,
) -> Result<bool, pa_library::Error> {
    let won = |body: OpBody| j.nodes().winning_op(&body.register());
    let watched = won(OpBody::Watched {
        profile: profile.clone(),
        key: key.clone(),
    })
    .map(|op| stamped(matches!(op.body, OpBody::Watched { .. }), op.hlc));
    let position = won(OpBody::ProgressUpsert {
        profile: profile.clone(),
        key: key.clone(),
        kind: pa_library::progress::kind_of_key(key),
        position_ms: 0,
        duration_ms: None,
    })
    .and_then(|op| match op.body {
        OpBody::ProgressUpsert {
            kind,
            position_ms,
            duration_ms,
            ..
        } => Some(stamped(
            MergedPosition {
                kind,
                position_ms,
                duration_ms,
            },
            op.hlc,
        )),
        _ => None,
    });
    let at_ms = position
        .as_ref()
        .map(|p| p.at_ms)
        .or(watched.as_ref().map(|w| w.at_ms));
    if let Some(at_ms) = at_ms {
        ensure_profile(conn, profile, at_ms);
    }
    write_merged(
        conn,
        profile,
        key,
        position.as_ref(),
        watched.as_ref(),
        keep_newer,
    )
}

/// The sink of a change made on this server: journals it.
pub(crate) struct OwnOps<'a> {
    hub: &'a Hub,
    journal: &'a mut SqliteJournal,
    device: String,
    stored: Vec<OpFrame>,
}

impl ProgressSink for OwnOps<'_> {
    fn device_id(&self) -> &str {
        &self.device
    }

    fn record_change(
        &mut self,
        _: &Connection,
        change: ProgressChange,
        _: i64,
    ) -> Result<(), SinkError> {
        let body = pa_sync::library::op_body(change);
        body.validate()?;
        let mut hlc = self.hub.tick();
        // The person changed what this server shows. That must win even if
        // the shown value was stamped by a clock from the future, or if the
        // clock went back since a deletion that only others remember.
        if let Some((shown, _)) = self.journal.nodes().winner(&body.register()) {
            if hlc <= *shown {
                hlc.wall_ms = shown.wall_ms;
                hlc.counter = shown.counter.saturating_add(1);
            }
        } else {
            hlc.wall_ms = hlc.wall_ms.max(self.journal.forgotten_ms()? + 1);
        }
        let frame = OpFrame::plain(&Op {
            op_id: OpId::new_v7(),
            hlc,
            aliases: Vec::new(),
            body,
        })?;
        self.stored.push(self.journal.store_own(frame, now_ms())?);
        Ok(())
    }
}

impl Hub {
    /// Runs `f`, which changes progress in the library on behalf of
    /// `device`. Every change is journaled before the library keeps it, so
    /// an error means that nothing is promised, and success that the change
    /// is in the log of this server.
    pub(crate) async fn record_progress<T, F>(
        &self,
        device: String,
        f: F,
    ) -> Result<T, pa_library::Error>
    where
        T: Send + 'static,
        F: FnOnce(&mut Connection, &mut OwnOps<'_>) -> Result<T, pa_library::Error>
            + Send
            + 'static,
    {
        let hub = self.clone();
        tokio::task::spawn_blocking(move || {
            let mut journal = hub.journal();
            let mut sink = OwnOps {
                hub: &hub,
                journal: &mut journal,
                device,
                stored: Vec::new(),
            };
            let done = {
                let library = &hub.inner.library;
                let mut conn = library.conn.lock().unwrap_or_else(|e| e.into_inner());
                let done = f(&mut conn, &mut sink);
                crate::end_transaction(&conn);
                done
            };
            let stored = sink.stored;
            for frame in &stored {
                hub.materialize_frame(&journal, frame);
            }
            drop(journal);
            for frame in stored {
                hub.publish(OWN, encode(&Message::Op(frame)));
            }
            done
        })
        .await
        .unwrap_or_else(|e| std::panic::resume_unwind(e.into_panic()))
    }

    /// Writes the title of an op just journaled.
    pub(super) fn materialize_frame(&self, j: &SqliteJournal, frame: &OpFrame) {
        if frame.payload.enc != ENC_PLAIN {
            return;
        }
        let Ok(op) = frame.open() else {
            return;
        };
        if matches!(op.body, OpBody::FolderRule { .. }) {
            // SRV-032: the libraries take it, not under this lock.
            self.inner.fixes.send_modify(|n| *n += 1);
        }
        let Some(title) = title_of(&op.body) else {
            return;
        };
        let conn = self.library_conn();
        if let Err(e) = write_title(&conn, j, &title, false) {
            tracing::warn!(error = %e, "sync: progress not written to the library; tried again later");
            self.behind().titles.insert(title);
        }
    }

    /// Writes every title of the journal.
    pub(super) fn materialize_all(&self, keep_newer: bool) -> bool {
        self.materialize_in(&self.journal(), keep_newer)
    }

    /// [`Hub::materialize_all`] with the journal locked.
    pub(super) fn materialize_in(&self, j: &SqliteJournal, keep_newer: bool) -> bool {
        let titles: BTreeSet<Title> = j
            .nodes()
            .winners()
            .filter(|(r, _)| r.starts_with("progress\u{1f}") || r.starts_with("watched\u{1f}"))
            .filter_map(|(r, _)| title_of(&j.nodes().winning_op(r)?.body))
            .collect();
        let done = self.write_titles(j, &titles, keep_newer);
        self.inner.fixes.send_modify(|n| *n += 1);
        if !done {
            self.behind().all = true;
        }
        done
    }

    fn write_titles(&self, j: &SqliteJournal, titles: &BTreeSet<Title>, keep_newer: bool) -> bool {
        let conn = self.library_conn();
        let written = (|| {
            let tx = conn.unchecked_transaction()?;
            let mut changed = 0usize;
            for title in titles {
                changed += usize::from(write_title(&tx, j, title, keep_newer)?);
            }
            tx.commit()?;
            Ok::<_, pa_library::Error>(changed)
        })();
        match written {
            Ok(0) => true,
            Ok(changed) => {
                tracing::info!(changed, "sync: library caught up with the journal");
                true
            }
            Err(e) => {
                tracing::warn!(error = %e, "sync: library behind the journal; tried again later");
                false
            }
        }
    }

    /// Writes the titles that could not be written before. Returns true if
    /// the library shows everything the journal has. Blocking.
    pub(super) fn catch_up_library(&self) -> bool {
        let journal = self.journal();
        let behind = std::mem::take(&mut *self.behind());
        if behind.all {
            return self.materialize_in(&journal, false);
        }
        if behind.titles.is_empty() || self.write_titles(&journal, &behind.titles, false) {
            return true;
        }
        self.behind().titles.extend(behind.titles);
        false
    }

    fn behind(&self) -> std::sync::MutexGuard<'_, Behind> {
        self.inner.behind.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn library_conn(&self) -> std::sync::MutexGuard<'_, Connection> {
        let library = &self.inner.library;
        library.conn.lock().unwrap_or_else(|e| e.into_inner())
    }
}
