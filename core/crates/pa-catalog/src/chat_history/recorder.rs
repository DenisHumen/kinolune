// SPDX-License-Identifier: MPL-2.0
//! Writes a running chat into the history (TWI-053).
//!
//! The chat hands over lines and never waits: a thread of the recorder
//! writes them, conversations and moderation within a second, the crowd in
//! larger batches. When the disk cannot keep up only the crowd is dropped.
//! Closing a chat does not wait either: the thread writes the rest and tries
//! again while the library is busy.

use std::collections::{HashSet, VecDeque};
use std::path::PathBuf;
use std::sync::{Arc, Condvar, Mutex, PoisonError};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use pa_library::rusqlite::Connection;
use pa_library::twitch_chat::{self as chat, Line, Me, Moderation, Prefs, recent};

use super::{ChatShared, lock};
use crate::{Catalog, Error, now_ms};

/// Conversations reach the disk after this long.
const TALK_WAIT: Duration = Duration::from_secs(1);
/// The crowd waits longer, or for this many lines.
const CROWD_WAIT: Duration = Duration::from_secs(5);
const CROWD_BATCH: usize = 256;
/// Most lines of the crowd that wait for the disk.
const MAX_CROWD: usize = 8192;
/// Own messages remembered to know the threads the user started.
const OWN: usize = 1000;
/// Lines remembered for an answer of the user to one of them.
const SEEN: usize = 1000;
/// A closed chat tries to write its conversations this often, a second to
/// ten apart: about ten minutes.
const LAST_TRIES: u32 = 60;

enum Item {
    Talk(Line),
    Crowd(Line),
    /// With Twitch's time when it came.
    Moderation(Moderation, i64),
}

/// What became of the recording.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct RecorderStatus {
    /// Lines of the crowd that were dropped: the disk was too slow.
    pub dropped: u64,
    /// The last write failed; conversations are kept and tried again, the
    /// crowd is not.
    pub error: Option<String>,
}

#[derive(Default)]
struct Queue {
    items: Vec<Item>,
    crowd: usize,
    /// Something in `items` must not wait for the crowd's batch.
    hurry: bool,
    since: Option<Instant>,
    own: VecDeque<String>,
    own_ids: HashSet<String>,
    seen: VecDeque<Line>,
    /// Asked for by [`ChatRecorder::flush`], and done.
    flush: u64,
    flushed: u64,
    closing: bool,
    /// The thread is gone.
    ended: bool,
    status: RecorderStatus,
}

impl Queue {
    fn note_own(&mut self, id: &str) {
        if self.own_ids.insert(id.to_owned()) {
            self.own.push_back(id.to_owned());
            if self.own.len() > OWN
                && let Some(old) = self.own.pop_front()
            {
                self.own_ids.remove(&old);
            }
        }
    }

    fn put(&mut self, item: Item) {
        match item {
            Item::Crowd(_) => self.crowd += 1,
            _ => self.hurry = true,
        }
        self.items.push(item);
        self.since.get_or_insert_with(Instant::now);
    }

    /// How long the batch may still wait.
    fn wait(&self) -> Option<Duration> {
        if self.closing || self.flush > self.flushed || self.crowd >= CROWD_BATCH {
            return Some(Duration::ZERO);
        }
        let limit = if self.hurry { TALK_WAIT } else { CROWD_WAIT };
        self.since.map(|s| limit.saturating_sub(s.elapsed()))
    }
}

pub(super) struct Inner {
    queue: Mutex<Queue>,
    wake: Condvar,
    me: Me,
}

impl Inner {
    /// See [`ChatRecorder::flush`]; no longer than until `end`.
    pub(super) fn flush(&self, end: Option<Instant>) {
        let mut q = lock(&self.queue);
        q.flush += 1;
        let ticket = q.flush;
        self.wake.notify_all();
        while q.flushed < ticket && !q.ended {
            let rest = end.map_or(Duration::from_secs(60), |e| {
                e.saturating_duration_since(Instant::now())
            });
            if rest.is_zero() {
                return;
            }
            q = self
                .wake
                .wait_timeout(q, rest)
                .unwrap_or_else(PoisonError::into_inner)
                .0;
        }
    }
}

/// Records one chat view into the history of the profile that was active
/// when it began. Dropping it lets its thread write what is left and does
/// not wait for that ([`finish`](Self::finish) does).
pub struct ChatRecorder {
    inner: Arc<Inner>,
    shared: Arc<ChatShared>,
    thread: Option<JoinHandle<()>>,
}

impl std::fmt::Debug for ChatRecorder {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("ChatRecorder").finish_non_exhaustive()
    }
}

impl Catalog {
    /// Starts recording for the active profile. `me` is the Twitch account
    /// the chat is seen with (empty: signed out, only the crowd is kept);
    /// `small` a phone or a TV with its smaller default limit.
    pub fn record_chat(&self, me: Me, small: bool) -> Result<ChatRecorder, Error> {
        let a = self.chat_active()?;
        let mut queue = Queue::default();
        if !me.id.is_empty() {
            for id in chat::own_ids(&a.conn, a.id, &me.id, OWN)? {
                queue.note_own(&id);
            }
        }
        let inner = Arc::new(Inner {
            queue: Mutex::new(queue),
            wake: Condvar::new(),
            me,
        });
        let writer = Writer {
            db: self.path().to_path_buf(),
            profile: a.sync_id,
            dir: a.recent,
            small,
            shared: Arc::clone(&self.chat),
            crowd: None,
            asked: true,
        };
        super::keep_tidy(self.path(), &self.chat);
        {
            let mut all = lock(&self.chat.recorders);
            all.retain(|r| r.strong_count() > 0);
            all.push(Arc::downgrade(&inner));
        }
        let shared = Arc::clone(&inner);
        let thread = std::thread::Builder::new()
            .name("chat-history".into())
            .spawn(move || run(&shared, writer))
            .map_err(|e| Error::Io(e.to_string()))?;
        Ok(ChatRecorder {
            inner,
            shared: Arc::clone(&self.chat),
            thread: Some(thread),
        })
    }
}

impl ChatRecorder {
    /// A line of the live chat, as shown (after the viewer's filters).
    /// Never waits.
    pub fn line(&self, line: Line) {
        self.shared.clock.heard(line.ts_ms);
        self.put(line, true);
    }

    /// A line of the replay of a recording: only a conversation is kept,
    /// the rest can be replayed again.
    pub fn replayed(&self, line: Line) {
        self.put(line, false);
    }

    fn put(&self, mut line: Line, crowd: bool) {
        let me = &self.inner.me;
        line.account.clone_from(&me.id);
        let mut q = lock(&self.inner.queue);
        if line.concerns(me, |id| q.own_ids.contains(id)) {
            if line.author_id == me.id {
                q.note_own(&line.message_id);
                // The answered line belongs to the conversation too.
                if let Some(at) = q
                    .seen
                    .iter()
                    .position(|l| !l.message_id.is_empty() && l.message_id == line.reply_id)
                    && let Some(asked) = q.seen.remove(at)
                {
                    q.put(Item::Talk(asked));
                }
            }
            q.put(Item::Talk(line));
        } else {
            if q.seen.len() >= SEEN {
                q.seen.pop_front();
            }
            q.seen.push_back(line.clone());
            if !crowd {
                return;
            }
            if q.crowd >= MAX_CROWD {
                q.status.dropped += 1;
                return;
            }
            q.put(Item::Crowd(line));
        }
        drop(q);
        self.inner.wake.notify_all();
    }

    /// What a moderator did.
    pub fn moderated(&self, what: Moderation) {
        let mut q = lock(&self.inner.queue);
        q.seen.retain(|l| match &what {
            Moderation::Message { message_id } => l.message_id != *message_id,
            Moderation::Person { channel, login } => {
                l.channel != *channel || !l.author.eq_ignore_ascii_case(login)
            }
            Moderation::Channel { channel } => l.channel != *channel,
        });
        q.put(Item::Moderation(what, self.shared.clock.now_ms()));
        drop(q);
        self.inner.wake.notify_all();
    }

    /// Waits until everything handed over so far was written, or could not
    /// be.
    pub fn flush(&self) {
        self.inner.flush(None);
    }

    /// Closes the recorder and waits until all of it is written.
    pub fn finish(mut self) {
        let thread = self.thread.take();
        drop(self);
        if let Some(t) = thread {
            let _ = t.join();
        }
    }

    /// Whether anything was lost.
    pub fn status(&self) -> RecorderStatus {
        lock(&self.inner.queue).status.clone()
    }
}

impl Drop for ChatRecorder {
    fn drop(&mut self) {
        lock(&self.inner.queue).closing = true;
        self.inner.wake.notify_all();
    }
}

fn run(inner: &Inner, mut writer: Writer) {
    /// Nobody waits for a thread that is gone, however it went.
    struct End<'a>(&'a Inner);
    impl Drop for End<'_> {
        fn drop(&mut self) {
            lock(&self.0.queue).ended = true;
            self.0.wake.notify_all();
        }
    }
    let _end = End(inner);
    let mut last_tries = 0;
    loop {
        let mut q = lock(&inner.queue);
        loop {
            match q.wait() {
                Some(Duration::ZERO) => break,
                Some(rest) => {
                    q = inner
                        .wake
                        .wait_timeout(q, rest)
                        .unwrap_or_else(PoisonError::into_inner)
                        .0;
                }
                None => q = inner.wake.wait(q).unwrap_or_else(PoisonError::into_inner),
            }
        }
        let items = std::mem::take(&mut q.items);
        (q.crowd, q.hurry, q.since) = (0, false, None);
        let (ticket, closing) = (q.flush, q.closing);
        drop(q);

        let done = writer.write(&items, closing);

        let mut q = lock(&inner.queue);
        match done {
            Ok(crowd) => q.status.error = crowd,
            Err(e) => {
                tracing::warn!(target: "pa_catalog::chat_history", error = %e, "chat not written");
                q.status.error = Some(e.to_string());
                // Tried again in a second, before what came meanwhile.
                let mut again: Vec<Item> = items
                    .into_iter()
                    .filter(|i| !matches!(i, Item::Crowd(_)))
                    .collect();
                if !again.is_empty() {
                    again.append(&mut q.items);
                    q.items = again;
                    q.hurry = true;
                    q.since = Some(Instant::now());
                }
            }
        }
        q.flushed = q.flushed.max(ticket);
        let left = !q.items.is_empty();
        drop(q);
        inner.wake.notify_all();
        if closing {
            if !left {
                break;
            }
            last_tries += 1;
            if last_tries > LAST_TRIES {
                tracing::error!(target: "pa_catalog::chat_history", "a conversation is lost: the library cannot be written");
                break;
            }
            std::thread::sleep(Duration::from_secs(u64::from(last_tries.min(10))));
        }
    }
    writer.finish();
}

/// What a moderator did to the crowd that waits with it: the lines go, their
/// quotes in other lines too.
fn moderate_waiting(crowd: &mut Vec<Line>, what: &Moderation) {
    let quoted = |l: &Line| match what {
        Moderation::Message { message_id } => l.reply_id == *message_id,
        Moderation::Person { channel, login } => {
            l.channel.eq_ignore_ascii_case(channel) && l.reply_user.eq_ignore_ascii_case(login)
        }
        Moderation::Channel { .. } => false,
    };
    crowd.retain(|l| match what {
        Moderation::Message { message_id } => l.message_id != *message_id,
        Moderation::Person { channel, login } => {
            !l.channel.eq_ignore_ascii_case(channel) || !l.author.eq_ignore_ascii_case(login)
        }
        Moderation::Channel { channel } => !l.channel.eq_ignore_ascii_case(channel),
    });
    for l in crowd.iter_mut().filter(|l| quoted(l)) {
        l.reply_text.clear();
    }
}

struct Writer {
    db: PathBuf,
    /// Sync id: the row may become another one when the library is rebuilt.
    profile: String,
    dir: PathBuf,
    small: bool,
    shared: Arc<ChatShared>,
    crowd: Option<(u64, recent::Writer)>,
    /// A round was asked for since the last conversation.
    asked: bool,
}

impl Writer {
    /// Writes `items` in their order. `Ok(Some(_))`: all but the crowd.
    fn write(&mut self, items: &[Item], closing: bool) -> Result<Option<String>, Error> {
        // Opened for each batch: a repair may put another file in its place.
        let conn = chat::connect(&self.db)?;
        let Some(profile) = chat::profile_id(&conn, &self.profile)? else {
            // The profile was deleted under the chat.
            self.crowd = None;
            let _ = recent::clear(&self.dir);
            return Ok(None);
        };
        let prefs = chat::prefs(&conn, profile)?;
        // One transaction, however much is moderated. Moderation is about
        // the lines before it, not the ones after.
        let (news, moderated) = chat::batch(&conn, |conn| {
            let mut news = Vec::new();
            let mut moderated = false;
            for part in items.split_inclusive(|i| matches!(i, Item::Moderation(..))) {
                let talk: Vec<Line> = part
                    .iter()
                    .filter_map(|i| match i {
                        Item::Talk(l) if prefs.keep => Some(l.clone()),
                        _ => None,
                    })
                    .collect();
                if !talk.is_empty() {
                    let merged = chat::add(conn, profile, &talk)?;
                    news.extend(merged.added.into_iter().chain(merged.changed));
                }
                if let Some(Item::Moderation(what, at)) = part.last() {
                    let gone = chat::moderate(conn, profile, what, *at)?;
                    moderated |= !gone.is_empty();
                    news.extend(gone);
                }
            }
            Ok((news, moderated))
        })?;
        if moderated {
            chat::checkpoint(&conn);
        }
        let crowd_error = self
            .limit(&prefs)
            .and_then(|()| self.write_crowd(&conn, profile, items))
            .err();
        let any = !news.is_empty();
        if any {
            self.shared.news(&self.profile, news);
            self.asked = false;
        }
        if prefs.sync == Some(true) && !self.asked {
            // The end of the chat does not wait for the next one.
            self.shared.ask(closing);
            self.asked = closing;
        }
        Ok(crowd_error.map(|e| e.to_string()))
    }

    /// Opens or closes the recent chat as the settings say.
    fn limit(&mut self, prefs: &Prefs) -> Result<(), Error> {
        let default = if self.small {
            recent::LIMIT_MB_SMALL
        } else {
            recent::LIMIT_MB
        };
        let bytes = u64::from(prefs.recent_mb.unwrap_or(default)) << 20;
        if bytes == 0 {
            self.crowd = None;
            if self.dir.exists() {
                recent::clear(&self.dir)?;
            }
        } else if self.crowd.as_ref().is_none_or(|(b, _)| *b != bytes) {
            self.crowd = Some((bytes, recent::Writer::new(self.dir.clone(), bytes)));
        }
        Ok(())
    }

    fn write_crowd(
        &mut self,
        conn: &Connection,
        profile: i64,
        items: &[Item],
    ) -> Result<(), Error> {
        let Some((_, writer)) = &mut self.crowd else {
            return Ok(());
        };
        let forgets = chat::forgets(conn, profile)?;
        let mut lines: Vec<Line> = Vec::new();
        let mut what: Vec<Moderation> = Vec::new();
        for i in items {
            match i {
                Item::Crowd(l) => lines.extend(chat::scrub(l, &forgets)),
                Item::Moderation(m, _) => {
                    moderate_waiting(&mut lines, m);
                    what.push(m.clone());
                }
                Item::Talk(_) => {}
            }
        }
        // What is in the files is older than what waits.
        recent::moderate(&self.dir, &what, self.shared.clock.now_ms())?;
        // Also without a line: it deletes what is a day old.
        writer.add(&lines, now_ms())?;
        Ok(())
    }

    /// The chat is closed: what moderators deleted leaves the copies too.
    fn finish(&self) {
        if let Err(e) = super::finish(&self.db) {
            tracing::warn!(target: "pa_catalog::chat_history", error = %e, "copies not cleaned");
        }
    }
}
