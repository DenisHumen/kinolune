// SPDX-License-Identifier: MPL-2.0
//! `pa-eval` CLI.
//!
//! ```text
//! pa-eval run [--recognizer naive|parser|abstain|scorer|tmdb|search|recorded] [--tape TAPE.jsonl]
//!             [--synthetic-tmdb RECORDS.jsonl]... [--record-tmdb OUT.jsonl] [--threshold X]
//!             [--synthetic-anime ANIME.jsonl] [--translations TITLES.jsonl]
//!             [--anime AOD.jsonl] [--catalog RECORDS.jsonl]... [--signals OUT.jsonl]
//!             [--anime-lists ANIME-LIST.xml] [--parses PARSES.jsonl] [--predictions PRED.jsonl]
//!             [--name NAME]
//!             [--kinds movie,show] [--no-validate] [--json OUT.json] [--md OUT.md]
//!             [--misses OUT.jsonl] CORPUS.jsonl...
//! pa-eval compare --baseline BASE.json --current CUR.json
//!             [--max-silent-regression-pp 0.2] [--md OUT.md]
//! pa-eval candidates [--anime AOD.jsonl] [--catalog RECORDS.jsonl]... [--k 1,3,5,10]
//!             [--no-validate] [--json OUT.json] [--md OUT.md] CORPUS.jsonl...
//! pa-eval errors --baseline BASE.json --current CUR.json [--categories A2,A3,A8]
//!             [--target-pct 30] [--md OUT.md]
//! pa-eval episodes --report CUR.json [--baseline BASE.json] [--categories A1,A2,A3,A4,A16]
//!             [--schemes anidb,tmdb] [--target-pct 97] [--md OUT.md]
//! pa-eval parse [--json OUT.json] [--md OUT.md] CORPUS.jsonl...
//! pa-eval prelabel DUMP.jsonl > PRELABELS.jsonl
//! pa-eval external [--guessit SUITE.yml]... [--anitomy DATA.json] [--source TEXT]...
//!             [--min-case-pct 85] [--json OUT.json] [--md OUT.md]
//!             [--cases OUT.jsonl] [--misses OUT.jsonl]
//! pa-eval positions --plan PLAN.json --tape TAPE.jsonl [--live] --out VERDICTS.json
//!             [--checked YYYY-MM-DD]
//! ```
//! Exit code: 0 ok, 1 regression (compare) or target missed (errors), 2
//! usage, I/O or invalid input.

use std::collections::BTreeSet;
use std::process::ExitCode;
use std::time::Instant;

use pa_eval::baseline::{ParsedSearch, Recorded, load_parses, load_predictions};
use pa_eval::provider::{Provider, ProviderError, ProviderRequest, RecordingProvider};
use pa_eval::recognizer::{Abstain, Naive, Parser};
use pa_eval::scorer::{Scorer, SignalLine};
use pa_eval::tmdb::{SyntheticTmdb, Tmdb};
use pa_eval::{Corpus, DEFAULT_THRESHOLD, Recognizer, ReplayProvider, Report, Tape};
use serde_json::Value;

/// Replays a tape and remembers the requests it could not answer, so a tape
/// can be filled for exactly the queries a recognizer makes (`--misses`).
struct MissLog {
    inner: ReplayProvider,
    missed: BTreeSet<String>,
}

impl Provider for MissLog {
    fn call(&mut self, request: &ProviderRequest) -> Result<Value, ProviderError> {
        let result = self.inner.call(request);
        if matches!(result, Err(ProviderError::TapeMiss(_))) {
            self.missed.insert(request.key());
        }
        result
    }
}

const USAGE: &str = "usage:
  pa-eval run [--recognizer naive|parser|abstain|scorer|tmdb|search|recorded] [--tape TAPE.jsonl]
              [--synthetic-tmdb RECORDS.jsonl]... [--record-tmdb OUT.jsonl] [--threshold X]
              [--synthetic-anime ANIME.jsonl] [--translations TITLES.jsonl]
              [--anime AOD.jsonl] [--catalog RECORDS.jsonl]... [--signals OUT.jsonl]
              [--anime-lists ANIME-LIST.xml] [--kinds movie,show] [--no-validate] [--json OUT.json] [--md OUT.md]
              [--parses PARSES.jsonl] [--predictions PRED.jsonl] [--name NAME]
              [--misses OUT.jsonl] CORPUS.jsonl...
  pa-eval compare --baseline BASE.json --current CUR.json
              [--max-silent-regression-pp 0.2] [--brief] [--md OUT.md]
  pa-eval candidates [--anime AOD.jsonl] [--catalog RECORDS.jsonl]... [--k 1,3,5,10]
              [--no-validate] [--json OUT.json] [--md OUT.md] CORPUS.jsonl...
  pa-eval errors --baseline BASE.json --current CUR.json [--categories A2,A3,A8]
              [--target-pct 30] [--md OUT.md]
  pa-eval episodes --report CUR.json [--baseline BASE.json] [--categories A1,A2,A3,A4,A16]
              [--schemes anidb,tmdb] [--target-pct 97] [--md OUT.md]
  pa-eval parse [--json OUT.json] [--md OUT.md] CORPUS.jsonl...
  pa-eval prelabel DUMP.jsonl > PRELABELS.jsonl
  pa-eval external [--guessit SUITE.yml]... [--anitomy DATA.json] [--source TEXT]...
              [--min-case-pct 85] [--json OUT.json] [--md OUT.md]
              [--cases OUT.jsonl] [--misses OUT.jsonl]
  pa-eval positions --plan PLAN.json --tape TAPE.jsonl [--live] --out VERDICTS.json
              [--checked YYYY-MM-DD]";

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let result = match args.first().map(String::as_str) {
        Some("run") => cmd_run(&args[1..]),
        Some("compare") => cmd_compare(&args[1..]),
        Some("candidates") => cmd_candidates(&args[1..]),
        Some("errors") => cmd_errors(&args[1..]),
        Some("episodes") => cmd_episodes(&args[1..]),
        Some("parse") => cmd_parse(&args[1..]),
        Some("prelabel") => cmd_prelabel(&args[1..]),
        Some("external") => cmd_external(&args[1..]),
        Some("positions") => cmd_positions(&args[1..]),
        Some("-h" | "--help") => {
            println!("{USAGE}");
            return ExitCode::SUCCESS;
        }
        _ => Err(USAGE.to_owned()),
    };
    match result {
        Ok(code) => code,
        Err(e) => {
            eprintln!("{e}");
            ExitCode::from(2)
        }
    }
}

/// Parsed `--flag value` pairs (switches carry an empty value).
type Opts = Vec<(String, String)>;

/// Splits `--flag value` options from positional arguments.
fn parse(
    args: &[String],
    with_value: &[&str],
    switches: &[&str],
) -> Result<(Opts, Vec<String>), String> {
    let mut opts = Vec::new();
    let mut rest = Vec::new();
    let mut it = args.iter();
    while let Some(a) = it.next() {
        if with_value.contains(&a.as_str()) {
            let v = it.next().ok_or(format!("{a} needs a value\n{USAGE}"))?;
            opts.push((a.clone(), v.clone()));
        } else if switches.contains(&a.as_str()) {
            opts.push((a.clone(), String::new()));
        } else if a.starts_with('-') {
            return Err(format!("unknown option {a}\n{USAGE}"));
        } else {
            rest.push(a.clone());
        }
    }
    Ok((opts, rest))
}

fn opt<'a>(opts: &'a Opts, name: &str) -> Option<&'a str> {
    opts.iter()
        .rev()
        .find(|(k, _)| k == name)
        .map(|(_, v)| v.as_str())
}

fn read(path: &str) -> Result<String, String> {
    std::fs::read_to_string(path).map_err(|e| format!("{path}: {e}"))
}

fn write(path: &str, text: &str) -> Result<(), String> {
    std::fs::write(path, text).map_err(|e| format!("{path}: {e}"))
}

fn cmd_run(args: &[String]) -> Result<ExitCode, String> {
    let (opts, files) = parse(
        args,
        &[
            "--recognizer",
            "--tape",
            "--threshold",
            "--json",
            "--md",
            "--misses",
            "--anime",
            "--catalog",
            "--signals",
            "--synthetic-tmdb",
            "--synthetic-anime",
            "--translations",
            "--record-tmdb",
            "--kinds",
            "--anime-lists",
            "--parses",
            "--predictions",
            "--name",
        ],
        &["--no-validate"],
    )?;
    if files.is_empty() {
        return Err(USAGE.to_owned());
    }
    let sources = ["--tape", "--synthetic-tmdb", "--record-tmdb"]
        .iter()
        .filter(|o| opt(&opts, o).is_some())
        .count();
    if sources > 1 {
        return Err("use one of --tape, --synthetic-tmdb, --record-tmdb".to_owned());
    }
    let kinds: Vec<String> = opt(&opts, "--kinds")
        .map(|k| {
            k.split(',')
                .map(|k| k.trim().to_owned())
                .filter(|k| !k.is_empty())
                .collect()
        })
        .unwrap_or_default();
    let mut scorer = None;
    let load_mappings = || match opt(&opts, "--anime-lists") {
        Some(path) => {
            let entries = pa_anime_mappings::anime_lists::parse(&read(path)?)
                .map_err(|e| format!("{path}: {e}"))?;
            let mut index = pa_anime_mappings::MappingIndex::new();
            index.add_anime_lists(entries);
            Ok::<_, String>(Some(index))
        }
        None => Ok(None),
    };
    let mappings = load_mappings()?;
    let mut recognizer: Box<dyn Recognizer> = match opt(&opts, "--recognizer").unwrap_or("naive") {
        "naive" => Box::new(Naive),
        "parser" => Box::new(Parser),
        "abstain" => Box::new(Abstain),
        // `--anime`: the anime-offline-database the app ships (META-030).
        "tmdb" => {
            let anime = match opt(&opts, "--anime") {
                Some(path) => {
                    let bytes = std::fs::read(path).map_err(|e| format!("{path}: {e}"))?;
                    Some(pa_catalog::AnimeTitles::new(
                        pa_eval::candidates::load_anime_entries(&bytes)
                            .map_err(|e| format!("{path}: {e}"))?,
                    ))
                }
                None => None,
            };
            // `--synthetic-anime`: the title cascade of META-041 on
            // synthetic Shikimori, AniList, Kitsu and Jikan.
            let cascade = opt(&opts, "--synthetic-anime").is_some();
            Box::new(Tmdb {
                mappings,
                anime,
                ai: None,
                cascade,
            })
        }
        "scorer" => {
            let index = build_index(&opts)?;
            scorer = Some(match &mappings {
                Some(m) => Scorer::with_series(
                    index,
                    pa_recognition::numbering::SeriesBook::from_mappings(m),
                ),
                None => Scorer::new(index),
            });
            Box::new(Abstain)
        }
        // META-004: a recorded external parse (`--parses`, guessit or
        // hunch) or the product parser, plus a naive TMDB search, top-1.
        "search" => match opt(&opts, "--parses") {
            Some(path) => Box::new(ParsedSearch::recorded(
                opt(&opts, "--name").unwrap_or("search"),
                load_parses(&read(path)?).map_err(|e| format!("{path}: {e}"))?,
            )),
            None => Box::new(ParsedSearch::product(
                opt(&opts, "--name").unwrap_or("parser+search"),
            )),
        },
        // META-004: recorded predictions of another system (Jellyfin…).
        "recorded" => {
            let path =
                opt(&opts, "--predictions").ok_or("--recognizer recorded needs --predictions")?;
            Box::new(Recorded::new(
                opt(&opts, "--name").unwrap_or("recorded"),
                load_predictions(&read(path)?).map_err(|e| format!("{path}: {e}"))?,
            ))
        }
        other => return Err(format!("unknown recognizer {other}")),
    };
    if opt(&opts, "--signals").is_some() && scorer.is_none() {
        return Err("--signals needs --recognizer scorer".to_owned());
    }
    let threshold = match opt(&opts, "--threshold") {
        Some(t) => t
            .parse::<f64>()
            .ok()
            .filter(|t| (0.0..=1.0).contains(t))
            .ok_or("--threshold must be in [0, 1]")?,
        None => DEFAULT_THRESHOLD,
    };
    let tape = match opt(&opts, "--tape") {
        Some(path) => Tape::parse(&read(path)?).map_err(|e| format!("{path}: {e}"))?,
        None => Tape::default(),
    };
    let docs = files
        .iter()
        .map(|f| Ok((f.clone(), read(f)?)))
        .collect::<Result<Vec<_>, String>>()?;
    let corpus = Corpus::load(&docs, opt(&opts, "--no-validate").is_none())?;

    let mut replay = MissLog {
        inner: ReplayProvider::new(tape),
        missed: BTreeSet::new(),
    };
    // `--synthetic-tmdb` may repeat: the corpus catalog and the anime
    // series TMDB lists (`tmdb-anime-catalog.jsonl`) form one search.
    let mut synthetic_records = Vec::new();
    for (_, path) in opts.iter().filter(|(k, _)| k == "--synthetic-tmdb") {
        synthetic_records.extend(
            pa_eval::candidates::load_catalog(&read(path)?).map_err(|e| format!("{path}: {e}"))?,
        );
    }
    let mut synthetic = opt(&opts, "--synthetic-tmdb")
        .is_some()
        .then(|| SyntheticTmdb::new(&synthetic_records));
    let mut recording = match opt(&opts, "--record-tmdb") {
        Some(_) => Some(RecordingProvider::new(live_tmdb()?)),
        None => None,
    };
    let tmdb: &mut dyn Provider = match (&mut synthetic, &mut recording) {
        (Some(s), _) => s,
        (_, Some(r)) => r,
        _ => &mut replay,
    };
    let mut tmdb = Some(tmdb);
    let mut with_anime = match opt(&opts, "--synthetic-anime") {
        Some(path) => {
            let mut anime = pa_eval::anime::SyntheticAnime::parse(&read(path)?)
                .map_err(|e| format!("{path}: {e}"))?;
            if let Some(path) = opt(&opts, "--translations") {
                anime = anime
                    .with_translations(&read(path)?)
                    .map_err(|e| format!("{path}: {e}"))?;
            }
            Some(pa_eval::anime::WithAnime {
                anime,
                inner: tmdb.take().expect("the TMDB provider"),
            })
        }
        None => None,
    };
    let provider: &mut dyn Provider = match &mut with_anime {
        Some(w) => w,
        None => tmdb.take().expect("the TMDB provider"),
    };

    let started = Instant::now();
    let report = match scorer.as_mut() {
        Some(s) => pa_eval::run(&corpus, s, provider, threshold),
        // Any other recognizer: AniDB numbers where they are certain.
        None => match load_mappings()? {
            Some(m) => {
                let mut with_numbers = pa_eval::one_entry::OneEntry::new(recognizer.as_mut(), m);
                pa_eval::run(&corpus, &mut with_numbers, provider, threshold)
            }
            None => pa_eval::run(&corpus, recognizer.as_mut(), provider, threshold),
        },
    };
    let report = if kinds.is_empty() {
        report
    } else {
        report.restrict_kinds(&kinds)
    };
    if let (Some(path), Some(r)) = (opt(&opts, "--record-tmdb"), recording) {
        write(path, &r.into_tape().to_jsonl())?;
    }
    let provider = replay;
    if let (Some(path), Some(s)) = (opt(&opts, "--signals"), &scorer) {
        let mut text = String::new();
        for (seq, file, m) in &s.log {
            let line = SignalLine {
                case_id: &corpus.cases[*seq].id,
                path: file,
                confidence: m.confidence,
                chosen: s.title(m.record),
                runner_up: s.title(m.signals.runner_up),
                signals: &m.signals,
                alternatives: s.alternatives(m),
            };
            text.push_str(&serde_json::to_string(&line).map_err(|e| e.to_string())?);
            text.push('\n');
        }
        write(path, &text)?;
    }
    if let Some(path) = opt(&opts, "--misses") {
        let mut text = String::new();
        for key in &provider.missed {
            text.push_str(key);
            text.push('\n');
        }
        write(path, &text)?;
    }
    eprintln!(
        "pa-eval: {} cases, {} files in {:.3} s (wall time is not part of the report)",
        report.corpus.cases,
        report.corpus.input_files,
        started.elapsed().as_secs_f64()
    );

    let json = opt(&opts, "--json");
    let md = opt(&opts, "--md");
    if let Some(path) = json {
        write(path, &report.to_json())?;
    }
    if let Some(path) = md {
        write(path, &report.to_markdown())?;
    }
    if json.is_none() && md.is_none() {
        print!("{}", report.to_markdown());
    }
    Ok(ExitCode::SUCCESS)
}

fn cmd_compare(args: &[String]) -> Result<ExitCode, String> {
    let (opts, rest) = parse(
        args,
        &[
            "--baseline",
            "--current",
            "--max-silent-regression-pp",
            "--md",
        ],
        &["--brief"],
    )?;
    if !rest.is_empty() {
        return Err(USAGE.to_owned());
    }
    let load = |name: &str| -> Result<Report, String> {
        let path = opt(&opts, name).ok_or(format!("{name} is required\n{USAGE}"))?;
        Report::from_json(&read(path)?).map_err(|e| format!("{path}: {e}"))
    };
    let baseline = load("--baseline")?;
    let current = load("--current")?;
    let max_pp = match opt(&opts, "--max-silent-regression-pp") {
        Some(v) => v
            .parse::<f64>()
            .ok()
            .filter(|v| *v >= 0.0)
            .ok_or("--max-silent-regression-pp must be a non-negative number")?,
        None => 0.2,
    };
    let cmp = pa_eval::compare(&baseline, &current, max_pp, opt(&opts, "--brief").is_some());
    match opt(&opts, "--md") {
        Some(path) => write(path, &cmp.markdown)?,
        None => print!("{}", cmp.markdown),
    }
    Ok(if cmp.regressions.is_empty() {
        ExitCode::SUCCESS
    } else {
        eprintln!("silent-error regression in: {}", cmp.regressions.join(", "));
        ExitCode::from(1)
    })
}

/// `pa-eval errors`: errors per category of two reports. Exit code 1 when a
/// category's reduction is below `--target-pct` or it has more silent
/// errors than the baseline.
fn cmd_errors(args: &[String]) -> Result<ExitCode, String> {
    let (opts, rest) = parse(
        args,
        &[
            "--baseline",
            "--current",
            "--categories",
            "--target-pct",
            "--md",
        ],
        &[],
    )?;
    if !rest.is_empty() {
        return Err(USAGE.to_owned());
    }
    let load = |name: &str| -> Result<Report, String> {
        let path = opt(&opts, name).ok_or(format!("{name} is required\n{USAGE}"))?;
        Report::from_json(&read(path)?).map_err(|e| format!("{path}: {e}"))
    };
    let (baseline, current) = (load("--baseline")?, load("--current")?);
    let categories: Vec<String> = opt(&opts, "--categories")
        .map(|c| {
            c.split(',')
                .map(|c| c.trim().to_owned())
                .filter(|c| !c.is_empty())
                .collect()
        })
        .unwrap_or_default();
    let target = match opt(&opts, "--target-pct") {
        Some(v) => v
            .parse::<f64>()
            .map_err(|_| "--target-pct must be a number")?,
        None => 30.0,
    };
    let cmp = pa_eval::errors::compare(&baseline, &current, &categories, target);
    match opt(&opts, "--md") {
        Some(path) => write(path, &cmp.markdown)?,
        None => print!("{}", cmp.markdown),
    }
    if !cmp.short.is_empty() {
        eprintln!("below {target} % fewer errors: {}", cmp.short.join(", "));
    }
    if !cmp.more_silent.is_empty() {
        eprintln!("more silent errors: {}", cmp.more_silent.join(", "));
    }
    Ok(if cmp.short.is_empty() && cmp.more_silent.is_empty() {
        ExitCode::SUCCESS
    } else {
        ExitCode::from(1)
    })
}

/// `pa-eval episodes`: episode accuracy per category and scheme. Exit
/// code 1 when an accuracy is below `--target-pct`.
/// META-024: the «Парсинг» report — field accuracy of the name parser
/// against the `parse` blocks of the corpus labels.
fn cmd_parse(args: &[String]) -> Result<ExitCode, String> {
    let (opts, rest) = parse(args, &["--json", "--md"], &[])?;
    if rest.is_empty() {
        return Err(USAGE.to_owned());
    }
    let docs = rest
        .iter()
        .map(|p| Ok((p.clone(), read(p)?)))
        .collect::<Result<Vec<_>, String>>()?;
    let report = pa_eval::parsing::score(&docs)?;
    if let Some(path) = opt(&opts, "--json") {
        write(path, &report.to_json())?;
    }
    match opt(&opts, "--md") {
        Some(path) => write(path, &report.to_markdown())?,
        None => print!("{}", report.to_markdown()),
    }
    Ok(ExitCode::SUCCESS)
}

/// The parser's reading of every name of a library dump, for the labelling
/// tool (META-019). The dump has no labels yet, so it is not a corpus.
fn cmd_prelabel(args: &[String]) -> Result<ExitCode, String> {
    let [path] = args else {
        return Err(USAGE.to_owned());
    };
    print!("{}", pa_eval::parsing::prelabel(&read(path)?)?);
    Ok(ExitCode::SUCCESS)
}

/// Parser accuracy on guessit/anitomy test cases (META-023). `--cases` and
/// `--misses` hold upstream test text: write them only into the git-ignored
/// cache.
fn cmd_external(args: &[String]) -> Result<ExitCode, String> {
    use pa_eval::external;
    let (opts, rest) = parse(
        args,
        &[
            "--guessit",
            "--anitomy",
            "--source",
            "--min-case-pct",
            "--json",
            "--md",
            "--cases",
            "--misses",
        ],
        &[],
    )?;
    if !rest.is_empty() {
        return Err(USAGE.to_owned());
    }
    let all = |name: &str| -> Vec<&str> {
        opts.iter()
            .filter(|(k, _)| k == name)
            .map(|(_, v)| v.as_str())
            .collect()
    };
    let mut suites = Vec::new();
    for path in all("--guessit") {
        let stem = path
            .rsplit(['/', '\\'])
            .next()
            .unwrap_or(path)
            .trim_end_matches(".yml")
            .trim_end_matches(".yaml");
        let stem = stem.strip_prefix("guessit-").unwrap_or(stem);
        let name = format!("guessit/{stem}");
        suites.push((name.clone(), external::guessit_suite(&name, &read(path)?)));
    }
    if let Some(path) = opt(&opts, "--anitomy") {
        suites.push(("anitomy".to_owned(), external::anitomy_suite(&read(path)?)?));
    }
    if suites.is_empty() {
        return Err(format!("give --guessit and/or --anitomy\n{USAGE}"));
    }
    let sources = all("--source").into_iter().map(str::to_owned).collect();
    let report = external::score(&suites, sources);
    let jsonl = |items: Vec<String>| {
        let mut s = items.join("\n");
        s.push('\n');
        s
    };
    if let Some(path) = opt(&opts, "--cases") {
        let lines = suites
            .iter()
            .flat_map(|(_, s)| s.cases.iter())
            .map(|c| serde_json::to_string(c).unwrap_or_default())
            .collect();
        write(path, &jsonl(lines))?;
    }
    if let Some(path) = opt(&opts, "--misses") {
        let lines = report
            .misses
            .iter()
            .map(|m| serde_json::to_string(m).unwrap_or_default())
            .collect();
        write(path, &jsonl(lines))?;
    }
    if let Some(path) = opt(&opts, "--json") {
        write(path, &report.to_json())?;
    }
    match opt(&opts, "--md") {
        Some(path) => write(path, &report.to_markdown())?,
        None => print!("{}", report.to_markdown()),
    }
    if let Some(min) = opt(&opts, "--min-case-pct") {
        let min = min
            .parse::<f64>()
            .map_err(|_| "--min-case-pct must be a number")?;
        let got = report.guessit_case_pct();
        if got + 1e-9 < min {
            eprintln!("guessit case accuracy {got:.2} % is below the threshold {min} %");
            return Ok(ExitCode::from(1));
        }
        eprintln!("guessit case accuracy {got:.2} % (threshold {min} %)");
    }
    Ok(ExitCode::SUCCESS)
}

fn cmd_episodes(args: &[String]) -> Result<ExitCode, String> {
    let (opts, rest) = parse(
        args,
        &[
            "--report",
            "--baseline",
            "--categories",
            "--schemes",
            "--target-pct",
            "--md",
        ],
        &[],
    )?;
    if !rest.is_empty() {
        return Err(USAGE.to_owned());
    }
    let load = |path: &str| -> Result<Report, String> {
        Report::from_json(&read(path)?).map_err(|e| format!("{path}: {e}"))
    };
    let current = load(opt(&opts, "--report").ok_or(format!("--report is required\n{USAGE}"))?)?;
    let baseline = opt(&opts, "--baseline").map(load).transpose()?;
    let list = |name: &str, default: &str| -> Vec<String> {
        opt(&opts, name)
            .unwrap_or(default)
            .split(',')
            .map(|c| c.trim().to_owned())
            .filter(|c| !c.is_empty())
            .collect()
    };
    let categories = list("--categories", "A1,A2,A3,A4,A16");
    let schemes = list("--schemes", "anidb,tmdb");
    let target = match opt(&opts, "--target-pct") {
        Some(v) => v
            .parse::<f64>()
            .map_err(|_| "--target-pct must be a number")?,
        None => 97.0,
    };
    let (md, short) =
        pa_eval::episodes::table(&current, baseline.as_ref(), &categories, &schemes, target);
    match opt(&opts, "--md") {
        Some(path) => write(path, &md)?,
        None => print!("{md}"),
    }
    if short.is_empty() {
        Ok(ExitCode::SUCCESS)
    } else {
        eprintln!("episode accuracy below {target} %: {}", short.join(", "));
        Ok(ExitCode::from(1))
    }
}

/// A live TMDB client for `--record-tmdb`: the user's key from
/// `TMDB_API_KEY`, the default language (`ru-RU`, as the app), an in-memory
/// cache. A recorded tape holds TMDB data: keep it local (TMDB terms), do
/// not commit it.
fn live_tmdb() -> Result<pa_catalog::pa_metadata::tmdb::TmdbClient, String> {
    use pa_catalog::pa_metadata::{cache::MemoryCache, tmdb};
    let key = std::env::var("TMDB_API_KEY")
        .ok()
        .filter(|k| !k.trim().is_empty())
        .ok_or("--record-tmdb needs the TMDB_API_KEY environment variable")?;
    Ok(tmdb::TmdbClient::live(
        tmdb::TmdbConfig::default(),
        Some(&key),
        std::sync::Arc::new(MemoryCache::default()),
    ))
}

/// Live TMDB and TheTVDB for `positions --live`: the user's keys from
/// `TMDB_API_KEY`, `TVDB_API_KEY` (and `TVDB_PIN` if the key needs one).
/// A provider without a key answers "unavailable", so its checks stay
/// unchecked.
struct LiveProviders {
    tmdb: Option<pa_catalog::pa_metadata::tmdb::TmdbClient>,
    tvdb: Option<pa_catalog::pa_metadata::tvdb::TvdbClient>,
}

impl LiveProviders {
    fn from_env() -> Self {
        use pa_catalog::pa_metadata::cache::MemoryCache;
        use pa_catalog::pa_metadata::tvdb::{TvdbClient, TvdbConfig};
        let var = |name: &str| std::env::var(name).ok().filter(|v| !v.trim().is_empty());
        let tvdb = var("TVDB_API_KEY").map(|key| {
            TvdbClient::live(
                TvdbConfig::default(),
                Some(&key),
                std::sync::Arc::new(MemoryCache::default()),
            )
            .with_pin(var("TVDB_PIN").as_deref())
        });
        Self {
            tmdb: live_tmdb().ok(),
            tvdb,
        }
    }
}

impl Provider for LiveProviders {
    fn call(&mut self, request: &ProviderRequest) -> Result<Value, ProviderError> {
        match request.provider.as_str() {
            "tmdb" => match &self.tmdb {
                Some(c) => c.answer(request),
                None => Err(ProviderError::Unavailable("no TMDB_API_KEY".into())),
            },
            "tvdb" => match &self.tvdb {
                Some(c) => pa_eval::positions::tvdb_answer(c, request),
                None => Err(ProviderError::Unavailable("no TVDB_API_KEY".into())),
            },
            other => Err(ProviderError::BadRequest(format!(
                "unknown provider {other}"
            ))),
        }
    }
}

/// META-025: checks the draft positions of corpus v0 (the generator's
/// `--plan`) against TMDB and TheTVDB and writes the verdict file. Answers
/// come from `--tape`; with `--live` the requests the tape lacks go to the
/// live providers and are added to it (the tape holds provider data: keep
/// it local, never commit it). Exit code 1 if some checks stay unchecked.
fn cmd_positions(args: &[String]) -> Result<ExitCode, String> {
    use pa_eval::positions;
    let (opts, rest) = parse(
        args,
        &["--plan", "--tape", "--out", "--checked"],
        &["--live"],
    )?;
    if !rest.is_empty() {
        return Err(USAGE.to_owned());
    }
    let need = |name: &str| opt(&opts, name).ok_or(format!("positions needs {name}\n{USAGE}"));
    let plan_path = need("--plan")?;
    let tape_path = need("--tape")?;
    let out = need("--out")?;
    let plan: positions::Plan =
        serde_json::from_str(&read(plan_path)?).map_err(|e| format!("{plan_path}: {e}"))?;
    let tape = match std::fs::read_to_string(tape_path) {
        Ok(text) => Tape::parse(&text).map_err(|e| format!("{tape_path}: {e}"))?,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound && opt(&opts, "--live").is_some() => {
            Tape::default()
        }
        Err(e) => return Err(format!("{tape_path}: {e}")),
    };
    let mut live = opt(&opts, "--live").map(|_| LiveProviders::from_env());
    let mut provider = positions::Layered {
        tape,
        live: live.as_mut().map(|l| l as &mut dyn Provider),
        recorded: 0,
    };
    let outcome = positions::check(&plan, &mut provider);
    if provider.recorded > 0 {
        write(tape_path, &provider.tape.to_jsonl())?;
    }
    let checked = opt(&opts, "--checked").unwrap_or("unknown");
    let verdicts = positions::verdicts(&outcome, checked);
    let text = serde_json::to_string_pretty(&verdicts).map_err(|e| e.to_string())? + "\n";
    write(out, &text)?;
    eprintln!(
        "pa-eval positions: {} recorded; {}",
        provider.recorded, verdicts["summary"]
    );
    let errors = positions::errors(&outcome);
    for e in errors.iter().take(5) {
        eprintln!("  unchecked: {e}");
    }
    if errors.len() > 5 {
        eprintln!("  ... {} more reasons", errors.len() - 5);
    }
    Ok(if errors.is_empty() {
        ExitCode::SUCCESS
    } else {
        ExitCode::from(1)
    })
}

/// Title index from `--anime` and `--catalog` options.
fn build_index(opts: &Opts) -> Result<pa_recognition::title::TitleIndex, String> {
    use pa_eval::candidates;
    let mut records = Vec::new();
    if let Some(path) = opt(opts, "--anime") {
        let bytes = std::fs::read(path).map_err(|e| format!("{path}: {e}"))?;
        records.extend(candidates::load_anime(&bytes).map_err(|e| format!("{path}: {e}"))?);
    }
    for (_, path) in opts.iter().filter(|(k, _)| k == "--catalog") {
        records.extend(candidates::load_catalog(&read(path)?).map_err(|e| format!("{path}: {e}"))?);
    }
    Ok(pa_recognition::title::TitleIndex::from_records(records))
}

fn cmd_candidates(args: &[String]) -> Result<ExitCode, String> {
    use pa_eval::candidates;
    let (opts, files) = parse(
        args,
        &["--anime", "--catalog", "--k", "--json", "--md"],
        &["--no-validate"],
    )?;
    if files.is_empty() {
        return Err(USAGE.to_owned());
    }
    let ks: Vec<usize> = match opt(&opts, "--k") {
        Some(list) => list
            .split(',')
            .map(|k| k.trim().parse::<usize>().ok().filter(|k| *k > 0))
            .collect::<Option<_>>()
            .ok_or("--k must be a comma-separated list of positive integers")?,
        None => candidates::DEFAULT_KS.to_vec(),
    };
    let started = Instant::now();
    let index = build_index(&opts)?;
    let built = started.elapsed();

    let docs = files
        .iter()
        .map(|f| Ok((f.clone(), read(f)?)))
        .collect::<Result<Vec<_>, String>>()?;
    let corpus = Corpus::load(&docs, opt(&opts, "--no-validate").is_none())?;
    let started = Instant::now();
    let report = candidates::evaluate(&corpus, &index, &ks);
    let elapsed = started.elapsed();
    eprintln!(
        "pa-eval: index {} records / {} titles built in {:.3} s; {} units searched in {:.3} s \
         ({:.3} ms each; wall time is not part of the report)",
        index.len(),
        index.title_count(),
        built.as_secs_f64(),
        report.overall.items,
        elapsed.as_secs_f64(),
        elapsed.as_secs_f64() * 1000.0 / report.overall.items.max(1) as f64,
    );
    let json = opt(&opts, "--json");
    let md = opt(&opts, "--md");
    if let Some(path) = json {
        write(path, &report.to_json())?;
    }
    if let Some(path) = md {
        write(path, &report.to_markdown())?;
    }
    if json.is_none() && md.is_none() {
        print!("{}", report.to_markdown());
    }
    Ok(ExitCode::SUCCESS)
}
