// SPDX-License-Identifier: MPL-2.0
//! External baselines (META-004, research 03 §6.3) on recorded fixtures.
//!
//! The other systems never run inside `pa-eval`: their output is recorded
//! once into a fixture next to the reports, and the runner only scores it,
//! offline and deterministically.
//!
//! - [`ParsedSearch`]: a filename parse (guessit, hunch, or the product
//!   parser for comparison) plus a naive TMDB search, top-1 — what most
//!   home-made scanners do. Fixture: [`ParseLine`] JSONL, written by
//!   `tools/recognition-eval/external/baselines/`.
//! - [`Recorded`]: whole predictions of a media server (Jellyfin, Plex…)
//!   converted to [`FilePrediction`] JSONL.

use std::collections::HashMap;

use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::corpus::{CaseInput, Ids, ParsedName};
use crate::provider::{Provider, ProviderRequest};
use crate::recognizer::{
    FilePrediction, Recognizer, WorkGuess, from_product_parse, normalize, numbering_from_parse,
};

/// What an external parser made of one path.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct ParseLine {
    /// Corpus input path, exactly as in the corpus.
    pub path: String,
    /// The parser's media type: `movie`, `episode`, or absent.
    #[serde(default, rename = "type", skip_serializing_if = "Option::is_none")]
    pub media_type: Option<String>,
    /// The parse mapped onto the corpus `parse` fields.
    #[serde(default)]
    pub parse: ParsedName,
}

/// One fixture line: a corpus case and its files. A parser that looks at
/// siblings (hunch) may read the same path differently in two cases, so
/// fixtures are keyed by the case's whole file list, not by path.
#[derive(Debug, Clone, Deserialize)]
struct CaseLine<T> {
    /// Corpus case id, for people reading the fixture.
    #[serde(default)]
    #[allow(dead_code)]
    case: String,
    files: Vec<T>,
}

/// Fixture rows of one kind, keyed by the case's input paths in order.
pub type Fixture<T> = HashMap<Vec<String>, Vec<T>>;

fn load_cases<T, F>(text: &str, path_of: F) -> Result<Fixture<T>, String>
where
    T: serde::de::DeserializeOwned + PartialEq,
    F: Fn(&T) -> &str,
{
    let mut out: Fixture<T> = HashMap::new();
    for (idx, line) in text.lines().enumerate() {
        if line.trim().is_empty() {
            continue;
        }
        let entry: CaseLine<T> =
            serde_json::from_str(line).map_err(|e| format!("line {}: {e}", idx + 1))?;
        let key: Vec<String> = entry.files.iter().map(|f| path_of(f).to_owned()).collect();
        match out.get(&key) {
            Some(prev) if *prev != entry.files => {
                return Err(format!("line {}: same files, different output", idx + 1));
            }
            Some(_) => {}
            None => {
                out.insert(key, entry.files);
            }
        }
    }
    Ok(out)
}

/// Parses a parse fixture: JSONL of `{"case", "files": [ParseLine]}`.
///
/// # Errors
/// A malformed line, or two lines with the same files and different parses.
pub fn load_parses(text: &str) -> Result<Fixture<ParseLine>, String> {
    load_cases(text, |l: &ParseLine| &l.path)
}

/// Parses recorded predictions: JSONL of `{"case", "files":
/// [FilePrediction]}`.
///
/// # Errors
/// A malformed line, a confidence outside `[0, 1]`, or two lines with the
/// same files and different predictions.
pub fn load_predictions(text: &str) -> Result<Fixture<FilePrediction>, String> {
    let out = load_cases(text, |p: &FilePrediction| &p.path)?;
    if out
        .values()
        .flatten()
        .any(|p| !(0.0..=1.0).contains(&p.confidence))
    {
        return Err("confidence outside [0, 1]".to_owned());
    }
    Ok(out)
}

fn case_key(case: &CaseInput) -> Vec<String> {
    case.files.iter().map(|f| f.path.clone()).collect()
}

/// Filename parse + one `tmdb/search` (kind from the parse), top-1.
///
/// Confidence is the naive rule of [`crate::recognizer::Naive`]: 0.95 when
/// the top result's title and year equal the parse, 0.85 for the title
/// alone, 0.5 otherwise. A path missing from the fixture abstains.
#[derive(Debug, Default)]
pub struct ParsedSearch {
    name: String,
    /// `None`: the product parser (`pa-recognition`) parses every path.
    parses: Option<Fixture<ParseLine>>,
}

impl ParsedSearch {
    /// Search over a recorded external parse, reported as `name`.
    #[must_use]
    pub fn recorded(name: &str, parses: Fixture<ParseLine>) -> Self {
        Self {
            name: name.to_owned(),
            parses: Some(parses),
        }
    }

    /// The same search over the product parser, for comparison.
    #[must_use]
    pub fn product(name: &str) -> Self {
        Self {
            name: name.to_owned(),
            parses: None,
        }
    }

    fn line(&self, key: &[String], path: &str) -> Option<ParseLine> {
        match &self.parses {
            Some(map) => map.get(key)?.iter().find(|l| l.path == path).cloned(),
            None => {
                let best = pa_recognition::parse::parse(path).best().parsed.clone();
                let parsed = from_product_parse(&best);
                let numbered = parsed.season.is_some()
                    || parsed.episodes.is_some()
                    || parsed.absolute.is_some()
                    || best.date.is_some();
                Some(ParseLine {
                    path: path.to_owned(),
                    media_type: Some(if numbered { "episode" } else { "movie" }.to_owned()),
                    parse: parsed,
                })
            }
        }
    }
}

/// `tv` for episodes (by type, or by any season or episode number), else
/// `movie`.
fn search_kind(line: &ParseLine) -> &'static str {
    let numbered = line.parse.season.is_some()
        || line.parse.episodes.is_some()
        || line.parse.absolute.is_some();
    match line.media_type.as_deref() {
        Some("episode") => "tv",
        Some("movie") if !numbered => "movie",
        _ if numbered => "tv",
        _ => "movie",
    }
}

impl Recognizer for ParsedSearch {
    fn name(&self) -> &str {
        &self.name
    }

    fn recognize(&mut self, case: &CaseInput, provider: &mut dyn Provider) -> Vec<FilePrediction> {
        let key = case_key(case);
        case.files
            .iter()
            .map(|file| {
                let mut prediction = FilePrediction {
                    path: file.path.clone(),
                    ..Default::default()
                };
                let Some(line) = self.line(&key, &file.path) else {
                    return prediction;
                };
                if let Some(title) = line.parse.title.as_deref().filter(|t| !t.trim().is_empty()) {
                    let mut request = ProviderRequest::new("tmdb", "search")
                        .param("kind", search_kind(&line))
                        .param("query", title);
                    if let Some(year) = line.parse.year {
                        request = request.param("year", year.to_string());
                    }
                    if let Ok(response) = provider.call(&request)
                        && let Some((work, confidence)) = top1(&response, title, line.parse.year)
                    {
                        prediction.work = Some(work);
                        prediction.confidence = confidence;
                        prediction.episodes = numbering_from_parse(&scheme_rule(&line.parse));
                    }
                }
                prediction.parse = Some(line.parse);
                prediction
            })
            .collect()
    }
}

/// One rule for every parser (as `convert.py` and `pa-eval external`): an
/// episode number without a season is the absolute number.
fn scheme_rule(parse: &ParsedName) -> ParsedName {
    let mut p = parse.clone();
    if p.season.is_none() && p.absolute.is_none() {
        p.absolute = p.episodes.take();
    }
    p
}

/// Top search result and the naive confidence; the title may equal the
/// result's localized or original title.
fn top1(response: &Value, title: &str, year: Option<u32>) -> Option<(WorkGuess, f64)> {
    let top = response.get("results")?.as_array()?.first()?;
    let ids: Ids = serde_json::from_value(top.get("ids")?.clone()).ok()?;
    let kind = top.get("kind").and_then(Value::as_str).map(str::to_owned);
    let key = normalize(title);
    let same_title = ["title", "original_title"]
        .iter()
        .filter_map(|f| top.get(*f).and_then(Value::as_str))
        .any(|t| normalize(t) == key);
    let same_year = match (year, top.get("year").and_then(Value::as_u64)) {
        (Some(a), Some(b)) => u64::from(a) == b,
        _ => false,
    };
    let confidence = match (same_title, same_year) {
        (true, true) => 0.95,
        (true, false) => 0.85,
        (false, _) => 0.5,
    };
    Some((WorkGuess { kind, ids }, confidence))
}

/// Replays recorded predictions of another system; unknown paths abstain.
#[derive(Debug, Default)]
pub struct Recorded {
    name: String,
    predictions: Fixture<FilePrediction>,
}

impl Recorded {
    #[must_use]
    pub fn new(name: &str, predictions: Fixture<FilePrediction>) -> Self {
        Self {
            name: name.to_owned(),
            predictions,
        }
    }
}

impl Recognizer for Recorded {
    fn name(&self) -> &str {
        &self.name
    }

    fn recognize(&mut self, case: &CaseInput, _provider: &mut dyn Provider) -> Vec<FilePrediction> {
        let recorded = self.predictions.get(&case_key(case));
        case.files
            .iter()
            .map(|file| {
                recorded
                    .and_then(|r| r.iter().find(|p| p.path == file.path))
                    .cloned()
                    .unwrap_or_else(|| FilePrediction {
                        path: file.path.clone(),
                        ..Default::default()
                    })
            })
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::corpus::InputFile;
    use crate::provider::ProviderError;
    use serde_json::json;

    struct Fake;

    impl Provider for Fake {
        fn call(&mut self, request: &ProviderRequest) -> Result<Value, ProviderError> {
            let kind = request.params.get("kind").map(String::as_str);
            let query = request.params.get("query").map(String::as_str);
            Ok(match (kind, query) {
                (Some("tv"), Some("Bleach")) => json!({"results": [
                    {"kind": "show", "title": "Блич", "original_title": "Bleach",
                     "year": 2004, "ids": {"tmdb": "tv:30984"}}]}),
                (Some("movie"), Some("Dune")) => json!({"results": [
                    {"kind": "movie", "title": "Dune", "year": 2021, "ids": {"tmdb": "movie:438631"}}]}),
                _ => json!({"results": []}),
            })
        }
    }

    fn case(paths: &[&str]) -> CaseInput {
        CaseInput {
            files: paths
                .iter()
                .map(|p| InputFile {
                    path: (*p).to_owned(),
                    ..Default::default()
                })
                .collect(),
        }
    }

    #[test]
    fn recorded_parse_drives_the_search() {
        let parses = load_parses(concat!(
            r#"{"case":"c1","files":["#,
            r#"{"path":"Anime/Bleach/[FFF] Bleach - 329.mkv","type":"episode","parse":{"title":"Bleach","absolute":[329]}},"#,
            r#"{"path":"Movies/Dune.2021.mkv","type":"movie","parse":{"title":"Dune","year":2021}}]}"#,
            "\n",
            r#"{"case":"c2","files":[{"path":"Movies/unknown.mkv","parse":{"title":"Dune"}}]}"#,
        ))
        .unwrap();
        let mut r = ParsedSearch::recorded("guessit+search", parses);
        let out = r.recognize(
            &case(&[
                "Anime/Bleach/[FFF] Bleach - 329.mkv",
                "Movies/Dune.2021.mkv",
            ]),
            &mut Fake,
        );
        let bleach = out[0].work.as_ref().unwrap();
        assert_eq!(bleach.ids.tmdb.as_deref(), Some("tv:30984"));
        assert!(
            (out[0].confidence - 0.85).abs() < 1e-9,
            "original title, no year"
        );
        assert_eq!(out[0].episodes[0].tvdb_absolute, Some(329));
        assert!((out[1].confidence - 0.95).abs() < 1e-9);
        let alone = r.recognize(&case(&["Movies/Dune.2021.mkv"]), &mut Fake);
        assert!(
            alone[0].work.is_none() && alone[0].parse.is_none(),
            "other case"
        );
    }

    #[test]
    fn kind_follows_type_then_numbers() {
        let line = |t: Option<&str>, season: Option<u32>| ParseLine {
            media_type: t.map(str::to_owned),
            parse: ParsedName {
                season,
                ..Default::default()
            },
            ..Default::default()
        };
        assert_eq!(search_kind(&line(Some("episode"), None)), "tv");
        assert_eq!(search_kind(&line(Some("movie"), None)), "movie");
        assert_eq!(search_kind(&line(Some("movie"), Some(1))), "tv");
        assert_eq!(search_kind(&line(None, None)), "movie");
    }

    #[test]
    fn episode_without_season_is_absolute() {
        let p = scheme_rule(&ParsedName {
            episodes: Some(vec![12.0]),
            ..Default::default()
        });
        assert_eq!((p.episodes, p.absolute), (None, Some(vec![12.0])));
        let q = scheme_rule(&ParsedName {
            season: Some(2),
            episodes: Some(vec![3.0]),
            ..Default::default()
        });
        assert_eq!(q.episodes, Some(vec![3.0]));
    }

    #[test]
    fn product_parser_variant_parses_itself() {
        let mut r = ParsedSearch::product("parser+search");
        let out = r.recognize(
            &case(&["Movies/Dune (2021)/Dune.2021.1080p.mkv"]),
            &mut Fake,
        );
        assert_eq!(
            out[0].work.as_ref().unwrap().ids.tmdb.as_deref(),
            Some("movie:438631")
        );
    }

    #[test]
    fn recorded_predictions_replay_and_validate() {
        let text = r#"{"case":"c","files":[{"path":"a.mkv","work":{"kind":"movie","ids":{"tmdb":"movie:1"}},"confidence":1.0},{"path":"b.mkv"}]}"#;
        let mut r = Recorded::new("jellyfin", load_predictions(text).unwrap());
        let out = r.recognize(&case(&["a.mkv", "b.mkv"]), &mut Fake);
        assert_eq!(
            out[0].work.as_ref().unwrap().ids.tmdb.as_deref(),
            Some("movie:1")
        );
        assert!(out[1].work.is_none());
        let other = r.recognize(&case(&["a.mkv"]), &mut Fake);
        assert!(other[0].work.is_none(), "different case, same path");
        assert!(load_predictions(r#"{"files":[{"path":"a","confidence":2}]}"#).is_err());
        let a = r#"{"files":[{"path":"a","parse":{"title":"A"}}]}"#;
        let b = r#"{"files":[{"path":"a","parse":{"title":"B"}}]}"#;
        assert!(
            load_parses(&format!("{a}\n{a}")).is_ok(),
            "identical repeat"
        );
        assert!(load_parses(&format!("{a}\n{b}")).is_err());
    }
}
