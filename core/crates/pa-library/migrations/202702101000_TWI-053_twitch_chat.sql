-- SPDX-License-Identifier: MPL-2.0
--
-- TWI-053: Twitch conversations, kept without a time limit. The crowd's
-- stream is not here: it lives for a day in files of its own
-- (`pa_library::twitch_chat::recent`).
--
-- twitch_chat_lines    a line the user wrote, one addressed to the user, or
--                      one the user answered. `id` grows with the time of
--                      the line (`ts_ms * 1024 + n`), so the newest lines
--                      come first without a sort. A line deleted by a
--                      moderator keeps its author and time, not its text.
--                      `cloud_holder`/`folder_holder`: the device whose file
--                      in the cloud / own folder holds the line; NULL: none.
-- twitch_chat_people   who the user talked with. Derived from the lines.
-- twitch_chat_talks    line -> person of the conversation. Derived.
--                      `quote_deleted`: a moderator deleted the answered
--                      line, no copy brings its quote back.
-- twitch_chat_forgets  what the user deleted: nothing that matches comes
--                      back from another device or a backup. `applied`: the
--                      lines are out of this database (0: not yet, 2: gone
--                      in bulk, the index is still to be built anew).
-- twitch_chat_marks    what moderators deleted lately, also of messages this
--                      device does not have: another one may bring them
--                      later. Kept for a month.
-- twitch_chat_prefs    per profile: keep conversations (synced, the last
--                      change wins) and sync them (this device; NULL: the
--                      user was not asked yet, which means no).
-- twitch_chat_sync     per destination: state of the files (JSON); `copies`:
--                      whether the copies of the library are to be cleaned.
-- twitch_chat_search   words of the lines, folded in Rust. Contentless with
--                      `secure-delete`: a deleted text leaves the file.
--
-- Expand only (LIB-002).

CREATE TABLE twitch_chat_lines (
    id             INTEGER PRIMARY KEY,
    profile_id     INTEGER NOT NULL REFERENCES profiles (id) ON DELETE CASCADE,
    message_id     TEXT    NOT NULL CHECK (message_id <> ''),
    kind           TEXT    NOT NULL DEFAULT 'chat',
    account        TEXT    NOT NULL,
    channel_id     TEXT    NOT NULL DEFAULT '',
    channel        TEXT    NOT NULL DEFAULT '',
    author_id      TEXT    NOT NULL DEFAULT '',
    author         TEXT    NOT NULL DEFAULT '',
    author_name    TEXT    NOT NULL DEFAULT '',
    ts_ms          INTEGER NOT NULL,
    text           TEXT    NOT NULL DEFAULT '',
    emotes         TEXT    NOT NULL DEFAULT '',
    action         INTEGER NOT NULL DEFAULT 0 CHECK (action IN (0, 1)),
    deleted        INTEGER NOT NULL DEFAULT 0 CHECK (deleted IN (0, 1)),
    reply_id       TEXT    NOT NULL DEFAULT '',
    reply_thread   TEXT    NOT NULL DEFAULT '',
    reply_user_id  TEXT    NOT NULL DEFAULT '',
    reply_user     TEXT    NOT NULL DEFAULT '',
    reply_name     TEXT    NOT NULL DEFAULT '',
    reply_text     TEXT    NOT NULL DEFAULT '',
    quote_deleted  INTEGER NOT NULL DEFAULT 0 CHECK (quote_deleted IN (0, 1)),
    vod_id         TEXT    NOT NULL DEFAULT '',
    vod_offset_ms  INTEGER NOT NULL DEFAULT 0 CHECK (vod_offset_ms >= 0),
    cloud_holder   TEXT,
    folder_holder  TEXT,
    UNIQUE (profile_id, message_id)
) STRICT;

CREATE INDEX twitch_chat_lines_ts ON twitch_chat_lines (profile_id, ts_ms);
CREATE INDEX twitch_chat_lines_reply ON twitch_chat_lines (profile_id, reply_id)
    WHERE reply_id <> '';
-- Lines another device was to write into its file (`~`): few, asked for by
-- every round.
CREATE INDEX twitch_chat_lines_cloud ON twitch_chat_lines (ts_ms) WHERE cloud_holder = '~';
CREATE INDEX twitch_chat_lines_folder ON twitch_chat_lines (ts_ms) WHERE folder_holder = '~';

CREATE TABLE twitch_chat_people (
    id          INTEGER PRIMARY KEY,
    profile_id  INTEGER NOT NULL REFERENCES profiles (id) ON DELETE CASCADE,
    -- '' until a line brings it: an @mention knows only the login.
    user_id     TEXT    NOT NULL DEFAULT '',
    login       TEXT    NOT NULL,
    name        TEXT    NOT NULL DEFAULT '',
    seen_ms     INTEGER NOT NULL DEFAULT 0
) STRICT;

CREATE UNIQUE INDEX twitch_chat_people_user ON twitch_chat_people (profile_id, user_id)
    WHERE user_id <> '';
CREATE UNIQUE INDEX twitch_chat_people_guest ON twitch_chat_people (profile_id, login)
    WHERE user_id = '';
CREATE INDEX twitch_chat_people_login ON twitch_chat_people (profile_id, login);

CREATE TABLE twitch_chat_talks (
    person_id  INTEGER NOT NULL REFERENCES twitch_chat_people (id) ON DELETE CASCADE,
    line_id    INTEGER NOT NULL REFERENCES twitch_chat_lines (id) ON DELETE CASCADE,
    PRIMARY KEY (person_id, line_id)
) STRICT, WITHOUT ROWID;

CREATE INDEX twitch_chat_talks_line ON twitch_chat_talks (line_id);

CREATE TABLE twitch_chat_forgets (
    profile_id    INTEGER NOT NULL REFERENCES profiles (id) ON DELETE CASCADE,
    scope         TEXT    NOT NULL CHECK (scope IN ('all', 'account', 'channel', 'person', 'message')),
    -- Twitch id of the account, channel, person or message; '' for `all`.
    -- A person or a channel known by login only is keyed `@login`.
    key           TEXT    NOT NULL,
    login         TEXT    NOT NULL DEFAULT '',
    until_ms      INTEGER NOT NULL,
    at_ms         INTEGER NOT NULL,
    applied       INTEGER NOT NULL DEFAULT 0 CHECK (applied IN (0, 1, 2)),
    -- 1 once the files of that destination were gone through.
    swept_cloud   INTEGER NOT NULL DEFAULT 0 CHECK (swept_cloud IN (0, 1)),
    swept_folder  INTEGER NOT NULL DEFAULT 0 CHECK (swept_folder IN (0, 1)),
    PRIMARY KEY (profile_id, scope, key)
) STRICT, WITHOUT ROWID;

CREATE TABLE twitch_chat_marks (
    profile_id    INTEGER NOT NULL REFERENCES profiles (id) ON DELETE CASCADE,
    kind          TEXT    NOT NULL CHECK (kind IN ('message', 'person', 'channel')),
    channel       TEXT    NOT NULL DEFAULT '',
    -- Message id, or login of the person; '' for a channel.
    key           TEXT    NOT NULL DEFAULT '',
    -- Twitch's time. A person and a channel: messages of the day before it.
    at_ms         INTEGER NOT NULL,
    PRIMARY KEY (profile_id, kind, channel, key, at_ms)
) STRICT, WITHOUT ROWID;

CREATE TABLE twitch_chat_prefs (
    profile_id    INTEGER PRIMARY KEY REFERENCES profiles (id) ON DELETE CASCADE,
    keep          INTEGER NOT NULL DEFAULT 1 CHECK (keep IN (0, 1)),
    keep_at_ms    INTEGER NOT NULL DEFAULT 0,
    sync          INTEGER CHECK (sync IN (0, 1)),
    -- Limit of the recent chat in MB; NULL: the default of the device, 0: off.
    recent_mb     INTEGER CHECK (recent_mb >= 0)
) STRICT;

CREATE TABLE twitch_chat_sync (
    dest   TEXT PRIMARY KEY CHECK (dest IN ('cloud', 'folder', 'copies')),
    state  TEXT NOT NULL DEFAULT '{}' CHECK (json_valid(state))
) STRICT, WITHOUT ROWID;

CREATE VIRTUAL TABLE twitch_chat_search USING fts5 (
    who, text, content = '', tokenize = "unicode61 remove_diacritics 0 tokenchars '_'"
);
INSERT INTO twitch_chat_search (twitch_chat_search, rank) VALUES ('secure-delete', 1);
