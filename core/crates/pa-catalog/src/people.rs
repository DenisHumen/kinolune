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

use crate::query::LibraryFilter;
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

/// Works of the people of `filter`; `None` when it asks for nobody.
pub(crate) fn works_of(
    conn: &Connection,
    filter: &LibraryFilter,
) -> Result<Option<HashSet<i64>>, Error> {
    if filter.people.is_empty() {
        return Ok(None);
    }
    let mut stmt = conn.prepare_cached("SELECT work_id FROM work_credits WHERE name = ?1")?;
    let mut out = HashSet::new();
    for name in &filter.people {
        for id in stmt.query_map([name], |r| r.get(0))? {
            out.insert(id?);
        }
    }
    Ok(Some(out))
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
        struct Found {
            rank: u8,
            photo: Option<String>,
            titles: HashSet<i64>,
            acts: HashSet<i64>,
        }
        let conn = self.lock();
        let open = self.index(&conn)?.work_ids();
        let mut stmt = conn
            .prepare_cached("SELECT name, work_id, role = 'cast', profile_url FROM work_credits")?;
        let mut rows = stmt.query([])?;
        // Names come again and again: each is compared once.
        let mut seen: HashMap<String, Option<Found>> = HashMap::new();
        while let Some(r) = rows.next()? {
            let work: i64 = r.get(1)?;
            if !open.contains(&work) {
                continue;
            }
            let name = r.get_ref(0)?.as_str().unwrap_or_default();
            if !seen.contains_key(name) {
                let found = matches(&query, &words(name)).map(|rank| Found {
                    rank,
                    photo: None,
                    titles: HashSet::new(),
                    acts: HashSet::new(),
                });
                seen.insert(name.to_owned(), found);
            }
            let Some(Some(found)) = seen.get_mut(name) else {
                continue;
            };
            found.titles.insert(work);
            if r.get(2)? {
                found.acts.insert(work);
            }
            if found.photo.is_none() {
                found.photo = r.get(3)?;
            }
        }
        let mut out: Vec<(u8, Person)> = seen
            .into_iter()
            .filter_map(|(name, found)| {
                let f = found?;
                Some((
                    f.rank,
                    Person {
                        name,
                        profile_url: f.photo,
                        titles: f.titles.len(),
                        acts: f.acts.len(),
                    },
                ))
            })
            .collect();
        out.sort_by(|(ra, a), (rb, b)| {
            ra.cmp(rb)
                .then(b.titles.cmp(&a.titles))
                .then(b.acts.cmp(&a.acts))
                .then_with(|| a.name.cmp(&b.name))
        });
        out.truncate(limit);
        Ok(out.into_iter().map(|(_, p)| p).collect())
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
