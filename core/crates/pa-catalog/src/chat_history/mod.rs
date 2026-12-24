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
use std::sync::atomic::{AtomicBool, AtomicI64, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError, Weak};
use std::time::{Duration, Instant};

use pa_library::rusqlite::Connection;
use pa_library::twitch_chat::{
    self as chat, Dest, FOREVER_MS, Forget, Found, Line, Person, Prefs, Scope, WordFilter, recent,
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
/// The recent chat is looked through for what got old this often, also when
/// no chat runs.
const TIDY: Duration = Duration::from_secs(15 * 60);

/// Shared by the catalog and its recorders.
#[derive(Default)]
pub(crate) struct ChatShared {
    revision: AtomicU64,
    /// Message ids for the home network, by the sync id of the profile.
    news: Mutex<News>,
    /// Asks for a round of cloud sync ([`Catalog::set_on_record`]).
    ask: Mutex<Option<pa_sync::OnRecord>>,
    asked_ms: AtomicI64,
    clock: Clock,
    /// Recorders that may still have something to write.
    recorders: Mutex<Vec<Weak<recorder::Inner>>>,
    /// The thread of [`TIDY`] runs.
    tidying: AtomicBool,
}

impl std::fmt::Debug for ChatShared {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("ChatShared").finish_non_exhaustive()
    }
}

/// Twitch's time, as far as its answers or a live chat have told it: the clock of the
/// device may be wrong, and what a deletion covers is counted in Twitch's
/// time.
#[derive(Debug)]
struct Clock {
    /// How far Twitch is ahead of the device; [`i64::MIN`]: not known.
    ahead_ms: AtomicI64,
    /// The same by an answer of Twitch, which is exact.
    told_ms: AtomicI64,
}

impl Default for Clock {
    fn default() -> Self {
        Self {
            ahead_ms: AtomicI64::new(i64::MIN),
            told_ms: AtomicI64::new(i64::MIN),
        }
    }
}

impl Clock {
    /// A line of a live chat has just come. The one that was the least on
    /// its way tells the most.
    fn heard(&self, ts_ms: i64) {
        self.ahead_ms.fetch_max(ts_ms - now_ms(), Ordering::AcqRel);
    }

    fn now_ms(&self) -> i64 {
        let known = [&self.told_ms, &self.ahead_ms]
            .map(|ms| ms.load(Ordering::Acquire))
            .into_iter()
            .find(|ms| *ms != i64::MIN);
        now_ms().saturating_add(known.unwrap_or(0))
    }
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

/// Takes what is deleted in the library at `db` out of it, of the recent
/// chat and of the copies. What fails is done with the next start or the
/// next deletion ([`chat::unfinished`]).
fn wipe(conn: &Connection, db: &Path) -> Result<(), Error> {
    // The recent chat first: it is quick and on the screen.
    let recent = || -> Result<(), pa_library::Error> {
        let day_ago = now_ms() - recent::KEEP_MS;
        for (id, sync_id) in profiles(conn)? {
            let mut forgets = chat::forgets(conn, id)?;
            forgets.retain(|f| f.until_ms.max(f.at_ms) >= day_ago);
            recent::forget(&chat::recent_dir(db, &sync_id), &forgets)?;
        }
        Ok(())
    };
    let recent = recent();
    let wiped = chat::forget_everywhere(conn, db)?;
    if wiped.unreadable > 0 {
        tracing::warn!(
            target: "pa_catalog::chat_history",
            unreadable = wiped.unreadable,
            "copies of the library that cannot be opened keep their chat"
        );
    }
    Ok(recent?)
}

/// [`wipe`] for what nobody waits for.
fn wipe_copies(conn: &Connection, db: &Path) {
    if let Err(e) = wipe(conn, db) {
        tracing::warn!(target: "pa_catalog::chat_history", error = %e, "copies not cleaned");
    }
}

/// Carries on what a crash or a full disk interrupted, and what moderators
/// deleted, into the copies.
fn finish(db: &Path) -> Result<(), Error> {
    let conn = chat::connect(db)?;
    if chat::unfinished(&conn)? {
        wipe(&conn, db)?;
    }
    chat::expire_marks(&conn, now_ms())?;
    Ok(())
}

/// The recent chat of the library at `db` when it opens: what is a day old
/// goes, and what belongs to a profile that is no more. A deletion that was
/// interrupted goes on in the background.
pub(crate) fn on_open(conn: &Connection, db: &Path, shared: &Arc<ChatShared>) {
    let unfinished = profiles(conn).and_then(|all| {
        let known: Vec<PathBuf> = all.iter().map(|(_, s)| chat::recent_dir(db, s)).collect();
        recent::tidy(&chat::recent_root(db), now_ms(), Some(&known));
        chat::unfinished(conn)
    });
    if chat::recent_root(db).exists() {
        keep_tidy(db, shared);
    }
    match unfinished {
        Ok(false) => {}
        Ok(true) => finish_later(db, shared),
        Err(e) => {
            tracing::warn!(target: "pa_catalog::chat_history", error = %e, "chat history not checked");
        }
    }
}

/// [`finish`] in the background.
fn finish_later(db: &Path, shared: &Arc<ChatShared>) {
    let db = db.to_path_buf();
    let shared = Arc::clone(shared);
    let _ = std::thread::Builder::new()
        .name("chat-history-finish".into())
        .spawn(move || {
            if let Err(e) = finish(&db) {
                tracing::warn!(target: "pa_catalog::chat_history", error = %e, "deletion not finished");
            }
            shared.changed();
        });
}

/// Starts the thread that deletes what gets a day old while the library is
/// open. It ends with the library.
fn keep_tidy(db: &Path, shared: &Arc<ChatShared>) {
    if shared.tidying.swap(true, Ordering::AcqRel) {
        return;
    }
    let root = chat::recent_root(db);
    let alive = Arc::downgrade(shared);
    let _ = std::thread::Builder::new()
        .name("chat-history-tidy".into())
        .spawn(move || {
            loop {
                std::thread::sleep(TIDY);
                if alive.strong_count() == 0 {
                    return;
                }
                recent::tidy(&root, now_ms(), None);
            }
        });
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
        self.chat_of(chat::connect(self.path())?, profile.id, profile.sync_id)
    }

    fn chat_of(&self, conn: Connection, id: i64, sync_id: String) -> Result<Active, Error> {
        Ok(Active {
            conn,
            id,
            recent: chat::recent_dir(self.path(), &sync_id),
            sync_id,
        })
    }

    /// Grows with every change of the history: a list on the screen is read
    /// again when it is another one.
    pub fn chat_revision(&self) -> u64 {
        self.chat.revision.load(Ordering::Acquire)
    }

    /// How far the clock of Twitch is ahead of this device's, by an answer
    /// of Twitch. Without it, and before a live chat runs, a deletion can
    /// only go by the clock of the device.
    pub fn set_chat_time(&self, ahead_ms: i64) {
        self.chat.clock.told_ms.store(ahead_ms, Ordering::Release);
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

    /// Deletes what there is of `scope` now, for good: here, in the recent
    /// chat, in the copies of the library, and with the next rounds on the
    /// other devices, in the cloud and in the folder
    /// ([`Catalog::chat_files_status`]). `forever`: later lines of the
    /// person or channel are not kept either. An account is deleted in all
    /// profiles, which share the sign-in, anything else in `profile` (its
    /// sync id), whichever is active by now; `None`: in the active one. Of a
    /// profile that is no more nothing is left to delete.
    ///
    /// «Now» is the time of Twitch, whatever the clock of the device says.
    /// An error: what is left is deleted with the next start.
    pub fn chat_delete(
        &self,
        profile: Option<&str>,
        scope: Scope,
        id: &str,
        login: &str,
        forever: bool,
    ) -> Result<(), Error> {
        let a = match profile {
            Some(sync_id) if scope != Scope::Account => {
                let conn = chat::connect(self.path())?;
                let Some(id) = chat::profile_id(&conn, sync_id)? else {
                    return Ok(());
                };
                self.chat_of(conn, id, sync_id.to_owned())?
            }
            _ => self.chat_active()?,
        };
        let of = match scope {
            Scope::Account => profiles(&a.conn)?,
            _ => vec![(a.id, a.sync_id.clone())],
        };
        for (profile, sync_id) in of {
            let mut what = Forget::new(scope, id, login, self.chat.clock.now_ms());
            // Nothing that is on the screen is «after» the deletion.
            for newest in [
                chat::newest_ms(&a.conn, profile)?,
                recent::newest_ms(&chat::recent_dir(self.path(), &sync_id))?,
            ] {
                what.until_ms = what.until_ms.max(newest.unwrap_or(0));
            }
            // Later than any deletion of the same that is known, or it
            // would not count.
            what.at_ms = chat::forgets(&a.conn, profile)?
                .iter()
                .filter(|f| f.scope == what.scope && f.key == what.key)
                .map(|f| f.at_ms.saturating_add(1))
                .fold(now_ms(), i64::max);
            if forever {
                what.until_ms = FOREVER_MS;
            }
            let all = chat::widened(&a.conn, profile, what)?;
            chat::remember(&a.conn, profile, &all)?;
        }
        self.wiped(&a, scope)
    }

    /// Deletes what `what` matches in the active profile, exactly as it
    /// says; see [`Catalog::chat_delete`].
    pub fn chat_forget(&self, what: Forget) -> Result<(), Error> {
        let a = self.chat_active()?;
        chat::remember(&a.conn, a.id, std::slice::from_ref(&what))?;
        self.wiped(&a, what.scope)
    }

    /// The second half of a deletion that was written down.
    fn wiped(&self, a: &Active, scope: Scope) -> Result<(), Error> {
        // The other devices hear of it even if something here fails.
        for (id, sync_id) in profiles(&a.conn)? {
            if id == a.id || scope == Scope::Account {
                self.chat.head(&sync_id);
            }
        }
        // Also when it was no news: a copy may have come back.
        let done = wipe(&a.conn, self.path());
        self.chat.changed();
        if !chat::synced_profiles(&a.conn)?.is_empty() {
            self.chat.ask(true);
        }
        done
    }

    /// Conversation lines seen with a Twitch account, in all profiles: what
    /// a deletion of [`Scope::Account`] takes.
    pub fn chat_account_lines(&self, account: &str) -> Result<i64, Error> {
        Ok(chat::account_lines(&chat::connect(self.path())?, account)?)
    }

    /// A profile was deleted: its recent chat goes, and in the background
    /// its conversation from the copies of the library.
    pub(crate) fn chat_drop_strangers(&self, conn: &Connection) {
        if let Ok(all) = profiles(conn) {
            let known: Vec<PathBuf> = all
                .iter()
                .map(|(_, s)| chat::recent_dir(self.path(), s))
                .collect();
            recent::tidy(&chat::recent_root(self.path()), now_ms(), Some(&known));
        }
        if chat::unfinished(conn).unwrap_or(true) {
            finish_later(self.path(), &self.chat);
        }
    }

    /// Waits until what the chats handed over is written, but no longer than
    /// `most`: the app is about to quit.
    pub(crate) fn chat_settle(&self, most: Duration) {
        let end = Instant::now() + most;
        let running: Vec<_> = lock(&self.chat.recorders)
            .iter()
            .filter_map(Weak::upgrade)
            .collect();
        for r in running {
            r.flush(Some(end));
        }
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
