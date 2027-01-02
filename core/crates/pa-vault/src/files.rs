// SPDX-License-Identifier: MPL-2.0
//! The tree of files, who sees what of it, and the pieces on the disk.

use std::io::{Read as _, Seek as _, SeekFrom, Write as _};

use rusqlite::{Connection, OptionalExtension as _, Row, params};
use zeroize::Zeroizing;

use crate::crypt::{self, EXTRA, Key, random};
use crate::people::space_aad;
use crate::{Error, Inner, Result, Vault};

/// Bytes sealed together: what a jump in a film reads at least.
pub const PIECE: u64 = 64 * 1024;
const SEALED: u64 = PIECE + EXTRA as u64;
/// The longest answer and the longest part of an upload in one call.
const MAX_CALL: u64 = 16 * 1024 * 1024;
const MAX_NAME: usize = 255;
const MAX_DEPTH: usize = 64;
const MAX_TAGS: usize = 32;
const DAY_MS: i64 = 24 * 60 * 60 * 1000;
/// The trash and uploads nobody went on with.
const TRASH_MS: i64 = 30 * DAY_MS;
const UPLOAD_MS: i64 = 7 * DAY_MS;

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Role {
    Look,
    Change,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Item {
    pub id: i64,
    pub folder: bool,
    pub name: String,
    pub tags: Vec<String>,
    pub size: u64,
    pub created: i64,
    pub changed: i64,
    pub star: bool,
    /// When it went to the trash.
    pub trashed: Option<i64>,
    pub owner: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Grant {
    pub person: String,
    pub role: Role,
}

/// A file on its way; go on from `got`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Upload {
    pub id: i64,
    pub got: u64,
}

struct Node {
    id: i64,
    owner: String,
    parent: Option<i64>,
    folder: bool,
    size: u64,
    blob: Option<String>,
    blob_key: Option<Vec<u8>>,
}

/// A node as one person meets it.
struct Met {
    node: Node,
    role: Role,
    mine: bool,
    /// It or a folder above it lies in the trash.
    trashed: bool,
}

const NODE: &str = "SELECT id, owner, parent, folder, size, blob, blob_key, trashed FROM nodes";

fn node(r: &Row<'_>) -> rusqlite::Result<(Node, bool)> {
    Ok((
        Node {
            id: r.get(0)?,
            owner: r.get(1)?,
            parent: r.get(2)?,
            folder: r.get(3)?,
            size: r.get(4)?,
            blob: r.get(5)?,
            blob_key: r.get(6)?,
        },
        r.get::<_, Option<i64>>(7)?.is_some(),
    ))
}

fn meet(c: &Connection, person: &str, id: i64) -> Result<Met> {
    let get = |id: i64| {
        c.query_row(&format!("{NODE} WHERE id = ?1"), params![id], node)
            .optional()
    };
    let (found, mut trashed) = get(id)?.ok_or(Error::NotFound)?;
    let mine = found.owner == person;
    let mut role = mine.then_some(Role::Change);
    let mut at = Some(id);
    while let Some(id) = at {
        if role.is_none() {
            // The nearest word counts.
            role = c
                .query_row(
                    "SELECT may_change FROM grants WHERE node = ?1 AND person = ?2",
                    params![id, person],
                    |r| r.get::<_, bool>(0),
                )
                .optional()?
                .map(|change| if change { Role::Change } else { Role::Look });
        }
        let Some((n, t)) = get(id)? else { break };
        trashed |= t;
        at = n.parent;
    }
    Ok(Met {
        node: found,
        role: role.ok_or(Error::NotFound)?,
        mine,
        trashed,
    })
}

/// [`meet`], out of the trash.
fn see(c: &Connection, person: &str, id: i64) -> Result<Met> {
    let m = meet(c, person, id)?;
    if m.trashed {
        Err(Error::NotFound)
    } else {
        Ok(m)
    }
}

/// [`see`], and may be changed.
fn hold(c: &Connection, person: &str, id: i64) -> Result<Met> {
    let m = see(c, person, id)?;
    if m.role < Role::Change {
        return Err(Error::ReadOnly);
    }
    Ok(m)
}

fn depth(c: &Connection, mut id: i64) -> Result<usize> {
    let mut n = 0;
    while let Some(Some(up)) = c
        .query_row("SELECT parent FROM nodes WHERE id = ?1", params![id], |r| {
            r.get::<_, Option<i64>>(0)
        })
        .optional()?
    {
        (id, n) = (up, n + 1);
    }
    Ok(n)
}

/// Folders below `id`, one under the other.
fn height(c: &Connection, id: i64) -> Result<usize> {
    Ok(c.query_row(
        "WITH RECURSIVE t(id, n) AS (
             SELECT ?1, 0 UNION ALL SELECT x.id, n + 1 FROM nodes x JOIN t ON x.parent = t.id)
         SELECT max(n) FROM t",
        params![id],
        |r| r.get(0),
    )?)
}

fn name_of(text: &str) -> Result<&str> {
    let ok = !text.trim().is_empty()
        && text.len() <= MAX_NAME
        && text != "."
        && text != ".."
        && !text
            .chars()
            .any(|c| c == '/' || c == '\\' || c.is_control());
    ok.then_some(text).ok_or(Error::Invalid("name"))
}

fn tags_of(tags: &[String]) -> Result<String> {
    let mut t: Vec<&str> = tags.iter().map(|t| t.trim()).collect();
    t.sort_unstable();
    t.dedup();
    if t.len() > MAX_TAGS
        || t.iter()
            .any(|t| t.is_empty() || t.len() > MAX_NAME || t.chars().any(char::is_control))
    {
        return Err(Error::Invalid("tag"));
    }
    Ok(t.join("\n"))
}

fn blob_aad(blob: &str, size: u64) -> Vec<u8> {
    format!("blob\0{blob}\0{size}").into_bytes()
}

impl Inner {
    fn root(&self, person: &str) -> Result<i64> {
        self.conn
            .query_row(
                "SELECT root FROM people WHERE id = ?1",
                params![person],
                |r| r.get(0),
            )
            .optional()?
            .ok_or(Error::NotFound)
    }
}

impl Vault {
    fn space(&self, c: &Connection, owner: &str) -> Result<Key> {
        let wrapped: Vec<u8> = c
            .query_row(
                "SELECT space_key FROM people WHERE id = ?1",
                params![owner],
                |r| r.get(0),
            )
            .optional()?
            .ok_or(Error::NotFound)?;
        crypt::unlock_key(&self.keys.wrap, &space_aad(owner), &wrapped)
    }

    fn items(
        &self,
        c: &Connection,
        person: &str,
        owner: &str,
        filter: &str,
        arg: i64,
    ) -> Result<Vec<Item>> {
        let space = self.space(c, owner)?;
        let mut q = c.prepare(&format!(
            "SELECT id, folder, name, tags, size, created, changed, trashed,
                    EXISTS (SELECT 1 FROM stars WHERE node = nodes.id AND person = ?1)
             FROM nodes WHERE owner = ?2 AND {filter}"
        ))?;
        let rows = q.query_map(params![person, owner, arg], |r| {
            let name: Vec<u8> = r.get(2)?;
            let tags: Vec<u8> = r.get(3)?;
            let item = Item {
                id: r.get(0)?,
                folder: r.get(1)?,
                name: String::new(),
                tags: Vec::new(),
                size: r.get(4)?,
                created: r.get(5)?,
                changed: r.get(6)?,
                trashed: r.get(7)?,
                star: r.get(8)?,
                owner: owner.to_owned(),
            };
            Ok((item, name, tags))
        })?;
        let mut items = Vec::new();
        for row in rows {
            let (mut item, name, tags) = row?;
            let open = |what: &[u8], sealed: &[u8]| -> Result<String> {
                if sealed.is_empty() {
                    return Ok(String::new());
                }
                let plain = crypt::unlock(&space, what, sealed)?;
                String::from_utf8(plain.to_vec()).map_err(|_| Error::Damaged)
            };
            item.name = open(b"name", &name)?;
            item.tags = open(b"tags", &tags)?
                .split('\n')
                .filter(|t| !t.is_empty())
                .map(str::to_owned)
                .collect();
            items.push(item);
        }
        // Folders first, then by name; another order is the app's.
        items.sort_by(|a, b| {
            b.folder
                .cmp(&a.folder)
                .then_with(|| a.name.to_lowercase().cmp(&b.name.to_lowercase()))
                .then(a.id.cmp(&b.id))
        });
        Ok(items)
    }

    fn item(&self, c: &Connection, person: &str, owner: &str, id: i64) -> Result<Item> {
        self.items(c, person, owner, "id = ?3", id)?
            .pop()
            .ok_or(Error::NotFound)
    }

    fn taken(
        &self,
        c: &Connection,
        owner: &str,
        parent: i64,
        name: &str,
        but: i64,
    ) -> Result<bool> {
        Ok(self
            .items(c, owner, owner, "parent = ?3 AND trashed IS NULL", parent)?
            .iter()
            .any(|i| i.id != but && i.name == name))
    }

    /// `name`, or `name (2)` with the ending where it was.
    fn free_name(&self, c: &Connection, owner: &str, parent: i64, name: &str) -> Result<String> {
        let taken: Vec<String> = self
            .items(c, owner, owner, "parent = ?3 AND trashed IS NULL", parent)?
            .into_iter()
            .map(|i| i.name)
            .collect();
        if !taken.iter().any(|t| t == name) {
            return Ok(name.to_owned());
        }
        let (stem, end) = match name.rfind('.') {
            Some(at) if at > 0 => name.split_at(at),
            _ => (name, ""),
        };
        let free = (2..)
            .map(|n| format!("{stem} ({n}){end}"))
            .find(|n| !taken.contains(n))
            .expect("numbers do not end");
        Ok(free)
    }

    /// What is in a folder; `None` is everything of the person's own.
    ///
    /// # Errors
    ///
    /// [`Error::NotFound`], also for what the person was not let into.
    pub fn list(&self, token: &str, folder: Option<i64>) -> Result<Vec<Item>> {
        let now = self.now();
        let mut inner = self.lock();
        let person = inner.person(token, now)?;
        let id = match folder {
            Some(id) => id,
            None => inner.root(&person)?,
        };
        let m = see(&inner.conn, &person, id)?;
        if !m.node.folder {
            return Err(Error::Invalid("not a folder"));
        }
        self.items(
            &inner.conn,
            &person,
            &m.node.owner,
            "parent = ?3 AND trashed IS NULL",
            id,
        )
    }

    /// What others let this person into.
    ///
    /// # Errors
    ///
    /// [`Error::Closed`].
    pub fn shared(&self, token: &str) -> Result<Vec<(Item, Role)>> {
        let now = self.now();
        let mut inner = self.lock();
        let person = inner.person(token, now)?;
        let ids: Vec<i64> = inner
            .conn
            .prepare("SELECT node FROM grants WHERE person = ?1 ORDER BY node")?
            .query_map(params![person], |r| r.get(0))?
            .collect::<Result<_, _>>()?;
        let mut all = Vec::new();
        for id in ids {
            let m = meet(&inner.conn, &person, id)?;
            if !m.trashed {
                let item = self.item(&inner.conn, &person, &m.node.owner, id)?;
                all.push((item, m.role));
            }
        }
        Ok(all)
    }

    /// The person's own files by a part of the name or a tag.
    ///
    /// # Errors
    ///
    /// [`Error::Closed`].
    pub fn find(&self, token: &str, text: &str, tag: Option<&str>) -> Result<Vec<Item>> {
        let now = self.now();
        let text = text.trim().to_lowercase();
        let mut inner = self.lock();
        let person = inner.person(token, now)?;
        let c = &inner.conn;
        let mut all = self.items(
            c,
            &person,
            &person,
            "parent IS NOT NULL AND trashed IS NULL AND ?3 = 0",
            0,
        )?;
        all.retain(|i| {
            i.name.to_lowercase().contains(&text)
                && tag.is_none_or(|t| i.tags.iter().any(|x| x == t))
        });
        let mut found = Vec::new();
        for i in all {
            if !meet(c, &person, i.id)?.trashed {
                found.push(i);
            }
        }
        Ok(found)
    }

    /// # Errors
    ///
    /// [`Error::Exists`], [`Error::ReadOnly`].
    pub fn make_folder(&self, token: &str, parent: Option<i64>, name: &str) -> Result<Item> {
        let name = name_of(name)?;
        let now = self.now();
        let mut inner = self.lock();
        let person = inner.person(token, now)?;
        let parent = match parent {
            Some(id) => id,
            None => inner.root(&person)?,
        };
        let c = &inner.conn;
        let owner = self.room(c, &person, parent)?;
        if self.taken(c, &owner, parent, name, 0)? {
            return Err(Error::Exists);
        }
        let space = self.space(c, &owner)?;
        c.execute(
            "INSERT INTO nodes (owner, parent, folder, name, tags, created, changed)
             VALUES (?1, ?2, 1, ?3, x'', ?4, ?4)",
            params![
                owner,
                parent,
                crypt::lock(&space, b"name", name.as_bytes())?,
                now
            ],
        )?;
        self.item(c, &person, &owner, c.last_insert_rowid())
    }

    /// The owner of a folder that takes one more.
    fn room(&self, c: &Connection, person: &str, parent: i64) -> Result<String> {
        let m = hold(c, person, parent)?;
        if !m.node.folder {
            return Err(Error::Invalid("not a folder"));
        }
        if depth(c, parent)? + 1 >= MAX_DEPTH {
            return Err(Error::Invalid("too deep"));
        }
        Ok(m.node.owner)
    }

    /// # Errors
    ///
    /// [`Error::Exists`], [`Error::ReadOnly`].
    pub fn rename(&self, token: &str, id: i64, name: &str) -> Result<()> {
        let name = name_of(name)?;
        let now = self.now();
        let mut inner = self.lock();
        let person = inner.person(token, now)?;
        let c = &inner.conn;
        let m = hold(c, &person, id)?;
        let parent = m.node.parent.ok_or(Error::Invalid("the top folder"))?;
        if self.taken(c, &m.node.owner, parent, name, id)? {
            return Err(Error::Exists);
        }
        let space = self.space(c, &m.node.owner)?;
        c.execute(
            "UPDATE nodes SET name = ?2, changed = ?3 WHERE id = ?1",
            params![id, crypt::lock(&space, b"name", name.as_bytes())?, now],
        )?;
        Ok(())
    }

    /// Into another folder of the same owner.
    ///
    /// # Errors
    ///
    /// [`Error::Invalid`] for a folder into itself, [`Error::Exists`].
    pub fn move_to(&self, token: &str, id: i64, folder: Option<i64>) -> Result<()> {
        let now = self.now();
        let mut inner = self.lock();
        let person = inner.person(token, now)?;
        let folder = match folder {
            Some(f) => f,
            None => inner.root(&person)?,
        };
        let c = &inner.conn;
        let m = hold(c, &person, id)?;
        let from = m.node.parent.ok_or(Error::Invalid("the top folder"))?;
        // Out of a folder is a change of that folder too: whoever was let
        // into this one alone does not take it away.
        hold(c, &person, from)?;
        if self.room(c, &person, folder)? != m.node.owner {
            return Err(Error::Invalid("files of two people"));
        }
        let mut at = Some(folder);
        while let Some(f) = at {
            if f == id {
                return Err(Error::Invalid("into itself"));
            }
            at = meet(c, &m.node.owner, f)?.node.parent;
        }
        if depth(c, folder)? + 1 + height(c, id)? >= MAX_DEPTH {
            return Err(Error::Invalid("too deep"));
        }
        let name = self.item(c, &person, &m.node.owner, id)?.name;
        if self.taken(c, &m.node.owner, folder, &name, id)? {
            return Err(Error::Exists);
        }
        c.execute(
            "UPDATE nodes SET parent = ?2 WHERE id = ?1",
            params![id, folder],
        )?;
        Ok(())
    }

    /// # Errors
    ///
    /// [`Error::ReadOnly`], [`Error::Invalid`].
    pub fn set_tags(&self, token: &str, id: i64, tags: &[String]) -> Result<()> {
        let tags = tags_of(tags)?;
        let now = self.now();
        let mut inner = self.lock();
        let person = inner.person(token, now)?;
        let c = &inner.conn;
        let m = hold(c, &person, id)?;
        let space = self.space(c, &m.node.owner)?;
        c.execute(
            "UPDATE nodes SET tags = ?2 WHERE id = ?1",
            params![id, crypt::lock(&space, b"tags", tags.as_bytes())?],
        )?;
        Ok(())
    }

    /// A favourite is everyone's own, also of what may only be looked at.
    ///
    /// # Errors
    ///
    /// [`Error::NotFound`].
    pub fn set_star(&self, token: &str, id: i64, star: bool) -> Result<()> {
        let now = self.now();
        let mut inner = self.lock();
        let person = inner.person(token, now)?;
        see(&inner.conn, &person, id)?;
        let sql = if star {
            "INSERT OR IGNORE INTO stars (person, node) VALUES (?1, ?2)"
        } else {
            "DELETE FROM stars WHERE person = ?1 AND node = ?2"
        };
        inner.conn.execute(sql, params![person, id])?;
        Ok(())
    }

    /// Into the trash of its owner, for 30 days.
    ///
    /// # Errors
    ///
    /// [`Error::ReadOnly`].
    pub fn trash(&self, token: &str, id: i64) -> Result<()> {
        let now = self.now();
        let mut inner = self.lock();
        let person = inner.person(token, now)?;
        let c = &inner.conn;
        let m = hold(c, &person, id)?;
        let parent = m.node.parent.ok_or(Error::Invalid("the top folder"))?;
        hold(c, &person, parent)?;
        c.execute(
            "UPDATE nodes SET trashed = ?2 WHERE id = ?1",
            params![id, now],
        )?;
        Ok(())
    }

    /// The trash of the person, last first.
    ///
    /// # Errors
    ///
    /// [`Error::Closed`].
    pub fn trashed(&self, token: &str) -> Result<Vec<Item>> {
        let now = self.now();
        let mut inner = self.lock();
        let person = inner.person(token, now)?;
        let mut all = self.items(
            &inner.conn,
            &person,
            &person,
            "trashed IS NOT NULL AND ?3 = 0",
            0,
        )?;
        all.sort_by_key(|i| std::cmp::Reverse(i.trashed));
        Ok(all)
    }

    /// Back to its folder, or to the top when that is gone; next to one of
    /// the same name it gets a number.
    ///
    /// # Errors
    ///
    /// [`Error::NotFound`] for what is not in this person's trash.
    pub fn restore(&self, token: &str, id: i64) -> Result<Item> {
        let now = self.now();
        let mut inner = self.lock();
        let person = inner.person(token, now)?;
        let root = inner.root(&person)?;
        let c = &inner.conn;
        let item = self.item(c, &person, &person, id)?;
        if item.trashed.is_none() {
            return Err(Error::NotFound);
        }
        let back = meet(c, &person, id)?.node.parent.unwrap_or(root);
        let back = if meet(c, &person, back)?.trashed {
            root
        } else {
            back
        };
        let name = self.free_name(c, &person, back, &item.name)?;
        let space = self.space(c, &person)?;
        c.execute(
            "UPDATE nodes SET trashed = NULL, parent = ?2, name = ?3 WHERE id = ?1",
            params![id, back, crypt::lock(&space, b"name", name.as_bytes())?],
        )?;
        self.item(c, &person, &person, id)
    }

    /// For good: from the trash, by the owner, not from a television that a
    /// phone opened.
    ///
    /// # Errors
    ///
    /// [`Error::NotFound`] for what is not in this person's trash.
    pub fn delete(&self, token: &str, id: i64) -> Result<()> {
        let now = self.now();
        let mut inner = self.lock();
        let person = inner.manager(token, now)?;
        let n = inner.conn.execute(
            "DELETE FROM nodes WHERE id = ?1 AND owner = ?2 AND trashed IS NOT NULL",
            params![id, person],
        )?;
        if n == 0 {
            return Err(Error::NotFound);
        }
        self.sweep(&inner.conn)
    }

    /// Once a day and after a start: what was in the trash for 30 days,
    /// uploads given up, and pieces that belong to nothing.
    ///
    /// # Errors
    ///
    /// The disk.
    pub fn clean(&self) -> Result<()> {
        let now = self.now();
        let inner = self.lock();
        inner.conn.execute(
            "DELETE FROM nodes WHERE trashed < ?1",
            params![now - TRASH_MS],
        )?;
        inner.conn.execute(
            "DELETE FROM uploads WHERE touched < ?1",
            params![now - UPLOAD_MS],
        )?;
        self.sweep(&inner.conn)
    }

    fn sweep(&self, c: &Connection) -> Result<()> {
        let mut known = c.prepare(
            "SELECT EXISTS (SELECT 1 FROM nodes WHERE blob = ?1)
                 OR EXISTS (SELECT 1 FROM uploads WHERE blob = ?1)",
        )?;
        for entry in std::fs::read_dir(self.dir.join("files"))? {
            let entry = entry?;
            let name = entry.file_name();
            if !known.query_row(params![name.to_string_lossy()], |r| r.get::<_, bool>(0))? {
                std::fs::remove_file(entry.path())?;
            }
        }
        Ok(())
    }

    /// Lets `person` into `id` (`None`: everything), or out again.
    ///
    /// # Errors
    ///
    /// [`Error::ReadOnly`] for what is somebody else's, [`Error::Invalid`]
    /// for a person without a lock of their own.
    pub fn grant(
        &self,
        token: &str,
        id: Option<i64>,
        person: &str,
        role: Option<Role>,
    ) -> Result<()> {
        let now = self.now();
        let mut inner = self.lock();
        let owner = inner.manager(token, now)?;
        let id = match id {
            Some(id) => id,
            None => inner.root(&owner)?,
        };
        if !see(&inner.conn, &owner, id)?.mine {
            return Err(Error::ReadOnly);
        }
        if person == owner || !inner.exists(person)? {
            return Err(Error::Invalid("person"));
        }
        match role {
            Some(role) => inner.conn.execute(
                "INSERT INTO grants (node, person, may_change) VALUES (?1, ?2, ?3)
                 ON CONFLICT (node, person) DO UPDATE SET may_change = excluded.may_change",
                params![id, person, role == Role::Change],
            )?,
            None => inner.conn.execute(
                "DELETE FROM grants WHERE node = ?1 AND person = ?2",
                params![id, person],
            )?,
        };
        Ok(())
    }

    /// Who was let into `id` itself.
    ///
    /// # Errors
    ///
    /// [`Error::ReadOnly`] for what is somebody else's.
    pub fn grants(&self, token: &str, id: Option<i64>) -> Result<Vec<Grant>> {
        let now = self.now();
        let mut inner = self.lock();
        let owner = inner.person(token, now)?;
        let id = match id {
            Some(id) => id,
            None => inner.root(&owner)?,
        };
        if !see(&inner.conn, &owner, id)?.mine {
            return Err(Error::ReadOnly);
        }
        let mut q = inner
            .conn
            .prepare("SELECT person, may_change FROM grants WHERE node = ?1 ORDER BY person")?;
        let all = q
            .query_map(params![id], |r| {
                let role = if r.get(1)? { Role::Change } else { Role::Look };
                Ok(Grant {
                    person: r.get(0)?,
                    role,
                })
            })?
            .collect::<Result<_, _>>()?;
        Ok(all)
    }

    /// Begins an upload or finds the one broken off: `mark` is a key the app
    /// makes of the contents.
    ///
    /// # Errors
    ///
    /// [`Error::ReadOnly`], [`Error::Invalid`].
    pub fn upload(
        &self,
        token: &str,
        folder: Option<i64>,
        name: &str,
        size: u64,
        mark: &str,
    ) -> Result<Upload> {
        let name = name_of(name)?;
        if mark.is_empty() || mark.len() > MAX_NAME || i64::try_from(size).is_err() {
            return Err(Error::Invalid("upload"));
        }
        let now = self.now();
        let mut inner = self.lock();
        let person = inner.person(token, now)?;
        let folder = match folder {
            Some(f) => f,
            None => inner.root(&person)?,
        };
        let c = &inner.conn;
        let owner = self.room(c, &person, folder)?;
        let space = self.space(c, &owner)?;
        // A mark in the open would tell which known film this is.
        let mark = crypt::blind(&space, mark);
        let known: Option<(i64, u64, u64)> = c
            .query_row(
                "SELECT id, got, size FROM uploads WHERE person = ?1 AND parent = ?2 AND mark = ?3",
                params![person, folder, mark],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
            )
            .optional()?;
        if let Some((id, got, was)) = known {
            return if was == size {
                Ok(Upload { id, got })
            } else {
                Err(Error::Invalid("upload"))
            };
        }
        let blob = random::<16>()?
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect::<String>();
        let key = Zeroizing::new(random::<32>()?);
        crypt::private_file(&self.dir.join("files").join(&blob))?;
        c.execute(
            "INSERT INTO uploads (person, parent, mark, name, size, blob, blob_key, touched)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)",
            params![
                person,
                folder,
                mark,
                crypt::lock(&space, b"name", name.as_bytes())?,
                size,
                blob,
                crypt::lock(&space, &blob_aad(&blob, size), key.as_ref())?,
                now
            ],
        )?;
        Ok(Upload {
            id: c.last_insert_rowid(),
            got: 0,
        })
    }

    /// The next part: from where the vault has got to, whole [`PIECE`]s but
    /// for the end of the file. Returns how much there is now.
    ///
    /// # Errors
    ///
    /// [`Error::Invalid`] for a part that does not follow.
    pub fn put(&self, token: &str, upload: i64, offset: u64, data: &[u8]) -> Result<u64> {
        let now = self.now();
        let mut inner = self.lock();
        let person = inner.person(token, now)?;
        let c = &inner.conn;
        let (folder, size, got, blob, key): (i64, u64, u64, String, Vec<u8>) = c
            .query_row(
                "SELECT parent, size, got, blob, blob_key FROM uploads
                 WHERE id = ?1 AND person = ?2",
                params![upload, person],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?)),
            )
            .optional()?
            .ok_or(Error::NotFound)?;
        let owner = hold(c, &person, folder)?.node.owner;
        let len = data.len() as u64;
        let end = offset + len;
        if offset != got
            || len == 0
            || len > MAX_CALL
            || end > size
            || (end != size && !len.is_multiple_of(PIECE))
        {
            return Err(Error::Invalid("part"));
        }
        let key = crypt::unlock_key(&self.space(c, &owner)?, &blob_aad(&blob, size), &key)?;
        let mut file = std::fs::OpenOptions::new()
            .write(true)
            .open(self.dir.join("files").join(&blob))?;
        let first = offset / PIECE;
        file.seek(SeekFrom::Start(first * SEALED))?;
        for (n, piece) in (first..).zip(data.chunks(PIECE as usize)) {
            file.write_all(&crypt::lock(&key, &n.to_le_bytes(), piece)?)?;
        }
        // On the disk before the vault says so.
        file.sync_data()?;
        c.execute(
            "UPDATE uploads SET got = ?2, touched = ?3 WHERE id = ?1",
            params![upload, end, now],
        )?;
        Ok(end)
    }

    /// The whole file is there: now it is seen.
    ///
    /// # Errors
    ///
    /// [`Error::Invalid`] while some of it is missing.
    pub fn finish(&self, token: &str, upload: i64) -> Result<Item> {
        let now = self.now();
        let mut inner = self.lock();
        let person = inner.person(token, now)?;
        let (folder, sealed, size, got): (i64, Vec<u8>, u64, u64) = inner
            .conn
            .query_row(
                "SELECT parent, name, size, got FROM uploads WHERE id = ?1 AND person = ?2",
                params![upload, person],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
            )
            .optional()?
            .ok_or(Error::NotFound)?;
        if got != size {
            return Err(Error::Invalid("not whole"));
        }
        let owner = self.room(&inner.conn, &person, folder)?;
        let space = self.space(&inner.conn, &owner)?;
        let name = crypt::unlock(&space, b"name", &sealed)?;
        let name = std::str::from_utf8(&name).map_err(|_| Error::Damaged)?;
        let name = self.free_name(&inner.conn, &owner, folder, name)?;
        let tx = inner.conn.transaction()?;
        tx.execute(
            "INSERT INTO nodes (owner, parent, folder, name, tags, size, blob, blob_key, created, changed)
             SELECT ?2, parent, 0, ?3, x'', size, blob, blob_key, ?4, ?4 FROM uploads WHERE id = ?1",
            params![upload, owner, crypt::lock(&space, b"name", name.as_bytes())?, now],
        )?;
        let id = tx.last_insert_rowid();
        tx.execute("DELETE FROM uploads WHERE id = ?1", params![upload])?;
        tx.commit()?;
        self.item(&inner.conn, &person, &owner, id)
    }

    /// Up to `len` bytes from `offset`; empty past the end.
    ///
    /// # Errors
    ///
    /// [`Error::Damaged`] for a file changed on the disk.
    pub fn read(&self, token: &str, id: i64, offset: u64, len: u64) -> Result<Vec<u8>> {
        let now = self.now();
        let (size, blob, key) = {
            let mut inner = self.lock();
            let person = inner.person(token, now)?;
            let n = see(&inner.conn, &person, id)?.node;
            let (Some(blob), Some(key)) = (n.blob, n.blob_key) else {
                return Err(Error::Invalid("a folder"));
            };
            debug_assert_eq!(n.id, id);
            let space = self.space(&inner.conn, &n.owner)?;
            let key = crypt::unlock_key(&space, &blob_aad(&blob, n.size), &key)?;
            (n.size, blob, key)
        };
        let end = offset.saturating_add(len.min(MAX_CALL)).min(size);
        if offset >= end {
            return Ok(Vec::new());
        }
        // The film of one person does not wait for the disk of another.
        let mut file = std::fs::File::open(self.dir.join("files").join(blob))?;
        let (first, last) = (offset / PIECE, (end - 1) / PIECE);
        file.seek(SeekFrom::Start(first * SEALED))?;
        let mut out = Vec::with_capacity((end - offset) as usize);
        for n in first..=last {
            let start = n * PIECE;
            let plain = PIECE.min(size - start);
            let mut sealed = vec![0u8; plain as usize + EXTRA];
            file.read_exact(&mut sealed).map_err(|_| Error::Damaged)?;
            let piece = crypt::unlock(&key, &n.to_le_bytes(), &sealed)?;
            let from = offset.saturating_sub(start) as usize;
            let to = (end - start).min(plain) as usize;
            out.extend_from_slice(&piece[from..to]);
        }
        Ok(out)
    }

    /// Bytes of the person's own files, the trash included.
    ///
    /// # Errors
    ///
    /// [`Error::Closed`].
    pub fn used(&self, token: &str) -> Result<u64> {
        let now = self.now();
        let mut inner = self.lock();
        let person = inner.person(token, now)?;
        Ok(inner.conn.query_row(
            "SELECT coalesce(sum(size), 0) FROM nodes WHERE owner = ?1",
            params![person],
            |r| r.get(0),
        )?)
    }
}
