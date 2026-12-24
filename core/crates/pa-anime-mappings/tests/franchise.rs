// SPDX-License-Identifier: MPL-2.0
//! META-044: franchises of anime-offline-database. `franchise-index.jsonl`
//! holds the entries of «Toaru Majutsu no Index» with everything upstream
//! relates to them (release 2026-45, ODbL-1.0, fewer synonyms).

use std::fmt::Write as _;

use pa_anime_mappings::offline_db::{self, OfflineEntry, bundle_header, read_bundle, write_bundle};

const INDEX: &str = include_str!("fixtures/franchise-index.jsonl");

fn parse(jsonl: &str) -> Vec<OfflineEntry> {
    offline_db::parse_upstream_jsonl(jsonl.as_bytes())
        .unwrap()
        .1
}

fn find<'a>(entries: &'a [OfflineEntry], title: &str) -> &'a OfflineEntry {
    entries.iter().find(|e| e.title == title).unwrap()
}

#[test]
fn index_railgun_and_accelerator_are_one_franchise() {
    let entries = parse(INDEX);
    let index = find(&entries, "Toaru Majutsu no Index");
    let franchise = index.franchise.unwrap();
    let mut parts: Vec<&OfflineEntry> = entries
        .iter()
        .filter(|e| e.franchise == Some(franchise) && e.kind == "TV")
        .collect();
    parts.sort_by_key(|e| e.released().unwrap_or(u32::MAX));
    let order: Vec<(Option<u32>, &str)> = parts
        .iter()
        .map(|e| (e.released(), e.title.as_str()))
        .collect();
    assert_eq!(
        order,
        [
            (Some(200_810), "Toaru Majutsu no Index"),
            (Some(200_910), "Toaru Kagaku no Railgun"),
            (Some(201_010), "Toaru Majutsu no Index II"),
            (Some(201_304), "Toaru Kagaku no Railgun S"),
            (Some(201_810), "Toaru Majutsu no Index III"),
            (Some(201_907), "Toaru Kagaku no Accelerator"),
            (Some(202_001), "Toaru Kagaku no Railgun T"),
            (Some(202_610), "Toaru Anbu no Item"),
            (None, "Toaru Kagaku no Railgun 4th Season"),
        ]
    );
    // Titles that only share a crossover with it, and specials.
    for other in ["Heavy Object", "Ookami-san to Shichinin no Nakama-tachi"] {
        assert_eq!(find(&entries, other).franchise, None, "{other}");
    }
    assert!(
        entries
            .iter()
            .filter(|e| e.kind == "SPECIAL")
            .all(|e| e.franchise.is_none())
    );
}

#[test]
fn the_bundle_keeps_franchises_and_reads_an_old_one() {
    let (meta, entries) = offline_db::parse_upstream_jsonl(INDEX.as_bytes()).unwrap();
    let mut out = Vec::new();
    write_bundle(&mut out, &bundle_header(&meta, "2026-45", ""), &entries).unwrap();
    let (_, back) = read_bundle(out.as_slice()).unwrap();
    let of = |list: &[OfflineEntry], t: &str| {
        let e = find(list, t);
        (e.franchise, e.month)
    };
    for t in ["Toaru Majutsu no Index", "Heavy Object"] {
        assert_eq!(of(&back, t), of(&entries, t));
    }
    let old = String::from_utf8(out)
        .unwrap()
        .lines()
        .map(|l| {
            let mut v: serde_json::Value = serde_json::from_str(l).unwrap();
            let v = v.as_object_mut().unwrap();
            v.remove("franchise");
            v.remove("month");
            serde_json::to_string(v).unwrap() + "\n"
        })
        .collect::<String>();
    let (_, old) = read_bundle(old.as_bytes()).unwrap();
    assert!(old.iter().all(|e| e.franchise.is_none()));
}

/// Synthetic upstream: `(title, sites it is on, titles it is related to)`.
fn upstream(rows: &[(&str, &[&str], &[&str])]) -> String {
    let url = |title: &str, site: &str| {
        let id = rows.iter().position(|r| r.0 == title).unwrap() + 1;
        let page = if site == "anidb.net" || site == "anilist.co" || site == "myanimelist.net" {
            "anime"
        } else {
            "a"
        };
        format!("https://{site}/{page}/{id}")
    };
    let mut out = String::from(
        "{\"license\":{\"name\":\"ODbL v1.0\"},\"repository\":\"x\",\"lastUpdate\":\"2026-11-08\"}\n",
    );
    for (title, sites, related) in rows {
        let sources: Vec<String> = sites.iter().map(|s| url(title, s)).collect();
        let related: Vec<String> = related
            .iter()
            .flat_map(|r| sites.iter().map(move |s| url(r, s)))
            .collect();
        let row = serde_json::json!({
            "sources": sources, "title": title, "type": "TV", "episodes": 12,
            "animeSeason": {"season": "SPRING", "year": 2020}, "relatedAnime": related,
        });
        writeln!(out, "{row}").unwrap();
    }
    out
}

const CORE: &[&str] = &["anidb.net", "anilist.co", "myanimelist.net"];
const ALL: &[&str] = &[
    "anidb.net",
    "anilist.co",
    "myanimelist.net",
    "kitsu.app",
    "livechart.me",
    "anisearch.com",
];

fn franchises(rows: &[(&str, &[&str], &[&str])]) -> Vec<Option<u32>> {
    parse(&upstream(rows)).iter().map(|e| e.franchise).collect()
}

#[test]
fn a_link_needs_more_than_one_site() {
    let one = &["anidb.net"][..];
    assert_eq!(
        franchises(&[("Kaiju", one, &["Kaiju Zero"]), ("Kaiju Zero", one, &[])]),
        [None, None]
    );
    assert_eq!(
        franchises(&[("Kaiju", CORE, &["Kaiju Zero"]), ("Kaiju Zero", CORE, &[])]),
        [Some(1), Some(1)]
    );
}

#[test]
fn another_name_needs_all_sites_and_a_small_group() {
    let rows = |sites| franchises(&[("Bakemono", sites, &["Nisemono"]), ("Nisemono", sites, &[])]);
    assert_eq!(rows(CORE), [None, None]);
    assert_eq!(rows(ALL), [Some(1), Some(1)]);

    // Two long series with one crossover stay two franchises.
    let names: Vec<String> = ["Detective", "Gentleman"]
        .iter()
        .flat_map(|n| (1..=7).map(move |i| format!("{n} {i}")))
        .collect();
    let related: Vec<Vec<&str>> = (0..14)
        .map(|i| match i {
            0 => vec![names[1].as_str(), names[7].as_str()],
            6 | 13 => vec![],
            i => vec![names[i + 1].as_str()],
        })
        .collect();
    let rows: Vec<(&str, &[&str], &[&str])> = (0..14)
        .map(|i| (names[i].as_str(), ALL, related[i].as_slice()))
        .collect();
    let found = franchises(&rows);
    assert_eq!(found[..7], [Some(1); 7]);
    assert_eq!(found[7..], [Some(2); 7]);
}

#[test]
fn a_common_first_word_is_not_a_name() {
    let filler: Vec<String> = (0..70).map(|i| format!("Kidou Thing{i}")).collect();
    let mut rows: Vec<(&str, &[&str], &[&str])> = vec![
        (
            "Kidou Senshi",
            CORE,
            &["Kidou Senshi Zeta", "Kidou Keisatsu"],
        ),
        ("Kidou Senshi Zeta", CORE, &[]),
        ("Kidou Keisatsu", CORE, &[]),
    ];
    rows.extend(filler.iter().map(|t| (t.as_str(), CORE, &[][..])));
    assert_eq!(franchises(&rows)[..3], [Some(1), Some(1), None]);
}

/// The whole upstream file (`tools/anime-mappings/upstream.env`), never
/// committed: `PA_ANIME_UPSTREAM=<jsonl> cargo test -p pa-anime-mappings
/// --test franchise -- --ignored --nocapture`.
#[test]
#[ignore = "needs the upstream database"]
fn whole_database() {
    let bytes = std::fs::read(std::env::var("PA_ANIME_UPSTREAM").unwrap()).unwrap();
    let start = std::time::Instant::now();
    let (_, entries) = offline_db::parse_upstream_jsonl(bytes.as_slice()).unwrap();
    let mut sizes = std::collections::HashMap::<u32, usize>::new();
    for f in entries.iter().filter_map(|e| e.franchise) {
        *sizes.entry(f).or_default() += 1;
    }
    println!(
        "{} entries, {} franchises, {} parts, largest {:?}, {:?}",
        entries.len(),
        sizes.len(),
        sizes.values().sum::<usize>(),
        sizes.values().max(),
        start.elapsed()
    );
    let of = |t: &str| {
        entries
            .iter()
            .find(|e| e.title == t && e.kind == "TV")
            .unwrap()
            .franchise
    };
    assert_eq!(
        of("Toaru Majutsu no Index"),
        of("Toaru Kagaku no Accelerator")
    );
    assert_eq!(of("Steins;Gate"), of("Steins;Gate 0"));
    assert_eq!(of("Bakemonogatari"), of("Nisemonogatari"));
    assert_ne!(of("Meitantei Conan"), of("Lupin III"));
    assert!(of("Meitantei Conan").is_some() && of("Lupin III").is_some());
    assert!(sizes.values().max() < Some(&150));
}
