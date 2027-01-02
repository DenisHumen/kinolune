// SPDX-License-Identifier: MPL-2.0
//! Sync operations: what one device tells the others.
//!
//! Every user change becomes an [`Op`]: a unique [`OpId`] (UUIDv7), the
//! [`Hlc`] timestamp of the change and an [`OpBody`]. Ops carry only stable
//! ids (`profiles.sync_id`, [`MediaKey`], external refs), never local row ids,
//! paths of files or secrets in clear text (ADR-0004, docs/research/04
//! §1.8); a secret travels only in the E2E container of [`crate::seal`].

use std::fmt;
use std::str::FromStr;

use pa_model::{MediaKey, MediaKind};
use serde::{Deserialize, Deserializer, Serialize, Serializer};
use uuid::Uuid;

use crate::Error;
use crate::hlc::Hlc;

/// Maximum length of an id or key inside an op (profile, ref, setting key).
pub const MAX_REF_LEN: usize = 256;

/// Maximum rating value (ratings are `0..=10`).
pub const MAX_RATING: u8 = 10;

/// Unique id of an operation: a UUIDv7, so ids also sort by creation time.
/// Receivers deduplicate by it.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct OpId(pub Uuid);

impl OpId {
    /// A fresh UUIDv7 from the system clock and a random tail.
    pub fn new_v7() -> Self {
        Self(Uuid::now_v7())
    }
}

impl fmt::Display for OpId {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        self.0.hyphenated().fmt(f)
    }
}

impl FromStr for OpId {
    type Err = Error;

    fn from_str(s: &str) -> Result<Self, Error> {
        Uuid::try_parse(s)
            .map(Self)
            .map_err(|_| Error::Invalid("op id"))
    }
}

impl Serialize for OpId {
    fn serialize<S: Serializer>(&self, s: S) -> Result<S::Ok, S::Error> {
        s.collect_str(self)
    }
}

impl<'de> Deserialize<'de> for OpId {
    fn deserialize<D: Deserializer<'de>>(d: D) -> Result<Self, D::Error> {
        String::deserialize(d)?
            .parse()
            .map_err(serde::de::Error::custom)
    }
}

/// One operation. Wire form (JSON):
/// `{"op_id":"…","hlc":{…},"op":"progress.upsert","profile":"default",…}`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Op {
    pub op_id: OpId,
    pub hlc: Hlc,
    /// Other keys of the item a progress op is about (SYNC-004,
    /// [`crate::matching`]): provider ids, `file:` and `ed2k:` keys the
    /// sender knows for it. Text, so keys of newer kinds do not fail the
    /// op on older peers; receivers read them with
    /// [`crate::matching::parse_aliases`]. Optional: absent on old senders.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub aliases: Vec<String>,
    #[serde(flatten)]
    pub body: OpBody,
}

impl Op {
    /// The aliases this build understands (at most
    /// [`crate::matching::MAX_ALIASES`]).
    pub fn alias_keys(&self) -> Vec<MediaKey> {
        crate::matching::parse_aliases(&self.aliases)
    }
}

/// What changed. Each variant writes one last-writer-wins register (see
/// [`crate::SyncState`]); `profile` is `profiles.sync_id`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "op")]
pub enum OpBody {
    /// Playback position of an item. Never changes "watched".
    #[serde(rename = "progress.upsert")]
    ProgressUpsert {
        profile: String,
        key: MediaKey,
        kind: MediaKind,
        position_ms: u64,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        duration_ms: Option<u64>,
    },
    /// Mark an item watched.
    #[serde(rename = "watched")]
    Watched { profile: String, key: MediaKey },
    /// Explicitly clear "watched"; wins only if newer than the last mark.
    #[serde(rename = "unwatch")]
    Unwatch { profile: String, key: MediaKey },
    /// Add (`true`) or remove a favorite. `target` is a media key or a stable
    /// work ref such as `tmdb:tv:1399`.
    #[serde(rename = "favorite.set")]
    Favorite {
        profile: String,
        target: String,
        favorite: bool,
    },
    /// Set (`0..=10`) or clear a rating of a media key or work ref.
    #[serde(rename = "rating.set")]
    Rating {
        profile: String,
        target: String,
        rating: Option<u8>,
    },
    /// Create or rename a playlist; `playlist` is a UUID made by its creator.
    #[serde(rename = "playlist.upsert")]
    PlaylistUpsert {
        profile: String,
        playlist: String,
        name: String,
        video: bool,
    },
    /// Delete a playlist (a later upsert with a newer HLC restores it).
    #[serde(rename = "playlist.delete")]
    PlaylistDelete { profile: String, playlist: String },
    /// Replace the item list of a playlist (the list is one register).
    #[serde(rename = "playlist.items")]
    PlaylistItems {
        profile: String,
        playlist: String,
        items: Vec<MediaKey>,
        /// Another key of each of `items`, `""` for none: a device that has
        /// not recognised the file finds it by this (SYNC-029). Optional:
        /// empty when no item has one.
        #[serde(default, skip_serializing_if = "Vec::is_empty")]
        also: Vec<String>,
    },
    /// Set or delete (`rule: None`) a folder rule of META-017. `rule_key`
    /// identifies the folder by a stable ref, `rule` is opaque JSON.
    #[serde(rename = "folder_rule.set")]
    FolderRule {
        rule_key: String,
        rule: Option<String>,
    },
    /// Set or reset (`value: None`) a setting; `value` is JSON text.
    /// Secrets are rejected by [`OpBody::validate`].
    #[serde(rename = "setting.set")]
    Setting { key: String, value: Option<String> },
    /// Follow or unfollow a Twitch channel locally (Twitch favorites).
    #[serde(rename = "twitch_follow.set")]
    TwitchFollow {
        profile: String,
        channel_id: String,
        followed: bool,
    },
    /// Create or change a network source (SYNC-010). `source` is the
    /// source's sync id (`sources.sync_id`), `config` its settings as a JSON
    /// object without credentials. `secret` is the password in the E2E
    /// container ([`crate::seal`]) if the user lets it sync; absent, the
    /// receiver keeps its own password.
    #[serde(rename = "source.upsert")]
    SourceUpsert {
        source: String,
        config: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        secret: Option<String>,
    },
    /// Delete a source (a later upsert with a newer HLC restores it).
    #[serde(rename = "source.delete")]
    SourceDelete {
        source: String,
        /// [`removal_mark`] of the share it was (SUB-043): a device that
        /// has the same share under an id of its own learns that the family
        /// removed it. Absent on older senders, and when only the id goes.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        mark: Option<String>,
    },
    /// Create or change a profile (SYNC-009). `config` is the JSON of
    /// [`crate::profiles::SyncedProfile`] (name, avatar, kid, limits); `pin`
    /// is the Argon2id hash of its PIN in the E2E container of
    /// [`crate::seal`] (context `profile-pin:<sync id>`), absent when there
    /// is no family key: the receiver then keeps its own PIN.
    #[serde(rename = "profile.upsert")]
    ProfileUpsert {
        profile: String,
        config: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        pin: Option<String>,
    },
    /// Delete a profile with its progress, favorites and lists.
    #[serde(rename = "profile.delete")]
    ProfileDelete { profile: String },
    /// Create or rename a user category of LIB-022 (SYNC-013). `category`
    /// is `user_categories.sync_id`; only the main library's categories
    /// sync, never those of a personal library.
    #[serde(rename = "category.upsert")]
    CategoryUpsert {
        profile: String,
        category: String,
        name: String,
    },
    /// Delete a user category (its items stay in the library).
    #[serde(rename = "category.delete")]
    CategoryDelete { profile: String, category: String },
    /// Put an item into a category (`member: true`) or take it out.
    /// `target` is a stable item ref (ADR-0079): a media key such as
    /// `tmdb:movie:603`, `tmdb:episode:…` or `file:…`, or a work ref such as
    /// `tmdb:tv:1399`; the op's `aliases` carry the item's other keys.
    #[serde(rename = "category.item")]
    CategoryItem {
        profile: String,
        category: String,
        target: String,
        member: bool,
    },
    /// Tag an item (`tagged: true`) or take a tag off. Tags are known by
    /// their [`name_key`](pa_library::labels::name_key); `tag` is the
    /// spelling of the sender.
    #[serde(rename = "tag.set")]
    TagSet {
        profile: String,
        tag: String,
        target: String,
        tagged: bool,
    },
    /// A step of a library upload (LIB-028): the durable part of the grey
    /// card on every device. `upload` is the upload id (the `i` of the
    /// ephemeral `up` ticks, [`crate::upload`]); `info` is a JSON object
    /// the apps read (file name, size, kind, the guess before copying, the
    /// source and folder, the sending device's name), without credentials.
    /// Progress itself is never an op.
    #[serde(rename = "upload.event")]
    UploadEvent {
        upload: String,
        phase: UploadPhase,
        info: String,
    },
    /// Twitch sign-in shared by the family's devices (TWI-045,
    /// [`crate::twitch_auth`]): the account and its token pair sealed with
    /// the family key (context `twitch-auth:<profile>:<user_id>`). Never in
    /// clear text: [`OpBody::validate`] refuses a `secret` that is not a
    /// container, and `user_id`/`login` must have the form of Twitch ids.
    #[serde(rename = "twitch_auth.set")]
    TwitchAuthSet {
        profile: String,
        user_id: String,
        login: String,
        secret: String,
    },
    /// "Sign out on all devices": the tombstone of `twitch_auth/<profile>`.
    #[serde(rename = "twitch_auth.clear")]
    TwitchAuthClear { profile: String, user_id: String },
    /// Whether `device` takes the shared Twitch sign-in of `profile`:
    /// `false` after "sign out on this device" (or on it from Devices).
    #[serde(rename = "twitch_auth.device")]
    TwitchAuthDevice {
        profile: String,
        device: String,
        active: bool,
    },
}

/// The durable steps of a library upload (LIB-028).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum UploadPhase {
    /// Dropped and queued: the grey card appears.
    Started,
    /// Recognized before (or after) copying: title, year, poster.
    Recognized,
    /// Copied, checked and renamed: the card turns into the item.
    Done,
    /// Cancelled: the card goes away.
    Cancelled,
    /// A phase of a newer version; kept, never shown.
    #[serde(other)]
    Other,
}

impl UploadPhase {
    /// The upload has ended.
    pub fn is_final(self) -> bool {
        matches!(self, Self::Done | Self::Cancelled)
    }
}

/// Largest `info` of an `upload.event`, in bytes.
pub const MAX_UPLOAD_INFO_LEN: usize = 8 * 1024;

/// Words that mark a setting key as a secret; such settings never sync in
/// clear text (SYNC-010 adds an E2E container for them).
const SECRET_PARTS: [&str; 5] = ["password", "passwd", "secret", "token", "credential"];
/// Whole words (between non-alphanumerics) that mark a secret.
const SECRET_WORDS: [&str; 3] = ["pin", "key", "apikey"];

/// Longest category name, in characters (as `pa_library::labels`).
pub const MAX_CATEGORY_NAME: usize = pa_library::labels::MAX_CATEGORY_NAME;

/// Longest tag, in characters (as `pa_library::labels`).
pub const MAX_TAG_NAME: usize = pa_library::labels::MAX_TAG_NAME;

/// A category sync id: `[0-9a-z-]`, 1–64 characters (the column's check).
fn check_category_id(s: &str) -> Result<(), Error> {
    let ok = (1..=64).contains(&s.len())
        && s.bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-');
    if ok {
        Ok(())
    } else {
        Err(Error::Invalid("category id"))
    }
}

/// A category or tag name: not blank, at most `max` characters, no control
/// characters.
fn check_label_name(s: &str, max: usize, what: &'static str) -> Result<(), Error> {
    if s.trim().is_empty() || s.chars().count() > max || s.chars().any(char::is_control) {
        Err(Error::Invalid(what))
    } else {
        Ok(())
    }
}

/// What a share is called in a `source.delete` (SUB-043): 8 hex digits of a
/// hash of its kind, address and account. The address itself does not go out
/// again when the source is gone.
pub fn removal_mark(kind: &str, uri: &str, username: Option<&str>) -> String {
    use sha2::{Digest as _, Sha256};
    let account = username.unwrap_or_default().trim().to_lowercase();
    let digest = Sha256::new()
        .chain_update(b"kinolune-source-removed-v1\0")
        .chain_update(kind.as_bytes())
        .chain_update([0])
        .chain_update(uri.trim_end_matches('/').as_bytes())
        .chain_update([0])
        .chain_update(account.as_bytes())
        .finalize();
    digest[..4].iter().map(|b| format!("{b:02x}")).collect()
}

fn is_removal_mark(mark: &str) -> bool {
    mark.len() == 8 && mark.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

/// Largest `config` of a `source.upsert`, in bytes.
pub const MAX_SOURCE_CONFIG_LEN: usize = 16 * 1024;

/// True if an object key of a source config names a credential (the
/// config must not carry one; the password goes only into `secret`).
fn is_credential_field(key: &str) -> bool {
    let key = key.to_ascii_lowercase();
    SECRET_PARTS.iter().any(|p| key.contains(p))
}

/// Whether a JSON value has an object key that names a credential.
fn has_credential_field(value: &serde_json::Value) -> bool {
    match value {
        serde_json::Value::Object(map) => map
            .iter()
            .any(|(k, v)| is_credential_field(k) || has_credential_field(v)),
        serde_json::Value::Array(items) => items.iter().any(has_credential_field),
        _ => false,
    }
}

/// True if a setting with this key must not go into a sync op.
pub fn is_secret_setting(key: &str) -> bool {
    let key = key.to_ascii_lowercase();
    SECRET_PARTS.iter().any(|p| key.contains(p))
        || key
            .split(|c: char| !c.is_ascii_alphanumeric())
            .any(|w| SECRET_WORDS.contains(&w))
}

pub(crate) fn check_ref(s: &str, what: &'static str) -> Result<(), Error> {
    if s.is_empty() || s.len() > MAX_REF_LEN || s.chars().any(char::is_control) {
        Err(Error::Invalid(what))
    } else {
        Ok(())
    }
}

fn check_json(s: &str, what: &'static str) -> Result<(), Error> {
    serde_json::from_str::<serde_json::Value>(s)
        .map(|_| ())
        .map_err(|_| Error::Invalid(what))
}

impl OpBody {
    /// The last-writer-wins register this op writes (see
    /// [`crate::SyncState`]): two ops with the same register are ordered by
    /// `(hlc, op_id)` and only the newer one matters. Used to compact the
    /// outbox ([`crate::outbox::compact`]).
    pub fn register(&self) -> String {
        let parts: [&str; 3] = match self {
            Self::ProgressUpsert { profile, key, .. } => {
                return format!("progress\u{1f}{profile}\u{1f}{key}");
            }
            Self::Watched { profile, key } | Self::Unwatch { profile, key } => {
                return format!("watched\u{1f}{profile}\u{1f}{key}");
            }
            Self::Favorite {
                profile, target, ..
            } => ["favorite", profile, target],
            Self::Rating {
                profile, target, ..
            } => ["rating", profile, target],
            Self::PlaylistUpsert {
                profile, playlist, ..
            }
            | Self::PlaylistDelete { profile, playlist } => ["playlist", profile, playlist],
            Self::PlaylistItems {
                profile, playlist, ..
            } => ["playlist_items", profile, playlist],
            Self::FolderRule { rule_key, .. } => ["folder_rule", "", rule_key],
            Self::Setting { key, .. } => ["setting", "", key],
            Self::TwitchFollow {
                profile,
                channel_id,
                ..
            } => ["twitch_follow", profile, channel_id],
            Self::SourceUpsert { source, .. } | Self::SourceDelete { source, .. } => {
                ["source", "", source]
            }
            Self::ProfileUpsert { profile, .. } | Self::ProfileDelete { profile } => {
                ["profile", "", profile]
            }
            Self::CategoryUpsert {
                profile, category, ..
            }
            | Self::CategoryDelete { profile, category } => ["category", profile, category],
            Self::CategoryItem {
                profile,
                category,
                target,
                ..
            } => {
                return format!("category_item\u{1f}{profile}\u{1f}{category}\u{1f}{target}");
            }
            Self::TagSet {
                profile,
                tag,
                target,
                ..
            } => {
                let key = pa_library::labels::name_key(tag);
                return format!("tag\u{1f}{profile}\u{1f}{key}\u{1f}{target}");
            }
            Self::UploadEvent { upload, .. } => ["upload", "", upload],
            Self::TwitchAuthSet { profile, .. } | Self::TwitchAuthClear { profile, .. } => {
                ["twitch_auth", "", profile]
            }
            Self::TwitchAuthDevice {
                profile, device, ..
            } => ["twitch_auth_device", profile, device],
        };
        parts.join("\u{1f}")
    }

    /// Whether the op only clears its register (a deletion, an unset
    /// value, "not a member"): a register that holds it reads the same as
    /// one that does not exist. Such tombstones are dropped once the whole
    /// cluster holds them ([`crate::nodelog::NodeLog::compact`], ADR-0157
    /// §6).
    pub fn is_tombstone(&self) -> bool {
        match self {
            Self::Unwatch { .. }
            | Self::PlaylistDelete { .. }
            | Self::SourceDelete { .. }
            | Self::ProfileDelete { .. }
            | Self::CategoryDelete { .. }
            | Self::TwitchAuthClear { .. } => true,
            Self::Favorite { favorite, .. } => !favorite,
            Self::Rating { rating, .. } => rating.is_none(),
            Self::FolderRule { rule, .. } => rule.is_none(),
            Self::Setting { value, .. } => value.is_none(),
            Self::TwitchFollow { followed, .. } => !followed,
            Self::CategoryItem { member, .. } => !member,
            Self::TagSet { tagged, .. } => !tagged,
            Self::ProgressUpsert { .. }
            | Self::Watched { .. }
            | Self::PlaylistUpsert { .. }
            | Self::PlaylistItems { .. }
            | Self::SourceUpsert { .. }
            | Self::ProfileUpsert { .. }
            | Self::CategoryUpsert { .. }
            | Self::UploadEvent { .. }
            | Self::TwitchAuthSet { .. }
            | Self::TwitchAuthDevice { .. } => false,
        }
    }

    /// Checks ids, ranges and the no-secrets rule. Ops are validated before
    /// they are recorded and when they are received.
    pub fn validate(&self) -> Result<(), Error> {
        match self {
            Self::ProgressUpsert { profile, key, .. }
            | Self::Watched { profile, key }
            | Self::Unwatch { profile, key } => {
                check_ref(profile, "profile")?;
                key.is_valid()
                    .then_some(())
                    .ok_or(Error::Invalid("media key"))
            }
            Self::Favorite {
                profile, target, ..
            } => {
                check_ref(profile, "profile")?;
                check_ref(target, "target")
            }
            Self::Rating {
                profile,
                target,
                rating,
            } => {
                check_ref(profile, "profile")?;
                check_ref(target, "target")?;
                match rating {
                    Some(r) if *r > MAX_RATING => Err(Error::Invalid("rating")),
                    _ => Ok(()),
                }
            }
            Self::PlaylistUpsert {
                profile,
                playlist,
                name,
                ..
            } => {
                check_ref(profile, "profile")?;
                check_ref(playlist, "playlist")?;
                check_ref(name, "playlist name")
            }
            Self::PlaylistDelete { profile, playlist } => {
                check_ref(profile, "profile")?;
                check_ref(playlist, "playlist")
            }
            Self::PlaylistItems {
                profile,
                playlist,
                items,
                also: _,
            } => {
                check_ref(profile, "profile")?;
                check_ref(playlist, "playlist")?;
                items
                    .iter()
                    .all(MediaKey::is_valid)
                    .then_some(())
                    .ok_or(Error::Invalid("media key"))
            }
            Self::FolderRule { rule_key, rule } => {
                check_ref(rule_key, "folder rule key")?;
                rule.as_deref()
                    .map_or(Ok(()), |r| check_json(r, "folder rule"))
            }
            Self::Setting { key, value } => {
                check_ref(key, "setting key")?;
                if is_secret_setting(key) {
                    return Err(Error::Invalid("secret setting"));
                }
                crate::ui_settings::validate(key, value.as_deref())?;
                value
                    .as_deref()
                    .map_or(Ok(()), |v| check_json(v, "setting value"))
            }
            Self::TwitchFollow {
                profile,
                channel_id,
                ..
            } => {
                check_ref(profile, "profile")?;
                check_ref(channel_id, "channel id")
            }
            Self::SourceUpsert {
                source,
                config,
                secret,
            } => {
                check_ref(source, "source id")?;
                if config.len() > MAX_SOURCE_CONFIG_LEN {
                    return Err(Error::Invalid("source config"));
                }
                let value: serde_json::Value =
                    serde_json::from_str(config).map_err(|_| Error::Invalid("source config"))?;
                if !value.is_object() {
                    return Err(Error::Invalid("source config"));
                }
                if has_credential_field(&value) {
                    return Err(Error::Invalid("credential in source config"));
                }
                match secret {
                    Some(s) if !crate::seal::is_sealed(s) => Err(Error::Invalid("sealed secret")),
                    _ => Ok(()),
                }
            }
            Self::SourceDelete { source, mark } => {
                check_ref(source, "source id")?;
                match mark {
                    Some(m) if !is_removal_mark(m) => Err(Error::Invalid("source mark")),
                    _ => Ok(()),
                }
            }
            Self::ProfileUpsert {
                profile,
                config,
                pin,
            } => {
                check_ref(profile, "profile")?;
                if config.len() > MAX_SOURCE_CONFIG_LEN {
                    return Err(Error::Invalid("profile config"));
                }
                let value: serde_json::Value =
                    serde_json::from_str(config).map_err(|_| Error::Invalid("profile config"))?;
                if !value.is_object() || has_credential_field(&value) {
                    return Err(Error::Invalid("profile config"));
                }
                match pin {
                    Some(p) if !crate::seal::is_sealed(p) => Err(Error::Invalid("sealed pin")),
                    _ => Ok(()),
                }
            }
            Self::ProfileDelete { profile } => {
                check_ref(profile, "profile")?;
                if profile == "default" {
                    return Err(Error::Invalid("the default profile is never deleted"));
                }
                Ok(())
            }
            Self::CategoryUpsert {
                profile,
                category,
                name,
            } => {
                check_ref(profile, "profile")?;
                check_category_id(category)?;
                check_label_name(name, MAX_CATEGORY_NAME, "category name")
            }
            Self::CategoryDelete { profile, category } => {
                check_ref(profile, "profile")?;
                check_category_id(category)
            }
            Self::CategoryItem {
                profile,
                category,
                target,
                ..
            } => {
                check_ref(profile, "profile")?;
                check_category_id(category)?;
                check_ref(target, "target")
            }
            Self::TagSet {
                profile,
                tag,
                target,
                ..
            } => {
                check_ref(profile, "profile")?;
                check_label_name(tag, MAX_TAG_NAME, "tag")?;
                check_ref(target, "target")
            }
            Self::UploadEvent { upload, info, .. } => {
                if !crate::upload::is_valid_id(upload) {
                    return Err(Error::Invalid("upload id"));
                }
                if info.len() > MAX_UPLOAD_INFO_LEN {
                    return Err(Error::Invalid("upload info"));
                }
                let value: serde_json::Value =
                    serde_json::from_str(info).map_err(|_| Error::Invalid("upload info"))?;
                if !value.is_object() || has_credential_field(&value) {
                    return Err(Error::Invalid("upload info"));
                }
                Ok(())
            }
            Self::TwitchAuthSet {
                profile,
                user_id,
                login,
                secret,
            } => {
                check_ref(profile, "profile")?;
                crate::twitch_auth::check_account(user_id, login)?;
                if crate::seal::is_sealed(secret) {
                    Ok(())
                } else {
                    Err(Error::Invalid("sealed twitch tokens"))
                }
            }
            Self::TwitchAuthClear { profile, user_id } => {
                check_ref(profile, "profile")?;
                crate::twitch_auth::check_user_id(user_id)
            }
            Self::TwitchAuthDevice {
                profile, device, ..
            } => {
                check_ref(profile, "profile")?;
                if crate::hlc::is_valid_device_id(device) {
                    Ok(())
                } else {
                    Err(Error::Invalid("device id"))
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn secret_settings_are_detected() {
        assert!(is_secret_setting("source.nas.password"));
        assert!(is_secret_setting("twitch/AccessToken"));
        assert!(is_secret_setting("tmdb.api_key"));
        assert!(is_secret_setting("parental.pin"));
        assert!(!is_secret_setting("player.subtitle_size"));
        assert!(!is_secret_setting("home.pinned_rows"));
        assert!(
            OpBody::Setting {
                key: "smb.password".into(),
                value: Some("\"x\"".into())
            }
            .validate()
            .is_err()
        );
    }

    /// SUB-043: `mark` is new. Senders from before it have none, and a build
    /// from before it passes over a field it does not know, as this one does.
    #[test]
    fn a_deletion_with_and_without_a_mark() {
        let old: OpBody = serde_json::from_str(r#"{"op":"source.delete","source":"s1"}"#).unwrap();
        assert_eq!(
            old,
            OpBody::SourceDelete {
                source: "s1".into(),
                mark: None
            }
        );
        assert!(!serde_json::to_string(&old).unwrap().contains("mark"));
        let newer: OpBody =
            serde_json::from_str(r#"{"op":"source.delete","source":"s1","later":{"a":1}}"#)
                .unwrap();
        assert_eq!(newer, old);
        let mark = removal_mark("smb", "smb://nas/films/", Some(" Anna "));
        assert_eq!(mark, removal_mark("smb", "smb://nas/films", Some("anna")));
        assert_ne!(mark, removal_mark("smb", "smb://nas/films", None));
        let with = |mark: &str| OpBody::SourceDelete {
            source: "s1".into(),
            mark: Some(mark.into()),
        };
        assert!(with(&mark).validate().is_ok());
        assert!(with("smb://nas").validate().is_err(), "never the address");
    }

    #[test]
    fn source_ops_refuse_credentials_in_clear() {
        let ok = OpBody::SourceUpsert {
            source: "s1".into(),
            config: r#"{"kind":"smb","uri":"smb://nas/m","options":{"tls_pin":null}}"#.into(),
            secret: None,
        };
        assert!(ok.validate().is_ok());
        assert_eq!(
            ok.register(),
            OpBody::SourceDelete {
                source: "s1".into(),
                mark: None,
            }
            .register()
        );
        for config in [
            r#"{"password":"x"}"#,
            r#"{"options":{"smb_Password":"x"}}"#,
            r#"{"list":[{"token":"x"}]}"#,
            r#"[1]"#,
            "nope",
        ] {
            let op = OpBody::SourceUpsert {
                source: "s1".into(),
                config: config.into(),
                secret: None,
            };
            assert!(op.validate().is_err(), "{config}");
        }
        let clear = OpBody::SourceUpsert {
            source: "s1".into(),
            config: "{}".into(),
            secret: Some("hunter2".into()),
        };
        assert!(clear.validate().is_err(), "a secret must be sealed");
    }

    #[test]
    fn op_id_round_trips() {
        let id = OpId::new_v7();
        assert_eq!(id.0.get_version_num(), 7);
        assert_eq!(id.to_string().parse::<OpId>().unwrap(), id);
        assert!("nope".parse::<OpId>().is_err());
    }
}
