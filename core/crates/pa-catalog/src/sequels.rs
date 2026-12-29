// SPDX-License-Identifier: MPL-2.0
//! Where files numbered by their release sit in the seasons TMDB has, when
//! the Anime-Lists list does not say it (BUG-414).
//!
//! The list places every AniDB entry in the TMDB series
//! ([`crate::numbering`]). A device without the list, or an entry the list
//! does not know, still has anime-offline-database: the entry a folder is
//! named after, its year and its number of episodes. With the years and
//! sizes of the TMDB seasons they decide:
//!
//! - **a sequel named by a subtitle** (`Show Subtitle S01E05`, never a
//!   number): the TMDB season that began in the year of its entry and has as
//!   many episodes; or the end of the one long season TMDB has, when the
//!   first entry and this one fill it exactly;
//! - **a second season inside one long TMDB season** (`S02E01` of 24): after
//!   the episodes of the first entry;
//! - **episodes TMDB lacks** (22 in the database, 20 on TMDB): known, no
//!   question to the user.
//!
//! A sequel that fits nowhere is [`Place::Unknown`]: a question. Its files
//! never stand as versions of season 1.

use std::collections::BTreeMap;

use pa_anime_mappings::offline_db::OfflineEntry;
use pa_recognition::numbering::{Placement, SeasonEpisode, Series};
use pa_recognition::title::TitleKey;

use crate::AnimeTitles;
use crate::metadata::{WorkEvidence, WorkQuery, local_anime};

/// Where the files of a sequel go.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Place {
    /// Episode `n` (up to `episodes`) is episode `n + offset` of `season`.
    At {
        season: u32,
        offset: u32,
        episodes: u32,
    },
    /// A sequel for certain, but TMDB has no place that fits. `episodes`:
    /// how many the series has that it is, if it is one.
    Unknown { episodes: Option<u32> },
}

impl Place {
    /// The TMDB position of episode `number`.
    pub(crate) fn episode(self, number: u32) -> Option<SeasonEpisode> {
        match self {
            Self::At {
                season,
                offset,
                episodes,
            } if (1..=episodes).contains(&number) => {
                Some(SeasonEpisode::new(season, number + offset))
            }
            _ => None,
        }
    }
}

/// The TMDB series and what the database on the device knows of it.
pub(crate) struct Sequels<'a> {
    series: &'a Series,
    anime: &'a AnimeTitles,
    /// The entry the series begins with.
    first: Option<&'a OfflineEntry>,
    /// TMDB's names lead to `first`, not only those of the files.
    first_sure: bool,
}

/// The entry `title` names: the whole title, not a part of it.
fn entry_of<'a>(anime: &'a AnimeTitles, title: &str) -> Option<&'a OfflineEntry> {
    let query = WorkQuery {
        kind: "anime".to_owned(),
        year: None,
        titles: vec![title.to_owned()],
        evidence: WorkEvidence::default(),
    };
    let entry = anime.entry(local_anime(&query, anime, None)?.anidb?)?;
    let key = |t: &str| {
        let k = TitleKey::new(t);
        (k.loose, k.season, k.part)
    };
    let want = key(title);
    std::iter::once(&entry.title)
        .chain(&entry.synonyms)
        .any(|t| key(t) == want)
        .then_some(entry)
}

/// A series of its own numbering: not a film, an OVA or a special.
fn is_series(e: &OfflineEntry) -> bool {
    matches!(e.kind.as_str(), "TV" | "ONA")
}

impl<'a> Sequels<'a> {
    /// `titles`: the names the work has in the library, of its sequels too;
    /// the year picks the entry the series begins with.
    pub(crate) fn new(series: &'a Series, anime: &'a AnimeTitles, titles: &[String]) -> Self {
        let year = series.tmdb_years.get(&1).copied();
        let find = |names: &[String]| {
            names
                .iter()
                .filter_map(|n| entry_of(anime, n))
                .find(|e| is_series(e) && e.year.map(i32::from) == year)
        };
        let sure = find(&series.names);
        Self {
            series,
            anime,
            first: sure.or_else(|| find(titles)),
            first_sure: sure.is_some(),
        }
    }

    /// The names of the first season in the database, when it is that one for
    /// certain: a sequel of the same year may be named by the files alone.
    pub(crate) fn first_names(&self) -> impl Iterator<Item = &'a str> {
        self.first
            .filter(|_| self.first_sure)
            .into_iter()
            .flat_map(|e| std::iter::once(&e.title).chain(&e.synonyms))
            .map(String::as_str)
    }

    fn names_series(&self, title: &str) -> bool {
        let key = TitleKey::new(title).loose;
        self.series
            .names
            .iter()
            .any(|n| TitleKey::new(n).loose == key)
    }

    /// The size of the one regular season TMDB has.
    fn only_season(&self) -> Option<u32> {
        let mut sizes = self.series.tmdb_seasons.iter();
        match (sizes.next(), sizes.next()) {
            (Some((1, &n)), None) => Some(n),
            _ => None,
        }
    }

    /// The place of the files named `title`; `None` when the title is the
    /// series itself, says its season in a number, or is unknown.
    pub(crate) fn place(&self, title: &str) -> Option<Place> {
        let key = TitleKey::new(title);
        if key.season.is_some() || key.part.is_some() || self.names_series(title) {
            return None;
        }
        let entry = entry_of(self.anime, title)?;
        let year = i32::from(entry.year?);
        let began = *self.series.tmdb_years.get(&1)?;
        // Another entry than the first one; without a known first one the
        // year alone must tell them apart (a season may cross a New Year).
        let sequel = match self.first {
            Some(first) => first.ids.anidb != entry.ids.anidb,
            None => year > began + 1,
        };
        if !sequel {
            return None;
        }
        Some(self.fit(entry, year).unwrap_or(Place::Unknown {
            episodes: entry.episodes.filter(|&n| n > 0 && is_series(entry)),
        }))
    }

    fn fit(&self, entry: &OfflineEntry, year: i32) -> Option<Place> {
        if !is_series(entry) {
            return None;
        }
        let episodes = entry.episodes.filter(|&n| n > 0)?;
        if let Some(size) = self.only_season() {
            let before = self.first?.episodes?;
            return (before + episodes == size).then_some(Place::At {
                season: 1,
                offset: before,
                episodes,
            });
        }
        let season = self.series.season_of_year(year)?;
        (self.series.tmdb_seasons.get(&season) == Some(&episodes)).then_some(Place::At {
            season,
            offset: 0,
            episodes,
        })
    }

    /// The place of a second season a release cuts out of the one season
    /// TMDB has: after the first entry.
    pub(crate) fn second_season(&self, title: Option<&str>) -> Option<Place> {
        let size = self.only_season()?;
        let first = self.first?;
        let before = first.episodes.filter(|&n| n > 0 && n < size)?;
        let same = title.is_none_or(|t| {
            self.names_series(t)
                || entry_of(self.anime, t).is_some_and(|e| e.ids.anidb == first.ids.anidb)
        });
        same.then_some(Place::At {
            season: 1,
            offset: before,
            episodes: size - before,
        })
    }

    /// Season → its last episode, where the database counts more episodes
    /// than TMDB has. Not where the entry runs on into a season TMDB begins
    /// anew.
    pub(crate) fn past_tmdb(&self) -> BTreeMap<u32, u32> {
        let mut out = BTreeMap::new();
        for (&season, &size) in &self.series.tmdb_seasons {
            let starts = |s: u32| {
                self.series.entries.iter().any(|e| {
                    e.tmdb
                        == Some(Placement::Season {
                            season: s,
                            offset: 0,
                        })
                })
            };
            if self.series.tmdb_seasons.contains_key(&(season + 1)) && !starts(season + 1) {
                continue;
            }
            let listed = self
                .series
                .entries
                .iter()
                .filter_map(|e| match e.tmdb? {
                    Placement::Season { season: s, offset } if s == season => {
                        Some((offset, e.anidb))
                    }
                    _ => None,
                })
                .max()
                .and_then(|(offset, anidb)| {
                    let n = self.anime.entry(anidb)?.episodes?;
                    u32::try_from(i64::from(offset) + i64::from(n)).ok()
                });
            let last = listed.or_else(|| {
                self.series
                    .entries
                    .is_empty()
                    .then(|| self.only_season().and(self.first?.episodes))
                    .flatten()
            });
            if let Some(last) = last.filter(|&n| n > size) {
                out.insert(season, last);
            }
        }
        out
    }
}
