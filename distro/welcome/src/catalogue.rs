// SPDX-License-Identifier: MPL-2.0
//! The list of programs (data/programs.toml) and what the computer may be for.

use std::collections::BTreeMap;

use serde::{Deserialize, Serialize};

use crate::text::Lang;

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Purpose {
    Home,
    Media,
    Office,
    Study,
    Games,
    Dev,
}

impl Purpose {
    pub const ALL: [Self; 6] = [
        Self::Home,
        Self::Media,
        Self::Office,
        Self::Study,
        Self::Games,
        Self::Dev,
    ];

    pub fn key(self) -> &'static str {
        match self {
            Self::Home => "home",
            Self::Media => "media",
            Self::Office => "office",
            Self::Study => "study",
            Self::Games => "games",
            Self::Dev => "dev",
        }
    }

    pub fn icon(self) -> &'static str {
        match self {
            Self::Home => "house",
            Self::Media => "tv",
            Self::Office => "briefcase",
            Self::Study => "graduation-cap",
            Self::Games => "gamepad-2",
            Self::Dev => "code-xml",
        }
    }
}

/// Where the programs come from: a Flatpak remote by name.
#[derive(Clone, Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Source {
    pub remote: String,
    pub title: String,
}

#[derive(Clone, Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Program {
    pub id: String,
    pub name: String,
    pub publisher: String,
    pub licence: String,
    pub verified: bool,
    #[serde(rename = "for")]
    purposes: Vec<String>,
    pub icon: String,
    text: BTreeMap<String, String>,
}

impl Program {
    pub fn closed(&self) -> bool {
        self.licence == "closed"
    }

    pub fn text(&self, lang: Lang) -> &str {
        self.text.get(lang.code()).map_or("", String::as_str)
    }

    pub fn is_for(&self, purpose: Purpose) -> bool {
        self.purposes
            .iter()
            .any(|p| p.trim_start_matches('+') == purpose.key())
    }

    /// Ticked when the computer is for this.
    pub fn suggested_for(&self, purpose: Purpose) -> bool {
        self.purposes
            .iter()
            .any(|p| p.strip_prefix('+') == Some(purpose.key()))
    }
}

#[derive(Clone, Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Catalogue {
    pub source: Source,
    #[serde(rename = "program")]
    pub programs: Vec<Program>,
}

impl Catalogue {
    pub fn built_in() -> Self {
        toml::from_str(include_str!("../data/programs.toml"))
            .expect("the list is checked by the tests")
    }

    pub fn find(&self, id: &str) -> Option<&Program> {
        self.programs.iter().find(|p| p.id == id)
    }

    /// Programs of these purposes in the order of the list; all of them when there is none.
    pub fn list<'a>(&'a self, purposes: &'a [Purpose]) -> impl Iterator<Item = &'a Program> {
        self.programs
            .iter()
            .filter(move |p| purposes.is_empty() || purposes.iter().any(|&u| p.is_for(u)))
    }
}

#[cfg(test)]
mod tests {
    use std::collections::BTreeSet;

    use super::*;

    #[test]
    fn the_list_is_whole() {
        let list = Catalogue::built_in();
        let known: BTreeSet<_> = Purpose::ALL.iter().map(|p| p.key()).collect();
        let mut ids = BTreeSet::new();
        for p in &list.programs {
            assert!(ids.insert(&p.id), "{} is there twice", p.id);
            assert!(
                p.id.split('.').count() >= 3,
                "{} is no application id",
                p.id
            );
            assert!(!p.publisher.is_empty() && !p.licence.is_empty(), "{}", p.id);
            assert!(!p.purposes.is_empty(), "{} is for nothing", p.id);
            for used in &p.purposes {
                assert!(
                    known.contains(used.trim_start_matches('+')),
                    "{}: {used}",
                    p.id
                );
            }
            for lang in Lang::ALL {
                assert!(
                    !p.text(lang).is_empty(),
                    "{} has no words in {}",
                    p.id,
                    lang.code()
                );
            }
            assert!(
                crate::ui::icon_exists(&p.icon),
                "{}: no icon {}",
                p.id,
                p.icon
            );
        }
    }

    #[test]
    fn every_purpose_suggests_something_and_not_too_much() {
        let list = Catalogue::built_in();
        for purpose in Purpose::ALL {
            let suggested = list
                .programs
                .iter()
                .filter(|p| p.suggested_for(purpose))
                .count();
            assert!(
                (2..=5).contains(&suggested),
                "{}: {suggested}",
                purpose.key()
            );
        }
    }
}
