// SPDX-License-Identifier: MPL-2.0
//! For how many works of the recognition corpus an internet trailer is
//! found (UI-036), asked of the live TMDB with the calls the app makes:
//!
//! ```text
//! TMDB_API_KEY=… cargo run --release -p pa-trailers --example share -- \
//!     [--picks OUT.tsv] tools/recognition-eval/corpus/v0/*.jsonl
//! ```
//!
//! Prints counts only: answers of TMDB are not published. `--picks` writes
//! the chosen videos to a local file, to check that their site plays them.

use std::collections::{BTreeMap, BTreeSet};
use std::fmt::Write as _;
use std::sync::Arc;

use pa_metadata::cache::MemoryCache;
use pa_metadata::tmdb::{MediaKind, TmdbClient, TmdbConfig};

const UI_LANGUAGES: [&str; 3] = ["en", "ru", "uk"];

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let mut args: Vec<String> = std::env::args().skip(1).collect();
    let mut picks_file = None;
    if let Some(i) = args.iter().position(|a| a == "--picks") {
        args.remove(i);
        if i >= args.len() {
            return Err("--picks needs a file".into());
        }
        picks_file = Some(args.remove(i));
    }
    // (group, TMDB kind, id): every work once.
    let mut works: BTreeSet<(String, bool, u64)> = BTreeSet::new();
    for file in &args {
        for line in std::fs::read_to_string(file)?.lines() {
            let case: serde_json::Value = serde_json::from_str(line)?;
            for w in case["labels"]["works"].as_array().into_iter().flatten() {
                let Some((kind, id)) = w["ids"]["tmdb"].as_str().and_then(|t| t.split_once(':'))
                else {
                    continue;
                };
                let movie = kind == "movie";
                let anime = w["kind"] == "anime";
                let group = match (anime, movie) {
                    (true, true) => "anime films",
                    (true, false) => "anime series",
                    (false, true) => "films",
                    (false, false) => "series",
                };
                works.insert((group.to_owned(), movie, id.parse()?));
            }
        }
    }
    let key = std::env::var("TMDB_API_KEY").ok();
    let tmdb = TmdbClient::live(
        TmdbConfig::default(),
        key.as_deref(),
        Arc::new(MemoryCache::default()),
    );
    // group → (works, found per UI language, in that very language).
    let mut table: BTreeMap<&str, (u32, [u32; 3], [u32; 3])> = BTreeMap::new();
    let mut unknown = 0;
    let mut picks = String::new();
    for (group, movie, id) in &works {
        let kind = if *movie {
            MediaKind::Movie
        } else {
            MediaKind::Tv
        };
        let original = match tmdb.details(kind, *id) {
            Ok(d) => d.original_language,
            Err(e) => {
                eprintln!("{} {id}: {e}", kind.as_str());
                unknown += 1;
                continue;
            }
        };
        let row = table.entry(group).or_default();
        row.0 += 1;
        for (i, ui) in UI_LANGUAGES.iter().enumerate() {
            let languages = pa_trailers::preferred_languages(ui, original.as_deref());
            let body = tmdb.videos(kind, *id, &pa_trailers::include_video_language(&languages))?;
            let videos = pa_trailers::parse_tmdb_videos(&body)?;
            if let Some(t) = pa_trailers::pick_online(&videos, &languages) {
                row.1[i] += 1;
                row.2[i] += u32::from(t.language.as_deref() == Some(*ui));
                writeln!(
                    picks,
                    "{group}\t{ui}\t{}:{id}\t{}\t{}",
                    kind.as_str(),
                    t.site.as_str(),
                    t.key
                )?;
            }
        }
    }
    println!("| Group | Works | en | ru (in Russian) | uk (in Ukrainian) |");
    println!("|---|---:|---:|---:|---:|");
    let pct = |n: u32, of: u32| 100.0 * f64::from(n) / f64::from(of.max(1));
    for (group, (n, found, own)) in &table {
        println!(
            "| {group} | {n} | {:.1} % | {:.1} % ({:.0} %) | {:.1} % ({:.0} %) |",
            pct(found[0], *n),
            pct(found[1], *n),
            pct(own[1], *n),
            pct(found[2], *n),
            pct(own[2], *n),
        );
    }
    println!("not answered by TMDB: {unknown}");
    if let Some(file) = picks_file {
        std::fs::write(file, picks)?;
    }
    Ok(())
}
