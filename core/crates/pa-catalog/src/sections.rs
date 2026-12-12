// SPDX-License-Identifier: MPL-2.0
//! The section of the menu a titled video goes to, by name, before any
//! provider answers (LIB-031). A media folder may hold movies, shows and
//! anime mixed, and the user never says which: the files of a folder vote
//! together ([`pa_recognition::content::sections`]), so a stray file of a
//! show folder lands in «Сериалы» and a bare-numbered episode among fansub
//! releases is anime, not a show.
//!
//! The vote only refines the plan of a file the name parser made
//! ([`crate::recognize::Planner`]); nothing is stored beyond the work and
//! match recognition already writes, so there is no schema change:
//!
//! - a show plan in an anime folder becomes an anime work, an anime plan
//!   (a bare `- 07`) in a folder of `S01E02` episodes a show work;
//! - a «movie» with no year and no episode number in a show folder
//!   (`Show/Pilot.mkv`) joins the show of its folder as bonus material
//!   instead of inventing a movie;
//! - NFO ids, a folder rule (META-017) and the user's own match always win;
//!   the provider's answer refines the kind later, as before.
//!
//! Music, audiobooks and own footage are split earlier, by content kind
//! (LIB-025, [`crate::content_kind`]); «Это не то» flips that kind.

use std::collections::HashMap;

use pa_library::rusqlite::Connection;
use pa_recognition::content::{ContentKind, Section, folder_of, sections};

use crate::Error;
use crate::recognize::{FilePlan, PlanRole, Planner, WorkPlan};

/// The name-based sections of the titled videos of one source.
pub(crate) struct Sections {
    of: HashMap<String, Section>,
    /// Titled videos by folder: where a stray file finds its show.
    by_folder: HashMap<String, Vec<String>>,
    /// The show of a folder, once looked up.
    shows: HashMap<String, Option<WorkPlan>>,
}

impl Sections {
    /// The sections of every present titled video of `source_id` (matched
    /// or not: they all vote).
    pub(crate) fn load(conn: &Connection, source_id: i64) -> Result<Self, Error> {
        let files = crate::recognize::video_files(conn, source_id, false)?;
        Ok(Self::new(files.iter().map(|(_, p)| p.as_str())))
    }

    /// The sections of `paths` (relative to the source root), all titled
    /// videos.
    pub(crate) fn new<'a>(paths: impl IntoIterator<Item = &'a str>) -> Self {
        let paths: Vec<&str> = paths.into_iter().collect();
        let input: Vec<(&str, ContentKind)> =
            paths.iter().map(|p| (*p, ContentKind::Video)).collect();
        let mut by_folder: HashMap<String, Vec<String>> = HashMap::new();
        for p in &paths {
            by_folder
                .entry(folder_of(p).to_owned())
                .or_default()
                .push((*p).to_owned());
        }
        let of = paths
            .iter()
            .map(|p| (*p).to_owned())
            .zip(sections(&input))
            .collect();
        Self {
            of,
            by_folder,
            shows: HashMap::new(),
        }
    }

    /// The section of `path`, if it is one of the source's titled videos.
    #[cfg(test)]
    pub(crate) fn section(&self, path: &str) -> Option<Section> {
        self.of.get(path).copied()
    }

    /// `plan` (the planner's for `path`) refined by the section of `path`.
    pub(crate) fn refine(
        &mut self,
        planner: &mut Planner<'_>,
        path: &str,
        plan: Option<FilePlan>,
    ) -> Option<FilePlan> {
        let mut plan = plan?;
        let Some(&section) = self.of.get(path) else {
            return Some(plan);
        };
        if !plan.work.ids.is_empty() {
            // An NFO (or an id in the name) said what it is.
            return Some(plan);
        }
        match (plan.work.is_series(), section) {
            (true, Section::Anime) => plan.work.kind = "anime",
            (true, Section::Shows) => plan.work.kind = "show",
            (false, Section::Shows) if plan.role == PlanRole::Main => {
                if let Some(show) = self.show_near(planner, path) {
                    plan = FilePlan {
                        work: show,
                        role: PlanRole::Extra,
                        episodes: Vec::new(),
                        episode_title: None,
                        confidence: plan.confidence,
                    };
                }
            }
            _ => {}
        }
        Some(plan)
    }

    /// The show of the nearest folder above `path` (its own first) whose
    /// other files are episodes; never the root of the source.
    fn show_near(&mut self, planner: &mut Planner<'_>, path: &str) -> Option<WorkPlan> {
        let mut dir = folder_of(path);
        while !dir.is_empty() {
            if let Some(show) = self.show_of(planner, dir) {
                return Some(show);
            }
            dir = folder_of(dir);
        }
        None
    }

    /// The show most episodes of `dir` belong to.
    fn show_of(&mut self, planner: &mut Planner<'_>, dir: &str) -> Option<WorkPlan> {
        if let Some(cached) = self.shows.get(dir) {
            return cached.clone();
        }
        let mut count: Vec<(WorkPlan, usize)> = Vec::new();
        for p in self.by_folder.get(dir).into_iter().flatten() {
            let Some(plan) = planner.plan(p) else {
                continue;
            };
            if !plan.work.is_series() || plan.episodes.is_empty() {
                continue;
            }
            let mut work = plan.work;
            if self.of.get(p.as_str()) == Some(&Section::Anime) {
                work.kind = "anime";
            }
            match count.iter_mut().find(|(w, _)| w.key() == work.key()) {
                Some((_, n)) => *n += 1,
                None => count.push((work, 1)),
            }
        }
        // Most episodes first; the first seen on a tie (paths are sorted).
        let best = count
            .into_iter()
            .rev()
            .max_by_key(|(_, n)| *n)
            .map(|(w, _)| w);
        self.shows.insert(dir.to_owned(), best.clone());
        best
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn refined(paths: &[&str], path: &str) -> Option<FilePlan> {
        let mut s = Sections::new(paths.iter().copied());
        let mut planner = Planner::new(&[]);
        let plan = planner.plan(path);
        s.refine(&mut planner, path, plan)
    }

    #[test]
    fn a_stray_file_of_a_show_folder_joins_the_show() {
        let paths = [
            "Mix/Show Name/Show Name S01E01.mkv",
            "Mix/Show Name/Show Name S01E02.mkv",
            "Mix/Show Name/Pilot.mkv",
        ];
        let p = refined(&paths, paths[2]).unwrap();
        assert_eq!(p.work.kind, "show");
        assert_eq!(p.work.title, "Show Name");
        assert_eq!(p.role, PlanRole::Extra);
        assert!(p.episodes.is_empty());
        // The episodes themselves stay episodes.
        let e = refined(&paths, paths[0]).unwrap();
        assert_eq!((e.work.kind, e.role), ("show", PlanRole::Main));
        assert_eq!(e.episodes.len(), 1);
    }

    #[test]
    fn a_movie_with_a_year_in_a_show_folder_stays_a_movie() {
        let paths = [
            "Mix/Show Name/Show Name S01E01.mkv",
            "Mix/Show Name/Show Name S01E02.mkv",
            "Mix/Show Name/Show Name The Movie (2019).mkv",
        ];
        let p = refined(&paths, paths[2]).unwrap();
        assert_eq!(p.work.kind, "movie");
        assert_eq!(p.role, PlanRole::Main);
    }

    #[test]
    fn a_stray_file_at_the_root_invents_no_show() {
        let paths = ["Show Name S01E01.mkv", "Show Name S01E02.mkv", "Pilot.mkv"];
        let p = refined(&paths, paths[2]).unwrap();
        assert_eq!(p.work.kind, "movie");
    }

    #[test]
    fn a_bare_number_among_fansub_releases_is_anime() {
        let paths = [
            "Downloads/[Grp] Karomi Velan - 01 [ABCD1234].mkv",
            "Downloads/[Grp] Karomi Velan - 02 [BCDE2345].mkv",
            "Downloads/Karomi Velan - 03.mkv",
        ];
        let s = Sections::new(paths.iter().copied());
        assert_eq!(s.section(paths[2]), Some(Section::Anime));
        let p = refined(&paths, paths[2]).unwrap();
        assert_eq!(p.work.kind, "anime");
    }

    #[test]
    fn a_bare_number_among_western_episodes_is_a_show() {
        let paths = [
            "Shows/Dorsel/Dorsel S01E01.mkv",
            "Shows/Dorsel/Dorsel S01E02.mkv",
            "Shows/Dorsel/Dorsel S01E03.mkv",
            "Shows/Dorsel/Dorsel - 04.mkv",
        ];
        let p = refined(&paths, paths[3]).unwrap();
        assert_eq!(p.work.kind, "show");
    }

    #[test]
    fn a_file_outside_the_vote_keeps_its_plan() {
        let mut s = Sections::new(["Movies/Arrival (2016).mkv"]);
        let mut planner = Planner::new(&[]);
        let path = "Other/Dune (2021).mkv";
        let plan = planner.plan(path);
        assert_eq!(s.refine(&mut planner, path, plan.clone()), plan);
    }
}
