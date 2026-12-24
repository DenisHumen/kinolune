// SPDX-License-Identifier: MPL-2.0
//! The history of Twitch chat for Dart (TWI-053): conversations of the
//! active profile without a time limit, and the chat of the last day.
//!
//! Recording: open one [`CoreChatHistory`] per library and hand it to
//! `CoreTwitchChat::record` before `events`, and to
//! `CoreChatReplay::record`. Nothing else is needed; closing the chat
//! writes what is left.
//!
//! Lists: read them again when [`CoreChatHistory::revision`] is another
//! number. Lines of others may come at any time from the other devices.
//!
//! Sync: off until [`CoreChatHistory::set_sync`]; it goes along with cloud
//! sync, folder sync and the home network, no call is needed for it.

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};

use flutter_rust_bridge::frb;
use pa_catalog::Catalog;
use pa_catalog::chat_history::{ChatFilesStatus, ChatRecorder};
use pa_imagecache::UreqFetcher;
use pa_library::twitch_chat::{Dest, Found, Line, Me, Moderation, Person, Scope, WordFilter};
use pa_twitch_chat as tc;

use super::library::{CoreLibrary, LibraryError};
use super::twitch_chat::{
    CoreChatFragment, CoreChatImage, CoreChatOptions, USER_AGENT, image_prefs, lock,
};

type Result<T> = std::result::Result<T, LibraryError>;

/// Requests of images remembered; more restart the map (a key that is asked
/// for again comes with its line again).
const MAX_IMAGES: usize = 8192;

/// One line of the history.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreHistoryLine {
    /// Place in its list: `before` of the next page.
    pub cursor: i64,
    /// Twitch's message id.
    pub id: String,
    /// Server time (Unix ms).
    pub ts_ms: i64,
    pub channel_id: String,
    /// Login of the channel.
    pub channel: String,
    pub user_id: String,
    pub login: String,
    pub display_name: String,
    /// The signed-in user wrote it.
    pub own: bool,
    /// Text and emotes; empty when [`Self::deleted`].
    pub fragments: Vec<CoreChatFragment>,
    /// `/me`.
    pub is_action: bool,
    /// A moderator deleted it: only who and when is left.
    pub deleted: bool,
    /// Message id of the answered line.
    pub reply_id: Option<String>,
    pub reply_login: Option<String>,
    pub reply_name: Option<String>,
    /// The quote of the answered line.
    pub reply_text: Option<String>,
    /// The recording and the place in it, if known.
    pub vod_id: Option<String>,
    pub vod_offset_ms: Option<i64>,
}

/// Somebody the user talked with.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreHistoryPerson {
    /// For [`CoreChatHistory::talk`] and [`CoreHistoryFilter::person`].
    pub id: i64,
    /// Twitch id; empty while only an `@mention` is known.
    pub user_id: String,
    pub login: String,
    pub display_name: String,
    /// Lines of the conversation.
    pub lines: i64,
    /// Time of the last one (Unix ms).
    pub last_ms: i64,
    /// Its text; empty when a moderator deleted it.
    pub last_text: String,
    /// The signed-in user wrote it.
    pub last_own: bool,
}

impl From<Person> for CoreHistoryPerson {
    fn from(p: Person) -> Self {
        Self {
            id: p.id,
            user_id: p.user_id,
            login: p.login,
            display_name: p.name,
            lines: p.lines,
            last_ms: p.last_ms,
            last_text: p.last_text,
            last_own: p.last_own,
        }
    }
}

/// What narrows a search.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct CoreHistoryFilter {
    /// [`CoreHistoryPerson::id`]; not for the recent chat.
    pub person: Option<i64>,
    /// Login of a channel.
    pub channel: Option<String>,
    /// From this time on (Unix ms).
    pub since_ms: Option<i64>,
    /// Before this time.
    pub until_ms: Option<i64>,
    /// The next page: [`CoreHistoryLine::cursor`] of the last line.
    pub before: Option<i64>,
}

impl From<CoreHistoryFilter> for WordFilter {
    fn from(f: CoreHistoryFilter) -> Self {
        Self {
            person: f.person,
            channel: f.channel,
            since_ms: f.since_ms,
            until_ms: f.until_ms,
            before: f.before,
        }
    }
}

/// What to delete.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoreForgetScope {
    /// Everything of the profile. `id` and `login` are ignored.
    All,
    /// What was seen with a Twitch account (`id`): signing out.
    Account,
    /// A channel by `id`, or only `login`.
    Channel,
    /// The conversation with a person, by `id` or only `login`.
    Person,
    /// One message by `id`.
    Message,
}

impl From<CoreForgetScope> for Scope {
    fn from(s: CoreForgetScope) -> Self {
        match s {
            CoreForgetScope::All => Self::All,
            CoreForgetScope::Account => Self::Account,
            CoreForgetScope::Channel => Self::Channel,
            CoreForgetScope::Person => Self::Person,
            CoreForgetScope::Message => Self::Message,
        }
    }
}

/// Sync of the conversations through the cloud or the user's folder.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct CoreHistorySync {
    /// This way of sync is on in the app. Off: what its files hold stays
    /// there until it is on again.
    pub enabled: bool,
    /// End of the last round (Unix ms).
    pub last_ms: Option<i64>,
    /// Why the last one failed: a code like in cloud sync (`unavailable`,
    /// `denied`, `full`, `other`, …).
    pub error: Option<String>,
    /// Only read: the subscription ended, or the source cannot be written.
    pub read_only: bool,
    /// The file of this device has conversations of the profile; also when
    /// their sync was turned off and the file could not be cleaned since.
    pub holds: bool,
    /// What the user deleted is not out of the files yet: it goes with the
    /// next round.
    pub deleting: bool,
    /// Lines up to this time did not fit and are on the devices only.
    pub older_only_here_ms: Option<i64>,
}

impl CoreHistorySync {
    fn of(s: ChatFilesStatus, enabled: bool) -> Self {
        Self {
            enabled,
            last_ms: s.last_ms,
            error: s.error,
            read_only: s.read_only,
            holds: s.holds,
            deleting: s.deleting,
            older_only_here_ms: s.older_only_here_ms,
        }
    }
}

/// Settings and size of the history of the active profile.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreHistoryStatus {
    /// Conversations are recorded.
    pub keep: bool,
    /// Conversations are synced; `None`: the user was not asked yet.
    pub sync: Option<bool>,
    /// Limit of the recent chat in MB, 0: off.
    pub recent_mb: u32,
    /// Lines of conversations.
    pub lines: i64,
    /// Their share of the library in bytes, estimated.
    pub bytes: i64,
    /// The recent chat in bytes.
    pub recent_bytes: i64,
    pub cloud: CoreHistorySync,
    pub folder: CoreHistorySync,
    /// Why the running chat cannot be written (no space); `None`: it can.
    pub record_error: Option<String>,
}

/// The history of Twitch chat of a library.
#[frb(opaque)]
pub struct CoreChatHistory {
    catalog: Arc<Catalog>,
    small: bool,
    options: CoreChatOptions,
    images: Mutex<HashMap<String, tc::ImageRequest>>,
    /// The recorder started last, for its status.
    recorder: Arc<Mutex<std::sync::Weak<ChatRecorder>>>,
}

fn some(s: String) -> Option<String> {
    (!s.is_empty()).then_some(s)
}

fn count(n: u32) -> usize {
    usize::try_from(n).unwrap_or(usize::MAX)
}

impl CoreChatHistory {
    /// The history of `library`. `small_device`: a phone or a TV, with a
    /// smaller default limit of the recent chat. `options` say which images
    /// the emotes of [`CoreHistoryLine::fragments`] have.
    #[frb(sync)]
    pub fn open(
        library: &CoreLibrary,
        small_device: bool,
        options: CoreChatOptions,
    ) -> CoreChatHistory {
        Self::of(library.catalog(), small_device, options)
    }

    #[frb(ignore)]
    pub(crate) fn of(catalog: Arc<Catalog>, small: bool, options: CoreChatOptions) -> Self {
        Self {
            catalog,
            small,
            options,
            images: Mutex::default(),
            recorder: Arc::default(),
        }
    }

    /// Changes with every change of the history, also by another device.
    #[frb(sync)]
    pub fn revision(&self) -> i64 {
        i64::try_from(self.catalog.chat_revision()).unwrap_or(i64::MAX)
    }

    /// Conversations with all the words of `query` in the text, the login
    /// or the name, the newest first. The last word may be a beginning.
    pub fn search(
        &self,
        query: String,
        filter: CoreHistoryFilter,
        limit: u32,
    ) -> Result<Vec<CoreHistoryLine>> {
        let found = self
            .catalog
            .chat_search(&query, &filter.into(), count(limit))?;
        Ok(self.lines(found))
    }

    /// The same in everything that was on the screen during the last day.
    pub fn search_recent(
        &self,
        query: String,
        filter: CoreHistoryFilter,
        limit: u32,
    ) -> Result<Vec<CoreHistoryLine>> {
        let found = self
            .catalog
            .chat_search_recent(&query, &filter.into(), count(limit))?;
        Ok(self.lines(found))
    }

    /// People the user talked with, the last conversation first; `query` is
    /// the beginning of a login or a name (empty: everybody).
    pub fn people(&self, query: String, limit: u32) -> Result<Vec<CoreHistoryPerson>> {
        Ok(self
            .catalog
            .chat_people(&query, count(limit))?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    /// One of them by the Twitch id (may be empty) or the login: the card of
    /// a viewer in the chat.
    pub fn person(&self, user_id: String, login: String) -> Result<Option<CoreHistoryPerson>> {
        let login = login.trim_start_matches('@').to_lowercase();
        Ok(self.catalog.chat_person(&user_id, &login)?.map(Into::into))
    }

    /// A page of the conversation with [`CoreHistoryPerson::id`], the newest
    /// first; `before`: [`CoreHistoryLine::cursor`] of the last line of the
    /// page before.
    pub fn talk(
        &self,
        person: i64,
        before: Option<i64>,
        limit: u32,
    ) -> Result<Vec<CoreHistoryLine>> {
        let found = self.catalog.chat_talk(person, before, count(limit))?;
        Ok(self.lines(found))
    }

    /// What was said in `channel` (login) around `ts_ms`, up to `side` lines
    /// before and after, the oldest first. All of the chat is there for a
    /// day, later only the conversations.
    pub fn around(&self, channel: String, ts_ms: i64, side: u32) -> Result<Vec<CoreHistoryLine>> {
        let lines = self
            .catalog
            .chat_around(&channel.to_lowercase(), ts_ms, count(side))?;
        Ok(self.lines(lines.into_iter().map(|line| Found { id: 0, line })))
    }

    /// The image of an emote by [`CoreChatFragment::emote_key`] of a line
    /// this object returned; loads it if needed. `None`: show the text.
    pub fn image(&self, key: String) -> Option<CoreChatImage> {
        let request = lock(&self.images).get(&key).cloned()?;
        let cache = tc::ChatImages::open(
            PathBuf::from(&self.options.cache_dir).join("twitch-chat"),
            tc::DEFAULT_CHAT_CACHE_BYTES,
            Arc::new(UreqFetcher::new(USER_AGENT)),
        )
        .ok()?;
        let path = cache.get(&request).ok()?;
        Some(CoreChatImage {
            key: request.key,
            path: path.to_string_lossy().into_owned(),
            // Twitch's emotes always say which kind they are.
            animated: request.animated.unwrap_or(false),
        })
    }

    /// Deletes for good: here, in the copies of the library, on the other
    /// devices, in the cloud and in the folder ([`CoreHistorySync::deleting`]
    /// until it is done there). `forever`: later messages of the person or
    /// channel are not kept either; `false` takes that back for new ones.
    /// An account is deleted in all profiles of the library, anything else
    /// in `profile` (its sync id; `None`: the active one). An error: what is left goes with the next start.
    pub fn forget(
        &self,
        scope: CoreForgetScope,
        id: String,
        login: String,
        forever: bool,
        profile: Option<String>,
    ) -> Result<()> {
        if let Some(ahead) = pa_twitch::server_ahead_ms() {
            self.catalog.set_chat_time(ahead);
        }
        Ok(self
            .catalog
            .chat_delete(profile.as_deref(), scope.into(), &id, &login, forever)?)
    }

    /// Lines of conversations seen with the Twitch account `id`, in all
    /// profiles: what [`CoreForgetScope::Account`] deletes.
    pub fn account_lines(&self, id: String) -> Result<i64> {
        Ok(self.catalog.chat_account_lines(&id)?)
    }

    /// Settings, size and sync of the active profile. Counts all lines: for
    /// the settings, not for every frame.
    pub fn status(&self) -> Result<CoreHistoryStatus> {
        let prefs = self.catalog.chat_prefs()?;
        let size = self.catalog.chat_size()?;
        let default = if self.small {
            pa_library::twitch_chat::recent::LIMIT_MB_SMALL
        } else {
            pa_library::twitch_chat::recent::LIMIT_MB
        };
        let running = lock(&self.recorder).upgrade();
        Ok(CoreHistoryStatus {
            keep: prefs.keep,
            sync: prefs.sync,
            recent_mb: prefs.recent_mb.unwrap_or(default),
            lines: size.lines,
            bytes: size.bytes,
            recent_bytes: i64::try_from(size.recent_bytes).unwrap_or(i64::MAX),
            cloud: CoreHistorySync::of(
                self.catalog.chat_files_status(Dest::Cloud)?,
                self.catalog.cloud_sync_status()?.enabled,
            ),
            folder: CoreHistorySync::of(
                self.catalog.chat_files_status(Dest::Folder)?,
                self.catalog.folder_sync_status()?.source_id.is_some(),
            ),
            record_error: running.and_then(|r| r.status().error),
        })
    }

    /// Records conversations or not, on all devices of the profile. What is
    /// there stays.
    pub fn set_keep(&self, keep: bool) -> Result<()> {
        Ok(self.catalog.set_chat_keep(keep)?)
    }

    /// Syncs the conversations of this profile from this device. Off: what
    /// this device wrote leaves the cloud and the folder.
    pub fn set_sync(&self, sync: bool) -> Result<()> {
        Ok(self.catalog.set_chat_sync(sync)?)
    }

    /// Limit of the recent chat in MB, 0 turns it off and deletes it,
    /// `None`: the default of the device.
    pub fn set_recent_mb(&self, mb: Option<u32>) -> Result<()> {
        Ok(self.catalog.set_chat_recent_mb(mb)?)
    }

    /// How a chat records: used when it starts.
    #[frb(ignore)]
    pub(crate) fn recording(&self) -> Recording {
        Recording {
            catalog: Arc::clone(&self.catalog),
            small: self.small,
            current: Arc::clone(&self.recorder),
        }
    }

    fn lines(&self, found: impl IntoIterator<Item = Found>) -> Vec<CoreHistoryLine> {
        let assets = tc::ChannelAssets::cdn_only();
        let prefs = image_prefs(&self.options);
        let mut images = lock(&self.images);
        if images.len() > MAX_IMAGES {
            images.clear();
        }
        found
            .into_iter()
            .map(|Found { id, line }| {
                let own = line.is_own();
                let rendered = assets.render(&tc::ChatMessage {
                    text: line.text.clone(),
                    emotes: emotes(&line.emotes),
                    ..tc::ChatMessage::default()
                });
                let fragments = rendered
                    .fragments
                    .into_iter()
                    .map(|f| match f {
                        tc::Fragment::Text(text) => CoreChatFragment {
                            text,
                            emote_key: None,
                            overlay: false,
                        },
                        tc::Fragment::Emote {
                            asset,
                            code,
                            overlay,
                        } => {
                            let request = tc::ImageRequest::emote(&asset, &prefs);
                            let key = request.key.clone();
                            images.insert(key.clone(), request);
                            CoreChatFragment {
                                text: code,
                                emote_key: Some(key),
                                overlay,
                            }
                        }
                    })
                    .collect();
                let vod = some(line.vod_id);
                CoreHistoryLine {
                    cursor: id,
                    id: line.message_id,
                    ts_ms: line.ts_ms,
                    channel_id: line.channel_id,
                    channel: line.channel,
                    user_id: line.author_id,
                    login: line.author,
                    display_name: line.author_name,
                    own,
                    fragments,
                    is_action: line.action,
                    deleted: line.deleted,
                    reply_id: some(line.reply_id),
                    reply_login: some(line.reply_user),
                    reply_name: some(line.reply_name),
                    reply_text: some(line.reply_text),
                    vod_offset_ms: vod.is_some().then_some(line.vod_offset_ms),
                    vod_id: vod,
                }
            })
            .collect()
    }
}

/// Starts a recorder for a chat of this app.
#[frb(ignore)]
#[derive(Clone)]
pub(crate) struct Recording {
    catalog: Arc<Catalog>,
    small: bool,
    current: Arc<Mutex<std::sync::Weak<ChatRecorder>>>,
}

impl Recording {
    /// `me`: `(user id, login)` of the signed-in user. A chat without a
    /// history is still a chat: a failure is logged.
    pub(crate) fn start(&self, me: Option<(String, String)>) -> Option<Arc<ChatRecorder>> {
        let me = me.map_or_else(Me::default, |(id, login)| Me { id, login });
        match self.catalog.record_chat(me, self.small) {
            Ok(r) => {
                let r = Arc::new(r);
                *lock(&self.current) = Arc::downgrade(&r);
                Some(r)
            }
            Err(e) => {
                tracing::warn!(error = %e, "chat is not recorded");
                None
            }
        }
    }
}

/// Hands what a session shows to `recorder`.
pub(crate) fn tap(recorder: Arc<ChatRecorder>) -> tc::ChatTap {
    Arc::new(move |seen| match seen {
        tc::Tapped::Line(m) => {
            if let Some(line) = history_line(m) {
                recorder.line(line);
            }
        }
        tc::Tapped::Event(e) => {
            if let Some(what) = moderation(e) {
                recorder.moderated(what);
            }
        }
    })
}

/// A chat message as a line of the history; `None` for what Twitch says
/// itself.
pub(crate) fn history_line(m: &tc::ChatMessage) -> Option<Line> {
    if m.notice.is_some() || m.id.is_empty() {
        return None;
    }
    let reply = m.reply.clone().unwrap_or_default();
    Some(Line {
        message_id: m.id.clone(),
        channel_id: m.channel.id.clone(),
        channel: m.channel.login.clone(),
        author_id: m.user.id.clone(),
        author: m.user.login.clone(),
        author_name: m.user.display_name.clone(),
        ts_ms: m.ts_ms,
        text: m.text.clone(),
        emotes: m
            .emotes
            .iter()
            .map(|e| format!("{}:{}-{}", e.id, e.start, e.end))
            .collect::<Vec<_>>()
            .join(","),
        action: m.is_action,
        reply_id: reply.parent_message_id,
        reply_thread: reply.thread_message_id.unwrap_or_default(),
        reply_user_id: reply.parent_user_id,
        reply_user: reply.parent_user_login,
        reply_name: reply.parent_display_name,
        reply_text: reply.parent_body,
        ..Line::default()
    })
}

/// The ranges [`history_line`] wrote. An id may have a `:` of its own.
fn emotes(text: &str) -> Vec<tc::EmoteRange> {
    text.split(',')
        .filter_map(|e| {
            let (id, range) = e.rsplit_once(':')?;
            let (start, end) = range.split_once('-')?;
            Some(tc::EmoteRange {
                id: id.to_owned(),
                start: start.parse().ok()?,
                end: end.parse().ok()?,
            })
        })
        .collect()
}

fn moderation(e: &tc::ChatEvent) -> Option<Moderation> {
    Some(match e {
        tc::ChatEvent::MessageDeleted { message_id, .. } => Moderation::Message {
            message_id: message_id.clone(),
        },
        tc::ChatEvent::UserCleared {
            channel,
            user_login,
            ..
        } => Moderation::Person {
            channel: channel.login.clone(),
            login: user_login.clone(),
        },
        tc::ChatEvent::ChatCleared { channel } => Moderation::Channel {
            channel: channel.login.clone(),
        },
        _ => return None,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn now_ms() -> i64 {
        i64::try_from(pa_sync::hlc::system_ms()).unwrap()
    }

    fn options(dir: &std::path::Path) -> CoreChatOptions {
        CoreChatOptions {
            cache_dir: dir.to_string_lossy().into_owned(),
            device_pixel_ratio: 1.0,
            dark: true,
            animate: false,
            flush_ms: 0,
            third_party_emotes: false,
        }
    }

    fn message(id: &str, login: &str, text: &str) -> tc::ChatMessage {
        tc::ChatMessage {
            id: id.into(),
            ts_ms: now_ms(),
            channel: tc::ChannelRef {
                id: "2001".into(),
                login: "test_channel".into(),
            },
            user: tc::ChatUser {
                id: format!("id_{login}"),
                login: login.into(),
                display_name: login.into(),
                ..tc::ChatUser::default()
            },
            text: text.into(),
            ..tc::ChatMessage::default()
        }
    }

    #[test]
    fn a_chat_reaches_the_lists_of_the_app() {
        let dir = tempfile::tempdir().unwrap();
        let catalog = Arc::new(Catalog::open(dir.path().join("library.db")).unwrap());
        let h = CoreChatHistory::of(catalog, true, options(dir.path()));
        let r = h
            .recording()
            .start(Some(("id_test_me".into(), "test_me".into())))
            .unwrap();
        let tap = tap(Arc::clone(&r));
        let asked = tc::ChatMessage {
            emotes: vec![tc::EmoteRange {
                id: "emotesv2_a:b".into(),
                start: 9,
                end: 14,
            }],
            ..message("a", "viewer_one", "@test_me Kappa привіт")
        };
        tap(tc::Tapped::Line(&asked));
        tap(tc::Tapped::Line(&message("b", "viewer_two", "crowd words")));
        tap(tc::Tapped::Line(&tc::ChatMessage {
            reply: Some(tc::ReplyInfo {
                parent_message_id: "a".into(),
                parent_user_id: "id_viewer_one".into(),
                parent_user_login: "viewer_one".into(),
                parent_display_name: "viewer_one".into(),
                parent_body: asked.text.clone(),
                ..tc::ReplyInfo::default()
            }),
            ..message("c", "test_me", "hello there")
        }));
        tap(tc::Tapped::Line(&message(
            "d",
            "viewer_one",
            "@test_me rude",
        )));
        tap(tc::Tapped::Event(&tc::ChatEvent::MessageDeleted {
            channel: asked.channel.clone(),
            message_id: "d".into(),
            user_login: None,
        }));
        r.flush();

        let person = h
            .person(String::new(), "@Viewer_One".into())
            .unwrap()
            .unwrap();
        assert_eq!(person.lines, 3);
        assert_eq!((person.last_text.as_str(), person.last_own), ("", false));
        let talk = h.talk(person.id, None, 10).unwrap();
        let ids: Vec<&str> = talk.iter().map(|l| l.id.as_str()).collect();
        assert_eq!(ids, ["d", "c", "a"]);
        assert!(talk[0].deleted && talk[0].fragments.is_empty());
        assert!(talk[1].own && talk[1].reply_id.as_deref() == Some("a"));
        let texts: Vec<&str> = talk[2].fragments.iter().map(|f| f.text.as_str()).collect();
        assert_eq!(texts, ["@test_me ", "Kappa", " привіт"]);
        assert!(talk[2].fragments[1].emote_key.is_some());
        assert_eq!(
            h.talk(person.id, Some(talk[1].cursor), 10).unwrap().len(),
            1
        );

        let none = CoreHistoryFilter::default;
        assert_eq!(h.search("ПРИВ".into(), none(), 10).unwrap()[0].id, "a");
        assert!(h.search("crowd".into(), none(), 10).unwrap().is_empty());
        assert_eq!(
            h.search_recent("crowd".into(), none(), 10).unwrap()[0].id,
            "b"
        );
        let revision = h.revision();
        h.forget(
            CoreForgetScope::Person,
            "id_viewer_one".into(),
            "viewer_one".into(),
            false,
            None,
        )
        .unwrap();
        assert!(h.revision() > revision);
        assert!(h.people(String::new(), 10).unwrap().is_empty());
        let s = h.status().unwrap();
        assert_eq!((s.keep, s.sync, s.recent_mb, s.lines), (true, None, 256, 0));
        assert_eq!(s.record_error, None);
        assert!(!s.cloud.enabled && !s.folder.enabled);
        assert_eq!(h.account_lines("id_test_me".into()).unwrap(), 0);
    }

    #[test]
    fn what_twitch_says_itself_is_no_line() {
        let mut m = message("a", "viewer_one", "hi");
        assert!(history_line(&m).is_some());
        m.notice = Some(tc::SystemNotice {
            kind: tc::NoticeKind::Sub,
            system_text: "subscribed".into(),
            params: std::collections::BTreeMap::default(),
        });
        assert!(history_line(&m).is_none());
    }
}
