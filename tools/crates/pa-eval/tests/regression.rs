// SPDX-License-Identifier: MPL-2.0
//! Regression cases from the owner's reports (`corpus/regression`), run
//! through the META-013 library matcher on their own synthetic TMDB.
//!
//! BUG-011: a film named by the title before its subtitle is decided alone
//! when it is the only candidate of the year; a shared head stays with the
//! user, and an exact title still wins over a subtitled one.
//!
//! META-041: titles in Russian or Ukrainian found by their variants.

use pa_eval::Recognizer;
use pa_eval::anime::{SyntheticAnime, WithAnime};
use pa_eval::corpus::Corpus;
use pa_eval::tmdb::{SyntheticTmdb, Tmdb};
use pa_recognition::title::TitleRecord;

const DIR: &str = concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/../../recognition-eval/corpus/regression"
);

/// The `auto` threshold of the metadata run (`pa_catalog::metadata::AUTO`).
const AUTO: f64 = 0.92;

fn load(name: &str) -> (Corpus, SyntheticTmdb) {
    let path = format!("{DIR}/{name}.jsonl");
    let text = std::fs::read_to_string(&path).unwrap();
    let corpus = Corpus::load(&[(path, text)], true).unwrap();
    let records: Vec<TitleRecord> = std::fs::read_to_string(format!("{DIR}/{name}-tmdb.jsonl"))
        .unwrap()
        .lines()
        .filter(|l| !l.trim().is_empty())
        .map(|l| serde_json::from_str(l).unwrap())
        .collect();
    (corpus, SyntheticTmdb::new(&records))
}

#[test]
fn bug_011_title_before_the_subtitle() {
    let (corpus, mut tmdb) = load("bug-011");
    assert_eq!(corpus.cases.len(), 4);
    for case in &corpus.cases {
        let out = Tmdb::default().recognize(&case.input, &mut tmdb);
        assert_eq!(out.len(), 1, "{}", case.id);
        let p = &out[0];
        let got = p.work.as_ref().and_then(|w| w.ids.tmdb.clone());
        let truth = case.labels.works[0].ids.tmdb.clone();
        if case.id == "bug011-shared-head-tie" {
            // Two films share the head and the year: never decided alone.
            assert!(
                p.confidence < AUTO,
                "{}: {got:?} at {}",
                case.id,
                p.confidence
            );
        } else {
            assert_eq!(got, truth, "{}", case.id);
            assert!(p.confidence >= AUTO, "{}: {}", case.id, p.confidence);
        }
    }
}

/// META-041: Russian and Ukrainian titles the (synthetic) TMDB knows only
/// in another script. The search also tries the title without service
/// words and its transliteration (`Наруто` → `Naruto`, `Zhmurki` →
/// `Жмурки`): those are found `auto`; names that need a translation
/// (`Блич`, `Тетрадь смерти`, `Кіборги`) or are spelled otherwise
/// (`Кланнад`, `Мушиси`, `sudby`) stay with the user, never a wrong work.
#[test]
fn meta_041_transliterated_titles() {
    let (corpus, mut tmdb) = load("meta-041");
    assert_eq!(corpus.cases.len(), 32);
    let found_by_variants = [
        "meta041-naruto",
        "meta041-bakuman",
        "meta041-gintama",
        "meta041-bakemonogatari",
        "meta041-toradora",
        "meta041-zhmurki",
        "meta041-kholop",
        "meta041-ekipazh",
        "meta041-dvizhenie-vverkh",
        "meta041-dovbush",
    ];
    for case in &corpus.cases {
        let out = Tmdb::default().recognize(&case.input, &mut tmdb);
        assert_eq!(out.len(), 1, "{}", case.id);
        let p = &out[0];
        let got = p.work.as_ref().and_then(|w| w.ids.tmdb.clone());
        let truth = case.labels.works[0].ids.tmdb.clone();
        if found_by_variants.contains(&case.id.as_str()) {
            assert_eq!(got, truth, "{}", case.id);
            assert!(p.confidence >= AUTO, "{}: {}", case.id, p.confidence);
        } else {
            assert!(
                got.is_none() || got == truth,
                "{}: a wrong work {got:?}",
                case.id
            );
            assert!(p.confidence < AUTO, "{}: {}", case.id, p.confidence);
        }
    }
}

/// META-041, the cascade: the same corpus with synthetic Shikimori,
/// AniList, Kitsu and MyAnimeList (Jikan) answering. A Russian title
/// Shikimori knows gives the romaji, AniList the English and Japanese
/// names, TMDB finds the work by them (two databases agree: `auto`);
/// romaji written in Cyrillic is found in Kitsu or Jikan. Ukrainian titles
/// Shikimori does not know, and spellings no database has, stay with the
/// user (a translator is the remainder), never a wrong work.
#[test]
fn meta_041_title_cascade() {
    let (corpus, tmdb) = load("meta-041");
    let anime = SyntheticAnime::parse(
        &std::fs::read_to_string(format!("{DIR}/meta-041-anime.jsonl")).unwrap(),
    )
    .unwrap();
    let mut tmdb = tmdb;
    let mut provider = WithAnime {
        inner: &mut tmdb,
        anime,
    };
    let not_found = [
        "meta041-mushishi",
        "meta041-ironiya-sudby",
        "meta041-cyborgs",
        "meta041-jujutsu-kaisen-uk",
        "meta041-attack-on-titan-uk",
        "meta041-one-piece-uk",
    ];
    let mut found = 0;
    for case in &corpus.cases {
        let mut recognizer = Tmdb {
            cascade: true,
            ..Tmdb::default()
        };
        let out = recognizer.recognize(&case.input, &mut provider);
        let p = &out[0];
        let got = p.work.as_ref().and_then(|w| w.ids.tmdb.clone());
        let truth = case.labels.works[0].ids.tmdb.clone();
        assert!(
            got.is_none() || got == truth || p.confidence < AUTO,
            "{}: a wrong work {got:?} at {}",
            case.id,
            p.confidence
        );
        if not_found.contains(&case.id.as_str()) {
            assert!(p.confidence < AUTO, "{}: {}", case.id, p.confidence);
        } else {
            assert_eq!(got, truth, "{}", case.id);
            assert!(p.confidence >= AUTO, "{}: {}", case.id, p.confidence);
            found += 1;
        }
    }
    // Twice as many and more as the transliteration alone (10 of 32).
    assert_eq!(found, 26);
}

/// META-041, the anime-offline-database on the device: Ukrainian names it
/// has and Shikimori does not (`Магічна битва`, `Атака титанів` — the
/// latter also the name of a film) are found by the entry's other names;
/// nothing else changes, and a name no database has stays with the user.
#[test]
fn meta_041_local_titles() {
    let (corpus, mut tmdb) = load("meta-041");
    let read = |name: &str| std::fs::read_to_string(format!("{DIR}/{name}.jsonl")).unwrap();
    let entries = read("meta-041-titles")
        .lines()
        .map(|l| serde_json::from_str(l).unwrap())
        .collect();
    let mut provider = WithAnime {
        inner: &mut tmdb,
        anime: SyntheticAnime::parse(&read("meta-041-anime")).unwrap(),
    };
    let mut recognizer = Tmdb {
        cascade: true,
        anime: Some(pa_catalog::AnimeTitles::new(entries)),
        ..Tmdb::default()
    };
    let mut undecided = Vec::new();
    for case in &corpus.cases {
        let out = recognizer.recognize(&case.input, &mut provider);
        let got = out[0].work.as_ref().and_then(|w| w.ids.tmdb.clone());
        if out[0].confidence < AUTO || got.is_none() {
            undecided.push(case.id.as_str());
        } else {
            assert_eq!(got, case.labels.works[0].ids.tmdb, "{}", case.id);
        }
    }
    assert_eq!(
        undecided,
        [
            "meta041-mushishi",
            "meta041-ironiya-sudby",
            "meta041-cyborgs",
            "meta041-one-piece-uk",
        ]
    );
}

/// META-041, the offline translator: what the Firefox model answered for the
/// titles still undecided (recorded). `Кіборги` is found, with the year of
/// the file and TMDB calling it a Ukrainian film; a name the model only
/// spells in Latin letters (`Ван-Піс` → `Van Pis`) stays with the user.
#[test]
fn meta_041_translated_titles() {
    let (corpus, mut tmdb) = load("meta-041");
    let read = |name: &str| std::fs::read_to_string(format!("{DIR}/{name}.jsonl")).unwrap();
    let entries = read("meta-041-titles")
        .lines()
        .map(|l| serde_json::from_str(l).unwrap())
        .collect();
    let mut provider = WithAnime {
        inner: &mut tmdb,
        anime: SyntheticAnime::parse(&read("meta-041-anime"))
            .unwrap()
            .with_translations(&read("meta-041-translations"))
            .unwrap(),
    };
    let mut recognizer = Tmdb {
        cascade: true,
        anime: Some(pa_catalog::AnimeTitles::new(entries)),
        ..Tmdb::default()
    };
    let mut undecided = Vec::new();
    for case in &corpus.cases {
        let out = recognizer.recognize(&case.input, &mut provider);
        let got = out[0].work.as_ref().and_then(|w| w.ids.tmdb.clone());
        if out[0].confidence < AUTO || got.is_none() {
            undecided.push(case.id.as_str());
        } else {
            assert_eq!(got, case.labels.works[0].ids.tmdb, "{}", case.id);
        }
    }
    assert_eq!(
        undecided,
        [
            "meta041-mushishi",
            "meta041-ironiya-sudby",
            "meta041-one-piece-uk",
        ]
    );
}
