// SPDX-License-Identifier: MPL-2.0
//! AniDB numbers for predictions that have none (META-004).
//!
//! The corpus labels some series by the AniDB number alone (`FLCL - 03`):
//! their TMDB seasons are not recorded in it. "Episode 3" or "1x03" of a TMDB
//! series that has exactly one AniDB entry is that entry's episode 3, whoever
//! says it, so [`OneEntry`] adds the number to the answers of any recognizer.
//! A series of several entries is left alone: the number depends on the entry.

use std::collections::HashMap;

use pa_anime_mappings::MappingIndex;
use pa_recognition::numbering::Series;

use crate::corpus::{AnidbEpisode, CaseInput, Numbering};
use crate::provider::Provider;
use crate::recognizer::{FilePrediction, Recognizer};

/// A recognizer whose answers get AniDB numbers where they are certain.
pub struct OneEntry<'r> {
    /// Whose answers they are.
    pub inner: &'r mut dyn Recognizer,
    /// The Anime-Lists list (`--anime-lists`).
    pub mappings: MappingIndex,
    entries: HashMap<String, Option<u32>>,
}

impl<'r> OneEntry<'r> {
    /// Wraps `inner`.
    pub fn new(inner: &'r mut dyn Recognizer, mappings: MappingIndex) -> Self {
        Self {
            inner,
            mappings,
            entries: HashMap::new(),
        }
    }

    fn entry(&mut self, tmdb: &str) -> Option<u32> {
        if let Some(known) = self.entries.get(tmdb) {
            return *known;
        }
        let entry = only_entry(&self.mappings, tmdb);
        self.entries.insert(tmdb.to_owned(), entry);
        entry
    }
}

/// The AniDB entry of the TMDB series `tmdb` (`tv:5895`) when the list has
/// exactly one.
fn only_entry(mappings: &MappingIndex, tmdb: &str) -> Option<u32> {
    let tv = tmdb.strip_prefix("tv:")?.parse().ok()?;
    match Series::from_mappings(mappings, Some(tv), None)?
        .entries
        .as_slice()
    {
        [entry] => Some(entry.anidb),
        _ => None,
    }
}

/// The running count of an episode: written as such, or of the first season.
fn count(n: &Numbering) -> Option<u32> {
    n.tvdb_absolute
        .or_else(|| n.tmdb.and_then(|t| (t.season == 1).then_some(t.episode)))
}

impl Recognizer for OneEntry<'_> {
    fn name(&self) -> &str {
        self.inner.name()
    }

    fn recognize(&mut self, case: &CaseInput, provider: &mut dyn Provider) -> Vec<FilePrediction> {
        let mut out = self.inner.recognize(case, provider);
        for p in &mut out {
            let Some(tmdb) = p.work.as_ref().and_then(|w| w.ids.tmdb.clone()) else {
                continue;
            };
            let Some(entry) = self.entry(&tmdb) else {
                continue;
            };
            for n in p.episodes.iter_mut().filter(|n| n.anidb.is_none()) {
                n.anidb = count(n).map(|number| AnidbEpisode {
                    kind: "regular".to_owned(),
                    number,
                    entry: Some(u64::from(entry)),
                });
            }
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::corpus::{Ids, SeasonEpisode};
    use crate::provider::ReplayProvider;
    use crate::recognizer::WorkGuess;

    struct Says(Vec<Numbering>);

    impl Recognizer for Says {
        fn name(&self) -> &str {
            "says"
        }

        fn recognize(&mut self, _: &CaseInput, _: &mut dyn Provider) -> Vec<FilePrediction> {
            vec![FilePrediction {
                work: Some(WorkGuess {
                    kind: None,
                    ids: Ids {
                        tmdb: Some("tv:5895".to_owned()),
                        ..Ids::default()
                    },
                }),
                episodes: self.0.clone(),
                ..FilePrediction::default()
            }]
        }
    }

    fn anidb(list: &[u32], said: Numbering) -> Option<(u32, Option<u64>)> {
        let rows: String = list
            .iter()
            .map(|id| {
                format!(
                    r#"<anime anidbid="{id}" tvdbid="1" defaulttvdbseason="a" tmdbtv="5895" tmdbseason=""><name>x</name></anime>"#
                )
            })
            .collect();
        let xml = format!("<anime-list>{rows}</anime-list>");
        let mut mappings = MappingIndex::new();
        mappings.add_anime_lists(pa_anime_mappings::anime_lists::parse(&xml).unwrap());
        let mut inner = Says(vec![said]);
        let mut provider = ReplayProvider::new(crate::provider::Tape::default());
        let out =
            OneEntry::new(&mut inner, mappings).recognize(&CaseInput::default(), &mut provider);
        out[0].episodes[0]
            .anidb
            .as_ref()
            .map(|a| (a.number, a.entry))
    }

    fn tmdb(season: u32, episode: u32) -> Numbering {
        Numbering {
            tmdb: Some(SeasonEpisode { season, episode }),
            ..Numbering::default()
        }
    }

    #[test]
    fn a_series_of_one_entry_has_its_numbers() {
        let running = Numbering {
            tvdb_absolute: Some(3),
            ..Numbering::default()
        };
        assert_eq!(anidb(&[117], running.clone()), Some((3, Some(117))));
        assert_eq!(anidb(&[117], tmdb(1, 3)), Some((3, Some(117))));
        assert_eq!(anidb(&[117], tmdb(0, 3)), None, "a special");
        assert_eq!(anidb(&[117, 118], running), None, "which entry is unknown");
        assert_eq!(anidb(&[], tmdb(1, 3)), None);
    }
}
