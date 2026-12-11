// SPDX-License-Identifier: MPL-2.0
//! Interface settings of a profile on all of its devices (SYNC-021) for
//! Dart: the app records a change of a whitelisted setting and reads the
//! family's values after every sync round and on a profile switch. The
//! calls are methods of [`CoreLibrary`]; see `pa_catalog::ui_settings`
//! and `pa_sync::ui_settings`.

use flutter_rust_bridge::frb;

use crate::api::library::{CoreLibrary, LibraryError};

type Result<T> = std::result::Result<T, LibraryError>;

/// One interface setting as the family last set it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreUiSetting {
    /// The app's preference key.
    pub key: String,
    /// The preference text; `None` the default.
    pub value: Option<String>,
}

/// The preference keys that sync between the devices of a profile (the
/// app keeps the same list).
#[frb(sync)]
pub fn ui_synced_setting_keys() -> Vec<String> {
    pa_catalog::pa_sync::ui_settings::KEYS
        .iter()
        .map(|k| (*k).to_owned())
        .collect()
}

impl CoreLibrary {
    /// Records a change of the interface setting `key` of `profile`
    /// (`profiles.sync_id`); `value` `None` is the default. `false` while
    /// the device has no family; an error for a key that does not sync.
    pub fn record_ui_setting(
        &self,
        profile: String,
        key: String,
        value: Option<String>,
    ) -> Result<bool> {
        Ok(self
            .catalog()
            .record_ui_setting(&profile, &key, value.as_deref())?)
    }

    /// The family's values of the interface settings of `profile` (only
    /// settings changed somewhere while sync was on).
    pub fn ui_settings(&self, profile: String) -> Result<Vec<CoreUiSetting>> {
        Ok(self
            .catalog()
            .ui_settings(&profile)?
            .into_iter()
            .map(|(key, value)| CoreUiSetting { key, value })
            .collect())
    }
}
