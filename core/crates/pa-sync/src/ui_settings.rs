// SPDX-License-Identifier: MPL-2.0
//! Interface settings of a profile on all of its devices (SYNC-021).
//!
//! A change of a whitelisted setting («Приглушать просмотренное», the
//! language, «Скрывать спойлеры», …) becomes a `setting.set` op with the
//! key `ui/<profile>/<name>`: one last-writer-wins register per profile and
//! setting, ordered by HLC like every other op. `value` is the app's raw
//! preference text as a JSON string; `null` resets the setting to its
//! default.
//!
//! Only the names in [`KEYS`] travel: no paths, passwords or settings of
//! one device (window size, player engine, folders, cache). A build refuses
//! to record any other name ([`set_op`]) and does not apply one it receives
//! ([`parse_key`] returns `None`); the op itself stays valid on the wire,
//! so an older build relays a setting a newer one added without dropping
//! it. The app keeps the same list (`uiSyncedSettingKeys` in Flutter).
//!
//! ```
//! use pa_sync::ui_settings;
//!
//! let op = ui_settings::set_op("default", "library_dim_watched", Some("false")).unwrap();
//! let pa_sync::OpBody::Setting { key, value } = &op else { unreachable!() };
//! assert_eq!(key, "ui/default/library_dim_watched");
//! assert_eq!(ui_settings::decode_value(value.as_deref()).as_deref(), Some("false"));
//! assert!(ui_settings::set_op("default", "player_engine", Some("mpv")).is_err());
//! ```

use crate::Error;
use crate::op::{OpBody, check_ref};

/// Prefix of the keys of interface settings.
pub const PREFIX: &str = "ui/";

/// The interface settings that sync between the devices of a profile:
/// the app's preference keys (Flutter `Preferences`).
pub const KEYS: &[&str] = &[
    // Язык интерфейса и язык описаний.
    "ui_locale",
    "metadata_language",
    // «Скрывать спойлеры», «Приглушать просмотренное», «Просмотренное в
    // конце списка».
    "library_hide_spoilers",
    "library_dim_watched",
    "library_watched_last",
    // Раздел Twitch в меню и «Не анимировать эмоуты в чате».
    "nav_show_twitch",
    "twitch_chat_pause_animations",
    // «Следующая серия сама», «Пауза, когда продолжили на другом».
    "playback_continuous",
    "sync_takeover_pause",
];

/// Names of what a profile unlocked (SUB-020): `achievement.<id>`, the value
/// is the time (Unix ms). They are registers like the settings, so they need
/// no op of their own; the app's list of settings does not have them.
pub const ACHIEVEMENT_PREFIX: &str = "achievement.";

fn is_achievement(name: &str) -> bool {
    name.strip_prefix(ACHIEVEMENT_PREFIX).is_some_and(|id| {
        !id.is_empty()
            && id.len() <= 64
            && id
                .bytes()
                .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
    })
}

/// Longest value of an interface setting, in bytes.
pub const MAX_VALUE_LEN: usize = 4 * 1024;

/// Whether `name` is an interface setting that syncs.
pub fn is_synced(name: &str) -> bool {
    KEYS.contains(&name) || is_achievement(name)
}

/// The register key of `name` for `profile` (`profiles.sync_id`).
pub fn register_key(profile: &str, name: &str) -> Result<String, Error> {
    check_profile(profile)?;
    if !is_synced(name) {
        return Err(Error::Invalid("interface setting not synced"));
    }
    Ok(format!("{PREFIX}{profile}/{name}"))
}

/// The `setting.set` op of a local change: `value` is the preference text,
/// `None` the default. Refuses a name outside [`KEYS`].
pub fn set_op(profile: &str, name: &str, value: Option<&str>) -> Result<OpBody, Error> {
    let key = register_key(profile, name)?;
    if value.is_some_and(|v| v.len() > MAX_VALUE_LEN) {
        return Err(Error::Invalid("interface setting value"));
    }
    let value = value.map(|v| serde_json::Value::String(v.to_owned()).to_string());
    Ok(OpBody::Setting { key, value })
}

/// `(profile, name)` of a received key, if it is an interface setting this
/// build knows; `None` for any other key.
pub fn parse_key(key: &str) -> Option<(&str, &str)> {
    let (profile, name) = split_key(key)?;
    is_synced(name).then_some((profile, name))
}

/// The preference text of a received `value`: `None` for the default (or a
/// value that is not a JSON string).
pub fn decode_value(value: Option<&str>) -> Option<String> {
    match serde_json::from_str(value?).ok()? {
        serde_json::Value::String(s) => Some(s),
        _ => None,
    }
}

/// `(profile, name)` of any `ui/` key, known or not.
fn split_key(key: &str) -> Option<(&str, &str)> {
    let (profile, name) = key.strip_prefix(PREFIX)?.split_once('/')?;
    (check_profile(profile).is_ok() && !name.is_empty() && !name.contains('/'))
        .then_some((profile, name))
}

fn check_profile(profile: &str) -> Result<(), Error> {
    check_ref(profile, "profile")?;
    if profile.contains('/') {
        return Err(Error::Invalid("profile"));
    }
    Ok(())
}

/// Checks the form of a `setting.set` key under [`PREFIX`] (called by
/// [`OpBody::validate`]): `ui/<profile>/<name>` and a JSON string or `null`
/// value. Names outside [`KEYS`] pass: they are not applied here.
pub(crate) fn validate(key: &str, value: Option<&str>) -> Result<(), Error> {
    if !key.starts_with(PREFIX) {
        return Ok(());
    }
    split_key(key).ok_or(Error::Invalid("interface setting key"))?;
    match value {
        None => Ok(()),
        Some(v) if v.len() <= MAX_VALUE_LEN + 2 && decode_value(Some(v)).is_some() => Ok(()),
        Some(_) => Err(Error::Invalid("interface setting value")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keys_are_not_secret_and_round_trip() {
        for name in KEYS {
            assert!(!crate::op::is_secret_setting(name), "{name}");
            let op = set_op("p1", name, Some("x")).unwrap();
            op.validate().unwrap();
            let OpBody::Setting { key, value } = op else {
                unreachable!()
            };
            assert_eq!(parse_key(&key), Some(("p1", *name)));
            assert_eq!(decode_value(value.as_deref()).as_deref(), Some("x"));
        }
    }

    #[test]
    fn refuses_other_names_and_bad_keys() {
        assert!(set_op("p1", "window_size", Some("1")).is_err());
        assert!(set_op("a/b", "ui_locale", Some("ru")).is_err());
        assert!(set_op("", "ui_locale", None).is_err());
        let long = "x".repeat(MAX_VALUE_LEN + 1);
        assert!(set_op("p1", "ui_locale", Some(&long)).is_err());
        // A name of a newer build: valid on the wire, not applied here.
        let newer = OpBody::Setting {
            key: "ui/p1/some_new_setting".into(),
            value: Some("\"1\"".into()),
        };
        assert!(newer.validate().is_ok());
        assert_eq!(parse_key("ui/p1/some_new_setting"), None);
        for bad in ["ui/", "ui/p1", "ui/p1/", "ui//ui_locale", "ui/p1/a/b"] {
            let op = OpBody::Setting {
                key: bad.into(),
                value: None,
            };
            assert!(op.validate().is_err(), "{bad}");
        }
        let not_string = OpBody::Setting {
            key: "ui/p1/ui_locale".into(),
            value: Some("1".into()),
        };
        assert!(not_string.validate().is_err());
    }
}
