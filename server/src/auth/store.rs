// SPDX-License-Identifier: MPL-2.0
//! Accounts and sessions on disk: `auth.sqlite3` in the data directory.
//!
//! - `users`: local accounts (no cloud): name, role, Argon2id hashes of the
//!   password and of the PIN (`pa_library::profiles` format).
//! - `sessions`: one login of a user or a device; refresh tokens rotate
//!   within it. Revoking a session kills its access tokens at once (they are
//!   checked against this table) and its refresh tokens.
//! - `family_sign_in`: accounts whose owner let the devices of the device
//!   family sign in as them without the password (SRV-029). Only on this
//!   server, not replicated to a server family; goes with the account and
//!   with a change of its password.
//! - `system_users`: accounts of people of Kinolune OS, whose password the
//!   system checks (DIST-048). Only on this server, not replicated.
//! - `refresh_tokens`: SHA-256 of each refresh token ever issued, with the
//!   time it was used. Presenting a used one again is reuse: the whole
//!   session is revoked (RFC 9700 §4.14.2) — unless nothing issued after it
//!   ever came back: then the answer was lost on the way, in a power cut for
//!   example, and the device has nothing else (BUG-425).

use std::path::Path;

use pa_library::rusqlite::{self, Connection, OptionalExtension, TransactionBehavior, params};

use super::{Method, Role, Scope};

/// Database file inside the data directory.
pub const FILE: &str = "auth.sqlite3";

const SCHEMA_VERSION: i64 = 4;

const SCHEMA: &str = "
CREATE TABLE IF NOT EXISTS users (
    id            TEXT PRIMARY KEY,
    name          TEXT NOT NULL UNIQUE COLLATE NOCASE,
    role          TEXT NOT NULL CHECK (role IN ('admin', 'member')),
    password_hash TEXT,
    pin_hash      TEXT,
    created_ms    INTEGER NOT NULL,
    updated_ms    INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS deleted_users (
    id         TEXT PRIMARY KEY,
    deleted_ms INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS sessions (
    id            TEXT PRIMARY KEY,
    user_id       TEXT,
    device_id     TEXT,
    scope         TEXT NOT NULL,
    method        TEXT NOT NULL,
    created_ms    INTEGER NOT NULL,
    refreshed_ms  INTEGER NOT NULL,
    revoked_ms    INTEGER,
    revoke_reason TEXT
);
CREATE INDEX IF NOT EXISTS sessions_user ON sessions (user_id);
CREATE INDEX IF NOT EXISTS sessions_device ON sessions (device_id);
CREATE TABLE IF NOT EXISTS family_sign_in (
    user_id    TEXT PRIMARY KEY,
    allowed_ms INTEGER NOT NULL
);
-- Schema 4 (DIST-048): whose account of the operating system this is.
CREATE TABLE IF NOT EXISTS system_users (
    name    TEXT PRIMARY KEY,
    user_id TEXT NOT NULL UNIQUE
);
CREATE TABLE IF NOT EXISTS refresh_tokens (
    hash       TEXT PRIMARY KEY,
    session_id TEXT NOT NULL,
    expires_ms INTEGER NOT NULL,
    used_ms    INTEGER,
    -- An access token issued together with it was used: the device has it.
    seen_ms    INTEGER,
    -- Its answer was lost and another one took its place.
    lost       INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS refresh_tokens_session ON refresh_tokens (session_id);
";

/// A local account.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct User {
    /// Stable id (UUID).
    pub id: String,
    /// Login and display name, unique without regard to case.
    pub name: String,
    /// Administrator or household member.
    pub role: Role,
    /// Argon2id hash of the password.
    pub password_hash: Option<String>,
    /// Argon2id hash of the PIN.
    pub pin_hash: Option<String>,
    /// Created, Unix ms.
    pub created_ms: i64,
}

/// One login.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Session {
    /// Session id (`sid` of its access tokens).
    pub id: String,
    /// The user, absent for a device session.
    pub user_id: Option<String>,
    /// The paired device the session is bound to.
    pub device_id: Option<String>,
    /// What the session may do.
    pub scope: Scope,
    /// How it was opened.
    pub method: Method,
    /// Opened, Unix ms.
    pub created_ms: i64,
    /// Revoked, Unix ms.
    pub revoked_ms: Option<i64>,
}

/// What a presented refresh token is.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Refresh {
    /// Never issued here.
    Unknown,
    /// Issued and not used yet.
    Fresh {
        /// Its session.
        session_id: String,
        /// Expiry, Unix ms.
        expires_ms: i64,
    },
    /// Already exchanged, but nothing that was given for it ever came back:
    /// the answer was lost (BUG-425).
    Lost {
        /// Its session.
        session_id: String,
        /// Expiry, Unix ms.
        expires_ms: i64,
    },
    /// Already exchanged once: somebody replays it.
    Used {
        /// Its session.
        session_id: String,
    },
}

/// The open database.
pub struct Store {
    conn: Connection,
}

fn role_str(role: Role) -> &'static str {
    match role {
        Role::Admin => "admin",
        Role::Member => "member",
    }
}

fn parse_role(s: &str) -> Role {
    if s == "admin" {
        Role::Admin
    } else {
        Role::Member
    }
}

fn scope_str(scope: Scope) -> &'static str {
    match scope {
        Scope::Admin => "admin",
        Scope::Member => "member",
        Scope::Device => "device",
    }
}

fn parse_scope(s: &str) -> Scope {
    match s {
        "admin" => Scope::Admin,
        "device" => Scope::Device,
        _ => Scope::Member,
    }
}

fn method_str(method: Method) -> &'static str {
    match method {
        Method::Password => "password",
        Method::Pin => "pin",
        Method::Device => "device",
    }
}

fn parse_method(s: &str) -> Method {
    match s {
        "password" => Method::Password,
        "pin" => Method::Pin,
        _ => Method::Device,
    }
}

fn user_row(r: &rusqlite::Row<'_>) -> rusqlite::Result<User> {
    Ok(User {
        id: r.get(0)?,
        name: r.get(1)?,
        role: parse_role(&r.get::<_, String>(2)?),
        password_hash: r.get(3)?,
        pin_hash: r.get(4)?,
        created_ms: r.get(5)?,
    })
}

/// An account as the members of a server family exchange it (SRV-022):
/// the row with its hashes, never a password.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct Account {
    /// Stable id.
    pub id: String,
    /// Login and display name.
    pub name: String,
    /// `admin` or `member`.
    pub role: String,
    /// Argon2id hash of the password.
    pub password_hash: Option<String>,
    /// Argon2id hash of the PIN.
    pub pin_hash: Option<String>,
    /// Created, Unix ms.
    pub created_ms: i64,
    /// Last change, Unix ms (the newer change wins).
    pub updated_ms: i64,
}

/// A deleted account.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct Tombstone {
    /// Id of the account.
    pub id: String,
    /// Deleted, Unix ms.
    pub deleted_ms: i64,
}

/// Every account and tombstone of a server.
#[derive(Debug, Clone, Default, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct Accounts {
    /// The accounts.
    pub users: Vec<Account>,
    /// The deleted accounts.
    #[serde(default)]
    pub deleted: Vec<Tombstone>,
}

/// What [`Store::merge_accounts`] changed.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Merged {
    /// Anything at all.
    pub changed: bool,
    /// Accounts new on this server.
    pub added: Vec<String>,
    /// Accounts removed by a tombstone.
    pub removed: Vec<String>,
    /// Accounts whose password or PIN changed.
    pub credentials: Vec<String>,
}

/// The name an account gets when an older account of the family has the
/// same one: `Anna (3f2a)`.
pub fn renamed(name: &str, id: &str) -> String {
    let tag: String = id.chars().take(4).collect();
    format!("{name} ({tag})")
}

fn valid_id(id: &str) -> bool {
    (1..=64).contains(&id.len()) && id.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
}

/// Whether `a` is a newer change of an account than `b`.
fn newer(a: &Account, b: &Account) -> bool {
    let rank = |x: &Account| {
        (
            x.updated_ms,
            x.role.clone(),
            x.password_hash.clone(),
            x.pin_hash.clone(),
            x.name.clone(),
        )
    };
    rank(a) > rank(b)
}

fn account_row(r: &rusqlite::Row<'_>) -> rusqlite::Result<Account> {
    Ok(Account {
        id: r.get(0)?,
        name: r.get(1)?,
        role: r.get(2)?,
        password_hash: r.get(3)?,
        pin_hash: r.get(4)?,
        created_ms: r.get(5)?,
        updated_ms: r.get(6)?,
    })
}

fn account(conn: &Connection, id: &str) -> rusqlite::Result<Option<Account>> {
    conn.query_row(
        "SELECT id, name, role, password_hash, pin_hash, created_ms, updated_ms
         FROM users WHERE id = ?1",
        [id],
        account_row,
    )
    .optional()
}

const USER_COLUMNS: &str = "id, name, role, password_hash, pin_hash, created_ms";

impl Store {
    /// Whether the devices of the family may sign in as `user_id`.
    pub fn family_sign_in(&self, user_id: &str) -> rusqlite::Result<bool> {
        self.conn
            .prepare_cached("SELECT 1 FROM family_sign_in WHERE user_id = ?1")?
            .exists([user_id])
    }

    /// Lets the devices of the family sign in as `user_id`, or stops it.
    pub fn set_family_sign_in(&self, user_id: &str, on: bool, now: i64) -> rusqlite::Result<()> {
        if on {
            self.conn.execute(
                "INSERT INTO family_sign_in (user_id, allowed_ms) VALUES (?1, ?2)
                 ON CONFLICT (user_id) DO NOTHING",
                params![user_id, now],
            )?;
        } else {
            self.conn
                .execute("DELETE FROM family_sign_in WHERE user_id = ?1", [user_id])?;
            // Who came in this way goes out with it.
            self.conn.execute(
                "UPDATE sessions SET revoked_ms = ?2, revoke_reason = 'family sign-in ended'
                 WHERE user_id = ?1 AND method = 'device' AND revoked_ms IS NULL",
                params![user_id, now],
            )?;
        }
        Ok(())
    }

    /// Opens (creating if needed) the database at `path`.
    pub fn open(path: &Path) -> rusqlite::Result<Self> {
        let conn = Connection::open(path)?;
        Self::init(conn)
    }

    /// An in-memory database (tests).
    pub fn memory() -> rusqlite::Result<Self> {
        Self::init(Connection::open_in_memory()?)
    }

    fn init(mut conn: Connection) -> rusqlite::Result<Self> {
        // BUG-412: a merge reads before it writes.
        conn.set_transaction_behavior(TransactionBehavior::Immediate);
        conn.pragma_update(None, "journal_mode", "WAL")?;
        // Not NORMAL: a power cut would undo the last sign-ins and renewals,
        // and the devices hold keys the server has forgotten (BUG-425).
        conn.pragma_update(None, "synchronous", "FULL")?;
        conn.execute_batch(SCHEMA)?;
        // Schema 1 → 2 (SRV-022): `updated_ms` for replication in a server
        // family; old accounts count as changed when they were created.
        let has_updated: bool = conn.query_row(
            "SELECT EXISTS (SELECT 1 FROM pragma_table_info('users') WHERE name = 'updated_ms')",
            [],
            |r| r.get(0),
        )?;
        if !has_updated {
            conn.execute_batch(
                "ALTER TABLE users ADD COLUMN updated_ms INTEGER NOT NULL DEFAULT 0;
                 UPDATE users SET updated_ms = created_ms;",
            )?;
        }
        // Schema 2 → 3 (BUG-425).
        let has_seen: bool = conn.query_row(
            "SELECT EXISTS (SELECT 1 FROM pragma_table_info('refresh_tokens') WHERE name = 'seen_ms')",
            [],
            |r| r.get(0),
        )?;
        if !has_seen {
            conn.execute_batch(
                "ALTER TABLE refresh_tokens ADD COLUMN seen_ms INTEGER;
                 ALTER TABLE refresh_tokens ADD COLUMN lost INTEGER NOT NULL DEFAULT 0;",
            )?;
        }
        conn.pragma_update(None, "user_version", SCHEMA_VERSION)?;
        Ok(Self { conn })
    }

    /// Whether an administrator account exists.
    pub fn has_admin(&self) -> rusqlite::Result<bool> {
        self.conn.query_row(
            "SELECT EXISTS (SELECT 1 FROM users WHERE role = 'admin')",
            [],
            |r| r.get(0),
        )
    }

    /// Number of administrators.
    pub fn admin_count(&self) -> rusqlite::Result<i64> {
        self.conn
            .query_row("SELECT count(*) FROM users WHERE role = 'admin'", [], |r| {
                r.get(0)
            })
    }

    /// Adds `user`; `Ok(false)` when the name is taken.
    pub fn insert_user(&self, user: &User) -> rusqlite::Result<bool> {
        let inserted = self.conn.execute(
            "INSERT INTO users (id, name, role, password_hash, pin_hash, created_ms, updated_ms)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?6) ON CONFLICT DO NOTHING",
            params![
                user.id,
                user.name,
                role_str(user.role),
                user.password_hash,
                user.pin_hash,
                user.created_ms
            ],
        )?;
        Ok(inserted == 1)
    }

    /// The account named `name` (any case).
    pub fn user_by_name(&self, name: &str) -> rusqlite::Result<Option<User>> {
        self.conn
            .query_row(
                &format!("SELECT {USER_COLUMNS} FROM users WHERE name = ?1"),
                [name],
                user_row,
            )
            .optional()
    }

    /// The account with `id`.
    pub fn user(&self, id: &str) -> rusqlite::Result<Option<User>> {
        self.conn
            .query_row(
                &format!("SELECT {USER_COLUMNS} FROM users WHERE id = ?1"),
                [id],
                user_row,
            )
            .optional()
    }

    /// All accounts, by name.
    pub fn users(&self) -> rusqlite::Result<Vec<User>> {
        let mut stmt = self.conn.prepare(&format!(
            "SELECT {USER_COLUMNS} FROM users ORDER BY name COLLATE NOCASE"
        ))?;
        stmt.query_map([], user_row)?.collect()
    }

    /// Replaces the password hash (`Some(None)` removes it) and/or the PIN
    /// hash of `id`.
    pub fn set_credentials(
        &self,
        id: &str,
        password_hash: Option<Option<&str>>,
        pin_hash: Option<Option<&str>>,
    ) -> rusqlite::Result<()> {
        let now = crate::sync::now_ms();
        if let Some(hash) = password_hash {
            self.conn.execute(
                "UPDATE users SET password_hash = ?2, updated_ms = max(updated_ms + 1, ?3)
                 WHERE id = ?1",
                params![id, hash, now],
            )?;
            // A new password asks every device again (SRV-029).
            self.set_family_sign_in(id, false, now)?;
        }
        if let Some(hash) = pin_hash {
            self.conn.execute(
                "UPDATE users SET pin_hash = ?2, updated_ms = max(updated_ms + 1, ?3)
                 WHERE id = ?1",
                params![id, hash, now],
            )?;
        }
        Ok(())
    }

    /// Gives `id` another role.
    pub fn set_role(&self, id: &str, role: Role) -> rusqlite::Result<()> {
        self.conn.execute(
            "UPDATE users SET role = ?2, updated_ms = max(updated_ms + 1, ?3) WHERE id = ?1",
            params![id, role_str(role), crate::sync::now_ms()],
        )?;
        Ok(())
    }

    // --- accounts of the operating system (DIST-048) ----------------------------

    /// The account of the login name `name`.
    pub fn system_user(&self, name: &str) -> rusqlite::Result<Option<String>> {
        self.conn
            .query_row(
                "SELECT user_id FROM system_users WHERE name = ?1",
                [name],
                |r| r.get(0),
            )
            .optional()
    }

    /// The login name of the account `id`, if the system has it.
    pub fn system_name(&self, id: &str) -> rusqlite::Result<Option<String>> {
        self.conn
            .query_row(
                "SELECT name FROM system_users WHERE user_id = ?1",
                [id],
                |r| r.get(0),
            )
            .optional()
    }

    /// Every login name and its account.
    pub fn system_links(&self) -> rusqlite::Result<Vec<(String, String)>> {
        let mut stmt = self
            .conn
            .prepare("SELECT name, user_id FROM system_users ORDER BY name")?;
        stmt.query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?
            .collect()
    }

    /// The account `id` belongs to the login name `name` from now on.
    pub fn link_system_user(&self, name: &str, id: &str) -> rusqlite::Result<()> {
        self.conn.execute(
            "INSERT OR REPLACE INTO system_users (name, user_id) VALUES (?1, ?2)",
            params![name, id],
        )?;
        Ok(())
    }

    /// The system has no `name` any more.
    pub fn unlink_system_user(&self, name: &str) -> rusqlite::Result<()> {
        self.conn
            .execute("DELETE FROM system_users WHERE name = ?1", [name])?;
        Ok(())
    }

    /// Deletes the account `id`; `false` if there was none. A tombstone
    /// keeps the deletion for the other members of a server family.
    pub fn delete_user(&self, id: &str) -> rusqlite::Result<bool> {
        let deleted = self.conn.execute("DELETE FROM users WHERE id = ?1", [id])? == 1;
        if deleted {
            self.set_family_sign_in(id, false, crate::sync::now_ms())?;
            self.conn.execute(
                "INSERT INTO deleted_users (id, deleted_ms) VALUES (?1, ?2)
                 ON CONFLICT (id) DO UPDATE SET deleted_ms = max(deleted_ms, excluded.deleted_ms)",
                params![id, crate::sync::now_ms()],
            )?;
        }
        Ok(deleted)
    }

    // --- replication in a server family (SRV-022) -------------------------------

    /// Every account and tombstone, for the other members of the family.
    pub fn accounts(&self) -> rusqlite::Result<Accounts> {
        let mut stmt = self.conn.prepare(
            "SELECT id, name, role, password_hash, pin_hash, created_ms, updated_ms
             FROM users ORDER BY id",
        )?;
        let users = stmt
            .query_map([], |r| {
                Ok(Account {
                    id: r.get(0)?,
                    name: r.get(1)?,
                    role: r.get(2)?,
                    password_hash: r.get(3)?,
                    pin_hash: r.get(4)?,
                    created_ms: r.get(5)?,
                    updated_ms: r.get(6)?,
                })
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        let mut stmt = self
            .conn
            .prepare("SELECT id, deleted_ms FROM deleted_users ORDER BY id")?;
        let deleted = stmt
            .query_map([], |r| {
                Ok(Tombstone {
                    id: r.get(0)?,
                    deleted_ms: r.get(1)?,
                })
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(Accounts { users, deleted })
    }

    /// Merges the accounts of another member: per account the newer
    /// change wins (`updated_ms`, then the content), a tombstone removes
    /// an account not changed after it. Two accounts with one name: the
    /// older one (`created_ms`, then `id`) keeps it, the other gets
    /// [`renamed`] — every member reaches the same result in any order.
    pub fn merge_accounts(&mut self, theirs: &Accounts) -> rusqlite::Result<Merged> {
        let tx = self.conn.transaction()?;
        let mut merged = Merged::default();
        for t in &theirs.deleted {
            if !valid_id(&t.id) {
                continue;
            }
            let stored: Option<i64> = tx
                .query_row(
                    "SELECT deleted_ms FROM deleted_users WHERE id = ?1",
                    [&t.id],
                    |r| r.get(0),
                )
                .optional()?;
            if stored.is_none_or(|ms| ms < t.deleted_ms) {
                tx.execute(
                    "INSERT INTO deleted_users (id, deleted_ms) VALUES (?1, ?2)
                     ON CONFLICT (id) DO UPDATE SET deleted_ms = excluded.deleted_ms",
                    params![t.id, t.deleted_ms],
                )?;
                merged.changed = true;
            }
            let n = tx.execute(
                "DELETE FROM users WHERE id = ?1 AND updated_ms <= ?2",
                params![t.id, t.deleted_ms],
            )?;
            if n > 0 {
                merged.removed.push(t.id.clone());
                merged.changed = true;
            }
        }
        for a in &theirs.users {
            if !valid_id(&a.id) || !matches!(a.role.as_str(), "admin" | "member") {
                continue;
            }
            let dead: Option<i64> = tx
                .query_row(
                    "SELECT deleted_ms FROM deleted_users WHERE id = ?1",
                    [&a.id],
                    |r| r.get(0),
                )
                .optional()?;
            if dead.is_some_and(|ms| ms >= a.updated_ms) {
                continue;
            }
            let mine = account(&tx, &a.id)?;
            if let Some(mine) = &mine
                && !newer(a, mine)
            {
                continue;
            }
            // The name: the older of two accounts keeps it.
            let mut name = a.name.clone();
            let holder = tx
                .query_row(
                    "SELECT id, name, role, password_hash, pin_hash, created_ms, updated_ms
                     FROM users WHERE name = ?1 AND id <> ?2",
                    params![a.name, a.id],
                    account_row,
                )
                .optional()?;
            if let Some(holder) = holder {
                if (holder.created_ms, &holder.id) < (a.created_ms, &a.id) {
                    name = renamed(&a.name, &a.id);
                } else {
                    tx.execute(
                        "UPDATE users SET name = ?2 WHERE id = ?1",
                        params![holder.id, renamed(&holder.name, &holder.id)],
                    )?;
                }
            }
            let credentials_changed = mine
                .as_ref()
                .is_some_and(|m| m.password_hash != a.password_hash || m.pin_hash != a.pin_hash);
            tx.execute(
                "INSERT INTO users (id, name, role, password_hash, pin_hash, created_ms, updated_ms)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
                 ON CONFLICT (id) DO UPDATE SET name = excluded.name, role = excluded.role,
                     password_hash = excluded.password_hash, pin_hash = excluded.pin_hash,
                     updated_ms = excluded.updated_ms",
                params![
                    a.id,
                    name,
                    a.role,
                    a.password_hash,
                    a.pin_hash,
                    a.created_ms,
                    a.updated_ms
                ],
            )?;
            if mine.is_none() {
                merged.added.push(a.id.clone());
            }
            if credentials_changed {
                merged.credentials.push(a.id.clone());
            }
            merged.changed = true;
        }
        tx.commit()?;
        Ok(merged)
    }

    /// Records a new session.
    pub fn insert_session(&self, s: &Session) -> rusqlite::Result<()> {
        self.conn.execute(
            "INSERT INTO sessions (id, user_id, device_id, scope, method, created_ms, refreshed_ms)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?6)",
            params![
                s.id,
                s.user_id,
                s.device_id,
                scope_str(s.scope),
                method_str(s.method),
                s.created_ms
            ],
        )?;
        Ok(())
    }

    /// The session `id`.
    pub fn session(&self, id: &str) -> rusqlite::Result<Option<Session>> {
        self.conn
            .query_row(
                "SELECT id, user_id, device_id, scope, method, created_ms, revoked_ms
                 FROM sessions WHERE id = ?1",
                [id],
                |r| {
                    Ok(Session {
                        id: r.get(0)?,
                        user_id: r.get(1)?,
                        device_id: r.get(2)?,
                        scope: parse_scope(&r.get::<_, String>(3)?),
                        method: parse_method(&r.get::<_, String>(4)?),
                        created_ms: r.get(5)?,
                        revoked_ms: r.get(6)?,
                    })
                },
            )
            .optional()
    }

    /// Records an issued refresh token (its hash).
    pub fn insert_refresh(
        &self,
        hash: &str,
        session_id: &str,
        expires_ms: i64,
    ) -> rusqlite::Result<()> {
        self.conn.execute(
            "INSERT INTO refresh_tokens (hash, session_id, expires_ms) VALUES (?1, ?2, ?3)",
            params![hash, session_id, expires_ms],
        )?;
        Ok(())
    }

    /// Looks a refresh token (its hash) up.
    pub fn refresh(&self, hash: &str) -> rusqlite::Result<Refresh> {
        let row: Option<(String, i64, bool, bool)> = self
            .conn
            .query_row(
                "SELECT session_id, expires_ms, used_ms IS NOT NULL, EXISTS (
                    SELECT 1 FROM refresh_tokens later
                     WHERE later.session_id = t.session_id AND later.rowid > t.rowid
                       AND (later.seen_ms IS NOT NULL
                            OR later.used_ms IS NOT NULL AND later.lost = 0))
                 FROM refresh_tokens t WHERE hash = ?1",
                [hash],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
            )
            .optional()?;
        Ok(match row {
            None => Refresh::Unknown,
            Some((session_id, _, true, true)) => Refresh::Used { session_id },
            Some((session_id, expires_ms, true, false)) => Refresh::Lost {
                session_id,
                expires_ms,
            },
            Some((session_id, expires_ms, false, _)) => Refresh::Fresh {
                session_id,
                expires_ms,
            },
        })
    }

    /// The answer to the renewal with token `hash` never arrived: what was
    /// issued after it is no longer good for anything.
    pub fn give_up_later(&self, hash: &str, now_ms: i64) -> rusqlite::Result<()> {
        self.conn.execute(
            "UPDATE refresh_tokens SET used_ms = coalesce(used_ms, ?2), lost = 1
              WHERE session_id = (SELECT session_id FROM refresh_tokens WHERE hash = ?1)
                AND rowid > (SELECT rowid FROM refresh_tokens WHERE hash = ?1)",
            params![hash, now_ms],
        )?;
        Ok(())
    }

    /// The device has the refresh token `hash`: it used what came with it.
    pub fn saw_refresh(&self, hash: &str, now_ms: i64) -> rusqlite::Result<()> {
        self.conn.execute(
            "UPDATE refresh_tokens SET seen_ms = ?2 WHERE hash = ?1 AND seen_ms IS NULL",
            params![hash, now_ms],
        )?;
        Ok(())
    }

    /// Marks a refresh token used; `false` if it already was (a concurrent
    /// exchange won).
    pub fn use_refresh(&self, hash: &str, now_ms: i64) -> rusqlite::Result<bool> {
        let changed = self.conn.execute(
            "UPDATE refresh_tokens SET used_ms = ?2 WHERE hash = ?1 AND used_ms IS NULL",
            params![hash, now_ms],
        )?;
        self.conn.execute(
            "UPDATE sessions SET refreshed_ms = ?2
             WHERE id = (SELECT session_id FROM refresh_tokens WHERE hash = ?1)",
            params![hash, now_ms],
        )?;
        Ok(changed == 1)
    }

    /// Revokes the session `id` (no-op when already revoked).
    pub fn revoke_session(&self, id: &str, reason: &str, now_ms: i64) -> rusqlite::Result<bool> {
        Ok(self.conn.execute(
            "UPDATE sessions SET revoked_ms = ?2, revoke_reason = ?3
             WHERE id = ?1 AND revoked_ms IS NULL",
            params![id, now_ms, reason],
        )? == 1)
    }

    /// Revokes the sessions of user `user_id` except `keep`; returns how many.
    pub fn revoke_user_sessions(
        &self,
        user_id: &str,
        keep: Option<&str>,
        reason: &str,
        now_ms: i64,
    ) -> rusqlite::Result<usize> {
        self.conn.execute(
            "UPDATE sessions SET revoked_ms = ?3, revoke_reason = ?4
             WHERE user_id = ?1 AND revoked_ms IS NULL AND id IS NOT ?2",
            params![user_id, keep, now_ms, reason],
        )
    }

    /// Binds an open session to `device_id`; `false` when it ended or
    /// belongs to another device.
    pub fn bind_session(&self, id: &str, device_id: &str) -> rusqlite::Result<bool> {
        let n = self.conn.execute(
            "UPDATE sessions SET device_id = ?2
             WHERE id = ?1 AND revoked_ms IS NULL
               AND (device_id IS NULL OR device_id = ?2)",
            params![id, device_id],
        )?;
        Ok(n == 1)
    }

    /// Revokes every session bound to `device_id`; returns how many.
    pub fn revoke_device_sessions(
        &self,
        device_id: &str,
        reason: &str,
        now_ms: i64,
    ) -> rusqlite::Result<usize> {
        self.conn.execute(
            "UPDATE sessions SET revoked_ms = ?2, revoke_reason = ?3
             WHERE device_id = ?1 AND revoked_ms IS NULL",
            params![device_id, now_ms, reason],
        )
    }

    /// Revokes every session (the token signing key changed); returns how
    /// many.
    pub fn revoke_all_sessions(&self, reason: &str, now_ms: i64) -> rusqlite::Result<usize> {
        self.conn.execute(
            "UPDATE sessions SET revoked_ms = ?1, revoke_reason = ?2 WHERE revoked_ms IS NULL",
            params![now_ms, reason],
        )
    }

    /// Drops refresh tokens expired before `before_ms` and sessions revoked
    /// before it. Their tokens could not be used anyway.
    pub fn prune(&self, before_ms: i64) -> rusqlite::Result<()> {
        self.conn.execute(
            "DELETE FROM refresh_tokens WHERE expires_ms < ?1
                OR session_id IN (SELECT id FROM sessions WHERE revoked_ms < ?1)",
            [before_ms],
        )?;
        self.conn
            .execute("DELETE FROM sessions WHERE revoked_ms < ?1", [before_ms])?;
        Ok(())
    }

    /// How many sign-ins of `user_id` are open: not ended, and with a refresh
    /// token that is still good.
    pub fn open_sessions(&self, user_id: &str, now: i64) -> rusqlite::Result<u32> {
        self.conn.query_row(
            "SELECT COUNT(*) FROM sessions s WHERE s.user_id = ?1 AND s.revoked_ms IS NULL
                AND EXISTS (SELECT 1 FROM refresh_tokens r
                            WHERE r.session_id = s.id AND r.expires_ms > ?2)",
            params![user_id, now],
            |r| r.get(0),
        )
    }

    /// Moves the WAL into the main file (shutdown).
    pub fn checkpoint(&self) -> rusqlite::Result<()> {
        self.conn
            .query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |_| Ok(()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn user(id: &str, name: &str, role: Role) -> User {
        User {
            id: id.into(),
            name: name.into(),
            role,
            password_hash: Some("h".into()),
            pin_hash: None,
            created_ms: 1,
        }
    }

    fn account(id: &str, name: &str, created: i64, updated: i64) -> Account {
        Account {
            id: id.into(),
            name: name.into(),
            role: "member".into(),
            password_hash: Some(format!("hash-{updated}")),
            pin_hash: None,
            created_ms: created,
            updated_ms: updated,
        }
    }

    fn names(store: &Store) -> Vec<(String, String)> {
        store
            .accounts()
            .unwrap()
            .users
            .into_iter()
            .map(|a| (a.id, a.name))
            .collect()
    }

    #[test]
    fn merge_takes_the_newer_change_and_keeps_tombstones() {
        let mut s = Store::memory().unwrap();
        let theirs = Accounts {
            users: vec![account("a1", "Kira", 1, 5)],
            deleted: Vec::new(),
        };
        let m = s.merge_accounts(&theirs).unwrap();
        assert!(m.changed);
        assert_eq!(m.added, ["a1"]);
        // The same again changes nothing: members stop echoing.
        assert!(!s.merge_accounts(&theirs).unwrap().changed);
        // An older change loses, a newer one wins and is a credentials change.
        let older = Accounts {
            users: vec![account("a1", "Kira", 1, 4)],
            deleted: Vec::new(),
        };
        assert!(!s.merge_accounts(&older).unwrap().changed);
        let newer = Accounts {
            users: vec![account("a1", "Kira", 1, 9)],
            deleted: Vec::new(),
        };
        assert_eq!(s.merge_accounts(&newer).unwrap().credentials, ["a1"]);
        assert_eq!(
            s.accounts().unwrap().users[0].password_hash.as_deref(),
            Some("hash-9")
        );
        // A tombstone after the last change removes it for good.
        let gone = Accounts {
            users: vec![account("a1", "Kira", 1, 9)],
            deleted: vec![Tombstone {
                id: "a1".into(),
                deleted_ms: 10,
            }],
        };
        let m = s.merge_accounts(&gone).unwrap();
        assert_eq!(m.removed, ["a1"]);
        assert!(s.user("a1").unwrap().is_none());
        assert!(!s.merge_accounts(&newer).unwrap().changed);
        assert_eq!(s.accounts().unwrap().deleted.len(), 1);
    }

    #[test]
    fn local_changes_move_the_change_time_and_leave_tombstones() {
        let s = Store::memory().unwrap();
        s.insert_user(&user("u1", "Ann", Role::Member)).unwrap();
        let before = s.accounts().unwrap().users[0].updated_ms;
        s.set_credentials("u1", Some(Some("new")), None).unwrap();
        assert!(s.accounts().unwrap().users[0].updated_ms > before);
        assert!(s.delete_user("u1").unwrap());
        assert_eq!(s.accounts().unwrap().deleted[0].id, "u1");
    }

    #[test]
    fn one_name_on_two_accounts_ends_the_same_in_any_order() {
        let older = account("aaaa1111", "Anna", 1, 1);
        let younger = account("bbbb2222", "anna", 2, 2);
        let mut x = Store::memory().unwrap();
        let mut y = Store::memory().unwrap();
        for (store, first, second) in [(&mut x, &older, &younger), (&mut y, &younger, &older)] {
            store
                .merge_accounts(&Accounts {
                    users: vec![first.clone()],
                    deleted: Vec::new(),
                })
                .unwrap();
            store
                .merge_accounts(&Accounts {
                    users: vec![second.clone()],
                    deleted: Vec::new(),
                })
                .unwrap();
        }
        let expected = vec![
            ("aaaa1111".to_owned(), "Anna".to_owned()),
            ("bbbb2222".to_owned(), "anna (bbbb)".to_owned()),
        ];
        assert_eq!(names(&x), expected);
        assert_eq!(names(&y), expected);
        // Exchanging the results changes nothing more.
        let from_y = y.accounts().unwrap();
        assert!(!x.merge_accounts(&from_y).unwrap().changed);
    }

    #[test]
    fn bad_records_are_skipped() {
        let mut s = Store::memory().unwrap();
        let mut bad = account("../x", "X", 1, 1);
        let mut root = account("r1", "Root", 1, 1);
        root.role = "root".into();
        bad.role = "member".into();
        let m = s
            .merge_accounts(&Accounts {
                users: vec![bad, root],
                deleted: Vec::new(),
            })
            .unwrap();
        assert!(!m.changed);
    }

    fn session(id: &str, user: Option<&str>, device: Option<&str>) -> Session {
        Session {
            id: id.into(),
            user_id: user.map(Into::into),
            device_id: device.map(Into::into),
            scope: Scope::Member,
            method: Method::Password,
            created_ms: 1,
            revoked_ms: None,
        }
    }

    #[test]
    fn users_are_unique_by_name_in_any_case() {
        let s = Store::memory().unwrap();
        assert!(!s.has_admin().unwrap());
        assert!(s.insert_user(&user("1", "Mom", Role::Admin)).unwrap());
        assert!(!s.insert_user(&user("2", "mom", Role::Member)).unwrap());
        assert!(s.has_admin().unwrap());
        assert_eq!(s.user_by_name("MOM").unwrap().unwrap().id, "1");
        s.set_credentials("1", None, Some(Some("p"))).unwrap();
        assert_eq!(s.user("1").unwrap().unwrap().pin_hash.as_deref(), Some("p"));
        assert!(s.delete_user("1").unwrap());
        assert!(!s.delete_user("1").unwrap());
    }

    #[test]
    fn refresh_tokens_are_single_use() {
        let s = Store::memory().unwrap();
        s.insert_session(&session("s", Some("u"), None)).unwrap();
        s.insert_refresh("h1", "s", 100).unwrap();
        assert_eq!(
            s.refresh("h1").unwrap(),
            Refresh::Fresh {
                session_id: "s".into(),
                expires_ms: 100
            }
        );
        assert!(s.use_refresh("h1", 5).unwrap());
        assert!(!s.use_refresh("h1", 6).unwrap());
        s.insert_refresh("h2", "s", 100).unwrap();
        s.saw_refresh("h2", 7).unwrap();
        assert_eq!(
            s.refresh("h1").unwrap(),
            Refresh::Used {
                session_id: "s".into()
            }
        );
        assert_eq!(s.refresh("nope").unwrap(), Refresh::Unknown);
    }

    /// BUG-425.
    #[test]
    fn a_lost_answer_is_not_a_theft() {
        let s = Store::memory().unwrap();
        s.insert_session(&session("s", Some("u"), None)).unwrap();
        let lost = Refresh::Lost {
            session_id: "s".into(),
            expires_ms: 100,
        };
        let used = Refresh::Used {
            session_id: "s".into(),
        };
        s.insert_refresh("h1", "s", 100).unwrap();
        s.use_refresh("h1", 5).unwrap();
        // The power went before the new one was even written.
        assert_eq!(s.refresh("h1").unwrap(), lost);
        // Written, but the answer never came; twice in a row.
        s.insert_refresh("h2", "s", 100).unwrap();
        assert_eq!(s.refresh("h1").unwrap(), lost);
        s.give_up_later("h1", 6).unwrap();
        s.insert_refresh("h3", "s", 100).unwrap();
        assert_eq!(s.refresh("h1").unwrap(), lost);
        // Exchanged further: whoever comes with an older one is a second one.
        s.use_refresh("h3", 8).unwrap();
        assert_eq!(s.refresh("h1").unwrap(), used);
        assert_eq!(s.refresh("h2").unwrap(), used);
        assert_eq!(s.refresh("h3").unwrap(), lost);
        // Another session does not count.
        s.insert_session(&session("other", Some("u"), None))
            .unwrap();
        s.insert_refresh("o1", "other", 100).unwrap();
        s.saw_refresh("o1", 9).unwrap();
        assert_eq!(s.refresh("h3").unwrap(), lost);
    }

    #[test]
    fn a_store_of_schema_2_is_taken_over() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join(FILE);
        let old = Connection::open(&path).unwrap();
        old.execute_batch(
            "CREATE TABLE refresh_tokens (hash TEXT PRIMARY KEY, session_id TEXT NOT NULL,
                 expires_ms INTEGER NOT NULL, used_ms INTEGER);
             INSERT INTO refresh_tokens VALUES ('h1', 's', 100, 5), ('h2', 's', 100, NULL);",
        )
        .unwrap();
        drop(old);
        let s = Store::open(&path).unwrap();
        assert!(matches!(s.refresh("h2").unwrap(), Refresh::Fresh { .. }));
        assert!(matches!(s.refresh("h1").unwrap(), Refresh::Lost { .. }));
        s.saw_refresh("h2", 7).unwrap();
        assert!(matches!(s.refresh("h1").unwrap(), Refresh::Used { .. }));
    }

    #[test]
    fn revocation_by_session_user_and_device() {
        let s = Store::memory().unwrap();
        s.insert_session(&session("a", Some("u"), Some("tv")))
            .unwrap();
        s.insert_session(&session("b", Some("u"), None)).unwrap();
        s.insert_session(&session("c", None, Some("tv"))).unwrap();
        assert_eq!(
            s.revoke_device_sessions("tv", "device revoked", 2).unwrap(),
            2
        );
        assert!(s.session("a").unwrap().unwrap().revoked_ms.is_some());
        assert!(s.session("b").unwrap().unwrap().revoked_ms.is_none());
        assert_eq!(s.revoke_user_sessions("u", Some("b"), "x", 3).unwrap(), 0);
        assert_eq!(s.revoke_user_sessions("u", None, "x", 3).unwrap(), 1);
        assert!(!s.revoke_session("b", "x", 4).unwrap());
        s.prune(10).unwrap();
        assert!(s.session("a").unwrap().is_none());
    }
}
