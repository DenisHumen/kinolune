// SPDX-License-Identifier: MPL-2.0
//! BUG-400: names of the user's files and folders in a line of text.
//!
//! A path says what somebody watches. [`Names::cut`] puts a token in its
//! place: `D:\Films\Some Film (2024).mkv` becomes `D:\<file:9f31c2ab.mkv>`, a
//! folder `/<path:9f31c2ab>`. What helps to find a bug stays: the kind of
//! place (drive, share, `~`, scheme and host), the extension, and the same
//! token wherever the same file is named, whichever way the path is written.
//! The token is a keyed hash: without the key, which never leaves the
//! device, nobody can check a guess against it.
//!
//! Found are Windows, UNC and POSIX paths, `~/…`, addresses of shares and
//! media (`smb://`, `ftp://`, `file://`, `http://…/x.mkv`, percent-encoded
//! ones too), and bare names with the extension of a video, music, subtitle,
//! playlist or picture. A path may hold spaces, and a line does not say
//! where it ends; in doubt too much is cut rather than too little. Left
//! alone are the app's own folder, system folders, source files of a stack
//! trace and requests to web services.
//!
//! One pass over the line, written by hand: no backtracking, nothing to
//! compile at the start of the app, and a line without a path costs a look
//! at its bytes.

use std::hash::{BuildHasher, DefaultHasher, Hasher, RandomState};

/// Extensions that make a bare word a media file.
const MEDIA: &[&str] = &[
    // Video and discs.
    "mkv", "mk3d", "mp4", "m4v", "mov", "avi", "wmv", "asf", "flv", "webm", "ts", "m2ts", "mts",
    "m2t", "mpg", "mpeg", "mpe", "vob", "ogv", "ogm", "divx", "rm", "rmvb", "3gp", "3g2", "mxf",
    "iso", "mpls", "bdmv", "ifo", "strm", // Music.
    "mp3", "flac", "m4a", "m4b", "m4p", "mka", "aac", "ac3", "eac3", "dts", "thd", "wav", "aif",
    "aiff", "ape", "wv", "tta", "tak", "alac", "ogg", "oga", "opus", "wma", "dsf", "dff", "mpc",
    // Subtitles, lyrics, playlists, descriptions, pictures.
    "srt", "ass", "ssa", "sub", "idx", "sup", "vtt", "smi", "ttml", "lrc", "m3u", "m3u8", "pls",
    "cue", "xspf", "nfo", "jpg", "jpeg", "png", "webp", "gif", "bmp", "tif", "tiff", "heic",
    "avif", "tbn", "torrent",
];

/// Other extensions worth keeping at a path.
const OTHER: &[&str] = &[
    "db", "zip", "rar", "7z", "json", "txt", "xml", "log", "tmp", "part", "apk", "exe", "dll",
    "so", "dylib",
];

/// Source files: a stack trace is no use without them.
const SOURCE: &[&str] = &[
    "rs", "dart", "c", "cc", "cpp", "h", "hpp", "mm", "swift", "kt", "java", "go", "js",
];

/// Folders of the system, nobody's films.
const SYSTEM: &[&str] = &[
    "/rustc/",
    "/usr/",
    "/lib/",
    "/lib64/",
    "/bin/",
    "/etc/",
    "/proc/",
    "/sys/",
    "/dev/",
    "/system/",
    "/apex/",
    "/vendor/",
    "/data/app/",
    "/snap/",
    "/System/",
    "/Library/",
    "/Applications/",
    ":\\windows\\",
    ":\\program files\\",
    ":\\program files (x86)\\",
];

/// Folders of the app with a space in their names.
const SPACED: &[&str] = &[
    "Application Support",
    "Program Files (x86)",
    "Program Files",
];

/// The app's own folder on every system.
const OWN: &str = "app.kinolune";

/// Errors of a source (`pa_vfs::ErrorKind`) followed by the path inside it.
const ABOUT_A_PATH: &[&str] = &[
    "not found",
    "permission denied",
    "not a directory",
    "is a directory",
    "invalid path",
    "already exists",
    "file in use",
];

/// Log fields with a path in quotes (`path="Films/2024"`).
const PATH_FIELDS: &[&str] = &["path", "folder", "dir", "file", "uri", "url", "name"];

/// The longest path looked for.
const MAX_PATH: usize = 2048;

/// The key of the tokens.
pub(crate) type Salt = [u8; 16];

/// A new random key. The standard library seeds its hash maps from the
/// system's random source; the key is made of two such seeds.
pub(crate) fn new_salt() -> Salt {
    let mut salt = [0; 16];
    for half in salt.chunks_mut(8) {
        half.copy_from_slice(&RandomState::new().build_hasher().finish().to_le_bytes());
    }
    salt
}

/// Cuts the names of files and folders (see the module docs).
pub(crate) struct Names {
    pub(crate) salt: Salt,
}

/// A path found in a line: the bytes `from..to` give way to a token.
struct Found {
    from: usize,
    to: usize,
}

impl Names {
    /// `text` without names; `None` when there is nothing to cut.
    pub(crate) fn cut(&self, text: &str) -> Option<String> {
        let mut out = String::new();
        let mut hit = false;
        for line in text.split_inclusive('\n') {
            match self.cut_line(line) {
                Some(l) => {
                    hit = true;
                    out.push_str(&l);
                }
                None => out.push_str(line),
            }
        }
        hit.then_some(out)
    }

    fn cut_line(&self, line: &str) -> Option<String> {
        let b = line.as_bytes();
        let mut out = String::new();
        // Copied up to here; everything before is done with.
        let mut done = 0;
        // The end of the last token.
        let mut token = None;
        let mut i = 0;
        while i < b.len() {
            let found = match b[i] {
                b'<' => {
                    // A token of an earlier pass.
                    if (line[i..].starts_with("<file:") || line[i..].starts_with("<path:"))
                        && let Some(end) = line[i..].find('>')
                    {
                        i += end + 1;
                        token = Some(i);
                        continue;
                    }
                    None
                }
                b':' => at_colon(line, i, done, token),
                b'%' => at_encoded(line, i),
                b'\\' => at_share(line, i),
                b'~' | b'/' => at_root(line, i),
                b'=' => at_field(line, i),
                b'.' => at_name(line, i, done),
                _ => None,
            };
            match found {
                None => i += 1,
                // Kept as it is.
                Some(f) if f.from >= f.to => i = f.to.max(i + 1),
                Some(f) => {
                    let from = f.from.max(done);
                    out.push_str(&line[done..from]);
                    out.push_str(&self.token(&line[from..f.to]));
                    done = f.to;
                    i = f.to;
                    token = Some(i);
                }
            }
        }
        (done > 0).then(|| {
            out.push_str(&line[done..]);
            out
        })
    }

    /// `<file:9f31c2ab.mkv>`, or `<path:9f31c2ab>` without a known extension.
    fn token(&self, path: &str) -> String {
        let plain = decode(path);
        let mut h = DefaultHasher::new();
        h.write(&self.salt);
        let parts = plain.split(['/', '\\']).filter(|p| !p.is_empty());
        // `file:///D:/Films` and `D:\Films`.
        for part in parts.filter(|p| !(p.len() == 2 && p.ends_with(':'))) {
            h.write(part.as_bytes());
            h.write_u8(b'/');
        }
        let hash = h.finish() as u32;
        let ext = plain
            .rsplit(['/', '\\'])
            .next()
            .and_then(|n| n.rsplit_once('.'))
            .map(|(_, e)| e.to_ascii_lowercase())
            .filter(|e| MEDIA.contains(&e.as_str()) || OTHER.contains(&e.as_str()));
        match ext {
            Some(e) => format!("<file:{hash:08x}.{e}>"),
            None => format!("<path:{hash:08x}>"),
        }
    }
}

/// Percent-encoding taken off, so that an address and a path match.
fn decode(s: &str) -> std::borrow::Cow<'_, str> {
    if !s.contains('%') {
        return s.into();
    }
    let hex = |c: u8| (c as char).to_digit(16).map(|d| d as u8);
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'%'
            && i + 2 < b.len()
            && let (Some(h), Some(l)) = (hex(b[i + 1]), hex(b[i + 2]))
        {
            out.push(h * 16 + l);
            i += 3;
        } else {
            out.push(b[i]);
            i += 1;
        }
    }
    String::from_utf8_lossy(&out).into_owned().into()
}

fn sep(c: u8) -> bool {
    c == b'/' || c == b'\\'
}

/// The character before `i`; a space at the start of the line.
fn before(line: &str, i: usize) -> char {
    line[..i].chars().next_back().unwrap_or(' ')
}

/// A path may start after this character.
fn opens(c: char) -> bool {
    c.is_whitespace() || "\"'`([{=,:;|«“‘".contains(c)
}

/// Where a media extension that starts with the dot at `dot` ends.
fn media_end(line: &str, dot: usize) -> Option<usize> {
    let rest = &line.as_bytes()[dot + 1..];
    let n = rest
        .iter()
        .take(8)
        .take_while(|c| c.is_ascii_alphanumeric())
        .count();
    let next = rest.get(n).copied().unwrap_or(b' ');
    if n < 2 || next == b'_' || next >= 0x80 {
        return None;
    }
    let ext = line[dot + 1..dot + 1 + n].to_ascii_lowercase();
    if !MEDIA.contains(&ext.as_str()) {
        return None;
    }
    let mut end = dot + 1 + n;
    // `film.mkv.part`, `film.mkv-shm`.
    while matches!(line.as_bytes().get(end), Some(b'.' | b'-'))
        && line
            .as_bytes()
            .get(end + 1)
            .is_some_and(u8::is_ascii_alphanumeric)
    {
        end += 1;
        while line
            .as_bytes()
            .get(end)
            .is_some_and(u8::is_ascii_alphanumeric)
        {
            end += 1;
        }
    }
    Some(end)
}

/// The end of the first media name in `from..to`; a folder called like a
/// file (`Film.mkv/Film.mkv`) goes on.
fn first_media(line: &str, from: usize, to: usize) -> Option<usize> {
    let b = line.as_bytes();
    let mut i = from;
    while i < to {
        if b[i] == b'.'
            && let Some(end) = media_end(line, i)
            && !b.get(end).copied().is_some_and(sep)
        {
            return (end <= to).then_some(end);
        }
        i += 1;
    }
    None
}

/// The end of the run without a space or a quote that starts at `from`.
/// What the other rules left (`<user>`) belongs to it.
fn word_end(line: &str, from: usize) -> usize {
    let mut end = from;
    loop {
        let Some(n) = line[end..].find(|c: char| c.is_whitespace() || "\"'`<>|".contains(c)) else {
            return line.len();
        };
        end += n;
        let Some(mark) = ["<user>", "<app>", "<redacted>", "<hex>"]
            .iter()
            .find(|m| line[end..].starts_with(**m))
        else {
            return end;
        };
        end += mark.len();
    }
}

/// `end` without the punctuation of the sentence around the path.
fn trim_end(line: &str, from: usize, end: usize) -> usize {
    from + line[from..end]
        .trim_end_matches(|c: char| c.is_whitespace() || ".,:;".contains(c))
        .len()
}

/// The bracket that closes the one before `s`: `(/films/2024 (HD)) now`.
fn closing_bracket(s: &str) -> Option<usize> {
    let mut open = 1;
    s.char_indices().find_map(|(n, c)| {
        match c {
            '(' => open += 1,
            ')' => open -= 1,
            _ => {}
        }
        (open == 0).then_some(n)
    })
}

/// Where the path that starts at `start` ends; its name begins at `body`.
fn extent(line: &str, start: usize, body: usize) -> usize {
    let quote = before(line, start);
    let mut limit = body + MAX_PATH;
    if limit >= line.len() {
        limit = line.len();
    }
    while !line.is_char_boundary(limit) {
        limit -= 1;
    }
    let rest = &line[body..limit];
    let close = match quote {
        '"' => rest.find('"'),
        '`' => rest.find('`'),
        '«' => rest.find('»'),
        '“' => rest.find('”'),
        '(' => closing_bracket(rest),
        // An apostrophe inside a word closes nothing.
        '\'' | '‘' => rest.char_indices().find_map(|(n, c)| {
            let next = rest[n + c.len_utf8()..].chars().next();
            (matches!(c, '\'' | '’') && next.is_none_or(|c| !c.is_alphanumeric())).then_some(n)
        }),
        _ => None,
    };
    if let Some(n) = close {
        let end = body + n;
        // `'/films/Boys' Night.mkv'`: the first quote was the title's.
        return first_media(line, end, limit)
            .filter(|m| {
                quote == '\'' && line[*m..].starts_with('\'') && !line[end..*m].contains(" '")
            })
            .unwrap_or(end);
    }
    // Another path first: it is the nearest stop in a line full of them.
    for stop in [
        " /", " ~/", "\"", "|", "\t", "\n", " -> ", " → ", " => ", "; ",
    ] {
        if let Some(n) = line[body..limit].find(stop) {
            limit = body + n;
        }
    }
    if let Some(end) = first_media(line, body, limit) {
        return end;
    }
    for stop in [": ", " (os error "] {
        if let Some(n) = line[body..limit].find(stop) {
            limit = body + n;
        }
    }
    // The next field of the log line: ` key=`.
    let b = line.as_bytes();
    let mut i = body;
    while i < limit {
        if b[i] == b' ' {
            let key = b[i + 1..limit]
                .iter()
                .take_while(|c| c.is_ascii_lowercase() || **c == b'_')
                .count();
            if key > 1 && b.get(i + 1 + key) == Some(&b'=') {
                limit = i;
                break;
            }
        }
        i += 1;
    }
    trim_end(line, body, limit)
}

/// The end of a path that stays readable: a system folder, the app's own
/// one, a source file, a request to a web service. `None`: it is cut.
fn kept(line: &str, start: usize, body: usize) -> Option<usize> {
    let mut end = word_end(line, body);
    for s in SPACED {
        // `C:\Program Files\Kinolune`, `~/Library/Application Support/…`.
        if let Some(n) = line[start..floor(line, end + s.len())].find(s) {
            end = end.max(word_end(line, start + n + s.len()));
            break;
        }
    }
    let word = &line[start..end];
    let path = word.split(['?', '#']).next().unwrap_or(word);
    if first_media(line, body, end).is_some() {
        return None;
    }
    // `src/lib.rs:12:5)`.
    let file = path.trim_end_matches(|c: char| c.is_ascii_digit() || ":),.".contains(c));
    let source = file
        .rsplit(['/', '\\'])
        .next()
        .and_then(|n| n.rsplit_once('.'))
        .is_some_and(|(_, e)| SOURCE.contains(&e));
    let plain = path.replace('/', "\\").to_ascii_lowercase();
    let system = SYSTEM.iter().any(|s| match s.strip_prefix(':') {
        Some(_) => plain.get(1..).is_some_and(|p| collapse(p).starts_with(s)),
        None => path.starts_with(s),
    });
    let own = own(path);
    // `GET /v1/devices`, `/rest/ping?u=…`.
    let ascii = path.bytes().all(|c| c.is_ascii() && c != b'%');
    let method = ["GET ", "POST ", "PUT ", "PATCH ", "DELETE ", "HEAD "]
        .iter()
        .any(|m| line[..start].ends_with(m));
    let request =
        ascii && word.starts_with('/') && (method || word.contains('?') && word.contains('='));
    (source || system || own || request).then_some(end)
}

/// A file of the app itself: the library, its copies, the logs. Downloads
/// are below the same folder and have names of films.
fn own(path: &str) -> bool {
    let mut parts = path.split(['/', '\\']);
    parts.any(|p| p == OWN || p.strip_prefix(OWN).is_some_and(|r| r.starts_with('-')))
        && parts.all(|p| {
            !matches!(p, "offline" | "downloads" | "recordings")
                && p.bytes().all(|c| {
                    c.is_ascii_lowercase() || c.is_ascii_digit() || b"._-:,()".contains(&c)
                })
        })
}

/// `\\` of a debug-printed path as one.
fn collapse(s: &str) -> String {
    s.replace("\\\\", "\\")
}

/// The char boundary at or before `i`.
fn floor(line: &str, i: usize) -> usize {
    let mut i = i.min(line.len());
    while !line.is_char_boundary(i) {
        i -= 1;
    }
    i
}

/// `<user>/` after a home prefix and doubled separators belong to the
/// readable part of a path.
fn skip_root(line: &str, mut body: usize) -> usize {
    let b = line.as_bytes();
    while b.get(body).copied().is_some_and(sep) {
        body += 1;
    }
    for home in ["home/", "Users/", "Users\\", "users/", "users\\"] {
        if let Some(rest) = line[body..].strip_prefix(home) {
            let rest = rest.trim_start_matches('\\');
            if let Some(r) = rest.strip_prefix("<user>") {
                body = line.len() - r.len();
                while b.get(body).copied().is_some_and(sep) {
                    body += 1;
                }
            }
        }
    }
    // iOS: the folder of the app has a random name, cut already.
    if let Some(n) = line[body..word_end(line, body)].find("<app>/") {
        body += n + "<app>/".len();
        for own in ["Library", "Documents"] {
            if line[body..].starts_with(own) {
                body += own.len();
                break;
            }
        }
        while b.get(body).copied().is_some_and(sep) {
            body += 1;
        }
    }
    body
}

/// A path whose readable part is `start..body`.
fn local(line: &str, start: usize, body: usize) -> Option<Found> {
    if let Some(end) = kept(line, start, body) {
        return Some(Found { from: end, to: end });
    }
    let body = skip_root(line, body);
    if line[body..].starts_with("<file:") || line[body..].starts_with("<path:") {
        return Some(Found {
            from: body,
            to: body,
        });
    }
    let end = extent(line, start, body);
    (end > body).then_some(Found {
        from: body,
        to: end,
    })
}

/// `scheme://…`, `D:\…` or `not found: …` at the colon `i`; the last token
/// of the line ends at `token`.
fn at_colon(line: &str, i: usize, done: usize, token: Option<usize>) -> Option<Found> {
    let b = line.as_bytes();
    let scheme = b[done..i]
        .iter()
        .rev()
        .take_while(|c| c.is_ascii_alphanumeric() || matches!(c, b'+' | b'-' | b'.'))
        .count();
    let start = i - scheme;
    if scheme == 1
        && b[start].is_ascii_alphabetic()
        && b.get(i + 1).copied().is_some_and(sep)
        && before(line, start) != '_'
        && !before(line, start).is_alphanumeric()
    {
        return local(line, start, i + 2);
    }
    if scheme > 1 && line[i..].starts_with("://") {
        // `<path:9f31c2ab>: error sending request for url (http://nas/dav/Films)`:
        // the address of the path before it (WebDAV of earlier builds).
        let same = token.is_some_and(|t| line[t..].starts_with(": "))
            && line[..start].ends_with(" for url (");
        return address(line, start, i + 3, same);
    }
    if b.get(i + 1) == Some(&b' ') && ABOUT_A_PATH.iter().any(|k| line[..i].ends_with(k)) {
        return after_error(line, i + 2);
    }
    None
}

/// The path inside a source after `not found: `. An id or plain words
/// (`not found: item 12`) are no path.
fn after_error(line: &str, from: usize) -> Option<Found> {
    if line[from..].starts_with(['/', '~', '<', '\\', '"', '\''])
        || line[from..].starts_with("No such file")
        || line.as_bytes().get(from + 1) == Some(&b':')
    {
        return None;
    }
    let first = word_end(line, from);
    if line[from..first].contains("://") {
        return None;
    }
    let end = extent(line, from, from);
    let name = &line[from..end];
    (name.contains(['/', '\\']) || name.chars().any(|c| c.is_uppercase() || !c.is_ascii()))
        .then_some(Found { from, to: end })
}

/// `scheme://host/path`: the host stays. An address of a web service stays
/// whole unless it names a media file, has a name in it (WebDAV folders) or
/// is known to be one of a file (`of_file`).
fn address(line: &str, start: usize, host: usize, of_file: bool) -> Option<Found> {
    let b = line.as_bytes();
    let scheme = line[start..host - 3].to_ascii_lowercase();
    let web = matches!(scheme.as_str(), "http" | "https" | "ws" | "wss");
    let share = matches!(
        scheme.as_str(),
        "smb"
            | "cifs"
            | "ftp"
            | "ftps"
            | "sftp"
            | "nfs"
            | "afp"
            | "dav"
            | "davs"
            | "webdav"
            | "webdavs"
            | "file"
            | "content"
            | "edl"
            | "bluray"
            | "bd"
            | "dvd"
            | "archive"
            | "concat"
    );
    // The host ends at the first separator; `<redacted>@nas` is part of it.
    let slash = line[host..]
        .find(|c: char| c.is_whitespace() || "/?#\"'`|".contains(c))
        .map_or(line.len(), |n| host + n);
    if b.get(slash) != Some(&b'/') {
        return Some(Found {
            from: slash,
            to: slash,
        });
    }
    let mut body = slash + 1;
    if share {
        return local(line, start, body);
    }
    let proxy = line[body..].starts_with("<proxy-token>/");
    if proxy {
        body += "<proxy-token>/".len();
    }
    if line[body..].starts_with("<file:") || line[body..].starts_with("<path:") {
        return Some(Found {
            from: body,
            to: body,
        });
    }
    let mut word = word_end(line, body);
    if before(line, start) == '('
        && let Some(n) = closing_bracket(&line[body..word])
    {
        word = body + n;
    }
    let path = line[body..word].find(['?', '#']).map_or(word, |n| body + n);
    let named = |s: &str| {
        !s.is_ascii()
            || s.contains("%20")
            || s.match_indices('%')
                .any(|(n, _)| matches!(s.as_bytes().get(n + 1), Some(b'c'..=b'f' | b'C'..=b'F')))
    };
    if proxy
        || !web
        || of_file
        || named(&line[body..path])
        || first_media(line, body, path).is_some()
    {
        let end = trim_end(line, body, path);
        // An address of the app itself (`kinolune://title/12`) has ids.
        if !web && !named(&line[body..path]) && first_media(line, body, path).is_none() {
            return Some(Found { from: end, to: end });
        }
        return (end > body).then_some(Found {
            from: body,
            to: end,
        });
    }
    // `https://nas/dav/Some Film.mkv`, not encoded.
    if path == word && b.get(word) == Some(&b' ') {
        let limit = floor(line, word + MAX_PATH / 4);
        let limit = line[word..limit].find(": ").map_or(limit, |n| word + n);
        if !line[body..word].ends_with([':', ',', ')'])
            && let Some(end) = first_media(line, word, limit)
        {
            return Some(Found {
                from: body,
                to: end,
            });
        }
    }
    // The parameters are looked at like the rest of the line.
    Some(Found {
        from: path,
        to: path,
    })
}

/// `smb%3A%2F%2F…`: an address inside another one.
fn at_encoded(line: &str, i: usize) -> Option<Found> {
    let head = line.get(i..i + 9)?;
    if !head.eq_ignore_ascii_case("%3A%2F%2F") {
        return None;
    }
    let end = trim_end(line, i + 9, word_end(line, i + 9));
    (end > i + 9).then_some(Found {
        from: i + 9,
        to: end,
    })
}

/// `\\host\share\…`, also debug-printed (`\\\\host\\share`).
fn at_share(line: &str, i: usize) -> Option<Found> {
    let b = line.as_bytes();
    if !opens(before(line, i)) {
        return None;
    }
    let slashes = b[i..].iter().take_while(|c| **c == b'\\').count();
    if slashes != 2 && slashes != 4 {
        return None;
    }
    let host = i + slashes;
    let n = b[host..]
        .iter()
        .take_while(|c| c.is_ascii_alphanumeric() || matches!(c, b'.' | b'-' | b'_' | b'?' | b'$'))
        .count();
    if n == 0 || b.get(host + n) != Some(&b'\\') {
        return None;
    }
    local(line, i, host + n + 1)
}

/// `/…` or `~/…`.
fn at_root(line: &str, i: usize) -> Option<Found> {
    let b = line.as_bytes();
    if !opens(before(line, i)) {
        return None;
    }
    let body = if b[i] == b'~' {
        if !b.get(i + 1).copied().is_some_and(sep) {
            return None;
        }
        i + 2
    } else {
        i + 1
    };
    let next = line[body..].chars().next()?;
    if next.is_whitespace() || "/\"'`)>,".contains(next) {
        return None;
    }
    local(line, i, body)
}

/// `path="Films/2024"`: a field of a log line, quoted, at the `=`.
fn at_field(line: &str, i: usize) -> Option<Found> {
    let from = i + 2;
    if line.as_bytes().get(i + 1) != Some(&b'"') {
        return None;
    }
    if !PATH_FIELDS.iter().any(|k| {
        line[..i]
            .strip_suffix(k)
            .is_some_and(|r| r.is_empty() || r.ends_with([' ', '{', ',']))
    }) {
        return None;
    }
    let value = &line[from..];
    // Anything that says where it starts is found on its own.
    if value.starts_with(['/', '~', '\\', '<'])
        || value.as_bytes().get(1) == Some(&b':')
        || value[..word_end(value, 0)].contains("://")
    {
        return None;
    }
    // A quote inside is escaped.
    let mut end = from;
    let b = line.as_bytes();
    while end < b.len() && b[end] != b'"' {
        end += if b[end] == b'\\' { 2 } else { 1 };
    }
    let end = floor(line, end);
    (end > from).then_some(Found { from, to: end })
}

/// `Some Film.mkv` or `Films/Some Film.mkv` at its dot `dot`: back to the
/// quote before it, else to the last `: `, field or bracket of the line.
fn at_name(line: &str, dot: usize, done: usize) -> Option<Found> {
    let end = media_end(line, dot)?;
    let far = floor(line, dot.saturating_sub(MAX_PATH)).max(done);
    let head = &line[far..dot];
    let quote = line[end..].chars().next();
    let open = match quote {
        Some('"') => head.rfind('"').map(|n| n + 1),
        Some('»') => head.rfind('«').map(|n| n + '«'.len_utf8()),
        Some('”') => head.rfind('“').map(|n| n + '“'.len_utf8()),
        Some('`') => head.rfind('`').map(|n| n + 1),
        Some('\'') => head
            .rmatch_indices('\'')
            .find_map(|(n, _)| opens(before(head, n)).then_some(n + 1)),
        _ => None,
    };
    let from = open.unwrap_or_else(|| {
        [": ", "=", "\"", "|", "\t", "[", " -> ", " → ", "; "]
            .iter()
            .filter_map(|s| head.rfind(s).map(|n| n + s.len()))
            .max()
            .unwrap_or(0)
    });
    let name = head[from..].trim_start_matches([' ', '(']);
    let from = dot - name.len();
    // The app's own pictures.
    if name.starts_with("assets/") || name.starts_with("packages/") {
        return Some(Found { from: end, to: end });
    }
    (!name.is_empty()).then_some(Found { from, to: end })
}

#[cfg(test)]
mod tests {
    use crate::Redactor;

    /// Every name in the lines below; none may stay.
    const NAMES: &[&str] = &[
        "Private",
        "private",
        "Movie",
        "Boys",
        "Night",
        "Films",
        "films",
        "Частное",
        "кино",
        "2024",
        "Hidden",
        "Dragon",
    ];

    fn clean(line: &str) -> String {
        let r = Redactor::with_homes(["/home/alice", "C:\\Users\\Alice"]);
        let out = r.redact(line).into_owned();
        assert_eq!(r.redact(&out), out, "a second pass changes nothing");
        out
    }

    /// The line without names, tokens shown as `#`.
    fn shape(line: &str) -> String {
        let re = regex::Regex::new(r"<(file|path):[0-9a-f]{8}").unwrap();
        let out = re.replace_all(&clean(line), "<#").into_owned();
        for n in NAMES {
            assert!(!out.contains(n), "{n:?} left of {line:?}: {out}");
        }
        out
    }

    #[test]
    fn paths_of_every_kind_lose_their_names() {
        for (line, want) in [
            // Windows, POSIX, UNC, as they are and debug-printed.
            (
                r"path = 'D:\Films\Private Movie (2024).mkv'",
                r"path = 'D:\<#.mkv>'",
            ),
            (
                r"open D:/Films/Private Movie.MKV: denied",
                r"open D:/<#.mkv>: denied",
            ),
            (
                r#"open "D:\\Films\\Private Movie.mkv" failed"#,
                r#"open "D:\\<#.mkv>" failed"#,
            ),
            (
                "open /mnt/media/Private Movie (2024).mkv: No such file",
                "open /<#.mkv>: No such file",
            ),
            (
                r"stat \\nas\Films\Private Movie.mkv (os error 5)",
                r"stat \\nas\<#.mkv> (os error 5)",
            ),
            (r"stat \\?\D:\Films\Private.mkv", r"stat \\?\<#.mkv>"),
            (r"~\Videos\Private Movie (2024).mkv", r"~\<#.mkv>"),
            ("scan /home/alice/Private/Movie.mkv", "scan ~/<#.mkv>"),
            ("/home/bob/Movies/Private.mkv", "/home/<user>/<#.mkv>"),
            (r"D:\Users\bob\Private.mkv", r"D:\Users\<user>\<#.mkv>"),
            // Folders have no extension to end at.
            ("scan /mnt/films/Private Movie: denied", "scan /<#>: denied"),
            (r"scan D:\Films\Private (2024)", r"scan D:\<#>"),
            (
                "scan /films/Private, Hidden Dragon (os error 2)",
                "scan /<#> (os error 2)",
            ),
            ("source=/mnt/Private Movie step=2", "source=/<#> step=2"),
            ("no room (/mnt/films/2024) now", "no room (/<#>) now"),
            ("scan /mnt/films/2024 /mnt/Private", "scan /<#> /<#>"),
            // Quotes of the title and of the sentence.
            (
                "open '/mnt/films/Boys' Night.mkv': denied",
                "open '/<#.mkv>': denied",
            ),
            (
                "файл «/mnt/Частное кино.mkv» занят",
                "файл «/<#.mkv>» занят",
            ),
            // Two in a line.
            (
                "rename /mnt/Private Movie.mkv to /mnt/films/Movie.mkv",
                "rename /<#.mkv> to /<#.mkv>",
            ),
            ("mv /mnt/Films/Private.mkv.part", "mv /<#.part>"),
        ] {
            assert_eq!(shape(line), want, "{line}");
        }
    }

    #[test]
    fn addresses_keep_the_host_only() {
        for (line, want) in [
            (
                "smb://bob:pw@nas/Films/Private Movie (2024).mkv: denied",
                "smb://<redacted>@nas/<#.mkv>: denied",
            ),
            ("smb://nas/Films", "smb://nas/<#>"),
            ("ftp://10.0.0.2:21/Films/Private/", "ftp://10.0.0.2:21/<#>"),
            ("file:///mnt/films/Private%20Movie.mkv", "file:///<#.mkv>"),
            ("file:///D:/Films/Private.mkv", "file:///<#.mkv>"),
            (
                "content://com.android.providers/tree/primary%3AFilms",
                "content://com.android.providers/<#>",
            ),
            (
                "GET https://nas.lan/dav/Films/Private%20Movie.mkv?x=1 failed",
                "GET https://nas.lan/<#.mkv>?x=1 failed",
            ),
            (
                "PROPFIND https://nas.lan/dav/Private%20Movie/",
                "PROPFIND https://nas.lan/<#>",
            ),
            (
                "open https://nas.lan/dav/Private Movie.mkv: 404",
                "open https://nas.lan/<#.mkv>: 404",
            ),
            (
                "http://127.0.0.1:41234/3f0c9a1b/7/Films/Private%20Movie",
                "http://127.0.0.1:41234/<proxy-token>/<#>",
            ),
            (
                "http://127.0.0.1:41234/3f0c9a1b/smb%3A%2F%2Fnas%2FFilms%2FPrivate.mkv",
                "http://127.0.0.1:41234/<proxy-token>/<#.mkv>",
            ),
            ("in smb%3A%2F%2Fnas%2FFilms%2FPrivate", "in smb%3A%2F%2F<#>"),
            (
                "error sending request for url (https://api.lan/3/search/movie?query=Private+Movie&year=1999)",
                "error sending request for url (https://api.lan/3/search/movie?query=<name>&year=1999)",
            ),
        ] {
            assert_eq!(shape(line), want, "{line}");
        }
    }

    /// WebDAV of builds before 0.1.0-alpha.31 wrote the path and its address.
    #[test]
    fn the_address_of_a_path_loses_the_same_name() {
        let line = "WARN pa_catalog::scan: NAS: /Private: /Private: error sending request for url (http://nas.lan:45129/dav/Private): client error (SendRequest): connection closed before message completed";
        assert_eq!(
            shape(line),
            "WARN pa_catalog::scan: NAS: /<#>: /<#>: error sending request for url (http://nas.lan:45129/<#>): client error (SendRequest): connection closed before message completed"
        );
        assert_eq!(
            shape(
                "/Films/Movie: error sending request for url (https://nas/remote.php/dav/files/bob/Films/Movie/)"
            ),
            "/<#>: error sending request for url (https://nas/<#>)"
        );
        // The bracket is not the path's.
        assert_eq!(
            shape(
                "error sending request for url (https://nas/dav/Private%20Movie%20(2024)/): refused"
            ),
            "error sending request for url (https://nas/<#>): refused"
        );
        // A request to a web service is still told whole.
        let api =
            "error sending request for url (https://api.lan/3/movie/603?language=ru): refused";
        assert_eq!(clean(api), api);
    }

    #[test]
    fn bare_names_and_paths_inside_a_source() {
        for (line, want) in [
            (
                r#"INFO scan: skipped step="probe" path="Films/Private Movie.mkv""#,
                r#"INFO scan: skipped step="probe" path="<#.mkv>""#,
            ),
            (r#"scan path="Films/2024" n=2"#, r#"scan path="<#>" n=2"#),
            ("not opened: 'Boys' Night.mkv'", "not opened: '<#.mkv>'"),
            ("mpv: Films/Private Movie.srt", "mpv: <#.srt>"),
            ("not found: Films/Private Movie", "not found: <#>"),
            (
                "permission denied: Private Movie: refused",
                "permission denied: <#>: refused",
            ),
        ] {
            assert_eq!(shape(line), want, "{line}");
        }
    }

    /// What earlier builds wrote themselves, still in an old log.
    #[test]
    fn titles_of_earlier_builds_are_cut_from_an_old_log() {
        for (line, want) in [
            (
                r#"INFO pa_catalog::metadata: search decision: auto kind=movie title=Some("Private \"X\" Movie") year=Some(1999) provider="tmdb" query=Private Movie score=0.9 candidates=Private Movie (0.9), Hidden queries=["Private Movie"] alt_titles_for=1"#,
                r#"INFO pa_catalog::metadata: search decision: auto kind=movie title=<name> year=Some(1999) provider="tmdb" query=<name> score=0.9 candidates=<name> queries=<name> alt_titles_for=1"#,
            ),
            (
                r#"metadata: auto work=7 title=Some("Private") shown=Some("Movie") explanation={"tmdb":{"title":"Private"}}"#,
                "metadata: auto work=7 title=<name> shown=<name> explanation=<name>",
            ),
            (
                "Lyrics of Private: Movie not read from the file: gone",
                "Lyrics of <name> not read from the file: gone",
            ),
            (
                "LRCLIB lookup of Private failed: HTTP 500",
                "LRCLIB lookup of <name> failed: HTTP 500",
            ),
            (
                "Media3 did not open Private: Movie: no codec",
                "Media3 did not open <name>: no codec",
            ),
            (
                "pa_player: subtitle Private Movie not loaded: x",
                "pa_player: subtitle <name> not loaded: x",
            ),
            (
                "pa_player: Private Movie: no part timeline",
                "pa_player: <name>: no part timeline",
            ),
        ] {
            assert_eq!(shape(line), want, "{line}");
        }
    }

    /// A report has to stay of use.
    #[test]
    fn what_is_nobodys_film_stays() {
        for line in [
            "scan finished: 12 files, 3 new in 140 ms",
            "thread 'main' panicked at core/crates/pa-log/src/lib.rs:12:5:",
            "  at /rustc/90b35a6/library/std/src/panicking.rs:697:5",
            "  at /home/<user>/kinolune/core/src/lib.rs:12",
            "#0 main (package:kinolune/main.dart:10:5)",
            "#1 f (file:///builds/kinolune/lib/main.dart:10:5)",
            "/usr/lib/x86_64-linux-gnu/libmpv.so.2: cannot open",
            r"C:\Windows\System32\d3d11.dll",
            r"C:\Program Files\Kinolune\libmpv-2.dll missing",
            "/data/app/~~a==/app.kinolune-1/lib/arm64/libmpv.so",
            "~/.local/share/app.kinolune/kinolune-core.db.corrupt-1798239079386",
            r"~\AppData\Roaming\app.kinolune\backups\kinolune-core.db.daily-1.db",
            "~/Library/Application Support/app.kinolune/kinolune-core.db",
            "GET https://api.lan/3/movie/603?language=ru 200 in 12 ms",
            "GET /v1/devices 401",
            "opened kinolune://title/12",
            "not found: item 12",
            "not found: No such file or directory (os error 2)",
            "Unable to load asset: \"assets/art/moon.png\"",
            "12/34 done, 5 MB/s, text/html, and/or, a / b, 24.976 fps, v0.1.0",
            "codec h264/aac 1920x1080@23.976",
        ] {
            assert_eq!(clean(line), line);
        }
    }

    #[test]
    fn one_file_has_one_token_however_it_is_written() {
        let r = Redactor::with_homes(Vec::<String>::new());
        let token = |s: &str| {
            let out = r.redact(s).into_owned();
            let from = out.find("<file:").unwrap_or_else(|| panic!("{out}"));
            out[from..].split('>').next().unwrap().to_owned()
        };
        let one = token(r"open D:\Films\Some Film.mkv: denied");
        for same in [
            r#"path="D:\\Films\\Some Film.mkv""#,
            "D:/Films/Some Film.mkv",
            "file:///D:/Films/Some%20Film.mkv",
            "smb://nas/Films/Some Film.mkv",
            r"\\nas\Films\Some Film.mkv",
        ] {
            assert_eq!(token(same), one, "{same}");
        }
        assert_ne!(token(r"D:\Films\Another.mkv"), one);
        // Another device, another key: a token proves no guess.
        let other = Redactor::with_homes(Vec::<String>::new());
        assert!(!other.redact(r"D:\Films\Some Film.mkv").contains(&one));
    }

    /// Long lines of the worst kind are done in no time: every pattern is
    /// looked for a bounded distance.
    #[test]
    fn a_huge_line_costs_no_more_than_its_length() {
        let r = Redactor::with_homes(Vec::<String>::new());
        for piece in [
            "/",
            "/a ",
            "a.b ",
            "D:\\x ",
            "http://a/b ",
            "'",
            ": ",
            "/usr/lib/x ",
            "=\"",
            "%3A%2F%2F",
            "\\\\a\\ ",
            "not found: a",
            "<file:",
            "Ж.mkv ",
        ] {
            let line = piece.repeat(100_000 / piece.len());
            let t = std::time::Instant::now();
            let _ = r.redact(&line);
            assert!(t.elapsed().as_secs() < 5, "{piece:?}: {:?}", t.elapsed());
        }
    }
}
