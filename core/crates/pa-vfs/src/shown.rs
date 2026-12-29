// SPDX-License-Identifier: MPL-2.0
//! The libraries of a Kinolune server as the first folders of its tree. The
//! app builds the tree with these names, the server needs them to know its
//! own folder in what an app says about it (SRV-032).

use std::collections::HashMap;

/// A library name as one path component.
fn component(name: &str, id: i64) -> String {
    let clean: String = name
        .trim()
        .chars()
        .map(|c| {
            if c == '/' || c == '\\' || c == '\0' {
                '_'
            } else {
                c
            }
        })
        .collect();
    match clean.as_str() {
        "" | "." | ".." => format!("Library {id}"),
        _ => clean,
    }
}

/// The folder of each library, in the order the server lists them; two of
/// one name are told apart by a number.
#[must_use]
pub fn library_folders(libraries: &[(i64, &str)]) -> Vec<(i64, String)> {
    let mut names: HashMap<String, usize> = HashMap::new();
    libraries
        .iter()
        .map(|&(id, name)| {
            let mut folder = component(name, id);
            let n = names.entry(folder.to_lowercase()).or_insert(0);
            *n += 1;
            if *n > 1 {
                folder = format!("{folder} ({n})");
            }
            (id, folder)
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn libraries_are_folders() {
        let folders = library_folders(&[
            (1, "Films"),
            (2, " films "),
            (3, "a/b"),
            (4, " .. "),
            (5, ""),
        ]);
        let names: Vec<&str> = folders.iter().map(|(_, n)| n.as_str()).collect();
        assert_eq!(
            names,
            ["Films", "films (2)", "a_b", "Library 4", "Library 5"]
        );
    }
}
