// SPDX-License-Identifier: MPL-2.0
//! The whole synced state of this device as ops (SUB-012, SYNC-022): what a
//! device writes to its cloud journal once, when it starts one.
//!
//! The outbox holds only changes made while sync is on and not yet taken by
//! the LAN. Without this a clean device restored from the cloud would miss
//! everything watched before, and everything the LAN had delivered already.
//!
//! Every op keeps the time of the change it repeats: on a device that knows
//! something newer it changes nothing.

use pa_library::progress as lib_progress;
use pa_library::rusqlite::{Connection, OptionalExtension, params};
use pa_model::MediaKey;
use pa_sync::seal::SealKey;
use pa_sync::twitch_auth::Left;
use pa_sync::{Hlc, Op, OpBody, OpId, outbox, ui_settings};
use serde::Deserialize;

use crate::progress::item_of_key;
use crate::{Catalog, Error, now_ms};

/// How long a removed source is told to devices that come later (SUB-043).
const REMOVALS_KEPT_MS: i64 = 180 * 24 * 60 * 60 * 1000;

/// The `{hlc, op_id}` JSON every synced table keeps.
#[derive(Deserialize)]
struct StampJson {
    hlc: Hlc,
}

fn stamp(text: Option<&str>) -> Option<Hlc> {
    serde_json::from_str::<StampJson>(text?).ok().map(|s| s.hlc)
}

/// Remembers the newest `twitch_auth.*` op of its profile.
pub(crate) fn keep_twitch_auth(conn: &Connection, op: &Op) -> Result<(), Error> {
    let (OpBody::TwitchAuthSet { profile, .. } | OpBody::TwitchAuthClear { profile, .. }) =
        &op.body
    else {
        return Ok(());
    };
    if twitch_auth(conn)?.iter().any(|kept| {
        matches!(&kept.body, OpBody::TwitchAuthSet { profile: p, .. } | OpBody::TwitchAuthClear { profile: p, .. } if p == profile)
            && (&kept.hlc, kept.op_id) >= (&op.hlc, op.op_id)
    }) {
        return Ok(());
    }
    conn.execute(
        "INSERT INTO twitch_auth_last (profile, payload) VALUES (?1, ?2)
         ON CONFLICT (profile) DO UPDATE SET payload = excluded.payload",
        params![profile, outbox::encode(op)?],
    )?;
    Ok(())
}

/// The row of `twitch_auth_last` that is no op but says how the family ended
/// ([`Left`]); no profile has this id, and its payload does not decode as an
/// op, so [`twitch_auth`] passes over it.
const LEFT_ROW: &str = "*left";

/// The device has no family any more: its last sign-in op goes, and `left`
/// stays until [`Catalog::twitch_left_done`]. Without a reason an earlier one
/// is kept.
pub(crate) fn forget_twitch_auth(conn: &Connection, left: Option<Left>) -> Result<(), Error> {
    conn.execute(
        "DELETE FROM twitch_auth_last WHERE profile <> ?1",
        [LEFT_ROW],
    )?;
    let word = match left {
        None => return Ok(()),
        Some(Left::Removed) => "removed",
        Some(Left::Alone) => "alone",
    };
    conn.execute(
        "INSERT INTO twitch_auth_last (profile, payload) VALUES (?1, json_quote(?2))
         ON CONFLICT (profile) DO UPDATE SET payload = excluded.payload",
        [LEFT_ROW, word],
    )?;
    Ok(())
}

impl Catalog {
    /// How this device's family ended, while its shared Twitch sign-in has
    /// not been dealt with yet (BUG-045). Kept across restarts.
    pub fn twitch_left(&self) -> Result<Option<Left>, Error> {
        let word: Option<String> = self
            .lock()
            .query_row(
                "SELECT json_extract(payload, '$') FROM twitch_auth_last WHERE profile = ?1",
                [LEFT_ROW],
                |r| r.get(0),
            )
            .optional()?;
        Ok(match word.as_deref() {
            Some("removed") => Some(Left::Removed),
            Some("alone") => Some(Left::Alone),
            _ => None,
        })
    }

    /// The shared sign-in is dealt with: [`Self::twitch_left`] is `None`.
    pub fn twitch_left_done(&self) -> Result<(), Error> {
        self.lock().execute(
            "DELETE FROM twitch_auth_last WHERE profile = ?1",
            [LEFT_ROW],
        )?;
        Ok(())
    }
}

pub(crate) fn twitch_auth(conn: &Connection) -> Result<Vec<Op>, Error> {
    let mut stmt = conn.prepare("SELECT payload FROM twitch_auth_last")?;
    let rows = stmt
        .query_map([], |r| r.get::<_, String>(0))?
        .collect::<Result<Vec<_>, _>>()?;
    Ok(rows.iter().filter_map(|p| outbox::decode(p).ok()).collect())
}

/// Collects ops stamped as this device's, each with the time of the change
/// it repeats.
struct State<'a> {
    me: &'a str,
    ops: Vec<Op>,
}

impl State<'_> {
    fn add(&mut self, body: OpBody, aliases: Vec<String>, at: Option<Hlc>, else_ms: i64) {
        let at = at.unwrap_or_else(|| Hlc {
            wall_ms: u64::try_from(else_ms).unwrap_or(0),
            counter: 0,
            device: String::new(),
        });
        self.ops.push(Op {
            op_id: OpId::new_v7(),
            // A journal holds only ops of its own device.
            hlc: Hlc {
                device: self.me.to_owned(),
                ..at
            },
            aliases,
            body,
        });
    }
}

/// `SELECT key, stamp` as a lookup.
fn stamps(conn: &Connection, sql: &str) -> Result<Vec<(String, Option<String>)>, Error> {
    let mut stmt = conn.prepare(sql)?;
    let rows = stmt.query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?;
    Ok(rows.collect::<Result<_, _>>()?)
}

impl Catalog {
    /// Queues the whole synced state for the devices of the family
    /// (BUG-155): one of them is new and the changes made before it came
    /// were never ops, or were taken long ago. The cloud journal has its
    /// own copy of the state and does not get these ops. Returns their
    /// number; 0 while sync is off.
    pub fn restate(&self) -> Result<usize, Error> {
        let (Some(me), Some(seal)) = (self.sync_device_id(), self.seal_key()) else {
            return Ok(0);
        };
        let ops = self.synced_state(&me, &seal)?;
        let now = now_ms();
        let mut conn = self.lock();
        let tx = conn.transaction()?;
        for op in &ops {
            outbox::enqueue(&tx, op, now)?;
            tx.execute(
                "DELETE FROM sync_cloud_outbox WHERE op_id = ?1",
                [op.op_id.to_string()],
            )?;
        }
        tx.commit()?;
        Ok(ops.len())
    }

    /// LIB-030: the library lost user data after the last good round of
    /// `table` (`sync_folder` or `sync_cloud`): what this device wrote to
    /// its own journal since is read back, too.
    pub(crate) fn read_own_after_loss(
        &self,
        table: &str,
        me: &str,
        cursors: &mut pa_sync::folder::Cursors,
    ) -> Result<(), Error> {
        let lost = self.restored_at();
        if lost == 0 {
            return Ok(());
        }
        let last: Option<i64> = self.lock().query_row(
            &format!("SELECT last_sync_ms FROM {table} WHERE id = 1"),
            [],
            |r| r.get(0),
        )?;
        if last.unwrap_or(0) < lost {
            cursors.entry(me.to_owned()).or_default();
        }
        Ok(())
    }

    /// Everything of this device that syncs, as ops of `me` (see the
    /// module). Passwords, PINs and tokens are sealed with `seal`, as in the
    /// outbox; what may go to the cloud the journal decides.
    pub(crate) fn synced_state(&self, me: &str, seal: &SealKey) -> Result<Vec<Op>, Error> {
        let all = {
            let conn = self.lock();
            pa_sources::sync::passwords_due(&conn, Some(seal), true)
                .map_err(|e| Error::Sync(e.to_string()))?
        };
        self.with_secrets(all, |secrets| self.synced_state_with(me, seal, secrets))
    }

    fn synced_state_with(
        &self,
        me: &str,
        seal: &SealKey,
        secrets: Option<&dyn pa_secrets::SecretStore>,
    ) -> Result<Vec<Op>, Error> {
        let mut conn = self.lock();
        let mut out = State {
            me,
            ops: Vec::new(),
        };
        let now = now_ms();

        // The first profile of a device that just joined waits for the
        // family's (BUG-236): told now, it would overwrite it.
        let waits = pa_sync::profiles::waits_for_family(&conn)?;

        // Profiles and sources: their own reconcile tells what each op
        // carries; it runs as if nothing was ever sent and is rolled back.
        let mut known = stamps(
            &conn,
            "SELECT 'profile:' || sync_id, sync_stamp FROM profiles
             UNION ALL SELECT 'source:' || sync_id, sync_stamp FROM sources
                       WHERE sync_id IS NOT NULL",
        )?;
        known.retain(|(_, s)| s.is_some());
        // SUB-043: what was removed is part of the state, too. `reset` below
        // forgets it, and the device that hears this would keep the source.
        let removed = pa_sources::sync_leave::removals(
            &conn,
            u64::try_from(now.saturating_sub(REMOVALS_KEPT_MS)).unwrap_or(0),
        )
        .map_err(|e| Error::Sync(e.to_string()))?;
        let at = |body: &OpBody| {
            let key = match body {
                OpBody::ProfileUpsert { profile, .. } => format!("profile:{profile}"),
                OpBody::SourceUpsert { source, .. } => format!("source:{source}"),
                OpBody::SourceDelete { source, .. } => {
                    let gone = removed.iter().find(|r| r.sync_id == *source)?;
                    return gone.stamp.as_ref().map(|s| s.0.clone());
                }
                _ => return None,
            };
            let (_, s) = known.iter().find(|(k, _)| *k == key)?;
            stamp(s.as_deref())
        };
        {
            let tx = conn.transaction()?;
            let mut record = |_: &Connection, body: OpBody| {
                let from = at(&body);
                out.add(body, Vec::new(), from, now);
                let op = out.ops.last().expect("just added");
                Ok((op.hlc.clone(), op.op_id))
            };
            pa_sync::profiles::tell_again(&tx)?;
            pa_sync::profiles::reconcile(&tx, Some(seal), &mut record)?;
            for gone in &removed {
                let body = OpBody::SourceDelete {
                    source: gone.sync_id.clone(),
                    mark: gone.mark.clone(),
                };
                record(&tx, body)?;
            }
            pa_sources::sync::reset(&tx).map_err(|e| Error::Sync(e.to_string()))?;
            pa_sources::sync::reconcile(&tx, secrets, Some(seal), &mut record)
                .map_err(|e| Error::Sync(e.to_string()))?;
            tx.rollback()?;
        }
        if waits {
            out.ops.retain(|op| {
                !matches!(&op.body, OpBody::ProfileUpsert { profile, .. } if profile == "default")
            });
        }

        // Labels and folder rules: the op or value the family agreed on.
        {
            let mut stmt =
                conn.prepare("SELECT op FROM label_sync WHERE op IS NOT NULL ORDER BY register")?;
            let rows = stmt
                .query_map([], |r| r.get::<_, String>(0))?
                .collect::<Result<Vec<_>, _>>()?;
            for op in rows.iter().filter_map(|p| outbox::decode(p).ok()) {
                out.add(op.body, op.aliases, Some(op.hlc), now);
            }
            let mut stmt = conn.prepare(
                "SELECT rule_key, rule, stamp FROM folder_rule_sync
                 WHERE rule IS NOT NULL AND state <> 'deleted' ORDER BY rule_key",
            )?;
            let mut rows = stmt.query([])?;
            while let Some(r) = rows.next()? {
                let body = OpBody::FolderRule {
                    rule_key: r.get(0)?,
                    rule: r.get(1)?,
                };
                let from = stamp(r.get::<_, Option<String>>(2)?.as_deref());
                out.add(body, Vec::new(), from, now);
            }
        }

        // Interface settings (SYNC-021).
        {
            let mut stmt = conn.prepare(
                "SELECT profile, name, value, stamp FROM ui_setting_sync ORDER BY profile, name",
            )?;
            let mut rows = stmt.query([])?;
            while let Some(r) = rows.next()? {
                let (profile, name): (String, String) = (r.get(0)?, r.get(1)?);
                let value: Option<String> = r.get(2)?;
                if let Ok(body) = ui_settings::set_op(&profile, &name, value.as_deref()) {
                    let from = stamp(r.get::<_, Option<String>>(3)?.as_deref());
                    out.add(body, Vec::new(), from, now);
                }
            }
        }

        // Devices the family did not let in (SUB-043).
        for (body, from) in crate::refused::state(&conn)? {
            out.add(body, Vec::new(), from, now);
        }

        // Favourite channels and the Twitch sign-in, unless it was sealed
        // with a key the family no longer uses.
        {
            let mut stmt = conn.prepare(
                "SELECT p.sync_id, f.user_id, f.added_at_ms FROM twitch_favorites f
                 JOIN profiles p ON p.id = f.profile_id
                 WHERE p.sync_id IS NOT NULL ORDER BY f.added_at_ms, f.user_id",
            )?;
            let mut rows = stmt.query([])?;
            while let Some(r) = rows.next()? {
                let body = OpBody::TwitchFollow {
                    profile: r.get(0)?,
                    channel_id: r.get(1)?,
                    followed: true,
                };
                out.add(body, Vec::new(), None, r.get(2)?);
            }
            for op in twitch_auth(&conn)? {
                if let OpBody::TwitchAuthSet { secret, .. } = &op.body
                    && pa_sync::seal::epoch_of(secret) == Some(seal.epoch())
                {
                    out.add(op.body, op.aliases, Some(op.hlc), now);
                }
            }
        }

        // Positions and "watched", with the item's other keys.
        let mut stmt = conn.prepare(
            "SELECT p.sync_id, g.media_key, g.position_ms, g.duration_ms, g.watched,
                    g.updated_at_ms, g.source_type
             FROM progress g JOIN profiles p ON p.id = g.profile_id
             WHERE p.sync_id IS NOT NULL ORDER BY g.updated_at_ms, g.media_key",
        )?;
        let mut rows = stmt.query([])?;
        while let Some(r) = rows.next()? {
            let (profile, key): (String, String) = (r.get(0)?, r.get(1)?);
            let Ok(key) = key.parse::<MediaKey>() else {
                continue;
            };
            let position_ms = r.get::<_, i64>(2)?.unsigned_abs();
            let duration_ms = r.get::<_, Option<i64>>(3)?.map(i64::unsigned_abs);
            let (watched, at_ms): (bool, i64) = (r.get(4)?, r.get(5)?);
            let aliases: Vec<String> = match item_of_key(&conn, &key)? {
                Some(item) => crate::matching::item_keys(&conn, item)?
                    .into_iter()
                    .flat_map(|k| std::iter::once(k.key).chain(k.aliases))
                    .filter(|k| *k != key)
                    .take(pa_sync::matching::MAX_ALIASES)
                    .map(|k| k.to_string())
                    .collect(),
                None => Vec::new(),
            };
            if position_ms > 0 || !watched {
                let body = OpBody::ProgressUpsert {
                    profile: profile.clone(),
                    key: key.clone(),
                    kind: lib_progress::parse_kind(&r.get::<_, String>(6)?)?,
                    position_ms,
                    duration_ms,
                };
                out.add(body, aliases.clone(), None, at_ms);
            }
            if watched {
                out.add(OpBody::Watched { profile, key }, aliases, None, at_ms);
            }
        }
        out.ops.retain(|op| op.body.validate().is_ok());
        Ok(out.ops)
    }
}
