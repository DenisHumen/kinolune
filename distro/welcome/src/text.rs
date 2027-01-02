// SPDX-License-Identifier: MPL-2.0
//! Words of the program in Russian, English and Ukrainian (i18n/*.toml).

use std::collections::BTreeMap;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Lang {
    Ru,
    En,
    Uk,
}

impl Lang {
    pub const ALL: [Self; 3] = [Self::Ru, Self::En, Self::Uk];

    pub fn code(self) -> &'static str {
        match self {
            Self::Ru => "ru",
            Self::En => "en",
            Self::Uk => "uk",
        }
    }

    /// `uk_UA.UTF-8`, `ru`, `uk:ru:en`; anything else is English.
    pub fn from_locale(locale: &str) -> Self {
        for part in locale.split(':') {
            let base = part.split(['_', '-', '.', '@']).next().unwrap_or_default();
            if let Some(lang) = Self::ALL
                .into_iter()
                .find(|l| l.code().eq_ignore_ascii_case(base))
            {
                return lang;
            }
        }
        Self::En
    }

    /// The language of the session, in the order gettext reads it.
    pub fn from_env() -> Self {
        let var = |name| std::env::var(name).ok().filter(|v| !v.is_empty());
        let locale = var("LC_ALL")
            .or_else(|| var("LC_MESSAGES"))
            .or_else(|| var("LANG"));
        // LANGUAGE counts only when the locale itself is not "C".
        match locale.as_deref() {
            None | Some("C" | "POSIX" | "C.UTF-8") => Self::En,
            Some(own) => Self::from_locale(&var("LANGUAGE").unwrap_or_else(|| own.to_owned())),
        }
    }
}

pub struct Text {
    pub lang: Lang,
    words: BTreeMap<String, String>,
}

fn flatten(prefix: &str, table: &toml::Table, out: &mut BTreeMap<String, String>) {
    for (key, value) in table {
        let key = if prefix.is_empty() {
            key.clone()
        } else {
            format!("{prefix}.{key}")
        };
        match value {
            toml::Value::Table(t) => flatten(&key, t, out),
            toml::Value::String(s) => {
                out.insert(key, s.clone());
            }
            _ => {}
        }
    }
}

impl Text {
    pub fn new(lang: Lang) -> Self {
        let source = match lang {
            Lang::Ru => include_str!("../i18n/ru.toml"),
            Lang::En => include_str!("../i18n/en.toml"),
            Lang::Uk => include_str!("../i18n/uk.toml"),
        };
        let mut words = BTreeMap::new();
        let table = source
            .parse::<toml::Table>()
            .expect("i18n files are checked by the tests");
        flatten("", &table, &mut words);
        Self { lang, words }
    }

    pub fn get(&self, key: &str) -> &str {
        debug_assert!(self.words.contains_key(key), "no words for {key}");
        self.words.get(key).map_or("", String::as_str)
    }

    pub fn with(&self, key: &str, values: &[(&str, &str)]) -> String {
        let mut text = self.get(key).to_owned();
        for (name, value) in values {
            text = text.replace(&format!("{{{name}}}"), value);
        }
        text
    }

    /// The form of `key` for the number: key.one, .few, .many or .other.
    pub fn count(&self, key: &str, n: usize) -> String {
        self.with(
            &format!("{key}.{}", plural(self.lang, n)),
            &[("n", &n.to_string())],
        )
    }
}

fn plural(lang: Lang, n: usize) -> &'static str {
    match (lang, n % 10, n % 100) {
        (Lang::En, _, _) if n == 1 => "one",
        (Lang::En, _, _) => "other",
        (_, 1, h) if h != 11 => "one",
        (_, 2..=4, h) if !(12..=14).contains(&h) => "few",
        _ => "many",
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn languages_have_the_same_keys_and_places() {
        let places = |s: &str| {
            let mut found: Vec<_> = s
                .split('{')
                .skip(1)
                .filter_map(|p| p.split('}').next())
                .collect();
            found.sort_unstable();
            found.join(",")
        };
        let ru = Text::new(Lang::Ru);
        for lang in [Lang::En, Lang::Uk] {
            let other = Text::new(lang);
            assert!(
                ru.words.keys().eq(other.words.keys()),
                "keys of ru and {} differ",
                lang.code()
            );
            for (key, words) in &ru.words {
                assert_eq!(
                    places(words),
                    places(other.get(key)),
                    "{key} in {}",
                    lang.code()
                );
            }
        }
    }

    #[test]
    fn locale_gives_the_language() {
        assert_eq!(Lang::from_locale("uk_UA.UTF-8"), Lang::Uk);
        assert_eq!(Lang::from_locale("ru"), Lang::Ru);
        assert_eq!(Lang::from_locale("de:uk:en"), Lang::Uk);
        assert_eq!(Lang::from_locale("de_DE.UTF-8"), Lang::En);
    }

    #[test]
    fn numbers_take_their_form() {
        let ru = Text::new(Lang::Ru);
        for (n, words) in [
            (1, "1 программу"),
            (3, "3 программы"),
            (11, "11 программ"),
            (22, "22 программы"),
            (25, "25 программ"),
        ] {
            assert_eq!(
                ru.count("programs.install", n),
                format!("Поставить {words}")
            );
        }
        assert_eq!(
            Text::new(Lang::En).count("programs.install", 1),
            "Install 1 program"
        );
        assert_eq!(
            Text::new(Lang::En).count("programs.install", 21),
            "Install 21 programs"
        );
    }
}
