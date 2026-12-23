// SPDX-License-Identifier: MPL-2.0
//! Synthetic anime databases for the title cascade of META-041
//! (`--synthetic-anime`): Shikimori, AniList, Kitsu and MyAnimeList
//! (Jikan) answer from one list of entries, in each provider's own JSON,
//! the way [`SyntheticTmdb`](crate::tmdb::SyntheticTmdb) answers for TMDB.
//!
//! An entry (JSONL, one per line):
//!
//! ```json
//! {"mal": 269, "kitsu": 244, "russian": "Блич", "romaji": "Bleach",
//!  "english": "Bleach", "native": "ブリーチ", "year": 2004, "format": "TV",
//!  "in": ["shikimori", "anilist", "kitsu", "jikan"]}
//! ```
//!
//! `in` says which databases know the entry (all of them when absent).
//! Searches: Shikimori matches the Russian title (also a Ukrainian one in
//! `russian` — the synthetic data knows what it is given), the others the
//! romaji, English and synonym titles; a query matches a title that equals
//! it or starts with it (case and punctuation ignored), as the real
//! searches return such titles first. Records are synthetic, not provider
//! data.
//!
//! The offline translator of titles answers from its recorded output
//! (`--translations`, JSONL `{"title": "Кіборги", "names": ["Cyborgs"]}`): the
//! models are too large for the repository.

use pa_recognition::title::normalize::fold;
use serde::Deserialize;
use serde_json::{Value, json};

use crate::provider::{Provider, ProviderError, ProviderRequest};

/// One synthetic anime entry.
#[derive(Debug, Clone, Default, Deserialize)]
pub struct AnimeEntry {
    /// MyAnimeList id (also the Shikimori id).
    pub mal: u64,
    /// Kitsu id.
    #[serde(default)]
    pub kitsu: Option<u64>,
    /// AniList id (defaults to `mal + 100000`).
    #[serde(default)]
    pub anilist: Option<u64>,
    /// Russian title on Shikimori.
    #[serde(default)]
    pub russian: Option<String>,
    /// Romaji title.
    pub romaji: String,
    /// English title.
    #[serde(default)]
    pub english: Option<String>,
    /// Japanese title.
    #[serde(default)]
    pub native: Option<String>,
    /// Other names.
    #[serde(default)]
    pub synonyms: Vec<String>,
    /// First year.
    #[serde(default)]
    pub year: Option<u32>,
    /// `TV` or `MOVIE`.
    #[serde(default)]
    pub format: Option<String>,
    /// Databases that know it; empty: all.
    #[serde(default, rename = "in")]
    pub known_in: Vec<String>,
}

impl AnimeEntry {
    fn known(&self, db: &str) -> bool {
        self.known_in.is_empty() || self.known_in.iter().any(|d| d == db)
    }

    fn movie(&self) -> bool {
        self.format.as_deref() == Some("MOVIE")
    }

    fn anilist_id(&self) -> u64 {
        self.anilist.unwrap_or(self.mal + 100_000)
    }

    fn date(&self) -> Option<String> {
        self.year.map(|y| format!("{y}-04-01"))
    }

    fn latin_titles(&self) -> impl Iterator<Item = &String> {
        std::iter::once(&self.romaji)
            .chain(self.english.iter())
            .chain(self.synonyms.iter())
    }

    fn shikimori(&self) -> Value {
        json!({
            "id": self.mal, "name": self.romaji, "russian": self.russian,
            "kind": if self.movie() { "movie" } else { "tv" },
            "aired_on": self.date(),
        })
    }

    fn anilist(&self) -> Value {
        json!({
            "id": self.anilist_id(), "idMal": self.mal,
            "format": self.format.as_deref().unwrap_or("TV"),
            "title": {"romaji": self.romaji, "english": self.english, "native": self.native},
            "synonyms": self.synonyms,
            "startDate": {"year": self.year},
        })
    }

    fn kitsu(&self) -> Value {
        json!({
            "id": self.kitsu.unwrap_or(self.mal + 200_000).to_string(),
            "attributes": {
                "canonicalTitle": self.romaji,
                "titles": {"en": self.english, "en_jp": self.romaji, "ja_jp": self.native},
                "abbreviatedTitles": self.synonyms,
                "startDate": self.date(),
                "subtype": if self.movie() { "movie" } else { "TV" },
            }
        })
    }

    fn jikan(&self) -> Value {
        json!({
            "mal_id": self.mal, "title": self.romaji, "title_english": self.english,
            "title_japanese": self.native, "title_synonyms": self.synonyms,
            "type": if self.movie() { "Movie" } else { "TV" }, "year": self.year,
        })
    }
}

/// A query matches a title equal to it or starting with it.
fn matches(query: &str, title: &str) -> bool {
    let (q, t) = (fold(query), fold(title));
    !q.is_empty() && (t == q || t.starts_with(&format!("{q} ")))
}

/// The synthetic anime databases.
#[derive(Debug, Clone, Default)]
pub struct SyntheticAnime {
    entries: Vec<AnimeEntry>,
    translations: Vec<Translation>,
}

/// What the translator answered for a title.
#[derive(Debug, Clone, Deserialize)]
struct Translation {
    title: String,
    names: Vec<String>,
}

/// One value per line.
fn jsonl<T: serde::de::DeserializeOwned>(text: &str) -> Result<Vec<T>, String> {
    text.lines()
        .enumerate()
        .filter(|(_, l)| !l.trim().is_empty())
        .map(|(i, l)| serde_json::from_str(l).map_err(|e| format!("line {}: {e}", i + 1)))
        .collect()
}

impl SyntheticAnime {
    /// Entries from JSONL.
    ///
    /// # Errors
    /// A line that is not an entry.
    pub fn parse(text: &str) -> Result<Self, String> {
        Ok(Self {
            entries: jsonl(text)?,
            translations: Vec::new(),
        })
    }

    /// With the translator's recorded output, from JSONL.
    ///
    /// # Errors
    /// A line that is not a translation.
    pub fn with_translations(mut self, text: &str) -> Result<Self, String> {
        self.translations = jsonl(text)?;
        Ok(self)
    }

    fn answer(&self, request: &ProviderRequest) -> Option<Value> {
        let get = |k: &str| request.params.get(k).map(String::as_str);
        let db = request.provider.as_str();
        let known = self.entries.iter().filter(|e| e.known(db));
        match (db, request.endpoint.as_str()) {
            ("shikimori", "search") => {
                let q = get("query")?;
                Some(Value::Array(
                    known
                        .filter(|e| e.russian.as_deref().is_some_and(|r| matches(q, r)))
                        .map(AnimeEntry::shikimori)
                        .collect(),
                ))
            }
            ("anilist", "by_mal") => {
                let mal: u64 = get("mal")?.parse().ok()?;
                known
                    .clone()
                    .find(|e| e.mal == mal)
                    .map(AnimeEntry::anilist)
            }
            ("anilist" | "kitsu" | "jikan", "search") => {
                let q = get("query")?;
                let hits = known.filter(|e| e.latin_titles().any(|t| matches(q, t)));
                Some(Value::Array(match db {
                    "anilist" => hits.map(AnimeEntry::anilist).collect(),
                    "kitsu" => hits.map(AnimeEntry::kitsu).collect(),
                    _ => hits.map(AnimeEntry::jikan).collect(),
                }))
            }
            ("translator", "titles") => {
                let title = get("title")?;
                let known = self.translations.iter().find(|t| t.title == title)?;
                Some(json!(known.names))
            }
            _ => None,
        }
    }
}

/// `inner` for TMDB, [`SyntheticAnime`] for the cascade's databases.
pub struct WithAnime<'a> {
    /// The TMDB provider.
    pub inner: &'a mut dyn Provider,
    /// The anime databases.
    pub anime: SyntheticAnime,
}

impl Provider for WithAnime<'_> {
    fn call(&mut self, request: &ProviderRequest) -> Result<Value, ProviderError> {
        if request.provider == "tmdb" {
            return self.inner.call(request);
        }
        self.anime
            .answer(request)
            .ok_or_else(|| ProviderError::NotFound(request.key()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn each_database_answers_in_its_own_json() {
        let a = SyntheticAnime::parse(concat!(
            r#"{"mal": 269, "kitsu": 244, "russian": "Блич", "romaji": "Bleach", "#,
            r#""native": "ブリーチ", "year": 2004, "in": ["shikimori", "jikan"]}"#,
        ))
        .unwrap();
        let req = |p: &str, e: &str, k: &str, v: &str| ProviderRequest::new(p, e).param(k, v);
        let s = a
            .answer(&req("shikimori", "search", "query", "блич"))
            .unwrap();
        assert_eq!(s[0]["id"], 269);
        let j = a
            .answer(&req("jikan", "search", "query", "Bleach"))
            .unwrap();
        assert_eq!(j[0]["mal_id"], 269);
        // AniList and Kitsu do not know it.
        let k = a
            .answer(&req("kitsu", "search", "query", "Bleach"))
            .unwrap();
        assert_eq!(k, json!([]));
        assert_eq!(a.answer(&req("anilist", "by_mal", "mal", "269")), None);
    }
}
