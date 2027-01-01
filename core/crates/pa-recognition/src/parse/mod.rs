// SPDX-License-Identifier: MPL-2.0
//! Filename and path parser with N-best hypotheses (stage \[3\] of the
//! recognition pipeline, `docs/research/03-metadata-recognition.md` §4.2).
//!
//! # Pipeline
//!
//! 1. **Path** — the path is split into folders and a name; the extension is
//!    removed; disc structures (`BDMV/`, `VIDEO_TS/`, `.iso`) take their name
//!    from the parent folder.
//! 2. **Tokenizer** — brackets `[] () {} 【】`, separators `. _ space`, dash
//!    and slash delimiters (see `token`).
//! 3. **Classifiers** — dictionaries and hand-written linear scanners tag
//!    tokens: `S01E02`, `1x02`, `第2話`, `Season 2`, `NCOP1`, resolution,
//!    source, codecs, languages, CRC32, `v2`, `cd1`, dates…
//! 4. **Hypotheses** — ambiguous numbers (`- 05`: episode / absolute /
//!    title; `1917`: title / year) produce weighted options; every
//!    combination becomes a [`Hypothesis`] with the product weight.
//! 5. **Folder context** — season folders, the show folder (title fallback,
//!    alternative title in another script), extras folders, library roots.
//!
//! Anime and Russian release rules (META-006): season, part and kind
//! qualifiers before ` - NN` stay in the title as AniDB names the entry
//! (`Title 2nd Season`, the bare `Title` becomes an alternative title);
//! `86 [01]` and `86 - NCOP` keep the number as the title; transliterated
//! `14.seriya` and `серии 1–8 из 10`; dubbing studios and trackers; trailing
//! scene groups after `H.264-` and before `CD1`. Whether a bare `- 35` counts
//! within a season or across the franchise cannot be told from the name: it
//! goes to `episodes` (or `absolute` for 3+ digits) and the other reading
//! stays in the N-best list for the matcher.
//!
//! No regular expressions are used, every stage is linear in the input, so
//! the parser is immune to ReDoS. The rules are our own; ideas follow the
//! public conventions also used by anitomy (MPL-2.0) and hunch (MIT), no code
//! from GPL/LGPL parsers is used.
//!
//! # Example
//!
//! ```
//! use pa_recognition::parse::{parse, EpisodeNumber};
//!
//! let r = parse("TV/Breaking Bad/Season 1/1x06-07.mkv");
//! let best = &r.best().parsed;
//! assert_eq!(best.title.as_deref(), Some("Breaking Bad")); // from the folder
//! assert_eq!(best.season, Some(1));
//! assert_eq!(best.episodes, [EpisodeNumber::whole(6), EpisodeNumber::whole(7)]);
//!
//! // Ambiguity is kept: `- 26` is most likely an episode, maybe absolute.
//! let r = parse("Attack on Titan - 26.mkv");
//! assert!(r.hypotheses.iter().any(|h| h.parsed.absolute == [EpisodeNumber::whole(26)]));
//! ```

mod classify;
mod interpret;
mod junk;
pub(crate) mod lexicon;
mod token;
mod types;

pub use types::{
    Date, DiscKind, EpisodeKind, EpisodeNumber, ExtraKind, Hypothesis, MediaHint, ParseOptions,
    ParseResult, ParsedName,
};

use std::borrow::Cow;

use interpret::{Analysis, Context};
use lexicon::RootKind;

/// Version of recognition: the parser rules, the season planning and the
/// anime numbering (META-037). Bump when any of them changes what a file
/// is: every automatic decision made by an older version is reviewed on the
/// next scan (`pa-catalog` `replan_outdated`).
pub const PARSER_VERSION: &str = "0.4.6";

/// Longest input we look at, in bytes. Longer paths are truncated from the
/// left (folders), keeping the name: protects against pathological input.
const MAX_INPUT: usize = 4096;

/// Parses a relative media path (or a bare file name) with default options.
///
/// The result always has at least one hypothesis.
pub fn parse(path: &str) -> ParseResult {
    parse_with(path, &ParseOptions::default())
}

/// Parses a relative media path with explicit options.
pub fn parse_with(path: &str, opts: &ParseOptions) -> ParseResult {
    let path = plain_characters(truncate_left(path, MAX_INPUT));
    let mut split = split_path(&path);
    // `Show.S01E02.1080p.WEB-GRP/3f9a…e1.mkv`, `Movie.DVDRip-GRP/grp-mv.avi`:
    // an obfuscated or abbreviated scene file name says nothing; the release
    // folder above it names the file.
    // `sample-westworld.s01e01.mkv`: a scene sample prefix.
    let mut sample_prefix = false;
    if let Some(rest) = split
        .name
        .strip_prefix("sample-")
        .or_else(|| split.name.strip_prefix("Sample-"))
        .filter(|r| !r.is_empty())
    {
        split.name = rest.to_owned();
        sample_prefix = true;
    }
    if opts.use_folders
        && split.disc.is_none()
        && let Some(last) = split.folders.last()
        && (is_obfuscated(&split.name) || is_scene_abbreviation(&split.name, last))
    {
        split.name = split.folders.pop().unwrap_or_default();
    }
    let folder = if opts.use_folders {
        folder_context(&split.folders)
    } else {
        FolderContext::default()
    };
    let ctx = Context {
        season_known: folder.season.is_some(),
    };
    let mut hyps = parse_name(&split.name, ctx);
    if sample_prefix {
        for h in &mut hyps {
            h.parsed.extra = Some(ExtraKind::Sample);
        }
    }
    for h in &mut hyps {
        apply_path(&mut h.parsed, &mut h.reasons, &split, &folder);
    }
    finish(hyps, opts.max_hypotheses.max(1))
}

/// The characters Windows forbids in names, back from the private range a Mac
/// or a Linux client writes them in on a shared folder: `Alien: Covenant` lies
/// on the NAS as `Alien<U+F022> Covenant` (BUG-467). A Mac numbers them in a row
/// from U+F020 (Services for Macintosh), Services for Unix adds 0xF000 to the
/// character. Only U+F022 means two things, `:` and `"`; the colon is the one
/// people write in titles.
fn plain_characters(path: &str) -> Cow<'_, str> {
    if !path.contains(|c| ('\u{f000}'..='\u{f07f}').contains(&c)) {
        return Cow::Borrowed(path);
    }
    path.chars()
        .map(|c| match c {
            '\u{f020}' => '"',
            '\u{f021}' | '\u{f02a}' => '*',
            '\u{f022}' | '\u{f03a}' => ':',
            '\u{f023}' | '\u{f03c}' => '<',
            '\u{f024}' | '\u{f03e}' => '>',
            '\u{f025}' | '\u{f03f}' => '?',
            '\u{f027}' | '\u{f07c}' => '|',
            '\u{f029}' => '.',
            // A backslash would split the path; the rest are spaces and
            // control characters.
            '\u{f000}'..='\u{f07f}' => ' ',
            c => c,
        })
        .collect::<String>()
        .into()
}

/// A random-looking name: a hash or an obfuscation token (`c48db7d2…`,
/// `mxNMuJWeO7PUWCME…`, `160725_02`, `XD607ebb-BRc59935-…`).
fn is_obfuscated(name: &str) -> bool {
    let n = name.trim();
    if n.contains([' ', '.']) {
        return false;
    }
    let letters = n.chars().filter(|c| c.is_ascii_alphabetic()).count();
    let digits = n.chars().filter(|c| c.is_ascii_digit()).count();
    let other = n.chars().count() - letters - digits;
    let alternations = n
        .as_bytes()
        .windows(2)
        .filter(|w| w[0].is_ascii_digit() != w[1].is_ascii_digit())
        .count();
    // Hex or base62 hashes.
    (n.len() >= 16 && other <= 4 && digits >= 3 && letters >= 3 && alternations >= 6)
        // Date-stamped numbers without words.
        || (letters == 0 && digits >= 6 && other <= 2 && n.contains('_'))
}

/// `dmd-aw` in `Alice.DVDRip.XviD-DiAMOND/`: a lower-case scene short name
/// that starts with the first letter of the folder's release group.
fn is_scene_abbreviation(name: &str, folder: &str) -> bool {
    let n = name.trim();
    if n.contains(' ') || n.chars().any(char::is_uppercase) || !n.contains('-') {
        return false;
    }
    let Some(prefix) = n.split('-').next().filter(|p| (1..=5).contains(&p.len())) else {
        return false;
    };
    let hyps = parse_name(folder, Context::default());
    let Some(best) = hyps.iter().max_by(|a, b| a.weight.total_cmp(&b.weight)) else {
        return false;
    };
    let p = &best.parsed;
    let tech = p.source.is_some() || p.video_codec.is_some() || p.resolution.is_some();
    // `dmd` ⊂ `DiAMOND`, `wthd` ⊂ `TheWretched`, `ano` ⊂ `AN0NYM0US`.
    match &p.release_group {
        Some(g) if tech => {
            let g: Vec<char> = g
                .to_lowercase()
                .chars()
                .map(|c| if c == '0' { 'o' } else { c })
                .collect();
            let mut it = g.iter();
            prefix.chars().all(|c| it.any(|&x| x == c))
        }
        _ => false,
    }
}

fn truncate_left(s: &str, max: usize) -> &str {
    if s.len() <= max {
        return s;
    }
    let mut start = s.len() - max;
    while !s.is_char_boundary(start) {
        start += 1;
    }
    &s[start..]
}

/// Path split into its parts.
#[derive(Debug, Default)]
struct SplitPath {
    /// Folders above the name, outermost first.
    folders: Vec<String>,
    /// The name that is parsed (file name without extension, or the disc folder).
    name: String,
    container: Option<String>,
    disc: Option<DiscKind>,
}

fn split_path(path: &str) -> SplitPath {
    let comps: Vec<&str> = path
        .split(['/', '\\'])
        .map(str::trim)
        .filter(|c| !c.is_empty() && *c != "." && *c != "..")
        .collect();
    let Some((&last, dirs)) = comps.split_last() else {
        return SplitPath::default();
    };
    let (stem, ext) = match last.rsplit_once('.') {
        Some((stem, ext))
            if !stem.is_empty() && lexicon::is_known_extension(&ext.to_ascii_lowercase()) =>
        {
            (stem, Some(ext.to_ascii_lowercase()))
        }
        _ => (last, None),
    };
    let mut out = SplitPath {
        container: ext.clone(),
        ..Default::default()
    };
    if matches!(ext.as_deref(), Some("iso" | "img")) {
        out.disc = Some(DiscKind::Iso);
    }
    // Disc structure: the name is the folder that contains BDMV/VIDEO_TS.
    if let Some(pos) = comps.iter().position(|c| {
        let l = c.to_ascii_lowercase();
        l == "bdmv" || l == "video_ts"
    }) {
        out.disc = Some(if comps[pos].eq_ignore_ascii_case("bdmv") {
            DiscKind::Bdmv
        } else {
            DiscKind::VideoTs
        });
        if pos > 0 {
            out.name = comps[pos - 1].to_string();
            out.folders = comps[..pos - 1].iter().map(|s| s.to_string()).collect();
            return out;
        }
    }
    out.name = stem.to_string();
    out.folders = dirs.iter().map(|s| s.to_string()).collect();
    out
}

/// What the folders say.
#[derive(Debug, Default, Clone)]
struct FolderContext {
    title: Option<String>,
    year: Option<u16>,
    season: Option<u32>,
    extra: Option<ExtraKind>,
    part: Option<u32>,
    root: Option<RootKind>,
    /// The work folder looks like an anime release.
    anime: bool,
    /// Release info of the work folder (`Show.S01.720p.HDTV-GRP/`).
    source: Option<String>,
    resolution: Option<String>,
    /// Season and episodes written in the release folder of one episode.
    folder_season: Option<u32>,
    folder_episodes: Vec<EpisodeNumber>,
    /// The season comes from a folder that sorts a season (`Season 2/`,
    /// `Show season 2/`), not from the release folder of one episode.
    season_folder: bool,
}

/// `Gantz TV` → `Gantz`: a trailing `TV` in a folder name is a type tag
/// (`Gantz_TV`, `Title [TV]` is dropped by the tokenizer already).
fn drop_type_tag(title: &str) -> String {
    let t = title.trim();
    match t.rsplit_once(' ') {
        Some((head, tag)) if tag == "TV" && !head.trim().is_empty() => head.trim().to_owned(),
        _ => t.to_owned(),
    }
}

/// `Season 2`, `S02`, `Сезон 2`, `2 сезон`, `Specials` → season number.
fn season_folder(name: &str) -> Option<u32> {
    let lower = name.to_lowercase();
    if lexicon::is_specials_word(&lower) || matches!(lower.as_str(), "season 0" | "s0" | "s00") {
        return Some(0);
    }
    let words: Vec<&str> = lower
        .split(|c: char| c.is_whitespace() || c == '.' || c == '_' || c == '-')
        .filter(|w| !w.is_empty())
        .collect();
    let num = |w: &str| w.parse::<u32>().ok().filter(|n| *n < 100 && w.len() <= 3);
    match words.as_slice() {
        [w, n]
            if matches!(
                *w,
                "season" | "saison" | "сезон" | "temporada" | "staffel" | "series"
            ) =>
        {
            num(n)
        }
        [n, w] if matches!(*w, "сезон" | "season") => num(n),
        [w] => w
            .strip_prefix('s')
            .and_then(num)
            .or_else(|| w.strip_prefix("season").and_then(num)),
        _ => None,
    }
}

/// `<Show> <tag> <specials word>` → `<Show>`: a title that ends in a
/// specials word (see [`lexicon::is_specials_word`]), maybe after a short
/// part tag of one or two letters or digits, names the specials of the show.
fn strip_specials_suffix(title: &str) -> Option<String> {
    let words: Vec<&str> = title.split_whitespace().collect();
    let (last, head) = words.split_last()?;
    if !lexicon::is_specials_word(&last.to_lowercase()) {
        return None;
    }
    let mut head = head.to_vec();
    if head.len() > 1
        && head
            .last()
            .is_some_and(|w| w.chars().count() <= 2 && w.chars().all(|c| c.is_alphanumeric()))
    {
        head.pop();
    }
    (!head.is_empty()).then(|| head.join(" "))
}

fn part_folder(name: &str) -> Option<u32> {
    let lower: String = name
        .to_lowercase()
        .chars()
        .filter(|c| !c.is_whitespace())
        .collect();
    for p in ["cd", "disc", "disk", "part"] {
        if let Some(rest) = lower.strip_prefix(p)
            && let Ok(n) = rest.parse::<u32>()
            && rest.len() <= 2
            && (1..=20).contains(&n)
        {
            return Some(n);
        }
    }
    None
}

fn folder_context(folders: &[String]) -> FolderContext {
    let mut ctx = FolderContext::default();
    let mut found_work = false;
    for (depth, f) in folders.iter().rev().enumerate() {
        let lower = f.to_lowercase();
        if lexicon::is_disc_internal_folder(&lower) {
            continue;
        }
        if let Some(root) = lexicon::library_root(&lower) {
            ctx.root = Some(root);
            break;
        }
        if found_work {
            continue;
        }
        if let Some(s) = season_folder(f) {
            if ctx.season.is_none() {
                ctx.season = Some(s);
                ctx.season_folder = true;
            }
            continue;
        }
        if let Some(e) = lexicon::extras_folder(&lower) {
            if depth <= 1 {
                ctx.extra = ctx.extra.or(Some(e));
            }
            continue;
        }
        if let Some(p) = part_folder(f) {
            ctx.part = ctx.part.or(Some(p));
            continue;
        }
        // The nearest other folder names the work.
        // A folder rarely names an episode: `Babylon 5/` keeps its number.
        let mut hyps = parse_name(f, Context::default());
        hyps.sort_by(|a, b| b.weight.total_cmp(&a.weight));
        let explicit = |h: &Hypothesis| {
            h.reasons.iter().any(|r| {
                r.ends_with(":episode")
                    || r.ends_with(":absolute")
                    || r.ends_with(":season_episode")
            })
        };
        let pick = match hyps.first() {
            Some(first) if explicit(first) => hyps.iter().find(|h| !explicit(h)).or(Some(first)),
            other => other,
        };
        if let Some(best) = pick {
            let p = &best.parsed;
            ctx.title = p.title.as_deref().map(drop_type_tag);
            ctx.year = p.year;
            ctx.source = p.source.clone();
            ctx.resolution = p.resolution.clone();
            ctx.folder_season = p.season;
            ctx.folder_episodes = p.episodes.clone();
            if ctx.season.is_none() && p.season.is_some() {
                ctx.season = p.season;
                // `Ворота season 2/` sorts a season; `Show.S02E03/` is the
                // release folder of another episode.
                ctx.season_folder = p.episodes.is_empty() && p.absolute.is_empty();
            }
            ctx.anime = p.anime_hint;
        }
        found_work = true;
    }
    ctx
}

/// Parses a single name (no folders) into weighted hypotheses (unsorted).
fn parse_name(name: &str, ctx: Context) -> Vec<Hypothesis> {
    let name = junk::strip(name);
    let name = name.as_ref();
    let (tokens, mut brackets) = token::tokenize(name);
    let classified = classify::classify(tokens, &mut brackets);
    let analysis: Analysis = interpret::analyze(name, classified, brackets, ctx);
    interpret::choices(&analysis.points)
        .into_iter()
        .map(|(choice, weight)| {
            let (parsed, reasons) = interpret::build(&analysis, &choice);
            Hypothesis {
                parsed,
                weight,
                reasons,
            }
        })
        .collect()
}

/// Normalized form for title comparison: lower-case letters and digits only.
fn norm(s: &str) -> String {
    s.chars()
        .filter(|c| c.is_alphanumeric())
        .flat_map(char::to_lowercase)
        .collect()
}

fn apply_path(p: &mut ParsedName, reasons: &mut Vec<String>, split: &SplitPath, f: &FolderContext) {
    p.container = split.container.clone();
    // `<Show> <tag> Specials - S01E01`: a specials pack of the show, season 0.
    if let Some(show) = p.title.as_deref().and_then(strip_specials_suffix) {
        p.title = Some(show);
        p.season = Some(0);
        reasons.push("season:specials_suffix".into());
    }
    p.disc = p.disc.or(split.disc);
    let same_work = match (&p.title, &f.title) {
        (Some(a), Some(b)) => {
            let (a, b) = (norm(a), norm(b));
            !a.is_empty() && !b.is_empty() && (a.contains(&b) || b.contains(&a))
        }
        _ => false,
    };
    // `Westworld.S02E03.720p/sample/Westworld.S01E01.sample.mkv`: a sample
    // or proof inside a release folder belongs to that release.
    let sample = p.extra == Some(ExtraKind::Sample)
        || split
            .name
            .to_ascii_lowercase()
            .split(['.', '-', '_', ' '])
            .any(|w| w == "proof");
    if sample && f.folder_episodes.len() == 1 {
        p.season = f.folder_season.or(p.season);
        p.episodes = f.folder_episodes.clone();
        reasons.push("episode:release_folder".into());
    }
    // `Show.S01.720p.HDTV-GRP/show.0106.720p-grp.mkv`: the release folder
    // tells what the short file name leaves out.
    if p.source.is_none() {
        p.source = f.source.clone();
    }
    if p.resolution.is_none() {
        p.resolution = f.resolution.clone();
    }
    // `The Wire/The Wire - Episode Name.mkv`: the folder's title, then the
    // episode's name.
    if let (Some(t), Some(ft)) = (&p.title, &f.title)
        && p.episode_title.is_none()
        && let Some(rest) = t
            .strip_prefix(ft.as_str())
            .and_then(|r| r.strip_prefix(" - "))
        && !rest.is_empty()
        && p.episodes.is_empty()
        && p.year.is_none()
    {
        p.episode_title = Some(rest.to_owned());
        p.title = Some(ft.clone());
        p.season = p.season.or(f.season.filter(|_| f.season_folder));
    }
    // `Caprica (2008)/Season 1/Apotheosis.mp4`: in a season folder a name
    // without numbers is the episode's name.
    if f.season_folder
        && f.season.is_some()
        && p.episodes.is_empty()
        && p.absolute.is_empty()
        && p.season.is_none()
        && p.year.is_none()
        && p.extra.is_none()
        && p.episode_title.is_none()
        && let (Some(t), Some(ft)) = (&p.title, &f.title)
        && norm(t) != norm(ft)
        // `Season 1/01 The Lesson Begins.m4v`: numbered names are left to
        // the library, which sees the whole folder.
        && !t.starts_with(|c: char| c.is_ascii_digit())
    {
        p.episode_title = Some(t.clone());
        p.title = Some(ft.clone());
        p.season = f.season;
        reasons.push("title:folder".into());
    }
    // `Show/01 - Pilot.mkv`: after a leading episode number the words name
    // the episode; the folder names the show.
    if reasons.iter().any(|r| r == "episode:leading")
        && p.release_group.is_none()
        && let Some(ft) = &f.title
        && !same_work
        && p.episode_title.is_none()
    {
        p.episode_title = p.title.take();
        p.title = Some(ft.clone());
        reasons.push("title:folder".into());
    }
    match (&p.title, &f.title) {
        (None, Some(ft)) => {
            p.title = Some(ft.clone());
            reasons.push("title:folder".into());
        }
        (Some(_), Some(ft)) if !same_work && !p.alt_titles.iter().any(|a| norm(a) == norm(ft)) => {
            p.alt_titles.push(ft.clone());
        }
        // A long subtitle after the folder's title (`Lord's Estate Defence
        // Turning a Nameless Village into…` in `Lord's Estate Defence/`): the
        // short folder title is what catalogues know (META-032).
        (Some(t), Some(ft)) if long_subtitle(t, ft) && !p.alt_titles.iter().any(|a| a == ft) => {
            p.alt_titles.push(ft.clone());
        }
        _ => {}
    }
    if p.year.is_none()
        && f.year.is_some()
        && (same_work || reasons.iter().any(|r| r == "title:folder"))
    {
        p.year = f.year;
    }
    let episodic = !p.episodes.is_empty() || p.episode_kind.is_some();
    if p.season.is_none() && episodic && p.absolute.is_empty() {
        p.season = f.season;
        // `Season 1/show.name.0106.720p.mkv`: the bare number starts with
        // the folder's season.
        if let Some(s) = p.season.filter(|s| *s > 0)
            && reasons
                .iter()
                .any(|r| r.starts_with("number ") && r.ends_with(":episode"))
            && p.episodes.len() == 1
            && p.episodes[0].number >= 100
            && p.episodes[0].number / 100 == s
            && !p.episodes[0].number.is_multiple_of(100)
        {
            p.episodes[0].number %= 100;
        }
    }
    // `Show season 2/Show s1e05.mp4`: sites number every season `s1`; the
    // folder the owner sorted it into knows better (META-032).
    if p.season == Some(1)
        && !p.episodes.is_empty()
        && f.season_folder
        && let Some(s) = f.season.filter(|s| *s >= 2)
    {
        p.season = Some(s);
        reasons.push("season:folder".into());
    }
    if p.extra.is_none() {
        p.extra = f.extra;
    }
    if p.part.is_none() {
        p.part = f.part;
    }
    if matches!(f.root, Some(RootKind::Anime | RootKind::AnimeMovies)) {
        p.anime_hint = true;
    }
    p.media = interpret::media_hint(p);
    if p.media == MediaHint::Unknown {
        p.media = match f.root {
            Some(RootKind::Movies | RootKind::AnimeMovies) => MediaHint::Movie,
            Some(RootKind::Shows) if f.season.is_some() => MediaHint::Episode,
            _ if p.title.is_some() && f.season.is_none() => MediaHint::Movie,
            _ => MediaHint::Unknown,
        };
    }
}

/// `title` is the folder title `folder` followed by a plain subtitle of at
/// least three words: a space, then words, no number right after the folder
/// title and no ` - ` (`Gundam 0080 - Pocket…` and `Bleach - Sennen
/// Kessen-hen` name their own entries).
fn long_subtitle(title: &str, folder: &str) -> bool {
    let (t, f) = (title.to_lowercase(), folder.trim().to_lowercase());
    let Some(rest) = t.strip_prefix(&f).filter(|_| !f.is_empty()) else {
        return false;
    };
    let words: Vec<&str> = rest
        .split(|c: char| !c.is_alphanumeric())
        .filter(|w| !w.is_empty())
        .collect();
    rest.starts_with(' ')
        && !rest.contains(" - ")
        && words.len() >= 3
        && !words[0].chars().any(|c| c.is_ascii_digit())
}

/// What the folders above a video say about its work: the nearest folder
/// that is not a season, extras, part or disc folder names the work.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct FolderWork {
    /// Title of the work folder, release tags removed.
    pub title: Option<String>,
    /// Year written in the work folder.
    pub year: Option<u16>,
    /// Season from a season folder or the work folder's name.
    pub season: Option<u32>,
    /// The work folder or a library root (`Anime/`) says anime.
    pub anime: bool,
}

/// [`FolderWork`] of the folder path `dir` (`Shows/Teacher/Season 1`), as
/// [`parse`] reads the folders of a file in it.
///
/// ```
/// use pa_recognition::parse::folder_work;
///
/// let f = folder_work("TV/Some Teacher [TV] BDRemux/Season 1");
/// assert_eq!(f.title.as_deref(), Some("Some Teacher"));
/// assert_eq!(f.season, Some(1));
/// ```
#[must_use]
pub fn folder_work(dir: &str) -> FolderWork {
    let folders: Vec<String> = dir
        .split(['/', '\\'])
        .map(str::trim)
        .filter(|c| !c.is_empty() && *c != "." && *c != "..")
        .map(str::to_owned)
        .collect();
    let f = folder_context(&folders);
    FolderWork {
        title: f.title,
        year: f.year,
        season: f.season,
        anime: f.anime || matches!(f.root, Some(RootKind::Anime | RootKind::AnimeMovies)),
    }
}

/// The first anime dubbing team named in `text` (a path, a folder or a
/// file name), as written there (META-042). Teams that also voice
/// live-action series (`LostFilm`…) are not anime teams; fansub groups are
/// asked of the parsed release group only ([`is_anime_release_group`]).
/// Team names that are also ordinary words or other things' names
/// (`Dreamcast`, `Studio Band`) count only inside `[brackets]`.
///
/// ```
/// use pa_recognition::parse::anime_group_in;
///
/// assert_eq!(
///     anime_group_in("Сериалы/Some Show/Some Show - 03 [AniLibria.TV].mkv").as_deref(),
///     Some("AniLibria.TV")
/// );
/// assert_eq!(anime_group_in("Shows/Some Show/S01E03 [Shiza Project].mkv").as_deref(),
///            Some("Shiza Project"));
/// assert_eq!(anime_group_in("Shows/Some Show/S01E03 [Dream Cast].mkv").as_deref(),
///            Some("Dream Cast"));
/// assert_eq!(anime_group_in("Shows/Some Show/S01E03.LostFilm.mkv"), None);
/// // A console's name in a folder is not a dubbing team.
/// assert_eq!(anime_group_in("Видео/Sega Dreamcast/Some Show/S01E03.mkv"), None);
/// assert_eq!(anime_group_in("Video/Studio Band Live/S01E03.mkv"), None);
/// ```
#[must_use]
pub fn anime_group_in(text: &str) -> Option<String> {
    // Inside `[brackets]` every team counts; elsewhere only the
    // distinctive names.
    let mut rest = text;
    while let Some(open) = rest.find('[') {
        let after = &rest[open + 1..];
        let Some(close) = after.find(']') else {
            break;
        };
        if let Some(found) = anime_team_in(&after[..close], true) {
            return Some(found);
        }
        rest = &after[close + 1..];
    }
    anime_team_in(text, false)
}

/// The first anime dubbing team among the words of `text`; `ambiguous`:
/// names that are also ordinary words count too.
fn anime_team_in(text: &str, ambiguous: bool) -> Option<String> {
    let words: Vec<&str> = text
        .split(|c: char| !(c.is_alphanumeric() || c == '.' || c == '-' || c == '\''))
        .flat_map(|w| {
            // `Show.S01E03.AniLibria.TV.mkv`: dots join words, but `.tv`
            // belongs to the group.
            let w = w.trim_matches(['.', '-']);
            let cut = w.len().saturating_sub(3);
            let tv = w.get(cut..).is_some_and(|s| s.eq_ignore_ascii_case(".tv"))
                && w.get(..cut)
                    .is_some_and(|s| !s.is_empty() && !s.contains('.'));
            if tv { vec![w] } else { w.split('.').collect() }
        })
        .filter(|w| !w.is_empty())
        .collect();
    let lower: Vec<String> = words.iter().map(|w| w.to_lowercase()).collect();
    for i in 0..words.len() {
        for (phrase, vague) in lexicon::ANIME_GROUP_PHRASES {
            if (ambiguous || !vague)
                && lower.len() >= i + phrase.len()
                && phrase.iter().zip(&lower[i..]).all(|(p, w)| p == w)
            {
                return Some(words[i..i + phrase.len()].join(" "));
            }
        }
        let team = if ambiguous {
            lexicon::is_anime_dub(&lower[i])
        } else {
            lexicon::is_distinctive_anime_dub(&lower[i])
        };
        if team {
            return Some(words[i].to_owned());
        }
    }
    None
}

/// Whether a release group the parser found (`[Group]`,
/// [`ParsedName::release_group`] or [`ParsedName::dub_studio`]) releases
/// only anime: an anime dubbing team or a fansub or raw group (META-042).
///
/// ```
/// use pa_recognition::parse::is_anime_release_group;
///
/// assert!(is_anime_release_group("SubsPlease"));
/// assert!(is_anime_release_group("AniDUB"));
/// assert!(!is_anime_release_group("LostFilm"));
/// ```
#[must_use]
pub fn is_anime_release_group(name: &str) -> bool {
    let lower = name.trim().to_lowercase();
    lexicon::is_anime_group(&lower) || anime_group_in(name).is_some()
}

/// Whether `word` names the specials of a show (`Specials`,
/// «Спецвыпуски»…) or an anime-only release kind (`OVA`, `OAD`, `ONA`), in
/// any case (META-042: a specials folder next to anime is anime too).
///
/// ```
/// use pa_recognition::parse::is_specials_or_ova_word;
///
/// assert!(is_specials_or_ova_word("Спецвыпуски"));
/// assert!(is_specials_or_ova_word("OVA"));
/// assert!(!is_specials_or_ova_word("Season"));
/// ```
#[must_use]
pub fn is_specials_or_ova_word(word: &str) -> bool {
    let lower = word.trim().to_lowercase();
    lexicon::is_specials_word(&lower) || is_ova_word(&lower)
}

/// `OVA`, `OAD`, `ONA`, their plurals and the Russian «ОВА»: words used
/// only for anime releases; `lower` is lower-case.
pub(crate) fn is_ova_word(lower: &str) -> bool {
    matches!(
        lower,
        "ova" | "ovas" | "oad" | "oads" | "ona" | "onas" | "ова"
    )
}

/// Merges duplicates, normalizes weights, sorts, truncates.
fn finish(hyps: Vec<Hypothesis>, max: usize) -> ParseResult {
    let total: f32 = hyps.iter().map(|h| h.weight).sum();
    let mut merged: Vec<Hypothesis> = Vec::new();
    for mut h in hyps {
        h.weight = if total > 0.0 { h.weight / total } else { 1.0 };
        match merged.iter_mut().find(|m| m.parsed == h.parsed) {
            Some(m) => {
                if h.weight > m.weight {
                    m.reasons = std::mem::take(&mut h.reasons);
                }
                m.weight += h.weight;
            }
            None => merged.push(h),
        }
    }
    // Stable sort keeps the deterministic generation order for equal weights.
    merged.sort_by(|a, b| b.weight.total_cmp(&a.weight));
    merged.truncate(max);
    if merged.is_empty() {
        merged.push(Hypothesis {
            parsed: ParsedName::default(),
            weight: 1.0,
            reasons: Vec::new(),
        });
    }
    ParseResult {
        parser_version: PARSER_VERSION.to_string(),
        hypotheses: merged,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_written_by_a_mac_on_a_shared_folder() {
        for name in [
            "Alien\u{f022} Covenant (2017)/Alien\u{f022} Covenant (2017).mkv",
            "Alien\u{f03a} Covenant (2017)/Alien\u{f03a} Covenant (2017).mkv",
        ] {
            assert_eq!(
                parse(name),
                parse("Alien: Covenant (2017)/Alien: Covenant (2017).mkv")
            );
        }
        // An icon of a font somewhere above the range is left alone.
        assert!(matches!(plain_characters("a\u{f0f0}b"), Cow::Borrowed(_)));
    }

    #[test]
    fn a_big_number_in_brackets_opens_the_title() {
        let p = parse("Films/(500) Days of Summer [2009] [720p] [WEBRip].mkv");
        assert_eq!(
            p.best().parsed.title.as_deref(),
            Some("(500) Days of Summer")
        );
        assert_eq!(p.best().parsed.year, Some(2009));
        assert!(p.best().parsed.absolute.is_empty() && p.best().parsed.episodes.is_empty());
        for name in ["(01) Pilot.mkv", "(001) Pilot.mkv"] {
            let p = parse(&format!("Show/{name}"));
            assert!(
                !p.best()
                    .parsed
                    .title
                    .clone()
                    .unwrap_or_default()
                    .contains('('),
                "{name}"
            );
        }
    }

    #[test]
    fn bracketed_title_in_another_script_is_an_alternative_title() {
        // META-033: the Russian title in brackets is a search title of its
        // own, not part of the English one.
        let r = parse("Movies/12 Monkeys [Двенадцать обезьян] (1995) BDRip 1080p.mkv");
        let best = &r.best().parsed;
        assert_eq!(best.title.as_deref(), Some("12 Monkeys"));
        assert_eq!(best.year, Some(1995));
        assert_eq!(best.alt_titles, ["Двенадцать обезьян"]);
        let r = parse("Двенадцать обезьян [Twelve Monkeys] (1995).mkv");
        assert_eq!(r.best().parsed.alt_titles, ["Twelve Monkeys"]);
        // A bracket in the same script is not a title.
        let r = parse("12 Monkeys [Remastered Edition] (1995).mkv");
        assert!(r.best().parsed.alt_titles.is_empty());
    }

    /// BUG-191: the dot of the last letter before a space or a bracket.
    #[test]
    fn acronyms_keep_their_dots() {
        for (path, title) in [
            ("Movies/D.O.A. (1950)/D.O.A. (1950).mkv", "D.O.A."),
            ("Movies/R.I.P.D. (2013).mkv", "R.I.P.D."),
            ("S.W.A.T. (2003) 1080p.mkv", "S.W.A.T."),
            ("S.W.A.T.2003.1080p.BluRay.mkv", "S.W.A.T."),
            (
                "The Man from U.N.C.L.E. (2015).mkv",
                "The Man from U.N.C.L.E.",
            ),
            (
                "TV/S.W.A.T. (2017)/Season 1/S.W.A.T. - S01E02.mkv",
                "S.W.A.T.",
            ),
            ("Movies/Plan A (2021).mkv", "Plan A"),
            ("Movies/Mr. T. Story (1990).mkv", "Mr. T. Story"),
        ] {
            let r = parse(path);
            assert_eq!(r.best().parsed.title.as_deref(), Some(title), "{path}");
        }
    }

    /// BUG-086: `<Show> <tag> <specials word>/` holds the specials of `<Show>`.
    #[test]
    fn specials_folder_with_show_prefix() {
        for (path, show) in [
            ("Show/Show T Specials/Show T Specials - S01E01.mkv", "Show"),
            (
                "Тестовый сериал/Тестовый сериал 2 Спецвыпуски/\
                 Тестовый сериал 2 Спецвыпуски - S01E01 (Озвучка Студия).mp4",
                "Тестовый сериал",
            ),
        ] {
            let r = parse(path);
            let p = &r.best().parsed;
            assert_eq!(p.title.as_deref(), Some(show), "{path}: {p:?}");
            assert_eq!(p.season, Some(0), "{path}: {p:?}");
        }
    }

    #[test]
    fn season_folders() {
        assert_eq!(season_folder("Season 2"), Some(2));
        assert_eq!(season_folder("Season.02"), Some(2));
        assert_eq!(season_folder("S03"), Some(3));
        assert_eq!(season_folder("Сезон 4"), Some(4));
        assert_eq!(season_folder("5 сезон"), Some(5));
        assert_eq!(season_folder("Specials"), Some(0));
        assert_eq!(season_folder("Shogun"), None);
        assert_eq!(season_folder("Seasons"), None);
    }

    #[test]
    fn disc_split() {
        let s = split_path("Movies/Inception (2010)/BDMV/STREAM/00001.m2ts");
        assert_eq!(s.name, "Inception (2010)");
        assert_eq!(s.disc, Some(DiscKind::Bdmv));
        assert_eq!(s.folders, ["Movies"]);
    }

    #[test]
    fn real_library_names() {
        // META-032: site junk, folder seasons and tags, long subtitles.
        let best = |p: &str| parse(p).best().parsed.clone();
        let p = best("Сигнал Полиорбита — смотреть аниме онлайн бесплатно на ПримерСайт.mp4");
        assert_eq!(p.title.as_deref(), Some("Сигнал Полиорбита"));
        let p = best("Fjorden 2015 1080p Blu-ray ReMuX kinotrekker.org.mkv");
        assert_eq!((p.title.as_deref(), p.year), (Some("Fjorden"), Some(2015)));
        let p = best("Ворота season 2/Ворота Там стоят стражи s1e10.mp4");
        assert_eq!((p.season, p.episodes.len()), (Some(2), 1));
        let p = best("Kanto_TV/Other Name S01E01.mkv");
        assert_eq!(p.alt_titles, ["Kanto"]);
        let p = best("Тихая оборона/Тихая оборона Как превратить хутор в город s1e1.mp4");
        assert_eq!(p.alt_titles, ["Тихая оборона"]);
        // An entry named after its franchise keeps its own title only.
        let p = best("Robo War 0080 - Pocket Days/Robo War 0080 - Pocket Days - 03.mkv");
        assert!(p.alt_titles.is_empty(), "{:?}", p.alt_titles);
        let f = folder_work("Anime/Steel Angel OVA [Lis & Sova] [DVDRip]");
        assert_eq!(f.title.as_deref(), Some("Steel Angel"));
        assert!(f.anime);
        assert_eq!(folder_work("Kanto_TV").title.as_deref(), Some("Kanto"));
        assert_eq!(folder_work("Show S01").season, Some(1));
    }

    /// BUG-429: Russian anime releases number the seasons as TV runs.
    #[test]
    fn a_tv_run_is_a_season() {
        for (path, season) in [
            ("Лунный мост TV-2/Лунный мост TV-2 - 03.mkv", 2),
            ("Лунный мост ТВ-2/Лунный мост ТВ-2 - 03.mkv", 2),
            ("Лунный мост (ТВ-3)/Лунный мост (ТВ-3) - 03.mkv", 3),
            ("Moon Bridge [TV-2] [03].mkv", 2),
            ("Moon Bridge [TV2] [03] [720p].mkv", 2),
            ("[Studio] Moon Bridge TV-1 - 03 [1080p].mkv", 1),
            ("Moon_Bridge_TV-2_[03].mkv", 2),
            ("Лунный мост (ТВ 2)/Лунный мост - 03.mkv", 2),
            ("Лунный мост ТВ2/03.mkv", 2),
        ] {
            let p = parse(path).best().parsed.clone();
            let title = p.title.clone().unwrap_or_default();
            assert!(
                title == "Лунный мост" || title == "Moon Bridge",
                "{path}: {p:?}"
            );
            assert_eq!(p.season, Some(season), "{path}: {p:?}");
            assert_eq!(p.episodes, [EpisodeNumber::whole(3)], "{path}: {p:?}");
        }
        assert_eq!(folder_work("Лунный мост TV-2").season, Some(2));
        // A channel, or the name itself.
        for (path, title) in [
            ("TV 2 Nyhederne S01E01.mkv", "TV 2 Nyhederne"),
            ("Reality TV 2 S01E01.mkv", "Reality TV 2"),
        ] {
            let p = parse(path).best().parsed.clone();
            assert_eq!(p.title.as_deref(), Some(title), "{path}: {p:?}");
            assert_eq!(p.season, Some(1), "{path}: {p:?}");
        }
    }

    #[test]
    fn empty_input_has_a_hypothesis() {
        assert_eq!(parse("").hypotheses.len(), 1);
        assert_eq!(parse("///").hypotheses.len(), 1);
    }
}
