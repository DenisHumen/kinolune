-- SPDX-License-Identifier: MPL-2.0
--
-- SYNC-022, SUB-012: a device that turns cloud sync on writes all of its
-- synced state to the cloud once, not only what changes from then on, so a
-- clean device gets the history too (`pa_catalog::cloud_state`).
--
-- sync_cloud.family   family and epoch of the key the own journal is sealed
--                     with; NULL or another one = the journal is written
--                     anew, with the whole state.
-- sync_cloud.roster   mark of the family roster and key the others were
--                     told of through the cloud (`pa_pairing::mail`).
-- twitch_auth_last    the newest `twitch_auth.*` op of a profile, own or
--                     received (the token pair inside is sealed with the
--                     family key, as in sync_outbox).
--
-- Expand only (LIB-002).

ALTER TABLE sync_cloud ADD COLUMN family TEXT;
ALTER TABLE sync_cloud ADD COLUMN roster TEXT;

CREATE TABLE twitch_auth_last (
    profile  TEXT PRIMARY KEY CHECK (profile <> ''),
    -- pa_model::Versioned<pa_sync::Op> as JSON, as in sync_outbox.
    payload  TEXT NOT NULL CHECK (json_valid(payload))
) STRICT;
