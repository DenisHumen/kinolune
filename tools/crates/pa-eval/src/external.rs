// SPDX-License-Identifier: MPL-2.0
//! Parser accuracy on the test cases of other open-source name parsers
//! (META-023): guessit (LGPL-3.0) YAML suites and anitomy (MPL-2.0)
//! `test/data.json`.
//!
//! The upstream files are **not** stored in this repository: they are fetched
//! at pinned commits into a git-ignored cache by
//! `tools/recognition-eval/external/fetch.sh` and read from there. This
//! module converts each upstream case into a `parse` block of the corpus
//! vocabulary ([`Case`]) and scores `pa_recognition::parse` on the compared
//! fields (03 §2.2): `title`, `year`, `season`, `episodes`, `absolute`,
//! `release_group`, `resolution`, `source`. Reports hold aggregate numbers
//! only, never upstream case text.
//!
//! Comparison rules:
//! - only fields present in an upstream expectation are compared;
//! - strings case-insensitively with collapsed white space;
//! - lists (episodes, seasons) as sets of numbers;
//! - `source` and `resolution` are mapped to one vocabulary on both sides
//!   (guessit normalizes `BluRay` → `Blu-ray`, our parser keeps the text as
//!   written, anitomy keeps `1280x720` where guessit says `720p`);
//! - guessit has no absolute numbering: an expected `episode` without an
//!   expected `season` also matches our `absolute` when `episodes` is empty
//!   (`Show - 105` is absolute 105 for us, episode 105 for guessit).
//!
//! A case passes top-1 when every compared field of the first hypothesis
//! matches, and N-best when any hypothesis matches all of them.

use std::collections::BTreeMap;
use std::fmt::Write as _;

use pa_recognition::parse::parse;
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

use crate::metrics::{ratio, round6};

/// Fields of the corpus `parse` block that are compared.
pub const FIELDS: [&str; 8] = [
    "title",
    "year",
    "season",
    "episodes",
    "absolute",
    "release_group",
    "resolution",
    "source",
];

/// One upstream case converted to the corpus `parse` vocabulary.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Case {
    /// Suite name (`guessit/episodes`, `anitomy`…).
    pub suite: String,
    /// Input string as given upstream (path or file name).
    pub input: String,
    /// Expected values of the compared fields, corpus field names.
    pub parse: Map<String, Value>,
}

/// Cases of one upstream file, plus the cases that were skipped.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Suite {
    pub cases: Vec<Case>,
    /// Negative cases (`? -name`: guessit expects *not* to match).
    pub skipped_negative: usize,
    /// Cases that need non-default guessit options (`options:`).
    pub skipped_options: usize,
    /// Cases without any compared field.
    pub skipped_no_fields: usize,
}

// ---------------------------------------------------------------------------
// guessit YAML (the subset its test suites use)
// ---------------------------------------------------------------------------

fn strip_comment(line: &str) -> &str {
    let bytes = line.as_bytes();
    let mut quote: Option<u8> = None;
    for (i, &b) in bytes.iter().enumerate() {
        match quote {
            Some(q) if b == q => quote = None,
            Some(_) => {}
            None if b == b'\'' || b == b'"' => {
                // A quote opens a quoted scalar only at its start.
                let prev = line[..i].trim_end();
                if prev.is_empty()
                    || prev.ends_with(':')
                    || prev.ends_with('-')
                    || prev.ends_with('?')
                    || prev.ends_with('[')
                    || prev.ends_with(',')
                {
                    quote = Some(b);
                }
            }
            None if b == b'#' && (i == 0 || bytes[i - 1] == b' ' || bytes[i - 1] == b'\t') => {
                return &line[..i];
            }
            None => {}
        }
    }
    line
}

fn unquote(s: &str) -> String {
    let s = s.trim();
    if s.len() >= 2 {
        let (f, l) = (s.as_bytes()[0], s.as_bytes()[s.len() - 1]);
        if (f == b'"' && l == b'"') || (f == b'\'' && l == b'\'') {
            let inner = &s[1..s.len() - 1];
            return if f == b'\'' {
                inner.replace("''", "'")
            } else {
                inner.replace("\\\"", "\"").replace("\\\\", "\\")
            };
        }
    }
    s.to_owned()
}

/// A YAML 1.1 plain or quoted scalar, or a flow list.
fn scalar(raw: &str) -> Value {
    let s = raw.trim();
    if s.is_empty() || s == "~" || s == "null" {
        return Value::Null;
    }
    if s.starts_with('[') && s.ends_with(']') {
        let inner = &s[1..s.len() - 1];
        return Value::Array(
            inner
                .split(',')
                .map(str::trim)
                .filter(|p| !p.is_empty())
                .map(scalar)
                .collect(),
        );
    }
    if s.starts_with('"') || s.starts_with('\'') {
        return Value::String(unquote(s));
    }
    match s {
        "true" | "True" | "yes" => return Value::Bool(true),
        "false" | "False" | "no" => return Value::Bool(false),
        _ => {}
    }
    let digits = s.strip_prefix(['-', '+']).unwrap_or(s);
    if !digits.is_empty()
        && digits.bytes().all(|b| b.is_ascii_digit())
        && (digits == "0" || !digits.starts_with('0'))
        && let Ok(n) = s.parse::<i64>()
    {
        return Value::from(n);
    }
    if digits.bytes().filter(|&b| b == b'.').count() == 1
        && digits.bytes().all(|b| b.is_ascii_digit() || b == b'.')
        && !digits.starts_with('.')
        && !digits.ends_with('.')
        && let Ok(f) = s.parse::<f64>()
    {
        return Value::from(f);
    }
    Value::String(s.to_owned())
}

/// Reads one guessit test YAML file into raw `(input, expected)` pairs,
/// keeping the `-`/`+` key prefixes. Keys without a value share the
/// expectation of the following key, as in guessit's `test_yml.py`.
fn guessit_raw(text: &str) -> Vec<(String, Map<String, Value>)> {
    let mut out: Vec<(String, Map<String, Value>)> = Vec::new();
    let mut pending: Vec<String> = Vec::new();
    let mut current: Option<Map<String, Value>> = None;
    let mut last_key: Option<String> = None;
    let mut nested_under: Option<String> = None;

    let flush = |out: &mut Vec<(String, Map<String, Value>)>,
                 pending: &mut Vec<String>,
                 current: &mut Option<Map<String, Value>>| {
        if let Some(map) = current.take() {
            for k in pending.drain(..) {
                out.push((k, map.clone()));
            }
        }
    };

    for raw in text.lines() {
        let line = strip_comment(raw).trim_end();
        if line.trim().is_empty() {
            continue;
        }
        if let Some(key) = line.strip_prefix("? ") {
            if current.is_some() {
                flush(&mut out, &mut pending, &mut current);
            }
            pending.push(unquote(key));
            last_key = None;
            nested_under = None;
            continue;
        }
        let (body, indent) = if let Some(rest) = line.strip_prefix(": ") {
            current = Some(Map::new());
            (rest, 0usize)
        } else {
            let indent = line.len() - line.trim_start().len();
            (line.trim_start(), indent)
        };
        let Some(map) = current.as_mut() else {
            continue;
        };
        if let Some(item) = body
            .strip_prefix("- ")
            .or_else(|| (body == "-").then_some(""))
        {
            if let Some(k) = &last_key {
                let entry = map.entry(k.clone()).or_insert(Value::Array(Vec::new()));
                if !entry.is_array() {
                    *entry = Value::Array(Vec::new());
                }
                if let Value::Array(a) = entry {
                    a.push(scalar(item));
                }
            }
            continue;
        }
        let Some((k, v)) = body.split_once(':') else {
            continue;
        };
        let k = unquote(k);
        if indent > 2 {
            // Nested mapping (`options:`); remember that it exists only.
            if let Some(parent) = &nested_under
                && let Some(Value::Object(m)) = map.get_mut(parent)
            {
                m.insert(k, scalar(v));
            }
            continue;
        }
        let value = scalar(v);
        if value.is_null() {
            map.insert(k.clone(), Value::Object(Map::new()));
            nested_under = Some(k.clone());
        } else {
            map.insert(k.clone(), value);
            nested_under = None;
        }
        last_key = Some(k);
    }
    flush(&mut out, &mut pending, &mut current);
    out
}

fn as_list(v: &Value) -> Vec<Value> {
    match v {
        Value::Array(a) => a.clone(),
        Value::Object(m) if m.is_empty() => Vec::new(),
        other => vec![other.clone()],
    }
}

fn number(v: &Value) -> Option<f64> {
    match v {
        Value::Number(n) => n.as_f64(),
        Value::String(s) => s.trim().parse::<f64>().ok(),
        _ => None,
    }
}

fn numbers(v: &Value) -> Option<Value> {
    let list: Option<Vec<Value>> = as_list(v)
        .iter()
        .map(|x| number(x).map(Value::from))
        .collect();
    list.filter(|l| !l.is_empty()).map(Value::Array)
}

fn text(v: &Value) -> Option<String> {
    match v {
        Value::String(s) => Some(s.clone()),
        Value::Number(n) => Some(n.to_string()),
        Value::Array(a) if a.len() == 1 => text(&a[0]),
        _ => None,
    }
}

/// Converts the guessit field map of one case into the corpus vocabulary.
fn guessit_parse(expected: &Map<String, Value>) -> Map<String, Value> {
    let mut p = Map::new();
    for (k, v) in expected {
        if v.is_null() {
            continue;
        }
        match k.as_str() {
            "title" => {
                if let Some(t) = text(v) {
                    p.insert("title".into(), Value::String(t));
                }
            }
            "year" => {
                if let Some(n) = number(v) {
                    p.insert("year".into(), Value::from(n));
                }
            }
            "season" => {
                if let Some(n) = numbers(v) {
                    p.insert("season".into(), n);
                }
            }
            "episode" => {
                if let Some(n) = numbers(v) {
                    p.insert("episodes".into(), n);
                }
            }
            "absolute_episode" => {
                if let Some(n) = numbers(v) {
                    p.insert("absolute".into(), n);
                }
            }
            "release_group" => {
                if let Some(t) = text(v) {
                    p.insert("release_group".into(), Value::String(t));
                }
            }
            "screen_size" => {
                if let Some(t) = text(v) {
                    p.insert("resolution".into(), Value::String(t));
                }
            }
            "source" => {
                if let Some(t) = text(v) {
                    p.insert("source".into(), Value::String(t));
                }
            }
            _ => {}
        }
    }
    p
}

/// Converts one guessit test YAML file (`suite` names it in reports).
pub fn guessit_suite(suite: &str, yaml: &str) -> Suite {
    let mut out = Suite::default();
    for (key, expected) in guessit_raw(yaml) {
        if key == "__default__" {
            continue;
        }
        let input = key.trim_start_matches([' ', '+', '-']).to_owned();
        let prefix = &key[..key.len() - input.len()];
        if prefix.contains('-') {
            out.skipped_negative += 1;
            continue;
        }
        if expected.contains_key("options") {
            out.skipped_options += 1;
            continue;
        }
        let parse = guessit_parse(&expected);
        if parse.is_empty() {
            out.skipped_no_fields += 1;
            continue;
        }
        out.cases.push(Case {
            suite: suite.to_owned(),
            input,
            parse,
        });
    }
    out
}

/// Converts anitomy's `test/data.json`.
pub fn anitomy_suite(json: &str) -> Result<Suite, String> {
    let data: Vec<Value> = serde_json::from_str(json).map_err(|e| format!("anitomy: {e}"))?;
    let mut out = Suite::default();
    for e in data {
        let Some(input) = e["input"].as_str() else {
            continue;
        };
        let Some(o) = e["output"].as_object() else {
            continue;
        };
        let mut p = Map::new();
        for (k, v) in o {
            match k.as_str() {
                "title" => {
                    if let Some(t) = text(v) {
                        p.insert("title".into(), Value::String(t));
                    }
                }
                "year" => {
                    if let Some(n) = number(v) {
                        p.insert("year".into(), Value::from(n));
                    }
                }
                "season" => {
                    if let Some(n) = numbers(v) {
                        p.insert("season".into(), n);
                    }
                }
                "episode" => {
                    if let Some(n) = numbers(v) {
                        p.insert("episodes".into(), n);
                    }
                }
                "release_group" => {
                    if let Some(t) = text(v) {
                        p.insert("release_group".into(), Value::String(t));
                    }
                }
                "video_resolution" => {
                    if let Some(t) = text(v) {
                        p.insert("resolution".into(), Value::String(t));
                    }
                }
                "source" => {
                    if let Some(t) = text(v) {
                        p.insert("source".into(), Value::String(t));
                    }
                }
                _ => {}
            }
        }
        if p.is_empty() {
            out.skipped_no_fields += 1;
            continue;
        }
        out.cases.push(Case {
            suite: "anitomy".into(),
            input: input.to_owned(),
            parse: p,
        });
    }
    Ok(out)
}

// ---------------------------------------------------------------------------
// Normalization
// ---------------------------------------------------------------------------

fn squash(s: &str) -> String {
    s.split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .to_lowercase()
}

/// Maps a source as written (`BDRip`, `WEB-DL`) or a guessit value
/// (`Blu-ray`, `Web`) to one vocabulary (guessit's).
pub fn canonical_source(s: &str) -> String {
    let k: String = s
        .chars()
        .filter(|c| c.is_alphanumeric())
        .collect::<String>()
        .to_lowercase();
    let k = k.as_str();
    let uhd = k.starts_with("uhd") || k.starts_with("ultrahd") || k.starts_with("4kuhd");
    let rest = k
        .trim_start_matches("ultrahd")
        .trim_start_matches("4kuhd")
        .trim_start_matches("uhd");
    let blu = |r: &str| {
        matches!(
            r,
            "bluray"
                | "bd"
                | "bdrip"
                | "brrip"
                | "bdremux"
                | "bdmv"
                | "bd25"
                | "bd50"
                | "bdr"
                | "blurayrip"
                | "bluray1080p"
                | "brip"
                | "remux"
                | "blurayremux"
                | "bluraymux"
                | "bdmux"
                | "brmux"
                | "bdripmux"
                | "brripmux"
        )
    };
    if uhd && blu(rest) {
        return "ultra hd blu-ray".into();
    }
    if uhd && matches!(rest, "tv" | "hdtv") {
        return "ultra hdtv".into();
    }
    if blu(k) {
        return "blu-ray".into();
    }
    let v = match k {
        "web" | "webdl" | "webrip" | "webhd" | "webdlrip" | "webhdrip" | "webcap" | "webmux"
        | "webuhd" | "dlmux" | "webdlmux" => "web",
        "hdtv" | "hdtvrip" | "hdrip" | "hdtvmux" => "hdtv",
        "ahdtv" | "analoghdtv" => "analog hdtv",
        "pdtv" | "dvb" | "dvbrip" | "dtv" | "digitaltv" | "pdtvrip" | "dtvrip" | "hdtvdvb" => {
            "digital tv"
        }
        "sdtv" | "tvrip" | "tv" => "tv",
        "dsr" | "dsrip" | "satrip" | "dthrip" | "dth" | "satellite" | "ds" => "satellite",
        "dvd" | "dvdrip" | "dvdr" | "dvd5" | "dvd9" | "dvdremux" | "dvdmux" | "videots"
        | "dvdiso" | "r5" | "dvdscr" | "dvdscreener" => "dvd",
        "hddvd" | "hddvdrip" => "hd-dvd",
        "vhs" | "vhsrip" => "vhs",
        "ld" | "laserdisc" | "ldrip" => "laserdisc",
        "cam" | "camrip" | "camera" => "camera",
        "hdcam" | "hdcamera" => "hd camera",
        "ts" | "telesync" | "tsrip" | "pdvd" => "telesync",
        "hdts" | "hdtelesync" => "hd telesync",
        "tc" | "telecine" => "telecine",
        "hdtc" | "hdtelecine" => "hd telecine",
        "wp" | "workprint" => "workprint",
        "ppv" | "payperview" | "ppvrip" => "pay-per-view",
        "vod" | "vodrip" | "videoondemand" => "video on demand",
        "dm" | "digitalmaster" | "dmrip" => "digital master",
        _ => return squash(s),
    };
    v.into()
}

/// Maps a resolution as written (`4K`, `1280x720`, `480P`) to one form.
pub fn canonical_resolution(s: &str) -> String {
    let k = s.trim().to_lowercase();
    match k.as_str() {
        "4k" | "uhd" | "2160p" | "4k uhd" => return "2160p".into(),
        "8k" | "4320p" => return "4320p".into(),
        "2k" => return "1440p".into(),
        _ => {}
    }
    // `1080p25`: the frame rate is not part of the size.
    if let Some((h, fps)) = k.split_once('p')
        && h.parse::<u32>().is_ok()
        && fps.parse::<u32>().is_ok()
    {
        return format!("{h}p");
    }
    if let Some((w, h)) = k.split_once(['x', '×', '*'])
        && w.trim().parse::<u32>().is_ok()
        && let Ok(h) = h.trim().trim_end_matches('p').parse::<u32>()
        && matches!(h, 360 | 480 | 540 | 576 | 720 | 1080 | 1440 | 2160 | 4320)
    {
        return format!("{h}p");
    }
    k
}

fn norm_field(field: &str, v: &Value) -> Option<Value> {
    match field {
        "title" | "release_group" => text(v).map(|t| Value::String(squash(&t))),
        "source" => text(v).map(|t| Value::String(canonical_source(&t))),
        "resolution" => text(v).map(|t| Value::String(canonical_resolution(&t))),
        "year" => number(v).map(|n| Value::String(n.to_string())),
        _ => {
            let mut items: Vec<String> = as_list(v)
                .iter()
                .filter_map(number)
                .map(|n| n.to_string())
                .collect();
            items.sort();
            items.dedup();
            (!items.is_empty())
                .then(|| Value::Array(items.into_iter().map(Value::String).collect()))
        }
    }
}

fn field_ok(field: &str, expected: &Map<String, Value>, got: &Value) -> bool {
    let Some(e) = expected.get(field).and_then(|v| norm_field(field, v)) else {
        return false;
    };
    let get = |k: &str| got.get(k).and_then(|v| norm_field(k, v));
    if get(field).as_ref() == Some(&e) {
        return true;
    }
    // A multi-season pack: `season` is the first, `seasons` all of them.
    if field == "season" && get("seasons").as_ref() == Some(&e) {
        return true;
    }
    // guessit has no absolute numbering.
    field == "episodes"
        && !expected.contains_key("season")
        && get("episodes").is_none()
        && get("absolute").as_ref() == Some(&e)
}

// ---------------------------------------------------------------------------
// Scoring and report
// ---------------------------------------------------------------------------

/// Labelled and correct counts of one field.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct FieldCount {
    pub labelled: usize,
    pub correct: usize,
}

/// Accuracy of one suite (or of a group of suites).
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct SuiteCounts {
    pub cases: usize,
    pub cases_top1: usize,
    pub cases_nbest: usize,
    pub fields: usize,
    pub fields_correct: usize,
    pub skipped_negative: usize,
    pub skipped_options: usize,
    pub skipped_no_fields: usize,
    pub case_accuracy: Option<f64>,
    pub nbest_accuracy: Option<f64>,
    pub field_accuracy: Option<f64>,
    pub per_field: BTreeMap<String, FieldCount>,
}

impl SuiteCounts {
    fn finish(&mut self) {
        let r = |a, b| ratio(a, b).map(round6);
        self.case_accuracy = r(self.cases_top1, self.cases);
        self.nbest_accuracy = r(self.cases_nbest, self.cases);
        self.field_accuracy = r(self.fields_correct, self.fields);
    }

    fn add(&mut self, o: &SuiteCounts) {
        self.cases += o.cases;
        self.cases_top1 += o.cases_top1;
        self.cases_nbest += o.cases_nbest;
        self.fields += o.fields;
        self.fields_correct += o.fields_correct;
        self.skipped_negative += o.skipped_negative;
        self.skipped_options += o.skipped_options;
        self.skipped_no_fields += o.skipped_no_fields;
        for (k, v) in &o.per_field {
            let e = self.per_field.entry(k.clone()).or_default();
            e.labelled += v.labelled;
            e.correct += v.correct;
        }
    }
}

/// A case that failed top-1 (for local analysis only: holds upstream text,
/// so it is never committed).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Miss {
    pub suite: String,
    pub input: String,
    pub fields: Vec<String>,
    pub expected: Map<String, Value>,
    pub got: Value,
}

/// The external-suites report.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct ExternalReport {
    pub parser_version: String,
    /// Upstream sources with their pinned revisions, as given by the caller.
    pub sources: Vec<String>,
    pub suites: BTreeMap<String, SuiteCounts>,
    /// All guessit suites together (the META-023 target).
    pub guessit: SuiteCounts,
    #[serde(skip)]
    pub misses: Vec<Miss>,
}

/// Scores the parser on converted suites `(name, suite)`.
pub fn score(suites: &[(String, Suite)], sources: Vec<String>) -> ExternalReport {
    let mut report = ExternalReport {
        parser_version: pa_recognition::parse::PARSER_VERSION.to_owned(),
        sources,
        ..Default::default()
    };
    for (name, suite) in suites {
        let mut c = SuiteCounts {
            skipped_negative: suite.skipped_negative,
            skipped_options: suite.skipped_options,
            skipped_no_fields: suite.skipped_no_fields,
            ..Default::default()
        };
        for case in &suite.cases {
            let hyps: Vec<Value> = parse(&case.input)
                .hypotheses
                .iter()
                .map(|h| serde_json::to_value(&h.parsed).unwrap_or(Value::Null))
                .collect();
            let first = hyps.first().cloned().unwrap_or(Value::Null);
            let mut bad = Vec::new();
            for field in FIELDS {
                if !case.parse.contains_key(field) {
                    continue;
                }
                let ok = field_ok(field, &case.parse, &first);
                c.fields += 1;
                let e = c.per_field.entry(field.to_owned()).or_default();
                e.labelled += 1;
                if ok {
                    c.fields_correct += 1;
                    e.correct += 1;
                } else {
                    bad.push(field.to_owned());
                }
            }
            c.cases += 1;
            if bad.is_empty() {
                c.cases_top1 += 1;
            } else {
                report.misses.push(Miss {
                    suite: name.clone(),
                    input: case.input.clone(),
                    fields: bad,
                    expected: case.parse.clone(),
                    got: first.clone(),
                });
            }
            if hyps.iter().any(|h| {
                FIELDS
                    .iter()
                    .filter(|f| case.parse.contains_key(**f))
                    .all(|f| field_ok(f, &case.parse, h))
            }) {
                c.cases_nbest += 1;
            }
        }
        c.finish();
        if name.starts_with("guessit") {
            report.guessit.add(&c);
        }
        report.suites.insert(name.clone(), c);
    }
    report.guessit.finish();
    report
}

fn pct(x: Option<f64>) -> String {
    x.map_or_else(|| "—".to_owned(), |v| format!("{:.1} %", v * 100.0))
}

impl ExternalReport {
    pub fn to_json(&self) -> String {
        let mut s = serde_json::to_string_pretty(self).unwrap_or_default();
        s.push('\n');
        s
    }

    /// Top-1 case accuracy over all guessit suites, in percent.
    pub fn guessit_case_pct(&self) -> f64 {
        self.guessit.case_accuracy.unwrap_or(0.0) * 100.0
    }

    pub fn to_markdown(&self) -> String {
        let mut o = String::new();
        let _ = writeln!(o, "## Парсер на тест-кейсах guessit и anitomy\n");
        let _ = writeln!(
            o,
            "Парсер `pa-recognition` {}. Источники: {}.\n",
            self.parser_version,
            self.sources.join("; ")
        );
        let _ = writeln!(
            o,
            "Кейс засчитан, если совпали все сравниваемые поля из ожидания ({}).\n",
            FIELDS.map(|f| format!("`{f}`")).join(", ")
        );
        let _ = writeln!(
            o,
            "| Набор | Кейсов | Кейс top-1 | Кейс N-best | Поля | Пропущено (neg/options/без полей) |"
        );
        let _ = writeln!(o, "|---|---:|---:|---:|---:|---|");
        let row = |o: &mut String, name: &str, c: &SuiteCounts| {
            let _ = writeln!(
                o,
                "| {name} | {} | {} | {} | {} | {}/{}/{} |",
                c.cases,
                pct(c.case_accuracy),
                pct(c.nbest_accuracy),
                pct(c.field_accuracy),
                c.skipped_negative,
                c.skipped_options,
                c.skipped_no_fields
            );
        };
        for (name, c) in &self.suites {
            row(&mut o, name, c);
        }
        row(&mut o, "**guessit, всего**", &self.guessit);
        let _ = writeln!(o, "\n### По полям\n");
        let names: Vec<&String> = self.suites.keys().collect();
        let _ = write!(o, "| Поле | guessit, всего |");
        for n in &names {
            let _ = write!(o, " {n} |");
        }
        let _ = writeln!(o);
        let _ = write!(o, "|---|---:|");
        for _ in &names {
            let _ = write!(o, "---:|");
        }
        let _ = writeln!(o);
        let cell = |c: Option<&FieldCount>| match c {
            Some(f) if f.labelled > 0 => format!(
                "{:.1} % ({}/{})",
                f.correct as f64 * 100.0 / f.labelled as f64,
                f.correct,
                f.labelled
            ),
            _ => "—".into(),
        };
        for f in FIELDS {
            let _ = write!(o, "| `{f}` | {} |", cell(self.guessit.per_field.get(f)));
            for n in &names {
                let _ = write!(o, " {} |", cell(self.suites[*n].per_field.get(f)));
            }
            let _ = writeln!(o);
        }
        o
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const YAML: &str = "? __default__\n: type: episode\n\n\
? Show.S01E02.720p.HDTV.x264-GRP.mkv\n: title: Show\n  season: 1\n  episode: 2\n  screen_size: 720p\n  source: HDTV\n  release_group: GRP\n\n\
? A.Show.1x03.mkv\n? A Show 1x03.avi   # same\n: title: A Show\n  season: 1\n  episode:\n  - 3\n  -episode_title: X\n\n\
? -Negative.S01E01\n: title: Nope\n\n\
? Opt.mkv\n: options: -t movie\n  title: Opt\n\n\
? Nested.mkv\n: options:\n    type: movie\n  title: Nested\n";

    #[test]
    fn reads_guessit_subset() {
        let s = guessit_suite("guessit/t", YAML);
        assert_eq!(s.cases.len(), 3, "{:?}", s.cases);
        assert_eq!(s.skipped_negative, 1);
        assert_eq!(s.skipped_options, 2);
        assert_eq!(s.cases[0].parse["resolution"], "720p");
        assert_eq!(s.cases[1].input, "A.Show.1x03.mkv");
        assert_eq!(s.cases[2].input, "A Show 1x03.avi");
        assert_eq!(s.cases[2].parse["episodes"], serde_json::json!([3.0]));
        assert!(!s.cases[2].parse.contains_key("episode_title"));
    }

    #[test]
    fn scores_with_normalization() {
        let s = guessit_suite("guessit/t", YAML);
        let r = score(&[("guessit/t".into(), s)], vec![]);
        assert_eq!(r.guessit.cases, 3);
        assert_eq!(r.guessit.cases_top1, 3, "{:?}", r.misses);
    }

    #[test]
    fn vocabularies() {
        assert_eq!(canonical_source("BluRay"), canonical_source("Blu-ray"));
        assert_eq!(canonical_source("BDRip"), "blu-ray");
        assert_eq!(canonical_source("WEB-DL"), canonical_source("Web"));
        assert_eq!(
            canonical_source("UHD BluRay"),
            canonical_source("Ultra HD Blu-ray")
        );
        assert_eq!(canonical_source("DVDRip"), "dvd");
        assert_eq!(canonical_resolution("1280x720"), "720p");
        assert_eq!(canonical_resolution("4K"), "2160p");
        assert_eq!(canonical_resolution("720x432"), "720x432");
    }

    #[test]
    fn anitomy_json() {
        let j = r#"[{"input":"[G]_T_-_01_[720p].mkv","output":{"release_group":"G","title":"T","episode":"01","video_resolution":"1280x720","file_extension":"mkv"}}]"#;
        let s = anitomy_suite(j).unwrap();
        assert_eq!(s.cases.len(), 1);
        assert_eq!(s.cases[0].parse["episodes"], serde_json::json!([1.0]));
    }
}
