// SPDX-License-Identifier: MPL-2.0
//! Achievements of the active profile (SUB-020, ADR-0256) for Dart. They are
//! computed and kept on the device, for everybody; whether the app shows
//! them in full is Kinolune+ (SUB-023), not a matter of these calls.

use pa_catalog as c;

use crate::api::library::{CoreLibrary, LibraryError, item_ref};

type Result<T> = std::result::Result<T, LibraryError>;

/// One achievement, with texts in the asked language.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreAchievement {
    pub id: String,
    pub title: String,
    pub text: String,
    /// Icon name (`moon`); an unknown one is a medal.
    pub icon: String,
    /// `common`, `uncommon`, `rare`, `epic` or `legendary`.
    pub level: String,
    /// Show «???» until it is unlocked.
    pub hidden: bool,
    /// Steps of one ladder share it.
    pub ladder: Option<String>,
    pub have: u32,
    pub need: u32,
    pub unlocked_at_ms: Option<i64>,
}

impl From<c::achievements::Achievement> for CoreAchievement {
    fn from(a: c::achievements::Achievement) -> Self {
        Self {
            id: a.id,
            title: a.title,
            text: a.text,
            icon: a.icon,
            level: a.level.as_str().to_owned(),
            hidden: a.hidden,
            ladder: a.ladder,
            have: a.have,
            need: a.need,
            unlocked_at_ms: a.unlocked_at_ms,
        }
    }
}

fn views(all: Vec<c::achievements::Achievement>) -> Vec<CoreAchievement> {
    all.into_iter().map(Into::into).collect()
}

impl CoreLibrary {
    /// Minutes the local time is ahead of UTC, for conditions like «at
    /// night». Set it on start and when the app comes back.
    #[flutter_rust_bridge::frb(sync)]
    pub fn set_utc_offset(&self, minutes: i32) {
        self.catalog().set_utc_offset(minutes);
    }

    /// Every achievement with the progress of the active profile.
    pub fn achievements(&self, language: String) -> Result<Vec<CoreAchievement>> {
        Ok(views(self.catalog().achievements(&language)?))
    }

    /// The achievements about the title of `item_id`; usually none.
    pub fn item_achievements(
        &self,
        item_id: String,
        language: String,
    ) -> Result<Vec<CoreAchievement>> {
        Ok(views(
            self.catalog()
                .item_achievements(item_ref(&item_id)?, &language)?,
        ))
    }

    /// Unlocks what is done now; returns what is new and worth a banner.
    /// Call it when something was watched, after a scan and on start.
    pub fn check_achievements(&self, language: String) -> Result<Vec<CoreAchievement>> {
        Ok(views(self.catalog().check_achievements(&language)?))
    }
}
