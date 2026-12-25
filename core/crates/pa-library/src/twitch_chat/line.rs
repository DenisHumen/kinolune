// SPDX-License-Identifier: MPL-2.0
//! One line of chat, what the user deleted, and how two versions of either
//! meet. Pure code: no database here.

use pa_recognition::title::normalize::fold;
use serde::{Deserialize, Serialize};

/// `until_ms` of a [`Forget`] without an end: «do not keep the messages of
/// this person».
pub const FOREVER_MS: i64 = 253_402_300_799_000;
/// Longest text kept of one line, in characters. Twitch allows 500.
pub const MAX_TEXT: usize = 2000;

/// One line of chat as it is stored and synced. Empty strings are «not
/// known».
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct Line {
    /// Twitch's message id: the key, together with the profile.
    #[serde(rename = "i")]
    pub message_id: String,
    /// Twitch id of the account the line was seen with.
    #[serde(rename = "a", skip_serializing_if = "String::is_empty")]
    pub account: String,
    #[serde(rename = "ci", skip_serializing_if = "String::is_empty")]
    pub channel_id: String,
    /// Login of the channel.
    #[serde(rename = "c", skip_serializing_if = "String::is_empty")]
    pub channel: String,
    #[serde(rename = "ui", skip_serializing_if = "String::is_empty")]
    pub author_id: String,
    /// Login of the author.
    #[serde(rename = "u", skip_serializing_if = "String::is_empty")]
    pub author: String,
    #[serde(rename = "n", skip_serializing_if = "String::is_empty")]
    pub author_name: String,
    #[serde(rename = "t")]
    pub ts_ms: i64,
    #[serde(rename = "m", skip_serializing_if = "String::is_empty")]
    pub text: String,
    /// Emotes of the text: `id:start-end` in characters, comma separated.
    #[serde(rename = "e", skip_serializing_if = "String::is_empty")]
    pub emotes: String,
    /// `/me`.
    #[serde(rename = "me", skip_serializing_if = "is_false")]
    pub action: bool,
    /// A moderator deleted it: no text.
    #[serde(rename = "d", skip_serializing_if = "is_false")]
    pub deleted: bool,
    #[serde(rename = "r", skip_serializing_if = "String::is_empty")]
    pub reply_id: String,
    /// The first message of the thread.
    #[serde(rename = "rt", skip_serializing_if = "String::is_empty")]
    pub reply_thread: String,
    #[serde(rename = "ri", skip_serializing_if = "String::is_empty")]
    pub reply_user_id: String,
    #[serde(rename = "ru", skip_serializing_if = "String::is_empty")]
    pub reply_user: String,
    #[serde(rename = "rn", skip_serializing_if = "String::is_empty")]
    pub reply_name: String,
    /// The quote of the answered line.
    #[serde(rename = "rm", skip_serializing_if = "String::is_empty")]
    pub reply_text: String,
    /// A moderator deleted the answered line: no quote, whoever brings one.
    #[serde(rename = "rd", skip_serializing_if = "is_false")]
    pub quote_deleted: bool,
    #[serde(rename = "v", skip_serializing_if = "String::is_empty")]
    pub vod_id: String,
    #[serde(rename = "vo", skip_serializing_if = "is_zero")]
    pub vod_offset_ms: i64,
}

#[allow(clippy::trivially_copy_pass_by_ref)] // serde's signature
fn is_false(b: &bool) -> bool {
    !*b
}

#[allow(clippy::trivially_copy_pass_by_ref)] // serde's signature
fn is_zero(n: &i64) -> bool {
    *n == 0
}

/// The user, as the chat knows them.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Me {
    /// Twitch id; empty: signed out, nothing is a conversation.
    pub id: String,
    pub login: String,
}

impl Line {
    /// Whether the account the line belongs to wrote it.
    pub fn is_own(&self) -> bool {
        !self.account.is_empty() && self.author_id == self.account
    }

    /// Whether the line concerns `me`: written by them, an answer to them,
    /// in a thread they started (`own` knows their message ids), or with
    /// their `@login`.
    pub fn concerns(&self, me: &Me, own: impl Fn(&str) -> bool) -> bool {
        if me.id.is_empty() {
            return false;
        }
        let login = me.login.to_lowercase();
        self.author_id == me.id
            || self.reply_user_id == me.id
            || (!login.is_empty()
                && (self.reply_user.to_lowercase() == login
                    || mentions(&self.text).any(|m| m == login)))
            || (!self.reply_thread.is_empty() && own(&self.reply_thread))
    }

    /// The same line as a moderator left it.
    pub(super) fn without_text(&self) -> Self {
        Self {
            deleted: true,
            text: String::new(),
            emotes: String::new(),
            reply_text: String::new(),
            quote_deleted: false,
            ..self.clone()
        }
    }

    /// The same line without the quote of a line a moderator deleted.
    pub(super) fn without_quote(&self) -> Self {
        Self {
            quote_deleted: true,
            reply_text: String::new(),
            ..self.clone()
        }
    }

    /// Whether this version keeps less of the text than `other` because of
    /// a moderator.
    pub(super) fn is_stricter_than(&self, other: &Self) -> bool {
        (self.deleted && !other.deleted) || (self.quote_deleted && !other.quote_deleted)
    }

    /// The least upper bound of two versions of one message: the same
    /// whatever the order. «Deleted» wins over any text.
    pub(super) fn join(&self, other: &Self) -> Self {
        fn most(a: &str, b: &str) -> String {
            a.max(b).to_owned()
        }
        let (vod_id, vod_offset_ms) =
            (&self.vod_id, self.vod_offset_ms).max((&other.vod_id, other.vod_offset_ms));
        let joined = Self {
            message_id: self.message_id.clone(),
            account: most(&self.account, &other.account),
            channel_id: most(&self.channel_id, &other.channel_id),
            channel: most(&self.channel, &other.channel),
            author_id: most(&self.author_id, &other.author_id),
            author: most(&self.author, &other.author),
            author_name: most(&self.author_name, &other.author_name),
            ts_ms: self.ts_ms.min(other.ts_ms),
            text: most(&self.text, &other.text),
            emotes: most(&self.emotes, &other.emotes),
            action: self.action || other.action,
            deleted: self.deleted || other.deleted,
            reply_id: most(&self.reply_id, &other.reply_id),
            reply_thread: most(&self.reply_thread, &other.reply_thread),
            reply_user_id: most(&self.reply_user_id, &other.reply_user_id),
            reply_user: most(&self.reply_user, &other.reply_user),
            reply_name: most(&self.reply_name, &other.reply_name),
            reply_text: if self.quote_deleted || other.quote_deleted {
                String::new()
            } else {
                most(&self.reply_text, &other.reply_text)
            },
            quote_deleted: self.quote_deleted || other.quote_deleted,
            vod_id: vod_id.clone(),
            vod_offset_ms,
        };
        if joined.deleted {
            joined.without_text()
        } else {
            joined
        }
    }

    /// The form that is stored: logins in lower case, no text of a deleted
    /// line, bounded lengths. `None`: not a line that can be kept.
    pub(super) fn normalized(&self) -> Option<Self> {
        if self.message_id.is_empty()
            || self.message_id.len() > 128
            || !(1..=FOREVER_MS).contains(&self.ts_ms)
        {
            return None;
        }
        let mut l = if self.deleted {
            self.without_text()
        } else {
            self.clone()
        };
        if l.quote_deleted {
            l.reply_text.clear();
        }
        l.vod_offset_ms = l.vod_offset_ms.max(0);
        for login in [&mut l.channel, &mut l.author, &mut l.reply_user] {
            *login = login.to_lowercase();
        }
        for text in [
            &mut l.text,
            &mut l.reply_text,
            &mut l.emotes,
            &mut l.author_name,
            &mut l.reply_name,
        ] {
            if let Some((at, _)) = text.char_indices().nth(MAX_TEXT) {
                text.truncate(at);
            }
        }
        Some(l)
    }

    /// Who the user talks with in this line, `(id, login, name)`: the author
    /// of a line of others; the answered one and everybody mentioned in an
    /// own line.
    pub(super) fn peers(&self) -> Vec<(String, String, String)> {
        if !self.is_own() {
            return if self.author.is_empty() {
                Vec::new()
            } else {
                vec![(
                    self.author_id.clone(),
                    self.author.clone(),
                    self.author_name.clone(),
                )]
            };
        }
        let mut out: Vec<(String, String, String)> = Vec::new();
        if !self.reply_user.is_empty() && self.reply_user_id != self.account {
            out.push((
                self.reply_user_id.clone(),
                self.reply_user.clone(),
                self.reply_name.clone(),
            ));
        }
        for login in mentions(&self.text) {
            if login != self.author && !out.iter().any(|(_, l, _)| *l == login) {
                out.push((String::new(), login, String::new()));
            }
        }
        out
    }
}

/// The logins mentioned with `@` in `text`, in lower case.
pub fn mentions(text: &str) -> impl Iterator<Item = String> + '_ {
    text.split_whitespace().filter_map(|word| {
        let login: String = word
            .trim_start_matches(|c: char| !c.is_alphanumeric() && c != '@' && c != '_')
            .strip_prefix('@')?
            .chars()
            .take_while(|c| c.is_ascii_alphanumeric() || *c == '_')
            .collect();
        (!login.is_empty()).then(|| login.to_lowercase())
    })
}

/// `text` as it is indexed and searched: case, diacritics and `ё` folded;
/// `_` stays a part of its word (`my_nick`, `chan_Hype` are one word).
///
/// ```
/// use pa_library::twitch_chat::fold_words;
/// assert_eq!(fold_words("@Test_Nick, ещё КАФÉ!"), "test_nick еще кафé".replace('é', "e"));
/// ```
pub fn fold_words(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for word in text.split_whitespace() {
        let start = out.len();
        for (i, part) in word.split('_').enumerate() {
            if i > 0 {
                out.push('_');
            }
            out.push_str(&fold(part));
        }
        if out.len() > start {
            out.push(' ');
        }
    }
    out.truncate(out.trim_end().len());
    out
}

/// What a [`Forget`] is about.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Scope {
    /// Every line of the profile.
    All,
    /// Lines seen with one Twitch account (signing out).
    Account,
    /// Lines of one channel.
    Channel,
    /// The conversation with one person.
    Person,
    /// One message.
    Message,
}

impl Scope {
    const EACH: [Self; 5] = [
        Self::All,
        Self::Account,
        Self::Channel,
        Self::Person,
        Self::Message,
    ];

    /// The name in the database and in the files.
    pub fn as_str(self) -> &'static str {
        match self {
            Self::All => "all",
            Self::Account => "account",
            Self::Channel => "channel",
            Self::Person => "person",
            Self::Message => "message",
        }
    }

    /// The scope with this name.
    pub fn parse(s: &str) -> Option<Self> {
        Self::EACH.into_iter().find(|v| v.as_str() == s)
    }
}

/// The user deleted lines, up to a moment. A matching line is removed and
/// refused from then on, wherever it comes from.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Forget {
    #[serde(rename = "s")]
    pub scope: Scope,
    /// Twitch id of the account, channel, person or message; `@login` when
    /// only the login is known; empty for [`Scope::All`].
    #[serde(rename = "k", default)]
    pub key: String,
    /// Login of the person or channel.
    #[serde(rename = "l", default, skip_serializing_if = "String::is_empty")]
    pub login: String,
    /// Lines up to this time (Unix ms); [`FOREVER_MS`]: also future ones.
    #[serde(rename = "t")]
    pub until_ms: i64,
    /// When the user did it: of two for one key the later stands.
    #[serde(rename = "w")]
    pub at_ms: i64,
}

impl Forget {
    /// `scope` with this Twitch `id` (or only a `login`), up to `now_ms`.
    pub fn new(scope: Scope, id: &str, login: &str, now_ms: i64) -> Self {
        let login = login.trim_start_matches('@').to_lowercase();
        let key = match scope {
            Scope::All => String::new(),
            Scope::Channel | Scope::Person if id.is_empty() => format!("@{login}"),
            _ => id.to_owned(),
        };
        Self {
            scope,
            key,
            login,
            until_ms: now_ms,
            at_ms: now_ms,
        }
    }

    /// Everything of the profile up to `now_ms`.
    pub fn all(now_ms: i64) -> Self {
        Self::new(Scope::All, "", "", now_ms)
    }

    /// The same without an end: later lines are not kept either.
    #[must_use]
    pub fn forever(mut self) -> Self {
        self.until_ms = FOREVER_MS;
        self
    }

    pub(super) fn valid(&self) -> bool {
        self.scope == Scope::All || !self.key.trim_start_matches('@').is_empty()
    }

    /// Whether the forgotten person or channel is this one; either side may
    /// know the login only.
    pub(super) fn names(&self, id: &str, login: &str) -> bool {
        (!id.is_empty() && id == self.key)
            || (!login.is_empty()
                && login == self.login
                && (id.is_empty() || self.key.starts_with('@')))
    }

    /// Whether `line` goes with it. A message is one message: its time does
    /// not matter, and the clock of the device may be wrong.
    pub fn matches(&self, line: &Line) -> bool {
        (line.ts_ms <= self.until_ms || self.scope == Scope::Message)
            && match self.scope {
                Scope::All => true,
                Scope::Account => line.account == self.key,
                Scope::Channel => self.names(&line.channel_id, &line.channel),
                Scope::Person => {
                    self.names(&line.author_id, &line.author)
                        || line
                            .peers()
                            .iter()
                            .any(|(id, login, _)| self.names(id, login))
                }
                Scope::Message => line.message_id == self.key,
            }
    }

    /// Whether the quote in `line` is of a forgotten line. When the answered
    /// line was written is not known, only that it is older than the answer.
    fn matches_quote(&self, line: &Line) -> bool {
        !line.reply_text.is_empty()
            && match self.scope {
                Scope::Person => {
                    line.ts_ms <= self.until_ms && self.names(&line.reply_user_id, &line.reply_user)
                }
                Scope::Message => line.reply_id == self.key,
                _ => false,
            }
    }

    /// Whether `other` adds nothing to this one.
    pub(super) fn covers(&self, other: &Self) -> bool {
        self.scope == Scope::All && other.scope != Scope::All && other.until_ms <= self.until_ms
    }
}

/// `line` after `forgets`: `None` when it is gone, else possibly without
/// its quote.
pub fn scrub(line: &Line, forgets: &[Forget]) -> Option<Line> {
    if forgets.iter().any(|f| f.matches(line)) {
        return None;
    }
    let mut out = line.clone();
    if forgets.iter().any(|f| f.matches_quote(line)) {
        out.reply_text.clear();
    }
    Some(out)
}

/// What a moderator did.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Moderation {
    /// One message was deleted.
    Message { message_id: String },
    /// A person was timed out or banned in a channel: their messages of the
    /// last [`MODERATION_MS`](super::MODERATION_MS) are gone.
    Person { channel: String, login: String },
    /// The chat of a channel was cleared.
    Channel { channel: String },
}
