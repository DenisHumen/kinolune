-- SPDX-License-Identifier: MPL-2.0
--
-- SYNC-021: interface settings of a profile on all of its devices.
--
-- ui_setting_sync   what the family agrees on per profile and interface
--                   setting (`pa_sync::ui_settings::KEYS`, the app's
--                   preference keys): `value` the preference text of the
--                   last sent or applied `setting.set` (NULL: the
--                   default), `stamp` `{hlc, op_id}` of that op (last
--                   writer wins).
--
-- Expand only (LIB-002).

CREATE TABLE ui_setting_sync (
    profile TEXT NOT NULL CHECK (profile <> ''),
    name    TEXT NOT NULL CHECK (name <> ''),
    value   TEXT,
    stamp   TEXT NOT NULL CHECK (json_valid(stamp)),
    PRIMARY KEY (profile, name)
) STRICT;
