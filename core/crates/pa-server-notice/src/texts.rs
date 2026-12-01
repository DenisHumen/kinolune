// SPDX-License-Identifier: MPL-2.0
//! The words of the notification in the app's languages (ru, en, uk): the
//! agent runs without Flutter and its localizations.

/// Title and body of "new server found" in `locale` (`ru`, `uk`, `en`,
/// `ru-RU`…); English for anything else.
pub fn new_server(locale: &str, name: &str) -> (String, String) {
    match language(locale) {
        "ru" => (
            "Найден новый сервер Kinolune".to_owned(),
            format!("«{name}» — нажмите, чтобы настроить"),
        ),
        "uk" => (
            "Знайдено новий сервер Kinolune".to_owned(),
            format!("«{name}» — натисніть, щоб налаштувати"),
        ),
        _ => (
            "New Kinolune server found".to_owned(),
            format!("“{name}” — click to set it up"),
        ),
    }
}

/// The label of the notification's action.
pub fn set_up(locale: &str) -> &'static str {
    match language(locale) {
        "ru" => "Настроить",
        "uk" => "Налаштувати",
        _ => "Set up",
    }
}

fn language(locale: &str) -> &str {
    let tag = locale.split(['-', '_', '.']).next().unwrap_or("");
    match tag.to_ascii_lowercase().as_str() {
        "ru" => "ru",
        "uk" => "uk",
        _ => "en",
    }
}

/// The locale of the user session (`LC_ALL`, `LC_MESSAGES`, `LANG`).
pub fn system_locale() -> String {
    ["LC_ALL", "LC_MESSAGES", "LANG"]
        .iter()
        .filter_map(|v| std::env::var(v).ok())
        .find(|v| !v.is_empty() && v != "C" && v != "POSIX")
        .unwrap_or_else(|| "en".to_owned())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn languages() {
        assert_eq!(new_server("ru", "Дом").0, "Найден новый сервер Kinolune");
        assert!(new_server("ru_RU.UTF-8", "Дом").1.contains("«Дом»"));
        assert_eq!(new_server("uk-UA", "x").0, "Знайдено новий сервер Kinolune");
        assert_eq!(new_server("de", "x").0, "New Kinolune server found");
        assert_eq!(set_up("en"), "Set up");
    }
}
