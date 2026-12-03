// SPDX-License-Identifier: MPL-2.0
//! What of a path may reach a model: the file name and at most two parent
//! folders, and only with the user's consent (META-020, SUB-007).

/// The file name plus at most [`NameClue::MAX_FOLDERS`] parent folders of a
/// media file: the only part of a path an AI request may carry.
///
/// It is made only by [`AiGate::name_clue`](crate::AiGate::name_clue),
/// which returns `None` unless AI is on and the user agreed to send names.
/// The root, the drive, the URL scheme and host, and the home folder with
/// the user name never get in.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NameClue {
    /// Parent folders (outermost first), then the file name.
    parts: Vec<String>,
}

impl NameClue {
    /// At most this many parent folders.
    pub const MAX_FOLDERS: usize = 2;

    /// The clue of `path` with up to `folders` parent folders (capped at
    /// [`MAX_FOLDERS`](Self::MAX_FOLDERS)); `None` without a file name.
    pub(crate) fn from_path(path: &str, folders: usize) -> Option<Self> {
        let folders = folders.min(Self::MAX_FOLDERS);
        let path = match path.find("://") {
            // A URL: drop the scheme and the host.
            Some(i) => path[i + 3..].split_once('/').map_or("", |(_, p)| p),
            None => path,
        };
        let segments: Vec<&str> = path
            .split(['/', '\\'])
            .filter(|s| !s.is_empty() && *s != "." && !is_drive(s))
            .collect();
        let start = private_prefix_len(&segments);
        let pool = &segments[start..];
        let (file, parents) = pool.split_last()?;
        let mut parts: Vec<String> = parents[parents.len().saturating_sub(folders)..]
            .iter()
            .map(|s| (*s).to_owned())
            .collect();
        parts.push((*file).to_owned());
        Some(Self { parts })
    }

    /// The file name.
    pub fn file_name(&self) -> &str {
        self.parts.last().map_or("", String::as_str)
    }

    /// The parent folders kept, outermost first.
    pub fn folders(&self) -> &[String] {
        &self.parts[..self.parts.len() - 1]
    }

    /// `Folder/Sub/file.mkv`: the text that goes into a request.
    pub fn text(&self) -> String {
        self.parts.join("/")
    }
}

/// `C:` and the like.
fn is_drive(segment: &str) -> bool {
    let b = segment.as_bytes();
    b.len() == 2 && b[0].is_ascii_alphabetic() && b[1] == b':'
}

/// How many leading segments are private: everything up to and including
/// the user name after `home`/`Users` (and a leading `root`).
fn private_prefix_len(segments: &[&str]) -> usize {
    let mut start = 0;
    for (i, s) in segments.iter().enumerate() {
        let lower = s.to_ascii_lowercase();
        if lower == "home" || lower == "users" || lower == "documents and settings" {
            start = (i + 2).min(segments.len());
        } else if i == 0 && lower == "root" {
            start = 1;
        }
    }
    start
}

/// True when `text` contains something that looks like a full path or a
/// URL: `/mnt/media/…`, `~/…`, `C:\…`, `\\server\…`, `smb://…`.
///
/// The gate refuses such requests: the only part of a path that may go out
/// is a [`NameClue`].
pub fn looks_like_path(text: &str) -> bool {
    text.split(|c: char| c.is_whitespace() || "\"'`()[]{}<>,;".contains(c))
        .any(token_is_path)
}

fn token_is_path(token: &str) -> bool {
    let b = token.as_bytes();
    let unix = b.first() == Some(&b'/') && token[1..].contains('/');
    let home = token.starts_with("~/") || token.starts_with("~\\");
    let unc = token.starts_with("\\\\");
    let drive =
        b.len() >= 3 && b[0].is_ascii_alphabetic() && b[1] == b':' && matches!(b[2], b'\\' | b'/');
    let url = token.find("://").is_some_and(|i| {
        i > 0
            && token[..i]
                .bytes()
                .all(|c| c.is_ascii_alphanumeric() || c == b'+')
    });
    unix || home || unc || drive || url
}

#[cfg(test)]
mod tests {
    use super::*;

    fn clue(path: &str, folders: usize) -> Option<String> {
        NameClue::from_path(path, folders).map(|c| c.text())
    }

    #[test]
    fn keeps_the_file_name_and_up_to_two_folders() {
        let path = "/mnt/media/Shows/Show (2019)/Season 01/Show.S01E02.1080p.mkv";
        assert_eq!(
            clue(path, 2).as_deref(),
            Some("Show (2019)/Season 01/Show.S01E02.1080p.mkv")
        );
        assert_eq!(
            clue(path, 1).as_deref(),
            Some("Season 01/Show.S01E02.1080p.mkv")
        );
        assert_eq!(clue(path, 0).as_deref(), Some("Show.S01E02.1080p.mkv"));
        assert_eq!(
            clue(path, 9).as_deref(),
            clue(path, NameClue::MAX_FOLDERS).as_deref()
        );
        let c = NameClue::from_path(path, 2).unwrap();
        assert_eq!(c.file_name(), "Show.S01E02.1080p.mkv");
        assert_eq!(c.folders(), ["Show (2019)", "Season 01"]);
    }

    #[test]
    fn never_keeps_the_home_folder_drive_or_host() {
        assert_eq!(
            clue("/home/alice/Movie.2001.mkv", 2).as_deref(),
            Some("Movie.2001.mkv")
        );
        assert_eq!(
            clue("/home/alice/Videos/Movie.2001.mkv", 2).as_deref(),
            Some("Videos/Movie.2001.mkv")
        );
        assert_eq!(
            clue(r"C:\Users\Bob\Movie.2001.mkv", 2).as_deref(),
            Some("Movie.2001.mkv")
        );
        assert_eq!(
            clue("smb://nas.local/share/Movie.2001.mkv", 2).as_deref(),
            Some("share/Movie.2001.mkv")
        );
        assert_eq!(clue("/root/x.mkv", 2).as_deref(), Some("x.mkv"));
        assert_eq!(clue("/home/alice", 2), None);
        assert_eq!(clue("", 2), None);
    }

    #[test]
    fn spots_paths_and_urls_in_text() {
        for text in [
            "file /mnt/media/x.mkv here",
            "~/Videos/x.mkv",
            r"C:\Users\Bob\x.mkv",
            "D:/Movies/x.mkv",
            r"\\nas\share\x.mkv",
            "(smb://nas/share/x.mkv)",
            "http://example.org/x",
        ] {
            assert!(looks_like_path(text), "{text}");
        }
        for text in [
            "1. AC/DC: Let There Be Rock (1980)",
            "Show (2019)/Season 01/Show.S01E02.mkv",
            "Fahrenheit 9/11 (2004)",
            "Answer with JSON: {\"pick\": 1}",
            "/",
        ] {
            assert!(!looks_like_path(text), "{text}");
        }
    }
}
