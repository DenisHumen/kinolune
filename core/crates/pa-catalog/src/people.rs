// SPDX-License-Identifier: MPL-2.0
//! People of the library (UI-087): the actors and the crew of the titles that
//! are open to the active profile, found by name, and the titles of one of
//! them (`LibraryFilter::people`).
//!
//! A person is a name as the metadata writes it: the providers have ids of
//! their own, and the same actor comes from two of them with one name.

use std::collections::{HashMap, HashSet};

use pa_library::rusqlite::Connection;
use pa_recognition::title::normalize::fold;

use crate::{Catalog, Error};

/// One person of the library.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Person {
    pub name: String,
    /// A photo of the provider's CDN, if one has it.
    pub profile_url: Option<String>,
    /// Titles with the person, as an actor or in the crew.
    pub titles: usize,
    /// In how many of them the person acts.
    pub acts: usize,
}

/// The words of `text` for the comparison: case, diacritics and `ё` do not
/// count, a hyphen parts words.
fn words(text: &str) -> Vec<String> {
    fold(text)
        .split(' ')
        .filter(|w| !w.is_empty())
        .map(str::to_owned)
        .collect()
}

/// Every word of the query begins a word of the name, each its own one. The
/// rank: 0 when the name begins with the query, 1 when its last name does,
/// 2 otherwise.
fn matches(query: &[String], name: &[String]) -> Option<u8> {
    let mut free: Vec<&String> = name.iter().collect();
    for q in query {
        let at = free.iter().position(|w| w.starts_with(q.as_str()))?;
        free.remove(at);
    }
    let first = query.first()?;
    Some(
        if name.first().is_some_and(|w| w.starts_with(first.as_str())) {
            0
        } else if name.last().is_some_and(|w| w.starts_with(first.as_str())) {
            1
        } else {
            2
        },
    )
}

/// The people of an index, read with the first question about them: half a
/// million credits take a quarter of a second, every letter typed after that
/// a few milliseconds.
#[derive(Debug, Clone, Default)]
pub(crate) struct People {
    known: Vec<Known>,
    by_name: HashMap<String, usize>,
}

#[derive(Debug, Clone)]
struct Known {
    name: String,
    words: Vec<String>,
    photo: Option<String>,
    /// Works of the index, each once.
    works: Vec<i64>,
    /// Those the person acts in.
    acts: Vec<i64>,
}

impl People {
    /// Of the works `open` holds.
    pub(crate) fn read(conn: &Connection, open: &HashSet<i64>) -> Result<Self, Error> {
        let mut stmt = conn
            .prepare_cached("SELECT name, work_id, role = 'cast', profile_url FROM work_credits")?;
        let mut rows = stmt.query([])?;
        let mut out = Self::default();
        while let Some(r) = rows.next()? {
            let work: i64 = r.get(1)?;
            if !open.contains(&work) {
                continue;
            }
            let name = r.get_ref(0)?.as_str().unwrap_or_default();
            let at = if let Some(at) = out.by_name.get(name) {
                *at
            } else {
                out.by_name.insert(name.to_owned(), out.known.len());
                out.known.push(Known {
                    name: name.to_owned(),
                    words: words(name),
                    photo: None,
                    works: Vec::new(),
                    acts: Vec::new(),
                });
                out.known.len() - 1
            };
            let known = &mut out.known[at];
            known.works.push(work);
            if r.get(2)? {
                known.acts.push(work);
            }
            if known.photo.is_none() {
                known.photo = r.get(3)?;
            }
        }
        // Two providers name one person, and a director may act.
        for known in &mut out.known {
            for works in [&mut known.works, &mut known.acts] {
                works.sort_unstable();
                works.dedup();
            }
        }
        Ok(out)
    }

    /// Works with any of the people `names`.
    pub(crate) fn works(&self, names: &[String]) -> HashSet<i64> {
        names
            .iter()
            .filter_map(|n| self.by_name.get(n))
            .flat_map(|at| self.known[*at].works.iter().copied())
            .collect()
    }

    fn find(&self, query: &[String], limit: usize) -> Vec<Person> {
        let mut out: Vec<(u8, &Known)> = self
            .known
            .iter()
            .filter_map(|k| Some((matches(query, &k.words)?, k)))
            .collect();
        out.sort_by(|(ra, a), (rb, b)| {
            ra.cmp(rb)
                .then(b.works.len().cmp(&a.works.len()))
                .then(b.acts.len().cmp(&a.acts.len()))
                .then_with(|| a.name.cmp(&b.name))
        });
        out.truncate(limit);
        out.into_iter()
            .map(|(_, k)| Person {
                name: k.name.clone(),
                profile_url: k.photo.clone(),
                titles: k.works.len(),
                acts: k.acts.len(),
            })
            .collect()
    }
}

impl Catalog {
    /// People whose name has every word of `text` at the beginning of a word,
    /// best first. Only those with a title the active profile may see.
    pub fn people(&self, text: &str, limit: usize) -> Result<Vec<Person>, Error> {
        let query = words(text);
        // One letter would name half of the library.
        if query.iter().map(|w| w.chars().count()).sum::<usize>() < 2 {
            return Ok(Vec::new());
        }
        let conn = self.lock();
        let index = self.index(&conn)?;
        Ok(index.people(&conn)?.find(&query, limit))
    }
}

#[cfg(test)]
mod tests {
    use super::{matches, words};

    fn rank(query: &str, name: &str) -> Option<u8> {
        matches(&words(query), &words(name))
    }

    #[test]
    fn a_name_is_found_by_the_beginnings_of_its_words() {
        assert_eq!(rank("cill", "Cillian Murphy"), Some(0));
        assert_eq!(rank("murphy", "Cillian Murphy"), Some(1));
        assert_eq!(rank("murphy cil", "Cillian Murphy"), Some(1));
        assert_eq!(rank("urphy", "Cillian Murphy"), None);
        assert_eq!(rank("cillian m m", "Cillian Murphy"), None);
        assert_eq!(rank("leon", "Ponce de Leon Junior"), Some(2));
    }

    #[test]
    fn marks_and_case_do_not_count() {
        assert_eq!(rank("мерфи", "Киллиан Мёрфи"), Some(1));
        assert_eq!(rank("penelope", "Penélope Cruz"), Some(0));
        assert_eq!(rank("o'hara", "Maureen OʼHara"), Some(1));
        assert_eq!(rank("levitt", "Joseph Gordon-Levitt"), Some(1));
    }
}
