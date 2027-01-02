-- SPDX-License-Identifier: MPL-2.0
--
-- SYNC-029: the person's own playlists travel between paired devices as
-- `playlist.upsert`, `playlist.delete` and `playlist.items` ops; their
-- registers live in `label_sync` with the other labels (SYNC-013).
--
-- playlists.sync_id  the id every device knows the playlist by; NULL until
--                    the first sync, and always for the ones mirrored from a
--                    media server (`server_playlists`): each device reads
--                    those from the server itself.
--
-- playlist_items.also  another key of the item, if it is known by two: a
--                      `file:` key beside a provider's id or the other way
--                      round. A device that knows the item only by that one
--                      finds it; NULL until the list is sent.
--
-- A device that ran an older version read the playlists of the others and
-- dropped them, so it reads the journals once more: an op it has is skipped.
--
-- Expand only (LIB-002).

ALTER TABLE playlists ADD COLUMN sync_id TEXT CHECK (sync_id IS NULL OR sync_id <> '');

CREATE UNIQUE INDEX playlists_sync_id ON playlists (sync_id) WHERE sync_id IS NOT NULL;

ALTER TABLE playlist_items ADD COLUMN also TEXT;

UPDATE sync_cloud SET cursors = '{}';
UPDATE sync_folder SET cursors = '{}';
