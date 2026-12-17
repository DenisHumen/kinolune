// SPDX-License-Identifier: MPL-2.0
//! What a profile watched, as the conditions see it.

/// Movie or show.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub enum Kind {
    #[default]
    Movie,
    Show,
}

/// A season of a show in the library.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Season {
    pub number: u32,
    /// Numbers of its regular episodes that are in the library, ascending.
    pub episodes: Vec<u32>,
    /// New episodes still come out.
    pub running: bool,
}

/// A movie or show of the library.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Work {
    pub kind: Kind,
    /// `tmdb:movie:<id>`, `tmdb:tv:<id>`, `anilist:<id>`…
    pub ids: Vec<String>,
    pub year: Option<i64>,
    /// Lower case, English.
    pub genres: Vec<String>,
    pub anime: bool,
    /// Of the movie, or of one episode.
    pub minutes: Option<u32>,
    pub seasons: Vec<Season>,
}

/// A movie, or an episode of a show, that counts as watched.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct Seen {
    /// Index into [`History::works`].
    pub work: usize,
    /// Season and number; `None` for a movie.
    pub episode: Option<(u32, u32)>,
}

/// Something the player played to its end.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Play {
    pub work: usize,
    pub episode: Option<(u32, u32)>,
    /// When it ended: milliseconds of the local clock of the device (Unix
    /// time plus the offset of its time zone).
    pub local_ms: i64,
}

/// Everything the conditions look at.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct History {
    pub works: Vec<Work>,
    /// Each item once.
    pub seen: Vec<Seen>,
    /// Oldest first.
    pub plays: Vec<Play>,
}
