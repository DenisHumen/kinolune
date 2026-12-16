// SPDX-License-Identifier: MPL-2.0
//! Twitch chat next to the picture on Apple TV (TV-012), read only.
//!
//! - [`TwitchChat`]: the live chat of a channel over anonymous IRC (no
//!   sign-in; `pa-twitch-chat`), in batches to a [`TwitchChatListener`];
//!   a made-up chat for UI tests.
//! - [`TwitchVideoChat`]: the chat of a recording at a place of it, only in
//!   full builds while the signed config allows `twitch.chat_replay`.
//!
//! Emotes arrive as URLs of still images: the app caches pictures itself.

use std::sync::{Arc, Mutex, PoisonError};

use pa_twitch_chat as tc;

use crate::{TwitchError, TwitchService};

/// A piece of a message: text, or an emote with its picture.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TwitchChatPart {
    /// Text, or the code of the emote.
    pub text: String,
    pub emote_url: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TwitchChatLine {
    pub id: String,
    pub user_id: String,
    pub name: String,
    /// `#RRGGBB` chosen by the user.
    pub color: Option<String>,
    pub parts: Vec<TwitchChatPart>,
    /// Text of Twitch above the message: a subscription, a raid.
    pub notice: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum TwitchChatEvent {
    Line {
        line: TwitchChatLine,
    },
    /// A moderator removed a message.
    Removed {
        id: String,
    },
    /// A moderator removed everything of a user.
    UserRemoved {
        user_id: String,
    },
    Cleared,
    /// The chat is joined, or it is being connected again.
    Connected {
        connected: bool,
    },
}

/// Receives the chat on a core thread: return fast.
#[uniffi::export(with_foreign)]
pub trait TwitchChatListener: Send + Sync {
    fn on_events(&self, events: Vec<TwitchChatEvent>);
}

/// Still emotes for a dark background at the size of a TV line.
fn prefs() -> tc::ImagePrefs {
    tc::ImagePrefs {
        scale: tc::Scale::for_ratio(2.0),
        theme: tc::Theme::Dark,
        animate: false,
    }
}

fn line(l: tc::ChatLine) -> TwitchChatLine {
    let prefs = prefs();
    let m = *l.message;
    let parts = l.rendered.fragments.into_iter().map(|f| match f {
        tc::Fragment::Text(text) => TwitchChatPart {
            text,
            emote_url: None,
        },
        tc::Fragment::Emote { asset, code, .. } => TwitchChatPart {
            text: code,
            emote_url: Some(tc::ImageRequest::emote(&asset, &prefs).url)
                .filter(|u| u.starts_with("https://")),
        },
    });
    TwitchChatLine {
        id: m.id,
        user_id: m.user.id,
        name: if m.user.display_name.is_empty() {
            m.user.login
        } else {
            m.user.display_name
        },
        color: m.user.color,
        parts: parts.collect(),
        notice: m.notice.map(|n| n.system_text).filter(|t| !t.is_empty()),
    }
}

fn event(e: tc::SessionEvent) -> Option<TwitchChatEvent> {
    use TwitchChatEvent as E;
    Some(match e {
        tc::SessionEvent::Line(l) => E::Line { line: line(l) },
        tc::SessionEvent::Event(e) => match e {
            tc::ChatEvent::MessageDeleted { message_id, .. } => E::Removed { id: message_id },
            tc::ChatEvent::UserCleared { user_id, .. } => E::UserRemoved { user_id },
            tc::ChatEvent::ChatCleared { .. } => E::Cleared,
            tc::ChatEvent::Status(s) => match s {
                tc::SourceStatus::Joined(_) => E::Connected { connected: true },
                tc::SourceStatus::Connected => return None,
                _ => E::Connected { connected: false },
            },
            _ => return None,
        },
        _ => return None,
    })
}

/// A live chat. [`leave`](Self::leave) it (or drop it) with the player.
#[derive(uniffi::Object)]
pub struct TwitchChat {
    session: Mutex<Option<tc::ChatSession>>,
}

impl TwitchChat {
    fn start<F>(make: F, listener: Arc<dyn TwitchChatListener>) -> Result<Arc<Self>, TwitchError>
    where
        F: FnOnce() -> Result<Box<dyn tc::ChatSource>, tc::ChatError> + Send + 'static,
    {
        let config = tc::SessionConfig {
            prefs: prefs(),
            ..tc::SessionConfig::default()
        };
        let emit = move |batch: Vec<tc::SessionEvent>| {
            let events: Vec<_> = batch.into_iter().filter_map(event).collect();
            if !events.is_empty() {
                listener.on_events(events);
            }
            true
        };
        let session = tc::ChatSession::start_filtered(
            make,
            Arc::new(tc::ChannelAssets::cdn_only()),
            None,
            config,
            Arc::new(tc::ChatFilters::default()),
            emit,
        );
        Ok(Arc::new(Self {
            session: Mutex::new(Some(session.map_err(|e| TwitchError::Failed {
                details: e.to_string(),
            })?)),
        }))
    }
}

#[uniffi::export]
impl TwitchChat {
    /// Joins the chat of `login`.
    #[uniffi::constructor]
    pub fn join(
        login: String,
        listener: Arc<dyn TwitchChatListener>,
    ) -> Result<Arc<Self>, TwitchError> {
        let login = tc::normalise_login(&login).map_err(|e| TwitchError::Failed {
            details: e.to_string(),
        })?;
        Self::start(
            move || {
                let source = tc::IrcChatSource::connect(tc::IrcConfig::new([login]))?;
                Ok(Box::new(source) as Box<dyn tc::ChatSource>)
            },
            listener,
        )
    }

    /// A made-up chat (UI tests, previews). Never touches the network.
    #[uniffi::constructor]
    pub fn demo(
        rate_per_second: u32,
        listener: Arc<dyn TwitchChatListener>,
    ) -> Result<Arc<Self>, TwitchError> {
        let rate = rate_per_second.max(1);
        Self::start(
            move || {
                let source = tc::SyntheticChatSource::new(rate, 0x5EED);
                Ok(Box::new(source) as Box<dyn tc::ChatSource>)
            },
            listener,
        )
    }

    /// Ends the chat. Not `close`: the Kotlin class has its own.
    pub fn leave(&self) {
        self.session
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .take();
    }
}

/// A chat line of a recording and when it was said.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TwitchTimedLine {
    pub at_ms: u64,
    pub line: TwitchChatLine,
}

/// The chat of a recording.
#[derive(uniffi::Object)]
pub struct TwitchVideoChat {
    #[cfg(pa_twitch_extras)]
    replay: pa_twitch::chat_replay::OnlineReplay,
    #[cfg(pa_twitch_extras)]
    rt: tokio::runtime::Runtime,
}

#[cfg(pa_twitch_extras)]
fn comment_line(c: &pa_twitch::chat_replay::Comment) -> TwitchChatLine {
    let plain = |text: &str| TwitchChatPart {
        text: text.to_owned(),
        emote_url: None,
    };
    let mut parts: Vec<TwitchChatPart> = c
        .message
        .fragments
        .iter()
        .map(|f| match &f.emoticon {
            Some(e) if !e.emoticon_id.is_empty() => TwitchChatPart {
                text: f.text.clone(),
                emote_url: Some(format!(
                    "https://static-cdn.jtvnw.net/emoticons/v2/{}/static/dark/2.0",
                    e.emoticon_id
                )),
            },
            _ => plain(&f.text),
        })
        .collect();
    if parts.is_empty() {
        parts.push(plain(&c.message.body));
    }
    TwitchChatLine {
        id: c.id.clone(),
        user_id: c.commenter.id.clone(),
        name: if c.commenter.display_name.is_empty() {
            c.commenter.name.clone()
        } else {
            c.commenter.display_name.clone()
        },
        color: c.message.user_color.clone().filter(|s| !s.is_empty()),
        parts,
        notice: None,
    }
}

#[uniffi::export]
impl TwitchVideoChat {
    /// The chat of `video_id`. [`TwitchError::Unavailable`] in store builds
    /// and while the config keeps it off. No network yet.
    #[uniffi::constructor]
    pub fn open(service: Arc<TwitchService>, video_id: String) -> Result<Arc<Self>, TwitchError> {
        #[cfg(pa_twitch_extras)]
        {
            use pa_twitch::chat_replay::{ChatReplayGql, OnlineReplay};

            let (config, context) = service.config_in_use();
            let gql = ChatReplayGql::resolve(&config, &context);
            let replay = OnlineReplay::new(&gql, &video_id, service.transport()).map_err(|e| {
                TwitchError::Unavailable {
                    code: e.code().to_owned(),
                    details: e.to_string(),
                }
            })?;
            let rt = tokio::runtime::Builder::new_current_thread()
                .enable_all()
                .build()
                .map_err(|e| TwitchError::Failed {
                    details: e.to_string(),
                })?;
            Ok(Arc::new(Self { replay, rt }))
        }
        #[cfg(not(pa_twitch_extras))]
        {
            let _ = (service, video_id);
            Err(TwitchError::Unavailable {
                code: "store_build".into(),
                details: "the chat of recordings is not in this build".into(),
            })
        }
    }

    /// The lines said in the `window_ms` before `at_ms`, oldest first.
    /// Fetches the pages that are missing; blocks on the network.
    pub fn lines(&self, at_ms: u64, window_ms: u64) -> Result<Vec<TwitchTimedLine>, TwitchError> {
        #[cfg(pa_twitch_extras)]
        {
            self.rt
                .block_on(self.replay.ensure(at_ms))
                .map_err(|e| TwitchError::Network {
                    details: e.to_string(),
                })?;
            let from = at_ms.saturating_sub(window_ms);
            Ok(self.replay.with_timeline(|t| {
                t.items()[..t.count_until(at_ms)]
                    .iter()
                    .rev()
                    .take_while(|c| c.at_ms >= from)
                    .map(|c| TwitchTimedLine {
                        at_ms: c.at_ms,
                        line: comment_line(&c.comment),
                    })
                    .collect::<Vec<_>>()
                    .into_iter()
                    .rev()
                    .collect()
            }))
        }
        #[cfg(not(pa_twitch_extras))]
        {
            let _ = (at_ms, window_ms);
            Ok(Vec::new())
        }
    }
}
