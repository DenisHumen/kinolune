// SPDX-License-Identifier: MPL-2.0
//! Bridge to the progress API of pa-library (LIB-011) and to its Twitch
//! favourites (TWI-007, [`FollowSink`], `twitch_follow.set`).
//!
//! [`Replica`] is a [`ProgressSink`]: `pa_library::progress` calls it inside
//! the transaction that writes `progress`, and every [`ProgressChange`]
//! becomes a `progress.upsert`, `watched` or `unwatch` op in the outbox of
//! the same database. [`Replica::receive_into`] goes the other way: it
//! merges a received op and writes the progress change into the library.
//!
//! ```
//! use pa_library::progress::{self, PositionReport, Thresholds};
//! use pa_model::MediaKind;
//! use pa_sync::Replica;
//!
//! let mut phone_db = pa_library::open_in_memory().unwrap();
//! let tv_db = pa_library::open_in_memory().unwrap();
//! let mut phone = Replica::new("phone").unwrap();
//! let mut tv = Replica::new("tv").unwrap();
//! let report = PositionReport {
//!     profile_id: 1,
//!     key: "tmdb:movie:603".parse().unwrap(),
//!     kind: MediaKind::Movie,
//!     position_ms: 7_900_000,
//!     duration_ms: Some(8_160_000),
//! };
//! let th = Thresholds::default();
//! progress::report_position(&mut phone_db, &mut phone, &th, &report, 1_763_000_000_000).unwrap();
//! // 96.8 %: a position op and a "watched" op are queued.
//! let queued = pa_sync::outbox::due(&phone_db, i64::MAX, 10).unwrap();
//! assert_eq!(queued.len(), 2);
//! for p in &queued {
//!     tv.receive_into(&tv_db, &p.op, 1_763_000_000_100).unwrap();
//! }
//! let item = progress::get(&tv_db, 1, &report.key).unwrap().unwrap();
//! assert!(item.watched);
//! assert_eq!(item.device_id, "phone");
//! ```

use pa_library::progress::{ProgressChange, ProgressSink, SinkError};
use pa_library::progress_parts::{self, Origin, PartStamp};
use pa_library::rusqlite::Connection;
use pa_library::twitch::{self, FollowChange, FollowSink};

use crate::op::{Op, OpBody};
use crate::{Error, Replica};

/// The sync op for a local progress change.
pub fn op_body(change: ProgressChange) -> OpBody {
    match change {
        ProgressChange::Position {
            profile,
            key,
            kind,
            position_ms,
            duration_ms,
        } => OpBody::ProgressUpsert {
            profile,
            key,
            kind,
            position_ms,
            duration_ms,
        },
        ProgressChange::Watched { profile, key } => OpBody::Watched { profile, key },
        ProgressChange::Unwatched { profile, key } => OpBody::Unwatch { profile, key },
    }
}

/// The progress change an op carries, if it is a progress op.
pub fn progress_change(body: &OpBody) -> Option<ProgressChange> {
    Some(match body.clone() {
        OpBody::ProgressUpsert {
            profile,
            key,
            kind,
            position_ms,
            duration_ms,
        } => ProgressChange::Position {
            profile,
            key,
            kind,
            position_ms,
            duration_ms,
        },
        OpBody::Watched { profile, key } => ProgressChange::Watched { profile, key },
        OpBody::Unwatch { profile, key } => ProgressChange::Unwatched { profile, key },
        _ => return None,
    })
}

/// The stamp of a progress op for the library.
fn part_stamp(op: &Op) -> Result<PartStamp, Error> {
    Ok(PartStamp {
        wall_ms: i64::try_from(op.hlc.wall_ms).map_err(|_| Error::Invalid("hlc"))?,
        counter: op.hlc.counter,
        device_id: op.hlc.device.clone(),
    })
}

/// The key of a progress op.
fn progress_key(body: &OpBody) -> Option<&pa_model::MediaKey> {
    match body {
        OpBody::ProgressUpsert { key, .. }
        | OpBody::Watched { key, .. }
        | OpBody::Unwatch { key, .. } => Some(key),
        _ => None,
    }
}

/// The sync op for a local Twitch favourite change (`twitch_follow.set`).
pub fn follow_op_body(change: FollowChange) -> OpBody {
    OpBody::TwitchFollow {
        profile: change.profile,
        channel_id: change.user_id,
        followed: change.followed,
    }
}

/// The favourite change a `twitch_follow.set` op carries.
pub fn follow_change(body: &OpBody) -> Option<FollowChange> {
    match body {
        OpBody::TwitchFollow {
            profile,
            channel_id,
            followed,
        } => Some(FollowChange {
            profile: profile.clone(),
            user_id: channel_id.clone(),
            followed: *followed,
        }),
        _ => None,
    }
}

impl FollowSink for Replica {
    fn record_follow(
        &mut self,
        conn: &Connection,
        change: FollowChange,
        now_ms: i64,
    ) -> Result<(), SinkError> {
        self.record(conn, follow_op_body(change), now_ms)?;
        Ok(())
    }
}

fn origin(replica: &Replica, now_ms: i64) -> Origin {
    if replica.is_past(now_ms) {
        Origin::Past { at_ms: now_ms }
    } else {
        Origin::Local
    }
}

impl ProgressSink for Replica {
    fn device_id(&self) -> &str {
        Replica::device_id(self)
    }

    fn record_change(
        &mut self,
        conn: &Connection,
        change: ProgressChange,
        now_ms: i64,
    ) -> Result<(), SinkError> {
        let op = self.record(conn, op_body(change.clone()), now_ms)?;
        progress_parts::apply(conn, &change, &part_stamp(&op)?, origin(self, now_ms))?;
        Ok(())
    }
}

/// The sink of one item's progress (SYNC-004): ops of `replica` that carry
/// the item's other keys (`Op::aliases`) along with the key they are about.
pub struct AliasedSink<'a> {
    pub replica: &'a mut Replica,
    pub aliases: Vec<String>,
}

impl ProgressSink for AliasedSink<'_> {
    fn device_id(&self) -> &str {
        self.replica.device_id()
    }

    fn record_change(
        &mut self,
        conn: &Connection,
        change: ProgressChange,
        now_ms: i64,
    ) -> Result<(), SinkError> {
        let op = self.replica.record_aliased(
            conn,
            op_body(change.clone()),
            self.aliases.clone(),
            now_ms,
        )?;
        let origin = origin(self.replica, now_ms);
        progress_parts::apply(conn, &change, &part_stamp(&op)?, origin)?;
        Ok(())
    }
}

impl Replica {
    /// [`Replica::receive`], then writes the op into the library of `conn`:
    /// progress ops into `progress` ([`progress_parts::apply`]),
    /// `twitch_follow.set` into `twitch_favorites`
    /// ([`twitch::apply_remote_follow`]). Returns whether anything changed.
    ///
    /// The merged state in memory starts empty and may be ahead of a library
    /// that could not be written, so for progress the library decides: a
    /// repeated op is compared there again (BUG-232).
    pub fn receive_into(&mut self, conn: &Connection, op: &Op, now_ms: i64) -> Result<bool, Error> {
        let changed = self.receive_saved(conn, op, now_ms)?;
        if let Some(key) = progress_key(&op.body) {
            // The links hold even for a stale op: they are about content.
            let aliases = op.alias_keys();
            if !aliases.is_empty() {
                pa_library::key_links::learn(conn, key, &aliases, now_ms)?;
            }
        }
        if let Some(change) = progress_change(&op.body) {
            return Ok(progress_parts::apply(
                conn,
                &change,
                &part_stamp(op)?,
                Origin::Remote,
            )?);
        }
        if let Some(change) = follow_change(&op.body) {
            // BUG-725: the newest op known is written again, as the library
            // may have been busy the first time.
            let key = (change.profile.clone(), change.user_id.clone());
            let newest = self.state().twitch_follows.get(&key);
            if newest.is_some_and(|r| r.stamp.1 == op.op_id) {
                let at_ms = i64::try_from(op.hlc.wall_ms).map_err(|_| Error::Invalid("hlc"))?;
                return Ok(twitch::apply_remote_follow(conn, &change, at_ms)? || changed);
            }
        }
        Ok(changed)
    }
}
