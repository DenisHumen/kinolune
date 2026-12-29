// SPDX-License-Identifier: MPL-2.0
//! Devices the user did not let in (SUB-043, [`pa_sync::refused`]): kept in
//! `family_refused`, told to the family, part of the synced state.

use pa_library::rusqlite::{Connection, OptionalExtension, params};
use pa_sync::refused::{self, RefusedDevice};
use pa_sync::{Hlc, Op, OpBody, OpId, Stamp};
use serde::{Deserialize, Serialize};

use crate::{Catalog, Error, LOCAL_DEVICE_ID, now_ms};

#[derive(Serialize, Deserialize)]
struct StampJson {
    hlc: Hlc,
    op_id: OpId,
}

/// Writes the answer about `key` if `stamp` is newer. Returns whether it
/// did.
fn put(
    conn: &Connection,
    key: &str,
    device: Option<&RefusedDevice>,
    stamp: &Stamp,
) -> Result<bool, Error> {
    let text = |e: serde_json::Error| Error::Sync(e.to_string());
    let known: Option<String> = conn
        .query_row(
            "SELECT stamp FROM family_refused WHERE key = ?1",
            [key],
            |r| r.get(0),
        )
        .optional()?;
    if known
        .and_then(|k| serde_json::from_str::<StampJson>(&k).ok())
        .is_some_and(|k| (k.hlc, k.op_id) >= *stamp)
    {
        return Ok(false);
    }
    let value = device
        .map(serde_json::to_string)
        .transpose()
        .map_err(text)?;
    let stamp = serde_json::to_string(&StampJson {
        hlc: stamp.0.clone(),
        op_id: stamp.1,
    })
    .map_err(text)?;
    conn.execute(
        "INSERT INTO family_refused (key, value, stamp) VALUES (?1, ?2, ?3)
         ON CONFLICT (key) DO UPDATE SET value = excluded.value, stamp = excluded.stamp",
        params![key, value, stamp],
    )?;
    Ok(true)
}

/// Every answer with its time, for the synced state.
pub(crate) fn state(conn: &Connection) -> Result<Vec<(OpBody, Option<Hlc>)>, Error> {
    let mut stmt = conn.prepare("SELECT key, value, stamp FROM family_refused ORDER BY key")?;
    let rows = stmt.query_map([], |r| {
        Ok((
            r.get::<_, String>(0)?,
            r.get::<_, Option<String>>(1)?,
            r.get::<_, String>(2)?,
        ))
    })?;
    let mut out = Vec::new();
    for row in rows {
        let (key, value, stamp) = row?;
        let device = value.and_then(|v| refused::decode(&key, &v));
        if let Ok(body) = refused::set_op(&key, device.as_ref()) {
            let at = serde_json::from_str::<StampJson>(&stamp).ok();
            out.push((body, at.map(|s| s.hlc)));
        }
    }
    Ok(out)
}

impl Catalog {
    /// The user did not let the device with the signing key `key` in, or
    /// (`None`) takes that back. Goes to the family; a device alone keeps it
    /// and tells the first device it lets in.
    pub fn refuse_device(&self, key: &str, device: Option<&RefusedDevice>) -> Result<(), Error> {
        let body = refused::set_op(key, device).map_err(|e| Error::Invalid(e.to_string()))?;
        let mut conn = self.lock();
        let mut sync = self.sync_lock();
        let tx = conn.transaction()?;
        let stamp = match sync.as_mut() {
            Some(replica) => {
                let op = replica.record(&tx, body, now_ms())?;
                (op.hlc, op.op_id)
            }
            None => (
                Hlc {
                    wall_ms: u64::try_from(now_ms()).unwrap_or(0),
                    counter: 0,
                    device: LOCAL_DEVICE_ID.to_owned(),
                },
                OpId::new_v7(),
            ),
        };
        put(&tx, key, device, &stamp)?;
        tx.commit()?;
        Ok(())
    }

    /// Devices that were not let in, newest first.
    pub fn refused_devices(&self) -> Result<Vec<RefusedDevice>, Error> {
        let conn = self.lock();
        let mut stmt =
            conn.prepare("SELECT key, value FROM family_refused WHERE value IS NOT NULL")?;
        let rows = stmt
            .query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))?
            .collect::<Result<Vec<_>, _>>()?;
        let mut out: Vec<RefusedDevice> = rows
            .iter()
            .filter_map(|(key, value)| refused::decode(key, value))
            .collect();
        out.sort_by_key(|d| std::cmp::Reverse(d.at_ms));
        Ok(out)
    }

    /// An answer given on another device.
    pub(crate) fn apply_remote_refused(&self, op: &Op) -> Result<bool, Error> {
        let mut conn = self.lock();
        let mut sync = self.sync_lock();
        let Some(replica) = sync.as_mut() else {
            return Ok(false);
        };
        replica.receive_saved(&conn, op, now_ms())?;
        drop(sync);
        let Some((key, device)) = refused::parse(&op.body) else {
            return Ok(false);
        };
        let tx = conn.transaction()?;
        let changed = put(&tx, key, device.as_ref(), &(op.hlc.clone(), op.op_id))?;
        tx.commit()?;
        Ok(changed)
    }
}

/// Whether an op is about a refused device.
pub(crate) fn is_refused_op(body: &OpBody) -> bool {
    matches!(body, OpBody::Setting { key, .. } if key.starts_with(refused::PREFIX))
}
