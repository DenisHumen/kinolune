// SPDX-License-Identifier: MPL-2.0

//! The words of the window (words/*.json), in the language of the session.

use std::collections::BTreeMap;

pub struct Words(BTreeMap<String, String>);

impl Words {
    pub fn new(lang: &str) -> Self {
        let text = match lang {
            "ru" => include_str!("../words/ru.json"),
            "uk" => include_str!("../words/uk.json"),
            _ => include_str!("../words/en.json"),
        };
        Words(serde_json::from_str(text).expect("checked by the tests"))
    }

    pub fn of_session() -> Self {
        Self::new(language(|k| {
            std::env::var(k).ok().filter(|v| !v.is_empty())
        }))
    }

    pub fn get(&self, key: &str) -> &str {
        debug_assert!(self.0.contains_key(key), "no words for {key}");
        self.0.get(key).map_or("", String::as_str)
    }

    pub fn has(&self, key: &str) -> bool {
        self.0.contains_key(key)
    }

    pub fn with(&self, key: &str, values: &[(&str, &str)]) -> String {
        values.iter().fold(self.get(key).to_string(), |t, (n, v)| {
            t.replace(&format!("{{{n}}}"), v)
        })
    }
}

/// In the order gettext reads it; English for everything we have not.
fn language(var: impl Fn(&str) -> Option<String>) -> &'static str {
    let locale = var("LC_ALL")
        .or_else(|| var("LC_MESSAGES"))
        .or_else(|| var("LANG"))
        .unwrap_or_default();
    if matches!(locale.as_str(), "" | "C" | "POSIX" | "C.UTF-8") {
        return "en";
    }
    let list = var("LANGUAGE").unwrap_or(locale);
    list.split(':')
        .find_map(|l| {
            let base = l.split(['_', '.', '@', '-']).next().unwrap_or_default();
            ["ru", "uk", "en"].into_iter().find(|k| *k == base)
        })
        .unwrap_or("en")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn languages_say_the_same() {
        let places = |s: &str| {
            let mut p: Vec<_> = s
                .split('{')
                .skip(1)
                .map(|x| x.split('}').next().unwrap().to_string())
                .collect();
            p.sort();
            p
        };
        let ru = Words::new("ru");
        for lang in ["en", "uk"] {
            let other = Words::new(lang);
            assert!(ru.0.keys().eq(other.0.keys()), "{lang}");
            for (k, v) in &ru.0 {
                assert_eq!(places(v), places(other.get(k)), "{lang} {k}");
                assert!(!other.get(k).is_empty());
            }
        }
        for part in kinolune_server::status::MAIN {
            assert!(ru.has(&format!("part.{part}")), "{part}");
        }
    }

    #[test]
    fn language_of_the_session() {
        let of = |vars: &[(&str, &str)]| {
            language(|k| {
                vars.iter()
                    .find(|(n, _)| *n == k)
                    .map(|(_, v)| v.to_string())
            })
        };
        assert_eq!(of(&[("LANG", "uk_UA.UTF-8")]), "uk");
        assert_eq!(of(&[("LANG", "de_DE.UTF-8"), ("LANGUAGE", "de:ru")]), "ru");
        assert_eq!(of(&[("LANG", "C.UTF-8"), ("LANGUAGE", "ru")]), "en");
        assert_eq!(of(&[]), "en");
    }
}
