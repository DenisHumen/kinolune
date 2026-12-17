// SPDX-License-Identifier: MPL-2.0
//! Definitions: what an achievement says and what unlocks it.

use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};

/// Texts by language (`en`, `ru`, `uk`); `en` is always there.
pub type Texts = BTreeMap<String, String>;

/// How hard its author thinks it is: shown until the real rarity is known
/// (SUB-022).
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Level {
    Common,
    Uncommon,
    Rare,
    Epic,
    Legendary,
}

impl Level {
    /// The name in documents and for the app.
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Common => "common",
            Self::Uncommon => "uncommon",
            Self::Rare => "rare",
            Self::Epic => "epic",
            Self::Legendary => "legendary",
        }
    }
}

/// One achievement.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Definition {
    /// Stable for ever: what is unlocked is stored and synced by it.
    pub id: String,
    pub title: Texts,
    pub text: Texts,
    /// Name of an icon of the app (`moon`); an unknown one is shown as a
    /// medal.
    pub icon: String,
    pub level: Level,
    /// Shown as «???» until unlocked.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub hidden: bool,
    /// Steps of one ladder (ten films, fifty films) share a name.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ladder: Option<String>,
    pub when: When,
}

impl Definition {
    /// The titles it is about, as `tmdb:movie:<id>`; empty for one about
    /// everything. The page of a title shows only its own.
    pub fn titles(&self) -> Vec<&str> {
        let mut out = Vec::new();
        self.when.collect_titles(&mut out);
        out.sort_unstable();
        out.dedup();
        out
    }
}

/// An id is stored, synced and part of a register key.
pub fn is_valid_id(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= 64
        && id
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
}

/// What is counted.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum What {
    Movies,
    Episodes,
    /// Movies and episodes.
    Titles,
    /// Seasons watched to the end.
    Seasons,
    /// Shows with every season here watched to the end.
    Shows,
    /// Minutes of everything watched.
    Minutes,
}

/// Which works count; empty: all.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct Filter {
    /// Any of these genres, in English as the providers name them, lower
    /// case.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub genres: Vec<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub year_from: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub year_to: Option<i64>,
    /// The work runs at least this long.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub minutes_from: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub anime: Option<bool>,
}

/// What unlocks an achievement.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum When {
    /// `at_least` of `what` are watched.
    Watched {
        what: What,
        at_least: u32,
        #[serde(default, rename = "where")]
        filter: Filter,
    },
    /// These titles are watched: a movie, or of a show every season of
    /// `seasons` (all that are here if empty). `at_least` of them; all when
    /// missing: a franchise.
    Titles {
        /// `tmdb:movie:<id>`, `tmdb:tv:<id>`, `anilist:<id>`.
        ids: Vec<String>,
        #[serde(default, skip_serializing_if = "Vec::is_empty")]
        seasons: Vec<u32>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        at_least: Option<u32>,
    },
    /// `at_least` of movies or episodes played within `hours`.
    Marathon {
        what: What,
        at_least: u32,
        hours: u32,
    },
    /// A season of at least `episodes` played within `days`.
    SeasonWithin {
        days: u32,
        episodes: u32,
    },
    /// `at_least` plays that ended between these local hours (`from` 23,
    /// `to` 4 goes over midnight).
    Hours {
        from: u8,
        to: u8,
        at_least: u32,
    },
    /// Something was watched on each of `days` days in a row.
    Streak {
        days: u32,
    },
    /// A show went on after a break of `days`.
    Comeback {
        days: u32,
    },
    /// `at_least` different titles were played to the end again.
    Again {
        at_least: u32,
    },
    All {
        of: Vec<When>,
    },
    Any {
        of: Vec<When>,
    },
    /// A condition of a newer version: never unlocks here.
    #[serde(other)]
    Unknown,
}

impl When {
    fn collect_titles<'a>(&'a self, out: &mut Vec<&'a str>) {
        match self {
            Self::Titles { ids, .. } => out.extend(ids.iter().map(String::as_str)),
            Self::All { of } | Self::Any { of } => {
                for w in of {
                    w.collect_titles(out);
                }
            }
            _ => {}
        }
    }

    /// What is wrong with it, for the author of a set.
    pub(crate) fn problem(&self) -> Option<&'static str> {
        match self {
            Self::Watched { at_least: 0, .. }
            | Self::Marathon { at_least: 0, .. }
            | Self::Hours { at_least: 0, .. }
            | Self::Again { at_least: 0 }
            | Self::Titles {
                at_least: Some(0), ..
            } => Some("at_least is 0"),
            Self::Titles { ids, at_least, .. } => {
                if ids.is_empty() {
                    Some("no titles")
                } else if at_least.is_some_and(|n| n as usize > ids.len()) {
                    Some("at_least is more than there are titles")
                } else {
                    None
                }
            }
            Self::Marathon { hours: 0, .. }
            | Self::SeasonWithin { days: 0, .. }
            | Self::SeasonWithin { episodes: 0, .. }
            | Self::Streak { days: 0 }
            | Self::Comeback { days: 0 } => Some("a length of 0"),
            Self::Marathon { what, .. }
                if !matches!(what, What::Movies | What::Episodes | What::Titles) =>
            {
                Some("a marathon is of movies or episodes")
            }
            Self::Hours { from, to, .. } if *from > 23 || *to > 24 || from == to => {
                Some("not a range of hours")
            }
            Self::All { of } | Self::Any { of } => {
                if of.is_empty() {
                    Some("nothing inside")
                } else {
                    of.iter().find_map(Self::problem)
                }
            }
            _ => None,
        }
    }
}
