-- SPDX-License-Identifier: MPL-2.0
--
-- SYNC-018 (ADR-0157 §3): the HLC of this device survives a restart. The
-- outbox alone is not enough: once the hub acked every op it is empty, and
-- a device whose clock is behind would forget the stamps it issued and
-- applied, so its next edit would order before an older one it had seen.
--
-- sync_clock.id       always 1 (one row)
-- sync_clock.wall_ms  the last HLC issued or observed: physical part
-- sync_clock.counter  its logical part
-- sync_clock.device   its device id
--
-- Expand only (LIB-002).

CREATE TABLE sync_clock (
    id       INTEGER PRIMARY KEY CHECK (id = 1),
    wall_ms  INTEGER NOT NULL,
    counter  INTEGER NOT NULL,
    device   TEXT    NOT NULL
) STRICT;
