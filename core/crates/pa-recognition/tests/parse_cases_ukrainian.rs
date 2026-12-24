// SPDX-License-Identifier: MPL-2.0
//! Ukrainian folder and file names (BUG-269): the words a Ukrainian library
//! is sorted with mean what the Russian ones do. Written for this project.

mod common;

use common::run_table;
use serde_json::json;

#[test]
fn seasons_and_episodes() {
    run_table(&[
        (
            "Серіали/Тестовий серіал/Сезон 2/Тестовий серіал - 3 серія.mkv",
            json!({"title": "Тестовий серіал", "season": 2, "episodes": [3]}),
        ),
        (
            "Серіали/Тестовий серіал/2 сезон/Серія 05.mkv",
            json!({"title": "Тестовий серіал", "season": 2, "episodes": [5]}),
        ),
        (
            "Тестовий серіал 1 сезон 7 серія.mkv",
            json!({"title": "Тестовий серіал", "season": 1, "episodes": [7]}),
        ),
        (
            "Тестовий серіал Сезон 1 Епізод 4.mkv",
            json!({"title": "Тестовий серіал", "season": 1, "episodes": [4]}),
        ),
        (
            "Тестовий серіал (Сезон 1, серії 1-3 з 10).mkv",
            json!({"title": "Тестовий серіал", "season": 1, "episodes": [1, 2, 3]}),
        ),
    ]);
}

#[test]
fn library_folders_name_no_work() {
    for folder in [
        "Фільми",
        "Кіно",
        "Завантаження",
        "Відео",
        "Мультфільми",
        "Серіали",
    ] {
        let path = format!("{folder}/Тестовий фільм (2010).mkv");
        run_table(&[(
            path.as_str(),
            json!({"title": "Тестовий фільм", "year": 2010, "alt_titles": null}),
        )]);
    }
}

#[test]
fn page_titles_and_parts() {
    run_table(&[
        (
            "Тестовий фільм (2010) дивитися онлайн безкоштовно.mkv",
            json!({"title": "Тестовий фільм", "year": 2010}),
        ),
        (
            "Тестовий фільм (2010) завантажити.mkv",
            json!({"title": "Тестовий фільм", "year": 2010}),
        ),
    ]);
}

/// Words that only look like the ones above stay in the title.
#[test]
fn titles_with_such_words_are_kept() {
    run_table(&[
        (
            "Фільми/Хлопчик з 7 кварталу (2012).mkv",
            json!({"title": "Хлопчик з 7 кварталу", "year": 2012}),
        ),
        (
            "Фільми/Фільм про кіно (2015).mkv",
            json!({"title": "Фільм про кіно", "year": 2015}),
        ),
    ]);
}
