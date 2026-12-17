// SPDX-License-Identifier: MPL-2.0
//! Interface settings of a profile on all of its devices (SYNC-021,
//! [`pa_sync::ui_settings`]): the app records a change of a whitelisted
//! setting, received changes land in `ui_setting_sync` (last writer wins by
//! HLC), and the app reads the profile's values after every sync round.

use pa_library::rusqlite::{Connection, OptionalExtension, params};
use pa_sync::{Hlc, Op, OpBody, OpId, Stamp, ui_settings};
use serde::{Deserialize, Serialize};

use crate::{Catalog, Error, now_ms};

#[derive(Serialize, Deserialize)]
struct StampJson {
    hlc: Hlc,
    op_id: OpId,
}

fn stamp_json(stamp: &Stamp) -> String {
    serde_json::to_string(&StampJson {
        hlc: stamp.0.clone(),
        op_id: stamp.1,
    })
    .unwrap_or_default()
}

fn parse_stamp(text: &str) -> Option<Stamp> {
    let s: StampJson = serde_json::from_str(text).ok()?;
    Some((s.hlc, s.op_id))
}

/// Writes the register if `stamp` is newer than the stored one. Returns
/// whether the value changed.
fn put(
    conn: &Connection,
    profile: &str,
    name: &str,
    value: Option<&str>,
    stamp: &Stamp,
) -> Result<bool, Error> {
    let known: Option<(Option<String>, String)> = conn
        .query_row(
            "SELECT value, stamp FROM ui_setting_sync WHERE profile = ?1 AND name = ?2",
            [profile, name],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .optional()?;
    if let Some((_, k)) = &known
        && parse_stamp(k).is_some_and(|k| &k >= stamp)
    {
        return Ok(false);
    }
    conn.execute(
        "INSERT INTO ui_setting_sync (profile, name, value, stamp) VALUES (?1, ?2, ?3, ?4)
         ON CONFLICT (profile, name) DO UPDATE SET value = excluded.value,
             stamp = excluded.stamp",
        params![profile, name, value, stamp_json(stamp)],
    )?;
    Ok(known.is_none_or(|(v, _)| v.as_deref() != value))
}

impl Catalog {
    /// Records a change of the interface setting `name` (the app's
    /// preference key) of `profile` (`profiles.sync_id`): `value` its text,
    /// `None` the default. `Ok(false)` while sync is off (the device has no
    /// family). A name outside [`ui_settings::KEYS`] is refused.
    pub fn record_ui_setting(
        &self,
        profile: &str,
        name: &str,
        value: Option<&str>,
    ) -> Result<bool, Error> {
        let body =
            ui_settings::set_op(profile, name, value).map_err(|e| Error::Invalid(e.to_string()))?;
        let mut conn = self.lock();
        let mut sync = self.sync_lock();
        let Some(replica) = sync.as_mut() else {
            return Ok(false);
        };
        let tx = conn.transaction()?;
        let op = replica.record(&tx, body, now_ms())?;
        put(&tx, profile, name, value, &(op.hlc, op.op_id))?;
        tx.commit()?;
        Ok(true)
    }

    /// The family's values of the interface settings of `profile`: `(name,
    /// value)`, `None` the default. Only settings changed somewhere since
    /// sync is on; names this build does not sync are left out.
    pub fn ui_settings(&self, profile: &str) -> Result<Vec<(String, Option<String>)>, Error> {
        let conn = self.lock();
        let mut stmt = conn
            .prepare("SELECT name, value FROM ui_setting_sync WHERE profile = ?1 ORDER BY name")?;
        let rows = stmt
            .query_map([profile], |r| Ok((r.get(0)?, r.get(1)?)))?
            .collect::<Result<Vec<(String, Option<String>)>, _>>()?;
        Ok(rows
            .into_iter()
            .filter(|(name, _)| {
                ui_settings::is_synced(name) && !name.starts_with(ui_settings::ACHIEVEMENT_PREFIX)
            })
            .collect())
    }

    /// Writes an interface setting of another device. A key outside the
    /// whitelist only moves the clock. Returns whether a value changed.
    pub(crate) fn apply_remote_ui_setting(&self, op: &Op) -> Result<bool, Error> {
        let OpBody::Setting { key, value } = &op.body else {
            return Ok(false);
        };
        let mut conn = self.lock();
        let mut sync = self.sync_lock();
        let Some(replica) = sync.as_mut() else {
            return Ok(false);
        };
        replica.receive_saved(&conn, op, now_ms())?;
        drop(sync);
        let Some((profile, name)) = ui_settings::parse_key(key) else {
            return Ok(false);
        };
        let value = ui_settings::decode_value(value.as_deref());
        let tx = conn.transaction()?;
        let changed = put(
            &tx,
            profile,
            name,
            value.as_deref(),
            &(op.hlc.clone(), op.op_id),
        )?;
        tx.commit()?;
        Ok(changed)
    }
}

/// Whether an op is an interface setting (SYNC-021).
pub(crate) fn is_ui_setting_op(body: &OpBody) -> bool {
    matches!(body, OpBody::Setting { key, .. } if key.starts_with(ui_settings::PREFIX))
}
