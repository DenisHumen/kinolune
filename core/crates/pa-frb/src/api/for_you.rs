// SPDX-License-Identifier: MPL-2.0
//! «Для вас сейчас» (DSN-018) for Dart: recording of what the active
//! profile watches on this device, the row with its reasons, «Не
//! интересно» and clearing. Methods of [`CoreLibrary`]; the core is
//! `pa_catalog::for_you`, the rules are in docs/design/recommendations.md.
//! Nothing of it is sent anywhere.

use pa_catalog as c;
use pa_library::taste::{Days, Reason};

use crate::api::library::{CoreItem, CoreLibrary, LibraryError, item_ref};

type Result<T> = std::result::Result<T, LibraryError>;

/// A moment as the app knows it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreMoment {
    /// Unix ms.
    pub at_ms: i64,
    /// Minutes the local time is ahead of UTC at that moment.
    pub utc_offset_min: i32,
    /// Language of the app (`ru`, `uk`): its holidays.
    pub language: String,
}

impl From<CoreMoment> for c::Moment {
    fn from(m: CoreMoment) -> Self {
        Self {
            at_ms: m.at_ms,
            utc_offset_min: m.utc_offset_min,
            language: m.language,
        }
    }
}

/// What a reason says; the app has the words.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CoreForYouReasonKind {
    /// Often watches [`CoreForYouReason::genre`] in this part of the day.
    Time,
    /// Often watches the genre.
    Genre,
    /// Finished titles directed by [`CoreForYouReason::name`].
    Director,
    /// Finished titles with the actor.
    Actor,
    /// Finished the title in [`CoreForYouReason::name`].
    BecauseOf,
    /// The genre suits [`CoreForYouReason::holiday`].
    Holiday,
    /// Began it long ago.
    LongAgo,
}

/// A reason proven by the journal of this device.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreForYouReason {
    pub kind: CoreForYouReasonKind,
    /// `comedy`, `science_fiction`… (`pa_library::taste::genres::KNOWN`).
    pub genre: Option<String>,
    /// Time: `morning`, `day`, `evening` or `night`.
    pub day_part: Option<String>,
    /// Time: `weekdays` or `weekends`, if only they are meant.
    pub days: Option<String>,
    /// `halloween`, `valentine`…
    pub holiday: Option<String>,
    /// A person or a title.
    pub name: Option<String>,
    /// Director, actor: how many titles were finished.
    pub titles: u32,
    /// Director, actor: there is a show among them.
    pub series: bool,
    /// Items it speaks of. If one of them may no longer be seen (it became
    /// personal media), the reason must not be shown either.
    pub about: Vec<String>,
}

impl From<c::Why> for CoreForYouReason {
    fn from(w: c::Why) -> Self {
        let slug = |genre: String| Some(genre.replace(' ', "_"));
        let mut out = Self {
            kind: CoreForYouReasonKind::LongAgo,
            genre: None,
            day_part: None,
            days: None,
            holiday: None,
            name: w.name,
            titles: 0,
            series: false,
            about: w.about.iter().map(ToString::to_string).collect(),
        };
        match w.reason {
            Reason::Time { genre, part, days } => {
                out.kind = CoreForYouReasonKind::Time;
                out.genre = slug(genre);
                out.day_part = Some(part.as_str().to_owned());
                out.days = days.map(|d| {
                    match d {
                        Days::Weekdays => "weekdays",
                        Days::Weekends => "weekends",
                    }
                    .to_owned()
                });
            }
            Reason::Genre { genre } => {
                out.kind = CoreForYouReasonKind::Genre;
                out.genre = slug(genre);
            }
            Reason::Person {
                role,
                titles,
                series,
                ..
            } => {
                out.kind = match role {
                    pa_library::taste::Role::Director => CoreForYouReasonKind::Director,
                    pa_library::taste::Role::Actor => CoreForYouReasonKind::Actor,
                };
                out.titles = titles;
                out.series = series;
            }
            Reason::BecauseOf { .. } => out.kind = CoreForYouReasonKind::BecauseOf,
            Reason::Holiday { holiday, genre } => {
                out.kind = CoreForYouReasonKind::Holiday;
                out.genre = slug(genre);
                out.holiday = Some(holiday.as_str().to_owned());
            }
            Reason::LongAgo => {}
        }
        out
    }
}

/// A card of the row.
#[derive(Debug, Clone, PartialEq)]
pub struct CoreForYouItem {
    pub item: CoreItem,
    /// Nothing is proven: the card stands without a reason.
    pub reason: Option<CoreForYouReason>,
}

/// The row. No items: no row.
#[derive(Debug, Clone, PartialEq)]
pub struct CoreForYou {
    /// Holds for at least half of the cards: the line under the heading.
    pub reason: Option<CoreForYouReason>,
    pub items: Vec<CoreForYouItem>,
}

/// What is remembered of the active profile, for the settings.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreRecommendationsState {
    pub viewings: u32,
    pub since_ms: Option<i64>,
    /// Titles marked «Не интересно».
    pub hidden: u32,
}

impl CoreLibrary {
    /// «Учитывать мои просмотры» of the active profile. Call it on start
    /// and after every change of the profile: until then nothing is
    /// written and there is no row.
    pub fn set_recommendations(&self, enabled: bool) -> Result<()> {
        Ok(self.catalog().set_recommendations(enabled)?)
    }

    /// `item_id` starts to play. The number for the other calls, `None`
    /// when it is not recorded.
    pub fn watch_begin(
        &self,
        item_id: String,
        position_ms: i64,
        moment: CoreMoment,
    ) -> Result<Option<i64>> {
        Ok(self
            .catalog()
            .watch_begin(item_ref(&item_id)?, position_ms, &moment.into())?)
    }

    /// Where a play is; as often as the player reports. `duration_ms` 0 if
    /// unknown. `false`: it is not recorded (any more).
    pub fn watch_report(
        &self,
        id: i64,
        position_ms: i64,
        duration_ms: i64,
        at_ms: i64,
    ) -> Result<bool> {
        Ok(self
            .catalog()
            .watch_report(id, position_ms, duration_ms, at_ms)?)
    }

    /// The player was closed.
    pub fn watch_end(&self, id: i64, position_ms: i64, duration_ms: i64, at_ms: i64) -> Result<()> {
        Ok(self
            .catalog()
            .watch_end(id, position_ms, duration_ms, at_ms)?)
    }

    /// Media3 tells after a crash of the app how far `item_id` came.
    pub fn watch_recover(
        &self,
        item_id: String,
        position_ms: i64,
        duration_ms: i64,
        at_ms: i64,
    ) -> Result<bool> {
        Ok(self
            .catalog()
            .watch_recover(item_ref(&item_id)?, position_ms, duration_ms, at_ms)?)
    }

    /// The row «Для вас сейчас», up to `limit` cards. Other calls do not
    /// wait for it.
    pub fn for_you(&self, moment: CoreMoment, limit: u32) -> Result<CoreForYou> {
        let row = self
            .catalog()
            .for_you(&moment.into(), usize::try_from(limit).unwrap_or(0))?;
        Ok(CoreForYou {
            reason: row.why.map(Into::into),
            items: row
                .items
                .into_iter()
                .map(|i| CoreForYouItem {
                    item: i.item.into(),
                    reason: i.why.map(Into::into),
                })
                .collect(),
        })
    }

    /// These cards were on the screen.
    pub fn for_you_shown(&self, item_ids: Vec<String>, moment: CoreMoment) -> Result<()> {
        let items = item_ids
            .iter()
            .map(|id| item_ref(id))
            .collect::<Result<Vec<_>>>()?;
        Ok(self.catalog().for_you_shown(&items, &moment.into())?)
    }

    /// «Не интересно»; with `similar` «Меньше похожего».
    pub fn not_interested(&self, item_id: String, similar: bool, at_ms: i64) -> Result<bool> {
        Ok(self
            .catalog()
            .not_interested(item_ref(&item_id)?, similar, at_ms)?)
    }

    /// «Отменить»: as if the mark had never been.
    pub fn interested_again(&self, item_id: String) -> Result<bool> {
        Ok(self.catalog().interested_again(item_ref(&item_id)?)?)
    }

    /// «Вернуть все»: how many titles came back. A supervised profile needs
    /// the parent token.
    pub fn interested_again_all(&self, parent_token: Option<String>) -> Result<u32> {
        Ok(self
            .catalog()
            .interested_again_all(parent_token.as_deref())?)
    }

    /// What is remembered of the active profile, switched on or not.
    pub fn recommendations_state(&self, now_ms: i64) -> Result<CoreRecommendationsState> {
        let s = self.catalog().recommendations_state(now_ms)?;
        Ok(CoreRecommendationsState {
            viewings: s.viewings,
            since_ms: s.since_ms,
            hidden: s.hidden,
        })
    }

    /// «Очистить историю подборок». A supervised profile needs the parent
    /// token.
    pub fn clear_recommendations(&self, at_ms: i64, parent_token: Option<String>) -> Result<()> {
        Ok(self
            .catalog()
            .clear_recommendations(at_ms, parent_token.as_deref())?)
    }
}

#[cfg(test)]
mod tests {
    use pa_library::taste::DayPart;

    use super::*;

    #[test]
    fn a_reason_goes_out_as_codes() {
        let r = CoreForYouReason::from(c::Why {
            reason: Reason::Time {
                genre: "science fiction".into(),
                part: DayPart::Night,
                days: Some(Days::Weekends),
            },
            name: None,
            about: vec![c::ItemRef::Movie(7)],
        });
        assert_eq!(r.about, ["m7"]);
        assert_eq!(r.kind, CoreForYouReasonKind::Time);
        assert_eq!(r.genre.as_deref(), Some("science_fiction"));
        assert_eq!(r.day_part.as_deref(), Some("night"));
        assert_eq!(r.days.as_deref(), Some("weekends"));
    }
}
