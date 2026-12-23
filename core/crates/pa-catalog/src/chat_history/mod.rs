// SPDX-License-Identifier: MPL-2.0
//! The history of Twitch chat (TWI-053): what [`pa_library::twitch_chat`]
//! keeps, written while a chat runs ([`ChatRecorder`]) and synced between
//! the devices of a family — through files ([`chat_files_round`]) and over
//! the home network ([`chat_receive`]).
//!
//! Every call here works on a connection of its own: a long search or a
//! merge does not hold the one the library is read with.
//!
//! [`chat_files_round`]: Catalog::chat_files_round
//! [`chat_receive`]: Catalog::chat_receive

use std::collections::{BTreeMap, BTreeSet};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicI64, AtomicU64, Ordering};
use std::sync::{Mutex, MutexGuard, PoisonError};

use pa_library::rusqlite::Connection;
use pa_library::twitch_chat::{
    self as chat, Dest, Forget, Found, Line, Person, Prefs, WordFilter, recent,
};

use crate::{Catalog, Error, now_ms};

mod lan;
mod recorder;
mod rounds;

pub use recorder::{ChatRecorder, RecorderStatus};
pub use rounds::{ChatFilesStatus, ChatLimits};

/// A running chat asks for a round of cloud sync this often at most.
const ASK_MS: i64 = 5 * 60 * 1000;
/// News for the home network kept while nobody takes it; more of it is
/// found by comparing.
const MAX_NEWS: usize = 2000;

/// Shared by the catalog and its recorders.
#[derive(Debug, Default)]
pub(crate) struct ChatShared {
    revision: AtomicU64,
    /// Message ids for the home network, by the sync id of the profile.
    news: Mutex<News>,
    /// Asks for a round of cloud sync ([`Catalog::set_on_record`]).
    ask: Mutex<Option<pa_sync::OnRecord>>,
    asked_ms: AtomicI64,
}

#[derive(Debug, Default)]
struct News {
    lines: BTreeMap<String, BTreeSet<String>>,
    /// Profiles where something was deleted or switched.
    heads: BTreeSet<String>,
}

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(PoisonError::into_inner)
}

impl ChatShared {
    pub(crate) fn changed(&self) {
        self.revision.fetch_add(1, Ordering::AcqRel);
    }

    pub(crate) fn set_ask(&self, call: pa_sync::OnRecord) {
        *lock(&self.ask) = Some(call);
    }

    /// Conversations of `profile` changed here.
    fn news(&self, profile: &str, ids: impl IntoIterator<Item = String>) {
        let mut news = lock(&self.news);
        let lines = news.lines.entry(profile.to_owned()).or_default();
        lines.extend(ids);
        if lines.len() > MAX_NEWS {
            lines.clear();
        }
        drop(news);
        self.changed();
    }

    fn head(&self, profile: &str) {
        lock(&self.news).heads.insert(profile.to_owned());
        self.changed();
    }

    /// Asks for a round: at once, or if the last one was not asked for just
    /// now.
    fn ask(&self, at_once: bool) {
        let now = now_ms();
        let last = self.asked_ms.load(Ordering::Acquire);
        if !at_once && (last..last + ASK_MS).contains(&now) {
            return;
        }
        self.asked_ms.store(now, Ordering::Release);
        let call = lock(&self.ask).clone();
        if let Some(call) = call {
            call.call();
        }
    }
}

/// Takes what is deleted in the library at `db` out of its copies and of the
/// recent chat. Failures are logged: the copies that cannot be opened stay.
fn wipe_copies(conn: &Connection, db: &Path) {
    let done = chat::forget_everywhere(conn, db).and_then(|wiped| {
        if wiped.unreadable > 0 {
            tracing::warn!(
                target: "pa_catalog::chat_history",
                unreadable = wiped.unreadable,
                "copies of the library that cannot be opened keep their chat"
            );
        }
        for (id, sync_id) in profiles(conn)? {
            let forgets = chat::forgets(conn, id)?;
            if !forgets.is_empty() {
                recent::forget(&chat::recent_dir(db, &sync_id), &forgets)?;
            }
        }
        Ok(())
    });
    if let Err(e) = done {
        tracing::warn!(target: "pa_catalog::chat_history", error = %e, "copies not cleaned");
    }
}

fn profiles(conn: &Connection) -> Result<Vec<(i64, String)>, pa_library::Error> {
    let mut stmt = conn.prepare("SELECT id, sync_id FROM profiles ORDER BY id")?;
    let rows = stmt.query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?;
    Ok(rows.collect::<Result<_, _>>()?)
}

/// What the history takes on this device.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct ChatSize {
    /// Lines of conversations of the active profile.
    pub lines: i64,
    /// Their share of the library, estimated.
    pub bytes: i64,
    /// The recent chat of the profile, in files.
    pub recent_bytes: u64,
}

/// The active profile, on a connection of the history.
struct Active {
    conn: Connection,
    id: i64,
    sync_id: String,
    recent: PathBuf,
}

impl Catalog {
    fn chat_active(&self) -> Result<Active, Error> {
        let profile = self.active_profile()?;
        Ok(Active {
            conn: chat::connect(self.path())?,
            id: profile.id,
            recent: chat::recent_dir(self.path(), &profile.sync_id),
            sync_id: profile.sync_id,
        })
    }

    /// Grows with every change of the history: a list on the screen is read
    /// again when it is another one.
    pub fn chat_revision(&self) -> u64 {
        self.chat.revision.load(Ordering::Acquire)
    }

    /// Conversations of the active profile with all the words of `query`,
    /// the newest first.
    pub fn chat_search(
        &self,
        query: &str,
        filter: &WordFilter,
        limit: usize,
    ) -> Result<Vec<Found>, Error> {
        let a = self.chat_active()?;
        Ok(chat::search(&a.conn, a.id, query, filter, limit)?)
    }

    /// The same in the chat of the last day.
    pub fn chat_search_recent(
        &self,
        query: &str,
        filter: &WordFilter,
        limit: usize,
    ) -> Result<Vec<Found>, Error> {
        let a = self.chat_active()?;
        Ok(recent::search(&a.recent, query, filter, now_ms(), limit)?)
    }

    /// The people the active profile talked with; `query` is the beginning
    /// of a login or a name.
    pub fn chat_people(&self, query: &str, limit: usize) -> Result<Vec<Person>, Error> {
        let a = self.chat_active()?;
        Ok(chat::people(&a.conn, a.id, query, limit)?)
    }

    /// One of them, by the Twitch id or the login.
    pub fn chat_person(&self, user_id: &str, login: &str) -> Result<Option<Person>, Error> {
        let a = self.chat_active()?;
        Ok(chat::person(&a.conn, a.id, user_id, login)?)
    }

    /// A page of the conversation with [`Person::id`], the newest first,
    /// from before the line `before` on.
    pub fn chat_talk(
        &self,
        person: i64,
        before: Option<i64>,
        limit: usize,
    ) -> Result<Vec<Found>, Error> {
        let a = self.chat_active()?;
        Ok(chat::talk(&a.conn, a.id, person, before, limit)?)
    }

    /// What was said in `channel` around `ts_ms`: up to `side` lines on each
    /// side, the oldest first. The crowd is there for a day, later only the
    /// conversations.
    pub fn chat_around(&self, channel: &str, ts_ms: i64, side: usize) -> Result<Vec<Line>, Error> {
        let a = self.chat_active()?;
        let mut out: Vec<Line> = chat::around(&a.conn, a.id, channel, ts_ms, side)?
            .into_iter()
            .chain(recent::around(&a.recent, channel, ts_ms, now_ms(), side)?)
            .map(|f| f.line)
            .collect();
        out.sort_by(|x, y| (x.ts_ms, &x.message_id).cmp(&(y.ts_ms, &y.message_id)));
        out.dedup_by(|x, y| x.message_id == y.message_id);
        let at = out.partition_point(|l| l.ts_ms < ts_ms);
        let end = (at + side).min(out.len());
        Ok(out.drain(at.saturating_sub(side)..end).collect())
    }

    /// What the history of the active profile takes.
    pub fn chat_size(&self) -> Result<ChatSize, Error> {
        let a = self.chat_active()?;
        let size = chat::size(&a.conn, a.id)?;
        Ok(ChatSize {
            lines: size.lines,
            bytes: size.bytes,
            recent_bytes: recent::size(&a.recent),
        })
    }

    /// Deletes what `what` matches in the active profile for good: here, in
    /// the recent chat, in the copies of the library, and with the next
    /// rounds on the other devices, in the cloud and in the folder
    /// ([`Catalog::chat_files_status`]).
    pub fn chat_forget(&self, what: Forget) -> Result<(), Error> {
        let a = self.chat_active()?;
        chat::forget(&a.conn, a.id, &[what])?;
        // Also when it was no news: a copy may have come back.
        wipe_copies(&a.conn, self.path());
        self.chat.head(&a.sync_id);
        if chat::prefs(&a.conn, a.id)?.sync == Some(true) {
            self.chat.ask(true);
        }
        Ok(())
    }

    /// The settings of the active profile.
    pub fn chat_prefs(&self) -> Result<Prefs, Error> {
        let a = self.chat_active()?;
        Ok(chat::prefs(&a.conn, a.id)?)
    }

    /// «Keep conversations», on all devices of the profile. Off: nothing
    /// new is written, what is there stays.
    pub fn set_chat_keep(&self, keep: bool) -> Result<(), Error> {
        self.edit_prefs(|p| {
            if p.keep != keep {
                p.keep = keep;
                p.keep_at_ms = now_ms().max(p.keep_at_ms + 1);
            }
        })
    }

    /// «Sync conversations» of this device and profile. Off: what this
    /// device wrote leaves the cloud and the folder.
    pub fn set_chat_sync(&self, sync: bool) -> Result<(), Error> {
        self.edit_prefs(|p| p.sync = Some(sync))
    }

    /// The limit of the recent chat in MB; 0 turns it off and deletes it,
    /// `None` is the default of the device.
    pub fn set_chat_recent_mb(&self, mb: Option<u32>) -> Result<(), Error> {
        self.edit_prefs(|p| p.recent_mb = mb)?;
        if mb == Some(0) {
            let a = self.chat_active()?;
            // A running recorder has a file open: it deletes them itself.
            let _ = recent::clear(&a.recent);
        }
        Ok(())
    }

    fn edit_prefs(&self, edit: impl FnOnce(&mut Prefs)) -> Result<(), Error> {
        let a = self.chat_active()?;
        let old = chat::prefs(&a.conn, a.id)?;
        let mut new = old;
        edit(&mut new);
        if new == old {
            return Ok(());
        }
        chat::set_prefs(&a.conn, a.id, new)?;
        self.chat.head(&a.sync_id);
        if new.sync == Some(true) || old.sync == Some(true) {
            self.chat.ask(true);
        }
        Ok(())
    }

    /// Whether what the user deleted still waits for the cloud or the
    /// folder, by destination.
    pub fn chat_deleting(&self) -> Result<Vec<Dest>, Error> {
        let mut out = Vec::new();
        for dest in Dest::ALL {
            let on = match dest {
                Dest::Cloud => self.cloud_sync_status()?.enabled,
                Dest::Folder => self.folder_sync_status()?.source_id.is_some(),
            };
            if on && self.chat_files_status(dest)?.deleting {
                out.push(dest);
            }
        }
        Ok(out)
    }
}
