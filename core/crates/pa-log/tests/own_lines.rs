// SPDX-License-Identifier: MPL-2.0
//! BUG-400: the core does not log titles at a level the app's log keeps
//! (INFO and above). A path in a line is cut by the redactor; a title cannot
//! be told from any other words, so it must not be written at all.

use std::path::{Path, PathBuf};

fn sources(dir: &Path, out: &mut Vec<PathBuf>) {
    for e in std::fs::read_dir(dir).into_iter().flatten().flatten() {
        let p = e.path();
        if p.is_dir() {
            sources(&p, out);
        } else if p.extension().is_some_and(|e| e == "rs") {
            out.push(p);
        }
    }
}

/// The arguments of every `info!`, `warn!` and `error!` in `code`.
fn log_calls(code: &str) -> Vec<&str> {
    let mut out = Vec::new();
    for name in ["info!(", "warn!(", "error!("] {
        for (i, _) in code.match_indices(name) {
            let args = &code[i + name.len()..];
            let mut depth = 1;
            let end = args.char_indices().find_map(|(n, c)| {
                match c {
                    '(' => depth += 1,
                    ')' => depth -= 1,
                    _ => {}
                }
                (depth == 0).then_some(n)
            });
            out.push(&args[..end.unwrap_or(args.len())]);
        }
    }
    out
}

#[test]
fn no_title_at_info_or_above() {
    let crates = Path::new(env!("CARGO_MANIFEST_DIR")).parent().unwrap();
    let mut files = Vec::new();
    for c in std::fs::read_dir(crates).unwrap().flatten() {
        sources(&c.path().join("src"), &mut files);
    }
    let field = regex::Regex::new(
        r"\b(title|titles|shown|query|queries|artist|album|explanation)\b\s*(=\s*[?%]|,|\})|[?%](title|query|name)\b|\.titles?\b",
    )
    .unwrap();
    let mut seen = 0;
    for f in &files {
        let code = std::fs::read_to_string(f).unwrap();
        for call in log_calls(&code) {
            seen += 1;
            assert!(
                !field.is_match(call),
                "{}: a title goes into the log: {call}",
                f.display()
            );
        }
    }
    assert!(seen > 100, "the calls are found: {seen}");
}

/// The lines of the app that name an item by its id are not taken for those
/// of earlier builds, which had a title in that place.
#[test]
fn the_app_s_own_lines_pass_the_redactor_whole() {
    let flutter = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../clients/flutter");
    let mut files = Vec::new();
    dart(&flutter.join("app/lib"), &mut files);
    dart(&flutter.join("packages"), &mut files);
    let call = regex::Regex::new(r"debugPrint\(\s*'((?:\$\{[^}]*\}|[^'])*)'").unwrap();
    let id = regex::Regex::new(r"\$\{(\w+)\.logName\}").unwrap();
    let value = regex::Regex::new(r"\$\{[^}]*\}|\$\w+").unwrap();
    let redactor = pa_log::Redactor::with_homes(Vec::<String>::new());
    let mut seen = 0;
    for f in &files {
        let code = std::fs::read_to_string(f).unwrap();
        for text in call.captures_iter(&code).map(|c| c[1].to_owned()) {
            let Some(item) = id.captures(&text) else {
                continue;
            };
            seen += 1;
            let name = if &item[1] == "subtitle" {
                "(rus, srt)"
            } else {
                "t12"
            };
            let line = id.replace(&text, name);
            for error in [
                "SocketException: Connection failed: timeout",
                "ERROR_CODE_IO_FILE_NOT_FOUND: Source error",
            ] {
                let line = value.replace_all(&line, error);
                assert_eq!(redactor.redact(&line), line, "{}", f.display());
            }
        }
    }
    assert!(seen >= 7, "the lines are found: {seen}");
}

fn dart(dir: &Path, out: &mut Vec<PathBuf>) {
    for e in std::fs::read_dir(dir).into_iter().flatten().flatten() {
        let p = e.path();
        if p.is_dir() {
            dart(&p, out);
        } else if p.extension().is_some_and(|e| e == "dart") {
            out.push(p);
        }
    }
}
