// SPDX-License-Identifier: MPL-2.0
//! META-020 done-when on corpus v0 (train + dev; the test split stays
//! closed) and the META-020 regression cases (`corpus/regression/
//! meta-020.jsonl`: remakes dated by a later release, which the titles
//! leave undecided): the opt-in LLM fallback of the metadata run, with a
//! scripted model in place of the user's (no live LLM). On v0 alone no
//! undecided work has its answer among the search's candidates, so v0
//! shows the safety and the regression cases show the gain.
//!
//! - off or without the consent to send names, not one request is made
//!   and every decision stays as it was;
//! - only works the search left undecided (`p < 0.70`) reach the model,
//!   and a request carries the file name with at most two folders, never
//!   the full path;
//! - a model that knows the answer raises Coverage on those works, and no
//!   model — not even one that always answers wrong — adds a silent error:
//!   a match the model helped with stays below `auto`.

use std::collections::HashMap;
use std::sync::{Arc, Mutex};

use pa_catalog::metadata::{AUTO, AiFallback, REVIEW};
use pa_catalog::pa_ai::{AiError, AiProvider, AiReply, AiRequest, AiSettings, ProviderKind};
use pa_eval::corpus::Corpus;
use pa_eval::metrics::{ItemOutcome, WorkOutcome};
use pa_eval::tmdb::{SyntheticTmdb, Tmdb};
use pa_eval::{Report, run};
use pa_recognition::title::TitleRecord;

const DIR: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/../../recognition-eval");

/// Titles and year of a labelled work.
type Work = (Vec<String>, Option<u16>);

/// Clue text (file name with up to two folders) → its labelled work;
/// `None` when two labels share the clue.
type Truth = HashMap<String, Option<Work>>;

/// What the scripted model answers.
#[derive(Clone, Copy, PartialEq)]
enum Script {
    /// The labelled work when it is among the candidates, else "none".
    Truth,
    /// Always a candidate that is not the labelled work, fully sure.
    Wrong,
}

/// A scripted model: reads the clue and the numbered candidates of a
/// `rank_request` and answers from the corpus labels.
struct Scripted {
    script: Script,
    /// Clue text (file name with up to two folders) → titles and year of
    /// its labelled work; `None` when two labels share the clue.
    truth: Truth,
    asked: Mutex<Vec<String>>,
}

impl AiProvider for Scripted {
    fn kind(&self) -> ProviderKind {
        ProviderKind::Local
    }

    fn complete(&self, request: &AiRequest) -> Result<AiReply, AiError> {
        let text = request.user_text();
        self.asked.lock().unwrap().push(text.clone());
        let lines: Vec<&str> = text.lines().collect();
        let clue = lines
            .iter()
            .position(|l| *l == "File:")
            .and_then(|i| lines.get(i + 1))
            .copied()
            .unwrap_or_default();
        let truth = self.truth.get(clue).cloned().flatten();
        let candidates: Vec<(usize, bool)> = lines
            .iter()
            .filter_map(|l| {
                let (n, rest) = l.split_once(". ")?;
                let n: usize = n.parse().ok()?;
                Some((n, truth.as_ref().is_some_and(|t| is_truth(rest, t))))
            })
            .collect();
        let pick = match self.script {
            Script::Truth => candidates.iter().find(|c| c.1).map_or(0, |c| c.0),
            Script::Wrong => candidates.iter().find(|c| !c.1).map_or(0, |c| c.0),
        };
        let confidence = match self.script {
            Script::Truth => 0.9,
            Script::Wrong => 1.0,
        };
        Ok(AiReply {
            text: format!("{{\"pick\": {pick}, \"confidence\": {confidence}}}"),
            via: ProviderKind::Local,
        })
    }
}

/// `Title / Original (1995) [movie]` names the work with `titles` and `year`.
fn is_truth(line: &str, (titles, year): &Work) -> bool {
    let line = line.rsplit_once(" [").map_or(line, |(l, _)| l);
    let (names, got_year) = match line.rsplit_once(" (") {
        Some((names, y)) => match y.trim_end_matches(')').parse::<u16>() {
            Ok(y) => (names, Some(y)),
            Err(_) => (line, None),
        },
        None => (line, None),
    };
    if let (Some(a), Some(b)) = (got_year, *year)
        && a != b
    {
        return false;
    }
    names
        .split(" / ")
        .any(|n| titles.iter().any(|t| t.eq_ignore_ascii_case(n.trim())))
}

/// The file name with up to two parent folders, as `NameClue` cuts it.
fn clue_of(path: &str) -> String {
    let parts: Vec<&str> = path.split('/').filter(|s| !s.is_empty()).collect();
    parts[parts.len().saturating_sub(3)..].join("/")
}

fn read(path: &str) -> String {
    std::fs::read_to_string(format!("{DIR}/{path}")).unwrap()
}

fn catalog() -> Vec<TitleRecord> {
    let mut records = Vec::new();
    for f in [
        "baselines/v0/title-catalog.jsonl",
        "baselines/v0/tmdb-anime-catalog.jsonl",
    ] {
        records.extend(pa_eval::candidates::load_catalog(&read(f)).unwrap());
    }
    records
}

/// Corpus v0 train + dev and the META-020 regression cases: remakes whose
/// file is dated by a later release, so the year is off for every version
/// and the titles alone leave the work undecided.
fn corpus() -> Corpus {
    let docs: Vec<(String, String)> = [
        "corpus/v0/train.jsonl",
        "corpus/v0/dev.jsonl",
        "corpus/regression/meta-020.jsonl",
    ]
    .iter()
    .map(|name| ((*name).to_owned(), read(name)))
    .collect();
    Corpus::load(&docs, true).unwrap()
}

fn truth(
    corpus: &Corpus,
    records: &[TitleRecord],
) -> Truth {
    let by_tmdb: HashMap<&str, &TitleRecord> = records
        .iter()
        .filter_map(|r| Some((r.ids.get("tmdb")?.as_str(), r)))
        .collect();
    let mut out: Truth = HashMap::new();
    for case in &corpus.cases {
        for label in &case.labels.files {
            let Some(work) = label
                .work
                .as_ref()
                .and_then(|r| case.labels.works.iter().find(|w| &w.reference == r))
            else {
                continue;
            };
            let Some(record) = work.ids.tmdb.as_deref().and_then(|t| by_tmdb.get(t)) else {
                continue;
            };
            let value = Some((record.titles.clone(), record.year));
            let key = clue_of(&label.path);
            match out.get(&key) {
                Some(old) if *old != value => {
                    out.insert(key, None);
                }
                Some(_) => {}
                None => {
                    out.insert(key, value);
                }
            }
        }
    }
    out
}

fn evaluate(corpus: &Corpus, records: &[TitleRecord], ai: Option<AiFallback>) -> Report {
    let mut tmdb = SyntheticTmdb::new(records);
    let mut recognizer = Tmdb {
        ai,
        ..Tmdb::default()
    };
    run(corpus, &mut recognizer, &mut tmdb, REVIEW)
}

fn scripted(
    script: Script,
    truth: &Truth,
) -> Arc<Scripted> {
    Arc::new(Scripted {
        script,
        truth: truth.clone(),
        asked: Mutex::new(Vec::new()),
    })
}

fn settings(names: bool) -> AiSettings {
    AiSettings::local("http://localhost:11434/v1", "scripted").with_names(names)
}

/// Decided: a work at the review threshold or above.
fn decided(i: &ItemOutcome) -> bool {
    i.work != WorkOutcome::None && i.confidence.is_some_and(|c| c >= REVIEW)
}

fn silent(items: &[ItemOutcome], threshold: f64) -> usize {
    items
        .iter()
        .filter(|i| i.work == WorkOutcome::Wrong && i.confidence.is_some_and(|c| c >= threshold))
        .count()
}

#[test]
fn llm_fallback_on_corpus_v0() {
    let corpus = corpus();
    let records = catalog();
    let truth = truth(&corpus, &records);
    let base = evaluate(&corpus, &records, None);
    let low: Vec<&ItemOutcome> = base
        .items
        .iter()
        .filter(|i| i.scorable() && !decided(i))
        .collect();
    assert!(!low.is_empty(), "corpus v0 has works with p < 0.70");

    // Off, or on without the consent to send names: not one request, the
    // same decisions.
    for settings in [AiSettings::default().with_names(true), settings(false)] {
        let model = scripted(Script::Truth, &truth);
        let report = evaluate(
            &corpus,
            &records,
            Some(AiFallback::new(model.clone(), settings)),
        );
        assert_eq!(report.items, base.items);
        assert!(model.asked.lock().unwrap().is_empty());
    }

    // A model that knows the answer.
    let model = scripted(Script::Truth, &truth);
    let with = evaluate(
        &corpus,
        &records,
        Some(AiFallback::new(model.clone(), settings(true))),
    );
    let asked = model.asked.lock().unwrap().clone();
    if std::env::var_os("META020_DEBUG").is_some() {
        for i in &low {
            eprintln!(
                "LOW {} {} {:?} {:?}",
                i.case_id, i.path, i.work, i.confidence
            );
        }
        for a in &asked {
            eprintln!("ASKED {a:?}");
        }
    }
    assert!(!asked.is_empty());
    for text in &asked {
        let clue = text.lines().nth(1).unwrap();
        assert!(clue.split('/').count() <= 3, "{clue}");
        assert!(!clue.starts_with('/'), "{clue}");
    }
    assert_eq!(base.items.len(), with.items.len());
    let mut gained = 0;
    let mut wrong_new = 0;
    for (b, w) in base.items.iter().zip(&with.items) {
        assert_eq!((&b.case_id, &b.path), (&w.case_id, &w.path));
        if decided(b) || !b.scorable() {
            // Decided works never reach the model.
            assert_eq!(b, w, "{} {}", b.case_id, b.path);
            continue;
        }
        if decided(w) {
            assert!(w.confidence.unwrap() < AUTO, "{} {}", w.case_id, w.path);
            match w.work {
                WorkOutcome::Correct => gained += 1,
                _ => wrong_new += 1,
            }
        }
    }
    let coverage = |r: &Report| {
        r.items
            .iter()
            .filter(|i| i.scorable() && decided(i))
            .count()
    };
    eprintln!(
        "META-020 corpus v0 train+dev + regression: p<0.70 items {}, decided with the model {gained} \
         (wrong {wrong_new}); coverage@0.70 {} -> {}; silent@0.92 {} -> {}",
        low.len(),
        coverage(&base),
        coverage(&with),
        silent(&base.items, AUTO),
        silent(&with.items, AUTO),
    );
    assert!(gained > 0, "Coverage grows on the works with p < 0.70");
    assert_eq!(wrong_new, 0);
    assert!(coverage(&with) > coverage(&base));
    assert_eq!(silent(&with.items, AUTO), silent(&base.items, AUTO));
    assert_eq!(silent(&with.items, REVIEW), silent(&base.items, REVIEW));

    // A model that is always wrong: whatever it makes the run take stays
    // «check this», no silent error appears.
    let liar = scripted(Script::Wrong, &truth);
    let lied = evaluate(
        &corpus,
        &records,
        Some(AiFallback::new(liar, settings(true))),
    );
    assert_eq!(silent(&lied.items, AUTO), silent(&base.items, AUTO));
    for (b, l) in base.items.iter().zip(&lied.items) {
        if b != l {
            assert!(!decided(b), "{} {}", b.case_id, b.path);
            assert!(
                l.confidence.is_none_or(|c| c < AUTO),
                "{} {}",
                l.case_id,
                l.path
            );
        }
    }
}
