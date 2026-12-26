// SPDX-License-Identifier: MPL-2.0
//! One name per genre whatever language the descriptions are in.
//!
//! Providers write genres in the language of the metadata («драма»,
//! «Drama») and each in its own way («Sci-Fi», «НФ и Фэнтези»). Taste and
//! achievements must not depend on it, so names come down to one English
//! word in lower case; a compound becomes two genres.

/// The genres a sentence can name (docs/design/recommendations.md §7).
/// Everything else may move the order but is never said aloud.
pub const KNOWN: [&str; 18] = [
    "comedy",
    "drama",
    "action",
    "thriller",
    "mystery",
    "crime",
    "science fiction",
    "fantasy",
    "horror",
    "romance",
    "animation",
    "family",
    "documentary",
    "history",
    "war",
    "western",
    "adventure",
    "music",
];

/// `true` if `genre` (a result of [`in_english`]) is one of [`KNOWN`].
pub fn is_known(genre: &str) -> bool {
    KNOWN.contains(&genre)
}

/// The genres `name` stands for; an unknown name stays itself, in lower
/// case.
///
/// ```
/// use pa_library::taste::genres::in_english;
///
/// assert_eq!(in_english("Мелодрама"), ["romance"]);
/// assert_eq!(in_english("НФ і Фентезі"), ["science fiction", "fantasy"]);
/// assert_eq!(in_english("Slice of Life"), ["slice of life"]);
/// ```
pub fn in_english(name: &str) -> Vec<String> {
    let lower = name
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .to_lowercase();
    let name = lower.strip_suffix(" film").unwrap_or(&lower);
    let known: &[&str] = match name {
        "комедия" | "комедія" => &["comedy"],
        "драма" => &["drama"],
        "боевик" | "бойовик" | "экшен" | "екшн" => &["action"],
        "триллер" | "трилер" => &["thriller"],
        "детектив" => &["mystery"],
        "криминал" | "кримінал" => &["crime"],
        "фантастика"
        | "научная фантастика"
        | "наукова фантастика"
        | "sci-fi"
        | "science-fiction" => &["science fiction"],
        "фэнтези" | "фентезі" => &["fantasy"],
        "ужасы" | "ужас" | "хоррор" | "жахи" | "горор" => &["horror"],
        "мелодрама" | "романтика" | "романтический" | "романтичний" | "romantic" => {
            &["romance"]
        }
        "мультфильм" | "мультфільм" | "анимация" | "анімація" | "animated" => {
            &["animation"]
        }
        "семейный" | "сімейний" | "детский" | "дитячий" | "kids" | "children's" => {
            &["family"]
        }
        "документальный" | "документальное" | "документальний" => {
            &["documentary"]
        }
        "история" | "исторический" | "історія" | "історичний" | "historical" => {
            &["history"]
        }
        "военный" | "військовий" | "воєнний" => &["war"],
        "вестерн" => &["western"],
        "приключения" | "пригоди" => &["adventure"],
        "музыка" | "музика" | "мюзикл" | "musical" => &["music"],
        // The compounds of TMDB's shows.
        "action & adventure" | "боевик и приключения" | "бойовик і пригоди" => {
            &["action", "adventure"]
        }
        "sci-fi & fantasy"
        | "нф и фэнтези"
        | "нф і фентезі"
        | "нф та фентезі"
        | "наукова фантастика та фентезі" => {
            &["science fiction", "fantasy"]
        }
        "war & politics" | "война и политика" | "війна і політика" => {
            &["war"]
        }
        "" => return Vec::new(),
        other => return vec![other.to_owned()],
    };
    known.iter().map(|g| (*g).to_owned()).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn three_languages_say_the_same() {
        for (names, genre) in [
            (["ужасы", "Жахи", "Horror"], "horror"),
            (["криминал", "Кримінал", "Crime"], "crime"),
            (
                ["документальный", "Документальний", "Documentary"],
                "documentary",
            ),
            (["военный", "Військовий", "War"], "war"),
            (["семейный", "Сімейний", "Family"], "family"),
            (["фантастика", "Фантастика", "Sci-Fi"], "science fiction"),
        ] {
            for n in names {
                assert_eq!(in_english(n), [genre], "{n}");
            }
            assert!(is_known(genre));
        }
        assert_eq!(in_english("  Horror   film "), ["horror"]);
        assert!(in_english(" ").is_empty());
    }

    #[test]
    fn a_name_nobody_knows_is_never_said_aloud() {
        for odd in ["Hentai", "erotica", "Adult", "Mahou Shoujo"] {
            let genres = in_english(odd);
            assert_eq!(genres, [odd.to_lowercase()]);
            assert!(!is_known(&genres[0]));
        }
        for known in KNOWN {
            assert_eq!(in_english(known), [known]);
        }
    }
}
