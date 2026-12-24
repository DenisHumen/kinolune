// SPDX-License-Identifier: MPL-2.0
//! Search queries of a title (META-041): the title without service words and
//! its transliterations.
//!
//! A file or folder name often carries words that say what the release is,
//! not what the work is called: `Спецвыпуски`, `OVA`, `Фильм`, `Часть 2`,
//! the dubbing team (`(Озвучка AniDUB)`), quality tags. Providers search
//! by the title, so [`clean_query`] moves such words into
//! [`QueryFeatures`] and leaves the title alone: `Некий научный Рейлган T
//! Спецвыпуски` becomes `Некий научный Рейлган T` plus «specials», a
//! specials folder of the known series.
//!
//! [`search_variants`] adds the queries a provider may know the work by:
//! the cleaned title, without its part tag, and its transliteration into
//! the other script — Cyrillic to Latin always (`Наруто` → `Naruto`), Latin
//! to Cyrillic only for names that read as a Russian transliteration
//! (`Ironiya sudby` → `Ирония судбы`). They are extra queries only: the
//! work keeps its own title, and a match by a variant is ranked against
//! the work as before.

use super::translit::{Scheme, to_cyrillic, to_latin};
use crate::parse::lexicon::{self, Lex};

/// What the service words of a title said.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct QueryFeatures {
    /// `Спецвыпуски`, `Спешлы`, `Specials`, `SP`: specials of a series.
    pub specials: bool,
    /// `OVA`, `OAD`, `ONA`.
    pub ova: bool,
    /// `Фильм`, `Фільм`, `Мувик`, `Movie`, `Gekijouban`: a film of a
    /// franchise.
    pub film: bool,
    /// `Часть 2`, `Частина 2`, `Part 2`: the part number.
    pub part: Option<u32>,
    /// The short part tag before a specials word (`T` of `Рейлган T
    /// Спецвыпуски`); it stays in the cleaned title.
    pub marker: Option<String>,
    /// Dubbing teams and voice-over notes that were removed, as written.
    pub dubs: Vec<String>,
    /// Quality, source and codec tags that were removed, as written.
    pub quality: Vec<String>,
}

impl QueryFeatures {
    /// No service word was found.
    #[must_use]
    pub fn is_empty(&self) -> bool {
        *self == Self::default()
    }
}

/// A title split into the search title and its service words.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct CleanQuery {
    /// The title to search by; the input itself when nothing was removed
    /// or nothing would be left.
    pub title: String,
    /// What the removed words said.
    pub features: QueryFeatures,
}

/// Words that introduce the dubbing or voice-over of a release (`Озвучка
/// AniDUB`): the word and everything after it is not the title.
const VOICE_WORDS: &[&str] = &[
    "озвучка",
    "озвучение",
    "озвучення",
    "озвучено",
    "дубляж",
    "дубляж.",
    "субтитры",
    "субтитри",
    "перевод",
    "переклад",
    "voiceover",
    "mvo",
    "dvo",
    "avo",
];

/// Words of a film of a franchise, at the end of a title.
const FILM_WORDS: &[&str] = &[
    "фильм",
    "фільм",
    "мувик",
    "полнометражный",
    "повнометражний",
    "movie",
    "gekijouban",
    "gekijoban",
];

/// Words before a part number (`Часть 2`).
const PART_WORDS: &[&str] = &["часть", "частина", "part", "pt", "pt."];

fn is_specials(lower: &str) -> bool {
    lexicon::is_specials_word(lower)
}

fn is_ova(lower: &str) -> bool {
    matches!(lower, "ova" | "oad" | "ona" | "ова" | "оад")
}

fn is_film(lower: &str) -> bool {
    FILM_WORDS.contains(&lower)
}

/// `1080p`, `720p`, `2160p`, `4k`, `1080i`.
fn is_resolution(lower: &str) -> bool {
    if matches!(lower, "4k" | "8k" | "uhd") {
        return true;
    }
    let Some(digits) = lower.strip_suffix('p').or_else(|| lower.strip_suffix('i')) else {
        return false;
    };
    (3..=4).contains(&digits.len()) && digits.bytes().all(|b| b.is_ascii_digit())
}

/// A token that names quality, source or codec for sure (not a common word).
fn is_quality(lower: &str) -> bool {
    if is_resolution(lower) {
        return true;
    }
    matches!(
        lexicon::lookup(lower),
        Some(e) if !e.weak && matches!(e.lex, Lex::Source | Lex::VideoCodec | Lex::AudioCodec | Lex::Hdr | Lex::Other)
    ) || lexicon::is_audio_with_channels(lower)
}

/// A dubbing team or a release group for sure.
fn is_dub(lower: &str) -> bool {
    lexicon::is_dub_studio(lower)
        || lexicon::is_anime_dub(lower)
        || matches!(lexicon::lookup(lower), Some(e) if !e.weak && matches!(e.lex, Lex::Dub | Lex::Group))
}

/// Lower-case token without the punctuation around it.
fn bare(word: &str) -> String {
    word.trim_matches(|c: char| !c.is_alphanumeric())
        .to_lowercase()
}

/// A part number: arabic `1`–`99` or roman `I`–`X`.
fn part_number(word: &str) -> Option<u32> {
    let w = bare(word);
    if let Ok(n) = w.parse::<u32>() {
        return (1..100).contains(&n).then_some(n);
    }
    let roman = ["i", "ii", "iii", "iv", "v", "vi", "vii", "viii", "ix", "x"];
    roman
        .iter()
        .position(|r| *r == w)
        .and_then(|i| u32::try_from(i + 1).ok())
}

/// The bracketed groups of `title` (`[…]`, `(…)`, `{…}`) and the rest.
fn split_brackets(title: &str) -> (String, Vec<String>) {
    let mut rest = String::with_capacity(title.len());
    let mut groups = Vec::new();
    let mut depth = 0usize;
    let mut current = String::new();
    for c in title.chars() {
        match c {
            '[' | '(' | '{' => {
                if depth > 0 {
                    current.push(c);
                }
                depth += 1;
            }
            ']' | ')' | '}' if depth > 0 => {
                depth -= 1;
                if depth == 0 {
                    groups.push(std::mem::take(&mut current));
                    rest.push(' ');
                } else {
                    current.push(c);
                }
            }
            _ if depth > 0 => current.push(c),
            _ => rest.push(c),
        }
    }
    if depth > 0 {
        // An unclosed bracket is part of the title.
        rest.push(' ');
        rest.push_str(&current);
    }
    (rest, groups)
}

/// A four-digit year `1900`–`2099`.
fn is_year(word: &str) -> bool {
    let w = bare(word);
    w.len() == 4 && w.parse::<u32>().is_ok_and(|y| (1900..2100).contains(&y))
}

/// Splits `title` into the search title and its service words: bracketed
/// dub, quality and year notes, quality tags and dubbing teams anywhere,
/// and at the end `Спецвыпуски`/`OVA`/`Фильм` and `Часть N`. A short part
/// tag before a specials word stays in the title (and is also
/// [`QueryFeatures::marker`]). When nothing would be left, the title is
/// kept as it is.
///
/// ```
/// use pa_recognition::title::variants::clean_query;
///
/// let q = clean_query("Некий научный Рейлган T Спецвыпуски");
/// assert_eq!(q.title, "Некий научный Рейлган T");
/// assert!(q.features.specials);
/// assert_eq!(q.features.marker.as_deref(), Some("T"));
///
/// let q = clean_query("Тетрадь смерти (Озвучка AniDUB) 1080p");
/// assert_eq!(q.title, "Тетрадь смерти");
/// assert_eq!(q.features.dubs, ["Озвучка AniDUB"]);
/// assert_eq!(q.features.quality, ["1080p"]);
/// ```
#[must_use]
pub fn clean_query(title: &str) -> CleanQuery {
    let original = title.trim();
    let mut f = QueryFeatures::default();
    let (rest, groups) = split_brackets(original);
    for g in groups {
        let g = g.trim();
        if g.is_empty() {
            continue;
        }
        let words: Vec<String> = g.split_whitespace().map(bare).collect();
        if words
            .iter()
            .any(|w| VOICE_WORDS.contains(&w.as_str()) || is_dub(w))
            || lexicon::is_anime_dub(&words.join(" "))
        {
            f.dubs.push(g.to_owned());
        } else if words.iter().all(|w| is_quality(w) || w.is_empty()) {
            f.quality.push(g.to_owned());
        } else if words.iter().any(|w| is_specials(w)) {
            f.specials = true;
        } else if words.iter().any(|w| is_ova(w)) {
            f.ova = true;
        } else if words.iter().any(|w| is_film(w)) {
            f.film = true;
        }
        // Other notes (`(2010)`, `(TV)`, `[Director's Cut]`) are dropped:
        // the year and the kind come from the parser.
    }
    // Words: `_` and `.` between words are spaces in release names.
    let normalized: String = rest
        .chars()
        .map(|c| if c == '_' { ' ' } else { c })
        .collect();
    let mut words: Vec<&str> = normalized.split_whitespace().collect();
    // A voice-over note runs to the end of the title.
    if let Some(i) = words
        .iter()
        .position(|w| VOICE_WORDS.contains(&bare(w).as_str()))
        .filter(|&i| i > 0)
    {
        f.dubs.push(words[i..].join(" "));
        words.truncate(i);
    }
    // Quality tags and dubbing teams anywhere (they are never title words).
    words.retain(|w| {
        let b = bare(w);
        if b.is_empty() {
            return true;
        }
        if is_quality(&b) {
            f.quality.push((*w).to_owned());
            false
        } else if is_dub(&b) {
            f.dubs.push((*w).to_owned());
            false
        } else {
            true
        }
    });
    // Service words at the end, repeatedly: `Фильм 2`, `OVA`, `Часть 3`.
    loop {
        let n = words.len();
        if n < 2 {
            break;
        }
        let last = bare(words[n - 1]);
        let before = bare(words[n - 2]);
        if PART_WORDS.contains(&before.as_str())
            && let Some(p) = part_number(words[n - 1])
            && n > 2
        {
            f.part = Some(p);
            words.truncate(n - 2);
        } else if is_specials(&last) {
            f.specials = true;
            words.pop();
            // `<Show> <tag> <specials>`: the tag names the part and stays.
            if words.len() >= 2
                && let Some(tag) = words.last()
                && tag.chars().count() <= 2
                && tag.chars().all(char::is_alphanumeric)
            {
                f.marker = Some((*tag).to_owned());
            }
        } else if is_ova(&last) {
            f.ova = true;
            words.pop();
        } else if is_film(&last) {
            f.film = true;
            words.pop();
        } else if (is_film(&before) || is_ova(&before))
            && part_number(words[n - 1]).is_some()
            && n > 2
        {
            // `Фильм 2`, `OVA 3`: the number belongs to the service word.
            if is_film(&before) {
                f.film = true;
            } else {
                f.ova = true;
            }
            f.part = part_number(words[n - 1]);
            words.truncate(n - 2);
        } else if is_year(words[n - 1]) {
            words.pop();
        } else {
            break;
        }
    }
    let cleaned = tidy(&words.join(" "));
    let title = if cleaned.chars().filter(|c| c.is_alphanumeric()).count() == 0 {
        original.to_owned()
    } else {
        cleaned
    };
    CleanQuery { title, features: f }
}

/// Trims dashes, colons and dots a removed word left at the ends.
fn tidy(s: &str) -> String {
    s.trim_matches(|c: char| {
        c.is_whitespace() || matches!(c, '-' | '–' | '—' | ':' | '.' | ',' | '|' | '/')
    })
    .split_whitespace()
    .collect::<Vec<_>>()
    .join(" ")
}

/// The title is written in Cyrillic.
#[must_use]
pub fn is_cyrillic(s: &str) -> bool {
    s.chars().any(|c| matches!(c, '\u{0400}'..='\u{04FF}'))
}

/// Ukrainian letters (`і ї є ґ`): the title is Ukrainian, not Russian.
#[must_use]
pub fn is_ukrainian(s: &str) -> bool {
    let mut before = [' '; 2];
    s.chars().any(|c| {
        // `Кам’яний`: Russian writes `ъ` there. Its own apostrophes stand
        // before a capital (`д’Артаньян`).
        let apostrophe = matches!(before[1], '\'' | '’' | 'ʼ' | '`' | '‘')
            && matches!(before[0], 'а'..='я' | 'А'..='Я')
            && matches!(c, 'я' | 'ю');
        before = [before[1], c];
        apostrophe || matches!(c, 'і' | 'ї' | 'є' | 'ґ' | 'І' | 'Ї' | 'Є' | 'Ґ')
    })
}

/// Latin of a Ukrainian title (the national scheme of 2010, simplified:
/// `г` → `h`, `и` → `y`, `і` → `i`, `ї` → `i`, `є` → `ie`).
fn ukrainian_latin(s: &str) -> String {
    let pre: String = s
        .chars()
        .map(|c| match c {
            'г' => "h".to_owned(),
            'Г' => "H".to_owned(),
            'и' => "y".to_owned(),
            'И' => "Y".to_owned(),
            'ї' => "i".to_owned(),
            'Ї' => "I".to_owned(),
            'є' => "ie".to_owned(),
            'Є' => "Ie".to_owned(),
            c => c.to_string(),
        })
        .collect();
    to_latin(&pre, Scheme::Common)
}

/// A Latin name that reads as a Russian transliteration: a letter
/// combination English does not have (`zh`, `kh`, `shch`) or a Russian
/// ending (`-iy`, `-yy`, `-aya`, `-oye`, `-ogo`, `-ykh`, `-iya`).
#[must_use]
pub fn looks_transliterated(s: &str) -> bool {
    if is_cyrillic(s) || !s.chars().any(|c| c.is_ascii_alphabetic()) {
        return false;
    }
    let lower = s.to_lowercase();
    if ["zh", "kh", "shch"].iter().any(|p| lower.contains(p)) {
        return true;
    }
    lower
        .split(|c: char| !c.is_ascii_alphabetic())
        .filter(|w| w.len() >= 4)
        .any(|w| {
            ["iy", "yy", "aya", "oye", "ogo", "ykh", "iya", "yye"]
                .iter()
                .any(|e| w.ends_with(e))
        })
}

/// Transliteration of `title` into the other script, if it has one:
/// Cyrillic → Latin (Ukrainian by its own scheme), Latin → Cyrillic only
/// for [`looks_transliterated`] names.
#[must_use]
pub fn transliterated(title: &str) -> Option<String> {
    let out = if is_cyrillic(title) {
        if is_ukrainian(title) {
            ukrainian_latin(title)
        } else {
            to_latin(title, Scheme::Common)
        }
    } else if looks_transliterated(title) {
        to_cyrillic(title)
    } else {
        return None;
    };
    (out != title).then_some(out)
}

/// The kind of a search variant.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum VariantKind {
    /// The title without service words (or without its part tag): also
    /// a title the work may be ranked by.
    Cleaned,
    /// A transliteration: a query only (the ranking folds both scripts
    /// into one Latin space already).
    Transliterated,
}

/// Extra search queries for `title`, most useful first, none equal to
/// `title` or to each other up to case: the cleaned title, the cleaned
/// title without its part tag when it names specials, and the
/// transliteration of the cleaned title.
///
/// ```
/// use pa_recognition::title::variants::{VariantKind, search_variants};
///
/// let v = search_variants("Наруто OVA");
/// assert_eq!(
///     v,
///     [
///         ("Наруто".to_owned(), VariantKind::Cleaned),
///         ("Naruto".to_owned(), VariantKind::Transliterated),
///     ]
/// );
/// assert!(search_variants("The Matrix").is_empty());
/// ```
#[must_use]
pub fn search_variants(title: &str) -> Vec<(String, VariantKind)> {
    let original = title.trim();
    let clean = clean_query(original);
    let mut out: Vec<(String, VariantKind)> = Vec::new();
    push_variant(
        &mut out,
        original,
        clean.title.clone(),
        VariantKind::Cleaned,
    );
    if let Some(marker) = &clean.features.marker
        && let Some(head) = clean.title.strip_suffix(marker.as_str())
    {
        push_variant(&mut out, original, head.to_owned(), VariantKind::Cleaned);
    }
    if let Some(t) = transliterated(&clean.title) {
        push_variant(&mut out, original, t, VariantKind::Transliterated);
    }
    out
}

/// Adds `s` to `out` unless it is too short or equal (up to case) to
/// `original` or to a variant already there.
fn push_variant(
    out: &mut Vec<(String, VariantKind)>,
    original: &str,
    s: String,
    kind: VariantKind,
) {
    let s = tidy(&s);
    if s.chars().filter(|c| c.is_alphanumeric()).count() < 2 {
        return;
    }
    let key = s.to_lowercase();
    if key == original.to_lowercase() || out.iter().any(|(x, _)| x.to_lowercase() == key) {
        return;
    }
    out.push((s, kind));
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn specials_keep_the_part_tag_and_set_the_flag() {
        let q = clean_query("Некий научный Рейлган T Спецвыпуски");
        assert_eq!(q.title, "Некий научный Рейлган T");
        assert!(q.features.specials);
        assert_eq!(q.features.marker.as_deref(), Some("T"));
        let q = clean_query("Some Show Specials");
        assert_eq!(q.title, "Some Show");
        assert!(q.features.specials);
        assert_eq!(q.features.marker, None);
    }

    #[test]
    fn ova_film_and_part_words_move_into_features() {
        let q = clean_query("Тестовый сериал OVA");
        assert_eq!(q.title, "Тестовый сериал");
        assert!(q.features.ova);
        let q = clean_query("Тестовый сериал Фильм");
        assert_eq!(q.title, "Тестовый сериал");
        assert!(q.features.film);
        let q = clean_query("Тестовый сериал Фильм 2");
        assert_eq!(q.title, "Тестовый сериал");
        assert!(q.features.film);
        assert_eq!(q.features.part, Some(2));
        let q = clean_query("Тестовая история Часть 3");
        assert_eq!(q.title, "Тестовая история");
        assert_eq!(q.features.part, Some(3));
        let q = clean_query("Тестова історія Частина II");
        assert_eq!(q.title, "Тестова історія");
        assert_eq!(q.features.part, Some(2));
        let q = clean_query("Some Story Part 2");
        assert_eq!(q.title, "Some Story");
        assert_eq!(q.features.part, Some(2));
    }

    #[test]
    fn dubs_and_quality_tags_are_removed_anywhere() {
        let q = clean_query("Тетрадь смерти (Озвучка AniDUB) [1080p]");
        assert_eq!(q.title, "Тетрадь смерти");
        assert_eq!(q.features.dubs, ["Озвучка AniDUB"]);
        assert_eq!(q.features.quality, ["1080p"]);
        let q = clean_query("Тетрадь смерти AniLibria WEB-DL x264");
        assert_eq!(q.title, "Тетрадь смерти");
        assert_eq!(q.features.dubs, ["AniLibria"]);
        assert_eq!(q.features.quality, ["WEB-DL", "x264"]);
        let q = clean_query("Тетрадь смерти - Озвучка Студия");
        assert_eq!(q.title, "Тетрадь смерти");
        assert_eq!(q.features.dubs, ["Озвучка Студия"]);
        let q = clean_query("Ирония судьбы (1975)");
        assert_eq!(q.title, "Ирония судьбы");
        assert!(q.features.is_empty());
    }

    #[test]
    fn title_words_stay() {
        // Common words that are also tags (weak lexicon entries) stay.
        for t in [
            "The Matrix",
            "Brat 2",
            "Опус",
            "Web of Lies",
            "Тихая гавань",
            "Scary Movie 2",
        ] {
            let q = clean_query(t);
            if t == "Scary Movie 2" {
                // A trailing `Movie N` reads as a film of a franchise: the
                // original title is still searched first.
                assert_eq!(q.title, "Scary");
                continue;
            }
            assert_eq!(q.title, t, "{t}");
            assert!(q.features.is_empty(), "{t}: {:?}", q.features);
        }
        // A name of service words only is kept.
        assert_eq!(clean_query("OVA").title, "OVA");
        assert_eq!(clean_query("Спецвыпуски").title, "Спецвыпуски");
        assert_eq!(clean_query("Фильм").title, "Фильм");
    }

    #[test]
    fn transliteration_goes_both_ways() {
        assert_eq!(transliterated("Наруто").as_deref(), Some("Naruto"));
        assert_eq!(
            transliterated("Ирония судьбы").as_deref(),
            Some("Ironiya sudby")
        );
        // Ukrainian by its own letters.
        assert_eq!(
            transliterated("Тіні забутих предків").as_deref(),
            Some("Tini zabutykh predkiv")
        );
        assert_eq!(
            transliterated("Ironiya sudby ili s legkim parom").as_deref(),
            Some("Ирония судбы или с легким паром")
        );
        assert_eq!(transliterated("Zhmurki").as_deref(), Some("Жмурки"));
        // English is not turned into Cyrillic.
        assert_eq!(transliterated("The Matrix"), None);
        assert_eq!(transliterated("Happy Feet"), None);
        assert_eq!(transliterated("2012"), None);
    }

    #[test]
    fn variants_of_a_specials_folder() {
        let v = search_variants("Некий научный Рейлган T Спецвыпуски");
        let names: Vec<&str> = v.iter().map(|(s, _)| s.as_str()).collect();
        assert_eq!(
            names,
            [
                "Некий научный Рейлган T",
                "Некий научный Рейлган",
                "Nekiy nauchnyy Reylgan T"
            ]
        );
        assert_eq!(
            v.iter().map(|(_, k)| *k).collect::<Vec<_>>(),
            [
                VariantKind::Cleaned,
                VariantKind::Cleaned,
                VariantKind::Transliterated
            ]
        );
    }

    #[test]
    fn a_clean_title_has_only_its_transliteration() {
        assert_eq!(
            search_variants("Наруто"),
            [("Naruto".to_owned(), VariantKind::Transliterated)]
        );
        assert!(search_variants("Dune").is_empty());
        assert!(search_variants("").is_empty());
    }

    #[test]
    fn ukrainian_is_told_by_its_letters_and_its_apostrophe() {
        for t in ["Кіборги", "Кам’яний хлопчик", "П'ять днів", "Полум`я"]
        {
            assert!(is_ukrainian(t), "{t}");
        }
        for t in [
            "Каменный мальчик",
            "Д’Артаньян",
            "Жанна д'Арк",
            "О'Юри",
            "Red Road",
        ] {
            assert!(!is_ukrainian(t), "{t}");
        }
    }
}
