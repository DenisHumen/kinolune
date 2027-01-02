// SPDX-License-Identifier: MPL-2.0
//! Kinolune OS Desktop (DIST-060): is this computer a console at the TV or an ordinary PC?
//! The page of System Settings for what `kinolune-session-select --boot` keeps. No root.
//!
//!   kinolune-start-mode            the question in a window
//!   kinolune-start-mode --status   tv or desktop

use std::process::{Command, ExitCode};

use kinolune_desktop_tools::Lang;

const SELECT: &str = "kinolune-session-select";
const ICON: &str = "video-television";

/// A value of the `key=value` lines of `kinolune-session-select --status`.
fn value<'a>(status: &'a str, key: &str) -> Option<&'a str> {
    status.lines().find_map(|l| l.strip_prefix(key)?.strip_prefix('='))
}

fn status() -> Result<String, String> {
    let out = Command::new(SELECT).arg("--status").output().map_err(|e| format!("{SELECT}: {e}"))?;
    if !out.status.success() {
        return Err(String::from_utf8_lossy(&out.stderr).trim().to_owned());
    }
    Ok(String::from_utf8_lossy(&out.stdout).into_owned())
}

fn select(args: &[&str]) -> Result<(), String> {
    let out = Command::new(SELECT).args(args).output().map_err(|e| format!("{SELECT}: {e}"))?;
    if out.status.success() { Ok(()) } else { Err(String::from_utf8_lossy(&out.stderr).trim().to_owned()) }
}

fn dialog(title: &str) -> Command {
    let mut c = Command::new("kdialog");
    c.args(["--icon", ICON, "--title", title]);
    c
}

/// The question: a button for each answer, and what is chosen now.
fn question(lang: Lang, boot: &str) -> Vec<String> {
    let tv = lang.pick("Console at the TV", "Приставка у телевизора", "Приставка біля телевізора");
    let pc = lang.pick("Ordinary computer", "Обычный компьютер", "Звичайний комп’ютер");
    let text = lang.pick(
        "What is this computer for?\n\n\
         Console at the TV: TV mode opens when it starts.\n\
         Ordinary computer: the desktop opens when it starts.\n\n\
         Chosen now: ",
        "Для чего этот компьютер?\n\n\
         Приставка у телевизора: при включении открывается Кинорежим.\n\
         Обычный компьютер: при включении открывается рабочий стол.\n\n\
         Сейчас выбрано: ",
        "Для чого цей комп’ютер?\n\n\
         Приставка біля телевізора: під час увімкнення відкривається Кінорежим.\n\
         Звичайний комп’ютер: під час увімкнення відкривається робочий стіл.\n\n\
         Зараз вибрано: ",
    );
    let now = if boot == "desktop" { pc } else { tv };
    vec![
        "--yesnocancel".into(),
        format!("{text}{now}."),
        "--yes-label".into(),
        tv.into(),
        "--no-label".into(),
        pc.into(),
    ]
}

/// The answer by the exit code of `kdialog --yesnocancel`; Cancel is 2.
fn answer(code: Option<i32>) -> Result<Option<&'static str>, String> {
    match code {
        Some(0) => Ok(Some("tv")),
        Some(1) => Ok(Some("desktop")),
        Some(2) => Ok(None),
        _ => Err("kdialog ended without an answer".into()),
    }
}

fn window(lang: Lang) -> Result<(), String> {
    let title = lang.pick("Console or computer", "Приставка или компьютер", "Приставка чи комп’ютер");
    let now = status()?;
    let boot = value(&now, "boot").unwrap_or("tv");
    let asked = dialog(title).args(question(lang, boot)).status().map_err(|e| format!("kdialog: {e}"))?;
    // Cancel leaves everything as it was.
    let chosen = match answer(asked.code())? {
        Some(mode) if mode != boot => mode,
        _ => return Ok(()),
    };
    select(&["--boot", chosen])?;
    // Opened from the desktop: the way to the TV closes its programs, so it is asked about.
    if chosen != "tv" || value(&now, "running") != Some("desktop") {
        return Ok(());
    }
    let go = dialog(title)
        .args([
            "--yesno",
            lang.pick(
                "Done. Open TV mode now? The programs on the desktop will close.",
                "Готово. Открыть Кинорежим сейчас? Программы на рабочем столе закроются.",
                "Готово. Відкрити Кінорежим зараз? Програми на робочому столі закриються.",
            ),
            "--yes-label",
            lang.pick("Open now", "Открыть сейчас", "Відкрити зараз"),
            "--no-label",
            lang.pick("After a restart", "После перезагрузки", "Після перезавантаження"),
        ])
        .status()
        .map_err(|e| format!("kdialog: {e}"))?;
    if go.success() { select(&["tv"]) } else { Ok(()) }
}

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let lang = Lang::from_env();
    let done = match args.iter().map(String::as_str).collect::<Vec<_>>()[..] {
        [] => window(lang).inspect_err(|e| {
            let text = lang.pick(
                "The choice was not saved.",
                "Не удалось сохранить выбор.",
                "Не вдалося зберегти вибір.",
            );
            let _ = Command::new("kdialog").args(["--detailederror", text, e]).status();
        }),
        ["--status"] => status().map(|s| println!("{}", value(&s, "boot").unwrap_or("tv"))),
        _ => {
            eprintln!("kinolune-start-mode [--status]");
            return ExitCode::from(2);
        }
    };
    match done {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("kinolune-start-mode: {e}");
            ExitCode::FAILURE
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_status_is_read_by_key() {
        let s = "running=desktop\nboot=tv\nlevel=0\n";
        assert_eq!(value(s, "boot"), Some("tv"));
        assert_eq!(value(s, "running"), Some("desktop"));
        assert_eq!(value(s, "run"), None);
        assert_eq!(value("running=\nboot=desktop\n", "running"), Some(""));
    }

    #[test]
    fn the_present_choice_is_named() {
        for lang in [Lang::En, Lang::Ru, Lang::Uk] {
            let (tv, pc) = (question(lang, "tv"), question(lang, "desktop"));
            assert!(tv[1].ends_with(&format!("{}.", tv[3])));
            assert!(pc[1].ends_with(&format!("{}.", pc[5])));
        }
    }

    #[test]
    fn a_dialog_that_died_is_no_answer() {
        assert_eq!(answer(Some(0)), Ok(Some("tv")));
        assert_eq!(answer(Some(1)), Ok(Some("desktop")));
        assert_eq!(answer(Some(2)), Ok(None));
        assert!(answer(None).is_err());
        assert!(answer(Some(134)).is_err());
    }
}
