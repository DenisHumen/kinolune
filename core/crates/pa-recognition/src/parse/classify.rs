// SPDX-License-Identifier: MPL-2.0
//! Token classifiers: give every token a [`Tag`].
//!
//! Classification is deterministic and unambiguous here; the genuinely
//! ambiguous tokens (bare numbers, year-like numbers) are tagged
//! [`Tag::Num`] and resolved into N-best hypotheses by `interpret`.
//! All matchers are hand-written scanners over the token text — no
//! backtracking regular expressions, so the cost is linear in the input.

use std::ops::Range;

use super::lexicon::{self, Entry, Lex, PHRASES};
use super::token::{Bracket, Token};
use super::types::{Date, EpisodeKind, EpisodeNumber, ExtraKind};

/// Plausible release years.
pub(crate) const YEAR_MIN: u32 = 1888;
pub(crate) const YEAR_MAX: u32 = 2039;
/// Longest episode range we expand (`01-12` → 12 numbers).
const MAX_RANGE: u32 = 300;

/// A bare number token: `05`, `1085`, `18.5`, `01v2`, `01-02`.
#[derive(Debug, Clone, PartialEq)]
pub(crate) struct NumTok {
    /// Values (a range is expanded).
    pub values: Vec<EpisodeNumber>,
    /// Digits in the first number as written (`008` → 3).
    pub digits: usize,
    /// `01v2` → 2.
    pub version: Option<u32>,
    /// The token is a plain 4-digit number in the year range.
    pub year_like: Option<u16>,
    /// The token is a range (`01-02`).
    pub range: bool,
}

/// Meaning of a token.
#[derive(Debug, Clone, PartialEq)]
pub(crate) enum Tag {
    /// Plain word: title material.
    Free,
    /// Ambiguous bare number.
    Num(NumTok),
    /// Year in its own bracket: `(2010)`.
    Year(u16),
    /// Season and/or episodes from an explicit marker (`S01E02`, `1x02`, `E05`, `第5話`).
    SeasonEp {
        season: Option<u32>,
        episodes: Vec<EpisodeNumber>,
        version: Option<u32>,
    },
    /// Season marker alone (`S02`, `Season 2`, `2nd Season`).
    Season(u32),
    /// Episode kind with an optional number (`NCOP1`, `OVA`, `SP2`).
    Kind(EpisodeKind, Option<EpisodeNumber>),
    /// Part of a split file (`cd2`, `Part 2`).
    Part(u32),
    /// Air date.
    Date(Date),
    Resolution,
    Source,
    VideoCodec,
    AudioCodec,
    Hdr,
    /// ISO 639-2 code, or `""` for "multi/dual" markers.
    Lang(&'static str),
    Edition,
    Other,
    Extra(ExtraKind),
    Crc(String),
    Version(u32),
    /// Known release group word.
    Group,
    /// Dubbing studio.
    Dub,
    /// Absorbed into the multi-token tag of an earlier token.
    Consumed,
}

impl Tag {
    /// Release information (not title material, not a number).
    pub fn is_release_info(&self) -> bool {
        matches!(
            self,
            Tag::Resolution
                | Tag::Source
                | Tag::VideoCodec
                | Tag::AudioCodec
                | Tag::Hdr
                | Tag::Lang(_)
                | Tag::Edition
                | Tag::Other
                | Tag::Crc(_)
                | Tag::Version(_)
                | Tag::Group
                | Tag::Dub
                | Tag::Extra(_)
        )
    }

    /// Markers that fix season/episode explicitly.
    pub fn is_episode_marker(&self) -> bool {
        matches!(
            self,
            Tag::SeasonEp { .. } | Tag::Date(_) | Tag::Kind(_, Some(_))
        )
    }
}

/// A classified token.
#[derive(Debug, Clone)]
pub(crate) struct Classified {
    pub tok: Token,
    pub tag: Tag,
    /// Display text of the tag (multi-token phrases are joined with spaces).
    pub display: String,
    /// Index range of tokens this tag covers (itself plus consumed ones).
    pub covers: Range<usize>,
    /// All seasons of a multi-season marker (`S01-S05`, `Season 1 - 4`).
    pub seasons: Vec<u32>,
}

/// Trim punctuation that is not part of a release token.
pub(crate) fn core(text: &str) -> &str {
    text.trim_matches(|c: char| {
        matches!(
            c,
            '.' | ',' | ';' | ':' | '!' | '?' | '"' | '\'' | '«' | '»' | '“' | '”' | '#'
        )
    })
}

fn ascii_digits_value(s: &str) -> Option<u32> {
    if s.is_empty() || s.len() > 6 || !s.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    s.parse().ok()
}

/// Map full-width digits to ASCII so `第０１話` works.
fn normalize_digits(s: &str) -> String {
    s.chars()
        .map(|c| match c {
            '０'..='９' => char::from(b'0' + (c as u32 - '０' as u32) as u8),
            _ => c,
        })
        .collect()
}

/// Parses `18`, `18.5`, `01v2`, `01-02`, `01~12`, `01-02v2`.
pub(crate) fn parse_num(s: &str) -> Option<NumTok> {
    let (body, version) = match s.find(['v', 'V']) {
        Some(p) => {
            let v = ascii_digits_value(&s[p + 1..])?;
            (&s[..p], Some(v))
        }
        None => (s, None),
    };
    if let Some((p, sep)) = body
        .char_indices()
        .find(|&(_, c)| matches!(c, '-' | '~' | '–'))
    {
        let (a, b) = (&body[..p], &body[p + sep.len_utf8()..]);
        let (x, y) = (ascii_digits_value(a)?, ascii_digits_value(b)?);
        if y <= x || y - x > MAX_RANGE || a.len() > 4 {
            return None;
        }
        return Some(NumTok {
            values: (x..=y).map(EpisodeNumber::whole).collect(),
            digits: a.len(),
            version,
            year_like: None,
            range: true,
        });
    }
    let (int, frac) = match body.split_once('.') {
        Some((i, f)) if f.len() == 1 => (i, Some(f)),
        Some(_) => return None,
        None => (body, None),
    };
    let n = ascii_digits_value(int)?;
    let fraction = match frac {
        Some(f) => Some(ascii_digits_value(f)? as u8),
        None => None,
    };
    let year_like = (int.len() == 4
        && fraction.is_none()
        && version.is_none()
        && (YEAR_MIN..=YEAR_MAX).contains(&n))
    .then_some(n as u16);
    Some(NumTok {
        values: vec![EpisodeNumber {
            number: n,
            fraction,
        }],
        digits: int.len(),
        version,
        year_like,
        range: false,
    })
}

/// A small cursor over ASCII bytes of a lower-cased token.
struct Cur<'a> {
    b: &'a [u8],
    i: usize,
}

impl Cur<'_> {
    fn eat(&mut self, c: u8) -> bool {
        if self.b.get(self.i) == Some(&c) {
            self.i += 1;
            true
        } else {
            false
        }
    }
    fn eat_str(&mut self, s: &str) -> bool {
        if self.b[self.i..].starts_with(s.as_bytes()) {
            self.i += s.len();
            true
        } else {
            false
        }
    }
    fn num(&mut self, max_digits: usize) -> Option<u32> {
        let start = self.i;
        while self.i < self.b.len()
            && self.b[self.i].is_ascii_digit()
            && self.i - start < max_digits
        {
            self.i += 1;
        }
        if self.i == start || (self.i < self.b.len() && self.b[self.i].is_ascii_digit()) {
            self.i = start;
            return None;
        }
        std::str::from_utf8(&self.b[start..self.i])
            .ok()?
            .parse()
            .ok()
    }
    fn done(&self) -> bool {
        self.i == self.b.len()
    }
}

fn push_episode(eps: &mut Vec<EpisodeNumber>, n: u32, range: bool) -> Option<()> {
    if range {
        let last = eps.last()?.number;
        if n <= last || n - last > MAX_RANGE {
            return None;
        }
        eps.extend((last + 1..=n).map(EpisodeNumber::whole));
    } else {
        eps.push(EpisodeNumber::whole(n));
    }
    Some(())
}

/// Episode list after the first number: `e02`, `-03`, `-e03`, `x02`, `v2`,
/// and the same season once more: `-s01e03`, `-1x03`.
fn episode_tail(
    c: &mut Cur<'_>,
    season: Option<u32>,
    eps: &mut Vec<EpisodeNumber>,
    x_style: bool,
) -> Option<Option<u32>> {
    let mut version = None;
    loop {
        if c.done() {
            return Some(version);
        }
        if c.eat(b'v') {
            version = Some(c.num(2)?);
            return c.done().then_some(version);
        }
        let plus = c.eat(b'+');
        let range = !plus && c.eat(b'-');
        if range && let Some(season) = season {
            let start = c.i;
            let marked = x_style || c.eat(b's');
            let mark = if x_style { b'x' } else { b'e' };
            if marked
                && let Some(s) = c.num(4)
                && c.eat(mark)
            {
                let n = c.num(4)?;
                // Into another season: only the first number is certain.
                if s == season {
                    push_episode(eps, n, true)?;
                }
                continue;
            }
            c.i = start;
        }
        let sep = c.eat(b'e') || (x_style && c.eat(b'x')) || plus;
        if !range && !sep {
            return None;
        }
        let n = c.num(4)?;
        push_episode(eps, n, range)?;
    }
}

/// `s01e02`, `s01e01e02`, `s01e01-e03`, `s1e2v2`, `s01` (season only).
fn parse_sxxexx(lower: &str) -> Option<Tag> {
    let mut c = Cur {
        b: lower.as_bytes(),
        i: 0,
    };
    // `T02E22`: Spanish `temporada`, only with an episode.
    let t_prefix = !c.eat(b's') && c.eat(b't');
    if c.i == 0 {
        return None;
    }
    let season = c.num(4)?;
    if c.done() {
        return (!t_prefix).then_some(Tag::Season(season));
    }
    // `S07D1`, `S01D01`: a disc of the season.
    if !t_prefix && c.eat(b'd') {
        c.num(2)?;
        let _ = c.eat(b'-');
        return Some(Tag::Season(season));
    }
    if c.eat(b'-') && c.eat(b's') {
        // Season range `s01-s03`: keep the first season.
        c.num(4)?;
        return c.done().then_some(Tag::Season(season));
    }
    // `s01.e02`, `S06xE01`, `s03-e01`.
    let _ = c.eat(b'.') || c.eat(b'x') || c.eat(b'-');
    if !c.eat(b'e') {
        return None;
    }
    let first = c.num(4)?;
    let mut eps = vec![EpisodeNumber::whole(first)];
    let version = episode_tail(&mut c, Some(season), &mut eps, false)?;
    Some(Tag::SeasonEp {
        season: Some(season),
        episodes: eps,
        version,
    })
}

/// `1x02`, `1x01-02`, `1x01x02`, `2×7`.
fn parse_nxnn(lower: &str) -> Option<Tag> {
    let owned;
    let lower = if lower.contains('×') {
        owned = lower.replace('×', "x");
        owned.as_str()
    } else {
        lower
    };
    let mut c = Cur {
        b: lower.as_bytes(),
        i: 0,
    };
    // `Looney Tunes 1940x01`: a year as the season.
    let season = c
        .num(2)
        .or_else(|| c.num(4).filter(|y| (YEAR_MIN..=YEAR_MAX).contains(y)))?;
    // `0x539` is hex, not season 0.
    if !c.eat(b'x') || lower.starts_with("0x") {
        return None;
    }
    let first = c.num(4)?;
    let mut eps = vec![EpisodeNumber::whole(first)];
    let version = episode_tail(&mut c, Some(season), &mut eps, true)?;
    Some(Tag::SeasonEp {
        season: Some(season),
        episodes: eps,
        version,
    })
}

/// `e05`, `ep05`, `ep.05`, `episode05`, `e01-e03`, `ep05v2`, `#05`.
fn parse_episode_glued(lower: &str) -> Option<Tag> {
    let mut c = Cur {
        b: lower.as_bytes(),
        i: 0,
    };
    if !(c.eat_str("episode") || c.eat_str("ep") || c.eat(b'e') || c.eat(b'#')) {
        return None;
    }
    c.eat(b'.');
    let first = c.num(4)?;
    let mut eps = vec![EpisodeNumber::whole(first)];
    // Fractional `ep18.5`.
    if c.eat(b'.') {
        let f = c.num(1)?;
        eps[0].fraction = Some(f as u8);
        return c.done().then_some(Tag::SeasonEp {
            season: None,
            episodes: eps,
            version: None,
        });
    }
    let version = episode_tail(&mut c, None, &mut eps, false)?;
    Some(Tag::SeasonEp {
        season: None,
        episodes: eps,
        version,
    })
}

/// `part1`, `pt2`, `cd1`, `disc2`, `disk1`.
fn parse_part_glued(lower: &str) -> Option<u32> {
    for p in ["part", "pt", "cd", "disc", "disk"] {
        if let Some(rest) = lower.strip_prefix(p) {
            // `cd1of2`.
            let rest = match rest.split_once("of") {
                Some((n, total)) if ascii_digits_value(total).is_some() => n,
                _ => rest,
            };
            let rest = rest.strip_prefix(['.', '-']).unwrap_or(rest);
            if let Some(n) = ascii_digits_value(rest)
                && rest.len() <= 2
                && (1..=20).contains(&n)
            {
                return Some(n);
            }
        }
    }
    None
}

/// `season2`, `season02`.
fn parse_season_glued(lower: &str) -> Option<u32> {
    for p in [
        "season",
        "saison",
        "сезон",
        "temporada",
        "stagione",
        "staffel",
    ] {
        if let Some(rest) = lower.strip_prefix(p)
            && let Some(n) = ascii_digits_value(rest)
            && rest.len() <= 3
        {
            return Some(n);
        }
    }
    None
}

/// `tv-2`, `тв-2`, `тв2`, and `tv2`, which may be a channel (`false`): the
/// run of an anime on Japanese TV, as Russian releases number the seasons.
fn tv_run(lower: &str) -> Option<(u32, bool)> {
    let (rest, cyrillic) = match lower.strip_prefix("тв") {
        Some(rest) => (rest, true),
        None => (lower.strip_prefix("tv")?, false),
    };
    let digit = rest.strip_prefix('-').unwrap_or(rest);
    let n = ascii_digits_value(digit).filter(|n| digit.len() == 1 && *n > 0)?;
    Some((n, cyrillic || digit.len() < rest.len()))
}

/// Chinese numerals 一…九十九 → number.
fn cjk_number(s: &str) -> Option<(u32, usize)> {
    let digit = |c: char| {
        "零一二三四五六七八九"
            .chars()
            .position(|d| d == c)
            .map(|p| p as u32)
    };
    let mut value = 0u32;
    let mut current = 0u32;
    let mut len = 0usize;
    for c in s.chars() {
        if let Some(d) = digit(c) {
            current = d;
        } else if c == '十' {
            value += if current == 0 { 10 } else { current * 10 };
            current = 0;
        } else if c == '两' {
            current = 2;
        } else {
            break;
        }
        len += c.len_utf8();
    }
    (len > 0).then_some((value + current, len))
}

/// CJK markers: `第01話`, `第1话`, `第1集`, `01話`, `第2期`, `第2季`,
/// `第二十三集`, `2期`, `シーズン2`.
fn parse_cjk(token: &str) -> Option<Tag> {
    let t = normalize_digits(token);
    if let Some(rest) = t.strip_prefix("シーズン") {
        return ascii_digits_value(rest).map(Tag::Season);
    }
    let t = t.strip_prefix('第').unwrap_or(&t);
    let (n, digits_end) = match t.find(|c: char| !c.is_ascii_digit()) {
        Some(0) => cjk_number(t).filter(|_| token.starts_with('第'))?,
        Some(e) => (ascii_digits_value(&t[..e])?, e),
        None => return None,
    };
    let rest = &t[digits_end..];
    match rest {
        "話" | "话" | "集" | "回" | "话完" | "話完" => Some(Tag::SeasonEp {
            season: None,
            episodes: vec![EpisodeNumber::whole(n)],
            version: None,
        }),
        "期" | "季" | "部" if token.starts_with('第') => Some(Tag::Season(n)),
        "期" | "季" => Some(Tag::Season(n)),
        _ => None,
    }
}

/// `2025.03.14`, `2025-03-14`.
fn parse_date(s: &str) -> Option<Date> {
    let b = s.as_bytes();
    // `03-29-2012`, `29.03.2012`: the year last; a first part above 12 is the day.
    if b.len() == 10 && (b[2] == b'-' || b[2] == b'.') && b[5] == b[2] {
        let a = ascii_digits_value(&s[0..2])?;
        let c = ascii_digits_value(&s[3..5])?;
        let y = ascii_digits_value(&s[6..10])?;
        return if a > 12 {
            valid_date(y, c, a)
        } else {
            valid_date(y, a, c).or_else(|| valid_date(y, c, a))
        };
    }
    if b.len() != 10 || !(b[4] == b'.' || b[4] == b'-') || b[7] != b[4] {
        return None;
    }
    let y = ascii_digits_value(&s[0..4])?;
    let m = ascii_digits_value(&s[5..7])?;
    let d = ascii_digits_value(&s[8..10])?;
    valid_date(y, m, d)
}

fn valid_date(y: u32, m: u32, d: u32) -> Option<Date> {
    ((YEAR_MIN..=YEAR_MAX).contains(&y) && (1..=12).contains(&m) && (1..=31).contains(&d))
        .then_some(Date {
            year: y as u16,
            month: m as u8,
            day: d as u8,
        })
}

/// `1080p`, `720i`, `4k`, `1920x1080`.
fn is_resolution(lower: &str) -> bool {
    if matches!(lower, "4k" | "8k" | "2k" | "uhd4k") {
        return true;
    }
    if let Some(num) = lower.strip_suffix(['p', 'i'])
        && let Some(n) = ascii_digits_value(num)
    {
        return (3..=4).contains(&num.len()) && (240..=4320).contains(&n);
    }
    // `1080p24`, `2160p60`: frame rate glued on.
    if let Some((num, fps)) = lower.split_once('p')
        && let (Some(n), Some(f)) = (ascii_digits_value(num), ascii_digits_value(fps))
    {
        return (3..=4).contains(&num.len())
            && (240..=4320).contains(&n)
            && matches!(f, 23 | 24 | 25 | 30 | 48 | 50 | 60 | 120);
    }
    if let Some((w, h)) = lower.split_once(['x', '*', '×'])
        && let (Some(w), Some(_)) = (ascii_digits_value(w), ascii_digits_value(h))
    {
        return (3..=4).contains(&h.len()) && w >= 320;
    }
    false
}

/// `v2`.
fn parse_version(lower: &str) -> Option<u32> {
    let rest = lower.strip_prefix('v')?;
    (rest.len() <= 2)
        .then(|| ascii_digits_value(rest))
        .flatten()
}

/// `ncop1`, `nced2`, `ova2`, `sp1`, `op1`, `ed2`, `special2`.
fn parse_kind_glued(lower: &str) -> Option<Tag> {
    let split = lower.find(|c: char| c.is_ascii_digit())?;
    if split == 0 {
        return None;
    }
    let (word, num) = (&lower[..split], &lower[split..]);
    // `OP4a`: a variant letter after the number.
    let num = match num.strip_suffix(|c: char| c.is_ascii_lowercase() && c != 'v') {
        Some(n) if matches!(word, "op" | "ed" | "ncop" | "nced") => n,
        _ => num,
    };
    let (num, _version) = match num.split_once('v') {
        Some((n, v)) => (n, Some(ascii_digits_value(v)?)),
        None => (num, None),
    };
    let n = ascii_digits_value(num).filter(|_| num.len() <= 3)?;
    let ep = Some(EpisodeNumber::whole(n));
    Some(match word {
        "ncop" | "nc-op" => Tag::Kind(EpisodeKind::Ncop, ep),
        "nced" | "nc-ed" => Tag::Kind(EpisodeKind::Nced, ep),
        "ova" | "oad" | "ova-" => Tag::Kind(EpisodeKind::Ova, ep),
        "ona" => Tag::Kind(EpisodeKind::Ona, ep),
        "sp" | "sp-" => Tag::Kind(EpisodeKind::Sp, ep),
        "special" | "specials" => Tag::Kind(EpisodeKind::Special, ep),
        "recap" => Tag::Kind(EpisodeKind::Recap, ep),
        "op" | "opening" => Tag::Extra(ExtraKind::Opening),
        "ed" | "ending" => Tag::Extra(ExtraKind::Ending),
        "pv" | "cm" => Tag::Extra(ExtraKind::Preview),
        _ => return None,
    })
}

fn tag_from_lex(lex: Lex) -> Tag {
    match lex {
        Lex::Source => Tag::Source,
        Lex::VideoCodec => Tag::VideoCodec,
        Lex::AudioCodec => Tag::AudioCodec,
        Lex::Hdr => Tag::Hdr,
        Lex::Lang(l) => Tag::Lang(l),
        Lex::Edition => Tag::Edition,
        Lex::Other => Tag::Other,
        Lex::Extra(e) => Tag::Extra(e),
        Lex::Kind(k) => Tag::Kind(k, None),
        Lex::Group => Tag::Group,
        Lex::Dub => Tag::Dub,
    }
}

/// Classifies one token on its own. Returns the tag and whether it is weak.
fn classify_single(text: &str, in_bracket_alone: bool, in_bracket: bool) -> (Tag, bool) {
    let c = core(text);
    if c.is_empty() {
        return (Tag::Free, false);
    }
    let lower = c.to_lowercase();
    // `#05` keeps its `#` (core() strips it).
    let lower_raw = text.to_lowercase();
    if let Some(d) = parse_date(&lower) {
        return (Tag::Date(d), false);
    }
    // `2005-2013`: the years a series ran, not episodes.
    if let Some((a, b)) = lower.split_once(['-', '–'])
        && a.len() == 4
        && b.len() == 4
        && parse_num(a).is_some_and(|n| n.year_like.is_some())
        && parse_num(b).is_some_and(|n| n.year_like.is_some())
    {
        return (Tag::Other, false);
    }
    if in_bracket_alone
        && c.len() == 8
        && c.bytes().all(|b| b.is_ascii_hexdigit())
        && parse_num(c).is_none_or(|n| n.values[0].number > 99_999_999)
    {
        return (Tag::Crc(c.to_ascii_uppercase()), false);
    }
    if in_bracket_alone
        && let Some(n) = parse_num(c)
        && let Some(y) = n.year_like
    {
        return (Tag::Year(y), false);
    }
    if let Some(e) = lexicon::lookup(&lower) {
        // `WWE Raw`: a lower/mixed-case `Raw` outside brackets is a title word.
        if matches!(lower.as_str(), "raw" | "raws")
            && !in_bracket
            && c.chars().any(|ch| ch.is_lowercase())
        {
            return (Tag::Free, false);
        }
        // A dictionary hit wins over patterns (`x264`, `dd5.1` via the next check).
        return (tag_from_lex(e.lex), e.weak);
    }
    if lexicon::is_audio_with_channels(&lower) {
        return (Tag::AudioCodec, false);
    }
    if is_resolution(&lower) {
        return (Tag::Resolution, false);
    }
    if lower_raw.starts_with('#')
        && let Some(t) = parse_episode_glued(&lower_raw)
    {
        return (t, false);
    }
    if let Some(t) = parse_sxxexx(&lower) {
        return (t, false);
    }
    if let Some(t) = parse_nxnn(&lower) {
        return (t, false);
    }
    if let Some(n) = parse_num(c) {
        return (Tag::Num(n), false);
    }
    if let Some(t) = parse_episode_glued(&lower) {
        return (t, false);
    }
    if let Some(p) = parse_part_glued(&lower) {
        return (Tag::Part(p), false);
    }
    if let Some(s) = parse_season_glued(&lower) {
        return (Tag::Season(s), false);
    }
    if let Some(v) = parse_version(&lower) {
        return (Tag::Version(v), false);
    }
    if let Some(t) = parse_kind_glued(&lower) {
        return (t, false);
    }
    if let Some(t) = parse_cjk(c) {
        return (t, false);
    }
    (Tag::Free, false)
}

fn is_tech(entry: Option<Entry>, lower: &str) -> bool {
    match entry {
        Some(e) => matches!(
            e.lex,
            Lex::Source | Lex::VideoCodec | Lex::AudioCodec | Lex::Hdr | Lex::Lang(_) | Lex::Other
        ),
        None => is_resolution(lower) || lexicon::is_audio_with_channels(lower),
    }
}

/// `HDTVx264`, `DLx264`: a source with the codec glued on.
fn is_source_codec(lower: &str) -> bool {
    ["x264", "x265", "h264", "h265"].iter().any(|c| {
        lower
            .strip_suffix(c)
            .is_some_and(|p| p == "dl" || lexicon::lookup(p).is_some_and(|e| e.lex == Lex::Source))
    })
}

/// Container and flag words glued before a group (`MP4-GROUP`,
/// `PREAiR-GROUP`, `HebSubs-GROUP`).
fn is_container_word(lower: &str) -> bool {
    matches!(
        lower,
        "mp4"
            | "mkv"
            | "avi"
            | "wmv"
            | "preair"
            | "hebsubs"
            | "nlsubs"
            | "esub"
            | "esubs"
            | "subs"
            | "dl"
            | "ws"
            | "fs"
            | "pal"
            | "ntsc"
            | "hc"
            | "dubbed"
            | "subbed"
            | "cz"
            | "hun"
            | "nl"
            | "audio"
            | "mp2"
            | "avchd"
            | "448kbps"
            | "384kbps"
            | "640kbps"
            | "dual"
    )
}

fn extra_suffix(lower: &str) -> Option<ExtraKind> {
    Some(match lower {
        "trailer" => ExtraKind::Trailer,
        "teaser" => ExtraKind::Teaser,
        "sample" => ExtraKind::Sample,
        "featurette" => ExtraKind::Featurette,
        "behindthescenes" => ExtraKind::BehindTheScenes,
        "deleted" => ExtraKind::DeletedScene,
        "interview" => ExtraKind::Interview,
        "scene" => ExtraKind::Scene,
        "short" => ExtraKind::Short,
        "other" | "clip" | "extra" => ExtraKind::Other,
        _ => return None,
    })
}

/// Splits hyphenated tokens that glue a release token to a group or an extra
/// suffix: `x264-GROUP` → `x264`, `GROUP`; `Inception-trailer` → `Inception`, `trailer`.
fn split_glued(tokens: Vec<Token>, brackets: &mut [Bracket]) -> Vec<Token> {
    let mut out = Vec::with_capacity(tokens.len());
    let mut queue: std::collections::VecDeque<Token> = tokens.into();
    while let Some(t) = queue.pop_front() {
        let lower = core(&t.text).to_lowercase();
        // `Recreation-s03-e01`, `Brothers-e01-Currahee`, `M-5x9`,
        // `S.H.I.E.L.D-S01E06`: an episode marker glued to words with
        // hyphens. Every hyphen of such a token separates.
        // `HDTVx264`, `VHSx264`, `WEB-DLx264`: source and codec glued.
        let codec_split = ["x264", "x265", "h264", "h265"].iter().find_map(|c| {
            let p = lower.len().checked_sub(c.len())?;
            (p > 0
                && lower.ends_with(c)
                && lower.is_char_boundary(p)
                && t.text.is_char_boundary(p)
                && t.text.len() == lower.len()
                && lexicon::lookup(&lower[..p]).is_some_and(|e| e.lex == Lex::Source)
                || (p > 0 && lower.is_char_boundary(p) && &lower[..p] == "dl"))
                .then_some(p)
        });
        if let Some(p) = codec_split {
            let base = out.len();
            let s0 = t.span.start;
            out.push(Token {
                text: t.text[..p].to_string(),
                span: s0..s0 + p,
                ..t.clone()
            });
            for b in brackets.iter_mut() {
                if b.tokens.start > base {
                    b.tokens.start += 1;
                }
                if b.tokens.end > base {
                    b.tokens.end += 1;
                }
            }
            queue.push_front(Token {
                text: t.text[p..].to_string(),
                span: s0 + p..t.span.end,
                dash_before: false,
                slash_before: false,
                glued_hyphen: false,
                bracket: t.bracket,
            });
            continue;
        }
        // `S01E10.24`, `S03E21.22`: the decimal rule kept a marker and a
        // number together.
        let dot_split = t.text.find('.').filter(|&p| {
            let head = t.text[..p].to_lowercase();
            p > 0
                && p + 1 < t.text.len()
                && (matches!(parse_sxxexx(&head), Some(Tag::SeasonEp { .. }))
                    || parse_nxnn(&head).is_some())
        });
        if let Some(p) = dot_split {
            let base = out.len();
            let s0 = t.span.start;
            out.push(Token {
                text: t.text[..p].to_string(),
                span: s0..s0 + p,
                ..t.clone()
            });
            for b in brackets.iter_mut() {
                if b.tokens.start > base {
                    b.tokens.start += 1;
                }
                if b.tokens.end > base {
                    b.tokens.end += 1;
                }
            }
            queue.push_front(Token {
                text: t.text[p + 1..].to_string(),
                span: s0 + p + 1..t.span.end,
                dash_before: false,
                slash_before: false,
                glued_hyphen: false,
                bracket: t.bracket,
            });
            continue;
        }
        let cjk_split = t
            .text
            .char_indices()
            .find(|&(i, c)| i > 0 && c == '第' && parse_cjk(&t.text[i..]).is_some())
            .map(|(i, _)| vec![(0, i), (i, t.text.len())]);
        if let Some(pieces) = cjk_split.or_else(|| split_at_marker(&t.text)) {
            let added = pieces.len() - 1;
            let base = out.len();
            let s = t.span.start;
            for (k, (a, b)) in pieces.into_iter().enumerate() {
                out.push(Token {
                    text: t.text[a..b].to_string(),
                    span: s + a..s + b,
                    dash_before: if k == 0 {
                        t.dash_before
                    } else {
                        // `03-Criminal`: the hyphen after a number reads as a dash.
                        t.text[..a]
                            .trim_end_matches('-')
                            .bytes()
                            .all(|b| b.is_ascii_digit())
                    },
                    slash_before: if k == 0 { t.slash_before } else { false },
                    glued_hyphen: false,
                    bracket: t.bracket,
                });
            }
            for b in brackets.iter_mut() {
                if b.tokens.start > base {
                    b.tokens.start += added;
                }
                if b.tokens.end > base {
                    b.tokens.end += added;
                }
            }
            continue;
        }
        let whole_known = lexicon::lookup(&lower).is_some()
            || parse_date(&lower).is_some()
            || parse_num(core(&t.text)).is_some()
            || parse_sxxexx(&lower).is_some()
            || parse_nxnn(&lower).is_some()
            || parse_episode_glued(&lower).is_some()
            || parse_kind_glued(&lower).is_some();
        let split = if whole_known {
            None
        } else {
            // `H.264-Erai-raws`: the first hyphen after a release token;
            // `Inception-trailer`: the last hyphen before an extra suffix.
            let left_tech = |p: usize| {
                let l = &t.text[..p];
                let ll = core(l).to_lowercase();
                !l.is_empty()
                    && p + 1 < t.text.len()
                    && (is_tech(lexicon::lookup(&ll), &ll)
                        || is_source_codec(&ll)
                        || parse_num(&ll).is_some_and(|n| n.range)
                        || is_container_word(&ll)
                        || matches!(ll.as_str(), "720" | "1080" | "2160" | "576" | "480")
                        || parse_sxxexx(&ll).is_some()
                        || parse_nxnn(&ll).is_some())
            };
            let right_extra =
                |p: usize| p > 0 && extra_suffix(&core(&t.text[p + 1..]).to_lowercase()).is_some();
            // The longest release-token prefix: `WEB-DL-GROUP` → `GROUP`.
            t.text
                .rmatch_indices('-')
                .map(|(p, _)| p)
                .find(|&p| left_tech(p))
                .or_else(|| t.text.rfind('-').filter(|&p| right_extra(p)))
        };
        match split {
            Some(p) => {
                let s = t.span.start;
                let base = out.len();
                // Shift bracket token ranges after this point.
                for b in brackets.iter_mut() {
                    if b.tokens.start > base {
                        b.tokens.start += 1;
                    }
                    if b.tokens.end > base {
                        b.tokens.end += 1;
                    }
                }
                // Both parts may split more (`HDTVx264-GROUP`, `1080-x264-GROUP`).
                queue.push_front(Token {
                    text: t.text[p + 1..].to_string(),
                    span: s + p + 1..t.span.end,
                    dash_before: false,
                    slash_before: false,
                    glued_hyphen: true,
                    bracket: t.bracket,
                });
                queue.push_front(Token {
                    text: t.text[..p].to_string(),
                    span: s..s + p,
                    glued_hyphen: t.glued_hyphen,
                    ..t.clone()
                });
            }
            None => out.push(t),
        }
    }
    out
}

/// Whether a hyphen-free piece is an episode marker on its own.
fn is_marker_piece(lower: &str) -> bool {
    let ep_glued =
        (lower.starts_with('e') || lower.starts_with("ep")) && parse_episode_glued(lower).is_some();
    matches!(parse_sxxexx(lower), Some(Tag::SeasonEp { .. }))
        || parse_nxnn(lower).is_some()
        || ep_glued
}

/// Byte ranges of the hyphen-separated pieces of `text` when a piece after
/// the first is an episode marker (`Name-s03-e01` → `Name`, `s03`, `e01`;
/// `s03` `e01` merge later). `None` otherwise.
fn split_at_marker(text: &str) -> Option<Vec<(usize, usize)>> {
    if !text.contains('-') || text.starts_with('-') || text.ends_with('-') {
        return None;
    }
    let mut pieces = Vec::new();
    let mut start = 0;
    for (i, _) in text.match_indices('-') {
        pieces.push((start, i));
        start = i + 1;
    }
    pieces.push((start, text.len()));
    if pieces.iter().any(|&(a, b)| a == b) {
        return None;
    }
    let lowers: Vec<String> = pieces
        .iter()
        .map(|&(a, b)| text[a..b].to_lowercase())
        .collect();
    // `s03-e01` alone is one marker already.
    let whole = text.to_lowercase();
    if parse_sxxexx(&whole).is_some()
        || parse_nxnn(&whole).is_some()
        || parse_episode_glued(&whole).is_some()
        || is_marker_piece(&lowers[0])
    {
        return None;
    }
    // `03-Criminal.Minds`: a padded episode number glued before the title.
    if pieces.len() == 2
        && lowers[0].len() == 2
        && lowers[0].starts_with('0')
        && lowers[0].bytes().all(|b| b.is_ascii_digit())
        && lowers[1].chars().count() >= 3
        && lowers[1].chars().all(char::is_alphabetic)
    {
        return Some(pieces);
    }
    // `Barbecue-2014-French-mHD-1080p`: release info joined with hyphens.
    let info = |l: &str| {
        lexicon::lookup(l).is_some_and(|e| !e.weak && e.lex != Lex::Group && e.lex != Lex::Dub)
            || is_resolution(l)
            || parse_num(l).is_some_and(|n| n.year_like.is_some())
    };
    if pieces.len() >= 3 && lowers[1..].iter().filter(|l| info(l)).count() >= 2 {
        return Some(pieces);
    }
    let marker_at = (1..pieces.len()).find(|&k| {
        is_marker_piece(&lowers[k])
            || (lowers[k].starts_with('s')
                && matches!(parse_sxxexx(&lowers[k]), Some(Tag::Season(_)))
                && lowers.get(k + 1).is_some_and(|n| is_marker_piece(n)))
    })?;
    // The piece before the marker must be a word, not a number range.
    lowers[marker_at - 1]
        .chars()
        .any(char::is_alphabetic)
        .then_some(pieces)
}

/// `1&3`, `1&2&4`: a list of seasons in one token.
fn season_list(lower: &str) -> Option<Vec<u32>> {
    let parts: Vec<&str> = lower.split('&').collect();
    if parts.len() < 2 {
        return None;
    }
    let v: Option<Vec<u32>> = parts
        .iter()
        .map(|p| ascii_digits_value(p).filter(|n| *n <= 99 && p.len() <= 2))
        .collect();
    v.filter(|v| v.windows(2).all(|w| w[0] < w[1]))
}

/// `s01-s10`, `s01-07`: a season range in one token.
fn season_range(lower: &str) -> Option<Vec<u32>> {
    let (a, b) = lower.split_once('-')?;
    let a = ascii_digits_value(a.strip_prefix('s')?)?;
    let b = ascii_digits_value(b.strip_prefix('s').unwrap_or(b))?;
    (a < b && b <= 99).then(|| (a..=b).collect())
}

/// Multi-season packs: `S01-S10`, `[S01-07]`, `Season 1 - 4`,
/// `Seasons 1 & 2`, `Seasons 1 to 5`, `Season 1-3`, `Season 1&3`.
fn multi_seasons(out: &mut [Classified], lowers: &[String]) {
    let next =
        |out: &[Classified], k: usize| (k + 1..out.len()).find(|&j| out[j].tag != Tag::Consumed);
    for k in 0..out.len() {
        let Tag::Season(first) = out[k].tag else {
            continue;
        };
        let last_tok = out[k].covers.end - 1;
        let tok_lower = &lowers[last_tok];
        if let Some(r) = season_range(&lowers[out[k].covers.start]) {
            out[k].seasons = r;
            continue;
        }
        if let Some(l) = season_list(tok_lower) {
            out[k].seasons = l;
            continue;
        }
        if let Some(n) = parse_num(core(&out[k].tok.text))
            .filter(|_| out[k].covers.len() == 1)
            .or_else(|| parse_num(tok_lower))
            .filter(|n| n.range && n.values.len() <= 30)
        {
            out[k].seasons = n.values.iter().map(|v| v.number).collect();
            continue;
        }
        if out[k].covers.len() < 2 {
            continue;
        }
        // `Season 1 - 4`, `Seasons 1 & 2`, `Seasons 1 to 5`.
        let Some(j) = next(out, k) else { continue };
        let joiner = matches!(
            lowers[out[j].covers.start].as_str(),
            "&" | "to" | "and" | "a" | "à"
        ) && out[j].tok.bracket == out[k].tok.bracket;
        let (num_at, consumed): (usize, Vec<usize>) = if joiner {
            match next(out, j) {
                Some(m) => (m, vec![j, m]),
                None => continue,
            }
        } else if out[j].tok.dash_before
            // Not `[Grp] Title Season 3 - 15 (1080p)` (an episode) or
            // `Season 2 - 05`: a pack is written without fansub brackets,
            // the last season unpadded and followed by release info.
            && out.first().is_none_or(|f| f.tok.bracket.is_none())
            && !out[j].tok.text.starts_with('0')
            && next(out, j).is_some_and(|m| {
                out[m].tok.bracket.is_none()
                    && (out[m].tag.is_release_info()
                        || matches!(lowers[out[m].covers.start].as_str(), "complete" | "integrale"))
            })
        {
            (j, vec![j])
        } else {
            continue;
        };
        let Tag::Num(n) = &out[num_at].tag else {
            continue;
        };
        let last = n.values[0].number;
        if n.range || n.year_like.is_some() || last <= first || last > 99 || last - first > 30 {
            continue;
        }
        out[k].seasons = (first..=last).collect();
        for c in consumed {
            out[c].tag = Tag::Consumed;
        }
    }
}

/// Episode words written after the number (`7 Bolum`, `5. rész`).
fn is_episode_word_after(lower: &str) -> bool {
    matches!(
        lower,
        "серия"
            | "серии"
            | "эпизод"
            | "серія"
            | "серії"
            | "серій"
            | "епізод"
            | "seriya"
            | "serii"
            | "seriia"
            | "serija"
            | "rész"
            | "bolum"
            | "bölüm"
            | "folge"
    )
}

/// Roman numerals I–XX (`Saison VII`) and number words (`Saison sept`).
fn roman(lower: &str) -> Option<u32> {
    const WORDS: [&[&str]; 10] = [
        &["one", "un", "une", "uno"],
        &["two", "deux", "dos"],
        &["three", "trois", "tres"],
        &["four", "quatre", "cuatro"],
        &["five", "cinq", "cinco"],
        &["six", "seis"],
        &["seven", "sept", "siete"],
        &["eight", "huit", "ocho"],
        &["nine", "neuf", "nueve"],
        &["ten", "dix", "diez"],
    ];
    if let Some(p) = WORDS.iter().position(|w| w.contains(&lower)) {
        return Some(p as u32 + 1);
    }
    const R: [&str; 20] = [
        "i", "ii", "iii", "iv", "v", "vi", "vii", "viii", "ix", "x", "xi", "xii", "xiii", "xiv",
        "xv", "xvi", "xvii", "xviii", "xix", "xx",
    ];
    R.iter().position(|r| *r == lower).map(|p| p as u32 + 1)
}

fn ordinal(lower: &str) -> Option<u32> {
    match lower {
        "first" => return Some(1),
        "second" => return Some(2),
        "third" => return Some(3),
        "fourth" => return Some(4),
        "fifth" => return Some(5),
        _ => {}
    }
    let digits_end = lower.find(|c: char| !c.is_ascii_digit())?;
    let n = ascii_digits_value(&lower[..digits_end])?;
    // `2nd`; Spanish/Portuguese `1a`, `04ª`, `2º`; Russian `5-й`, `09-я`.
    matches!(
        &lower[digits_end..],
        "st" | "nd"
            | "rd"
            | "th"
            | "a"
            | "ª"
            | "º"
            | "o"
            | "e"
            | "-й"
            | "-я"
            | "-го"
            | "-ый"
            | "-ой"
            | "-th"
    )
    .then_some(n)
}

/// Classifies all tokens of a name.
pub(crate) fn classify(tokens: Vec<Token>, brackets: &mut [Bracket]) -> Vec<Classified> {
    let tokens = split_glued(tokens, brackets);
    let n = tokens.len();
    let lowers: Vec<String> = tokens
        .iter()
        .map(|t| core(&t.text).to_lowercase())
        .collect();
    let bracket_len = |t: &Token| t.bracket.map(|b| brackets[b].tokens.len());
    // `same_run(i, j)`: tokens i..=j may form a phrase (same bracket, no delimiter).
    let same_run = |i: usize, j: usize| {
        j < n
            && tokens[j].bracket == tokens[i].bracket
            && (i + 1..=j).all(|k| !tokens[k].dash_before && !tokens[k].slash_before)
    };

    let names_season = lowers.iter().any(|l| {
        parse_season_glued(l).is_some()
            || matches!(
                parse_sxxexx(l),
                Some(
                    Tag::Season(_)
                        | Tag::SeasonEp {
                            season: Some(_),
                            ..
                        }
                )
            )
    });

    let mut out: Vec<Classified> = Vec::with_capacity(n);
    let mut weak = vec![false; n];
    let mut i = 0;
    while i < n {
        let t = &tokens[i];
        let mut tag = None;
        let mut covers = i..i + 1;

        // Multi-word dictionary phrases.
        for (words, lex) in PHRASES {
            let len = words.len();
            if same_run(i, i + len - 1) && (0..len).all(|k| lowers[i + k] == words[k]) {
                tag = Some(tag_from_lex(*lex));
                covers = i..i + len;
                break;
            }
        }

        // Two-token patterns.
        if tag.is_none() && same_run(i, i + 1) {
            let (a, b) = (lowers[i].as_str(), lowers[i + 1].as_str());
            let next_num = parse_num(core(&tokens[i + 1].text));
            let prev_num = parse_num(core(&t.text));
            let small = |n: &Option<NumTok>, max: u32| {
                n.as_ref()
                    .filter(|n| {
                        n.year_like.is_none() && n.values[0].number <= max && n.version.is_none()
                    })
                    .map(|n| n.values[0].number)
            };
            tag = match a {
                "season" | "saison" | "сезон" | "temporada" | "staffel" | "stagione"
                | "seizoen" | "sezon" | "sezonul" | "seasons" | "säsong" | "sæson" | "sesong"
                | "kausi" | "sezona" | "temp" | "tem" => small(&next_num, 99)
                    .or_else(|| season_list(b).map(|l| l[0]))
                    .or_else(|| roman(b).filter(|_| tokens[i + 1].text.len() <= 4))
                    .map(Tag::Season),
                "episode" | "ep" | "e" if parse_nxnn(b).is_some() => parse_nxnn(b),
                // `[Cap.102_104]`: a range written with an underscore.
                "cap" | "capitulo" | "capítulo"
                    if same_run(i, i + 2)
                        && tokens[i + 2].span.start == tokens[i + 1].span.end + 1
                        && small(&next_num, 9999).is_some_and(|x| {
                            small(&parse_num(core(&tokens[i + 2].text)), 9999)
                                .is_some_and(|y| y > x && y - x <= 30)
                        }) =>
                {
                    let x = small(&next_num, 9999).unwrap_or(0);
                    let y = small(&parse_num(core(&tokens[i + 2].text)), 9999).unwrap_or(x);
                    covers = i..i + 3;
                    Some(Tag::SeasonEp {
                        season: None,
                        episodes: (x..=y).map(EpisodeNumber::whole).collect(),
                        version: None,
                    })
                }
                "episode" | "ep" | "e" | "серия" | "серии" | "эпизод" | "серія" | "серії"
                | "епізод" | "session" | "folge" | "seriya" | "serii" | "seriia" | "serija"
                | "episodio" | "capitulo" | "capítulo" | "cap" | "aflevering" | "episodul"
                | "épisode" | "odcinek" | "afsnit" | "jakso" | "avsnitt" => next_num
                    .as_ref()
                    .filter(|n| n.year_like.is_none())
                    .map(|n| Tag::SeasonEp {
                        season: None,
                        episodes: n.values.clone(),
                        version: n.version,
                    }),
                // `Kill Bill - Volume 2` is a title; only the short forms are release info.
                "vol" | "том" => small(&next_num, 99).map(|_| Tag::Other),
                // `серии 1-8 из 10`, `[11 из 11]`: the total after a number is dropped.
                "из" | "of" | "de" | "di" | "van" | "din" | "von" | "от" | "з" | "із"
                    if out
                        .iter()
                        .rev()
                        .find(|p| p.tag != Tag::Consumed)
                        .is_some_and(|p| matches!(p.tag, Tag::Num(_) | Tag::SeasonEp { .. }))
                        && small(&next_num, 9999).is_some() =>
                {
                    Some(Tag::Consumed)
                }
                "part" | "pt" | "cd" | "disc" | "disk" | "часть" | "частина" => {
                    small(&next_num, 20).filter(|&p| p >= 1).map(Tag::Part)
                }
                "ova" | "oad" | "ona" | "sp" | "special" | "ncop" | "nced" => small(&next_num, 999)
                    .map(|e| {
                        let kind = match a {
                            "ova" | "oad" => EpisodeKind::Ova,
                            "ona" => EpisodeKind::Ona,
                            "sp" => EpisodeKind::Sp,
                            "special" => EpisodeKind::Special,
                            "ncop" => EpisodeKind::Ncop,
                            _ => EpisodeKind::Nced,
                        };
                        Tag::Kind(kind, Some(EpisodeNumber::whole(e)))
                    }),
                _ => None,
            };
            if tag.is_none() {
                // `Studio 60 Сезон 5`: the number after the word wins.
                let number_after = same_run(i + 1, i + 2)
                    && small(&parse_num(core(&tokens[i + 2].text)), 99).is_some()
                    && !(same_run(i + 2, i + 3) && is_episode_word_after(&lowers[i + 3]));
                tag = match b {
                    "season" | "сезон" | "temporada" | "staffel" | "évad" | "sezon" | "sezonul"
                    | "stagione" | "saison"
                        if !number_after =>
                    {
                        ordinal(a)
                            .or_else(|| small(&prev_num, 99))
                            .filter(|_| !t.text.contains(['.']) || core(&t.text) != t.text)
                            .map(Tag::Season)
                    }
                    "серия" | "серии" | "эпизод" | "серія" | "серії" | "серій" | "епізод"
                    | "seriya" | "serii" | "seriia" | "serija" | "rész" | "bolum" | "bölüm"
                    | "folge" | "episode" | "episodio" => prev_num
                        .as_ref()
                        .filter(|n| n.year_like.is_none())
                        .map(|n| n.values.clone())
                        .or_else(|| ordinal(a).map(|n| vec![EpisodeNumber::whole(n)]))
                        .filter(|_| b != "episode" && b != "episodio" || ordinal(a).is_some())
                        .map(|episodes| Tag::SeasonEp {
                            season: None,
                            episodes,
                            version: None,
                        }),
                    _ => None,
                };
            }
            // `1 x 03`.
            if tag.is_none()
                && b == "x"
                && same_run(i, i + 2)
                && let (Some(se), Some(ep)) = (
                    small(&prev_num, 99),
                    small(&parse_num(core(&tokens[i + 2].text)), 999),
                )
            {
                tag = Some(Tag::SeasonEp {
                    season: Some(se),
                    episodes: vec![EpisodeNumber::whole(ep)],
                    version: None,
                });
                covers = i..i + 3;
            }
            // `14.03 2025` → date (dd.mm yyyy).
            if tag.is_none()
                && let Some((d, m)) = a.split_once('.')
                && let (Some(d), Some(m)) = (ascii_digits_value(d), ascii_digits_value(m))
                && let Some(y) = ascii_digits_value(b).filter(|_| b.len() == 4)
            {
                tag = valid_date(y, m, d).map(Tag::Date);
            }
            if tag.is_some() && covers.len() == 1 {
                covers = i..i + 2;
            }
        }

        // `Title - OP`, `Title - ED`: an opening or ending after a dash.
        if tag.is_none() && t.dash_before && matches!(t.text.as_str(), "OP" | "ED") {
            tag = Some(Tag::Extra(if t.text.ends_with("OP") {
                ExtraKind::Opening
            } else {
                ExtraKind::Ending
            }));
        }
        // `Наруто ТВ-2`, `[TV-2]`: the second run is the second season. After
        // a title only, and not beside a season of its own: `TV-2 S01E03` is
        // for the user to say.
        if tag.is_none() && i > 0 && !names_season {
            let lower = lowers[i].as_str();
            if let Some((n, sure)) = tv_run(lower)
                && (sure || t.bracket.is_some())
            {
                tag = Some(Tag::Season(n));
            } else if matches!(lower, "tv" | "тв")
                && same_run(i, i + 1)
                && let Some((n, _)) = tv_run(&format!("тв-{}", lowers[i + 1]))
                && (lower == "тв" || tokens[i + 1].glued_hyphen || bracket_len(t) == Some(2))
            {
                tag = Some(Tag::Season(n));
                covers = i..i + 2;
            }
        }
        let tag = match tag {
            Some(tag) => tag,
            None => {
                let alone = bracket_len(t) == Some(1);
                let (tag, w) = classify_single(&t.text, alone, t.bracket.is_some());
                weak[i] = w && !t.glued_hyphen;
                tag
            }
        };
        let display = if covers.len() == 1 {
            core(&t.text).to_string()
        } else {
            covers
                .clone()
                .map(|k| core(&tokens[k].text))
                .collect::<Vec<_>>()
                .join(" ")
        };
        let end = covers.end;
        out.push(Classified {
            tok: t.clone(),
            tag,
            display,
            covers: covers.clone(),
            seasons: Vec::new(),
        });
        for (k, tok) in tokens
            .iter()
            .enumerate()
            .take(covers.end)
            .skip(covers.start + 1)
        {
            out.push(Classified {
                tok: tok.clone(),
                tag: Tag::Consumed,
                display: String::new(),
                covers: k..k + 1,
                seasons: Vec::new(),
            });
        }
        i = end;
    }

    multi_seasons(&mut out, &lowers);

    // `Eyes.Of.Dawn.1991.E01`: a year right before a bare episode marker
    // numbers the season.
    for k in 0..out.len().saturating_sub(1) {
        if let Tag::Num(n) = &out[k].tag
            && let Some(y) = n.year_like
            && let Tag::SeasonEp {
                season: None,
                episodes,
                version,
            } = out[k + 1].tag.clone()
            && !out[k + 1].tok.dash_before
            && out[k + 1].tok.text.to_ascii_lowercase().starts_with('e')
            && out[k + 1].covers.len() == 1
        {
            out[k].tag = Tag::SeasonEp {
                season: Some(u32::from(y)),
                episodes,
                version,
            };
            out[k].covers.end = out[k + 1].covers.end;
            out[k + 1].tag = Tag::Consumed;
        }
    }
    // Two adjacent markers `S01` `E02` → one SeasonEp.
    for k in 0..out.len().saturating_sub(1) {
        if let Tag::Season(s) = out[k].tag
            && let Tag::SeasonEp {
                season: None,
                episodes,
                version,
            } = out[k + 1].tag.clone()
            && !out[k + 1].tok.dash_before
        {
            out[k].tag = Tag::SeasonEp {
                season: Some(s),
                episodes,
                version,
            };
            out[k].covers.end = out[k + 1].covers.end;
            out[k + 1].tag = Tag::Consumed;
        }
    }

    demote_weak(&mut out, &weak);

    // `(Alain Cavalier, 1967)`, `(Gregor Schnitzler 2003)`: a year closing
    // a bracket of credits.
    for b in brackets.iter() {
        if b.open != '(' || b.tokens.len() < 2 {
            continue;
        }
        let last = b.tokens.end - 1;
        let Some(k) = out.iter().position(|c| c.covers.start == last) else {
            continue;
        };
        if let Tag::Num(n) = &out[k].tag
            && let Some(y) = n.year_like
            && out[..k]
                .iter()
                .rev()
                .take_while(|c| c.tok.bracket == out[k].tok.bracket)
                .any(|c| c.tag == Tag::Free)
        {
            out[k].tag = Tag::Year(y);
        }
    }
    // `2013.720.x264`, `BRrip 720 AAC`: a bare frame height next to codecs.
    for k in 0..out.len() {
        let Tag::Num(n) = &out[k].tag else { continue };
        let v = n.values[0].number;
        if n.range || n.version.is_some() || !matches!(v, 480 | 576 | 720 | 1080 | 2160) {
            continue;
        }
        let next = (k + 1..out.len()).find(|&j| out[j].tag != Tag::Consumed);
        if next.is_some_and(|j| {
            matches!(out[j].tag, Tag::VideoCodec | Tag::AudioCodec)
                && out[j].tok.bracket == out[k].tok.bracket
        }) {
            out[k].tag = Tag::Resolution;
            out[k].display = format!("{v}p");
        }
    }
    out
}

/// Weak dictionary words count as release info only inside brackets, after
/// the first strong marker, or next to another release token. Otherwise they
/// are title words (`Web of Lies`, `The Trailer`, `City of Ember`).
fn demote_weak(out: &mut [Classified], weak: &[bool]) {
    let strong =
        |c: &Classified, w: bool| !w && !matches!(c.tag, Tag::Free | Tag::Num(_) | Tag::Consumed);
    let first_strong = out
        .iter()
        .enumerate()
        .position(|(k, c)| c.tok.bracket.is_none() && strong(c, weak[k]))
        .unwrap_or(usize::MAX);
    let tagged = |c: &Classified| {
        !matches!(
            c.tag,
            Tag::Free | Tag::Num(_) | Tag::Consumed | Tag::Year(_)
        )
    };
    let year_next = |k: usize| {
        out.get(k + 1).is_some_and(|c| {
            matches!(c.tag, Tag::Year(_)) || matches!(&c.tag, Tag::Num(n) if n.year_like.is_some())
        })
    };
    let mut demote = Vec::new();
    for k in 0..out.len() {
        if !weak[k] || out[k].tok.bracket.is_some() || k > first_strong {
            continue;
        }
        let left = k.checked_sub(1).map(|j| &out[j]);
        let right = out.get(k + 1);
        // `The English`, `A French Affair`: an article makes it a title word.
        if left.is_some_and(|c| {
            matches!(
                c.tok.text.to_lowercase().as_str(),
                "the" | "a" | "an" | "le" | "la" | "der" | "die" | "das"
            )
        }) {
            demote.push(k);
            continue;
        }
        // `Alien DC (1979)`, `Aliens.SE.1986`, `Immersion.French.2011`: an
        // edition or language word right before the year.
        let before_year = year_next(k)
            && matches!(out[k].tag, Tag::Edition | Tag::Lang(_) | Tag::Other)
            && left.is_some_and(|c| c.tag == Tag::Free);
        let neighbour = before_year
            || left.is_some_and(|c| (tagged(c) || matches!(c.tag, Tag::Year(_))) && !weak[k - 1])
            || right.is_some_and(|c| tagged(c) && !weak[k + 1])
            || right.is_some_and(|c| c.tok.bracket.is_some() && c.tag.is_release_info())
            || (right.is_none() && left.is_some_and(tagged));
        if !neighbour {
            demote.push(k);
        }
    }
    for k in demote {
        out[k].tag = Tag::Free;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::parse::token::tokenize;

    fn tags(name: &str) -> Vec<Tag> {
        let (t, mut b) = tokenize(name);
        classify(t, &mut b).into_iter().map(|c| c.tag).collect()
    }

    #[test]
    fn sxxexx_forms() {
        let ep = |s, e: &[u32]| Tag::SeasonEp {
            season: s,
            episodes: e.iter().copied().map(EpisodeNumber::whole).collect(),
            version: None,
        };
        assert_eq!(parse_sxxexx("s01e02"), Some(ep(Some(1), &[2])));
        assert_eq!(parse_sxxexx("s01e01e02"), Some(ep(Some(1), &[1, 2])));
        assert_eq!(parse_sxxexx("s01e01-e03"), Some(ep(Some(1), &[1, 2, 3])));
        assert_eq!(parse_sxxexx("s01e01-03"), Some(ep(Some(1), &[1, 2, 3])));
        assert_eq!(parse_sxxexx("s02"), Some(Tag::Season(2)));
        assert_eq!(parse_nxnn("1x06-07"), Some(ep(Some(1), &[6, 7])));
        assert_eq!(parse_nxnn("1x01x02"), Some(ep(Some(1), &[1, 2])));
        assert_eq!(parse_nxnn("3x01-3x02"), Some(ep(Some(3), &[1, 2])));
        assert_eq!(parse_nxnn("3x01-3"), Some(ep(Some(3), &[1, 2, 3])));
        assert_eq!(parse_nxnn("3x10-4x01"), Some(ep(Some(3), &[10])));
        assert_eq!(parse_sxxexx("s01e01-s01e02"), Some(ep(Some(1), &[1, 2])));
        assert_eq!(parse_sxxexx("s01e10-s02e01"), Some(ep(Some(1), &[10])));
        assert_eq!(parse_sxxexx("s01e03-e01"), None);
        assert_eq!(parse_sxxexx("steins"), None);
    }

    #[test]
    fn numbers() {
        let n = parse_num("01v2").unwrap();
        assert_eq!(n.version, Some(2));
        assert_eq!(n.values, vec![EpisodeNumber::whole(1)]);
        let n = parse_num("18.5").unwrap();
        assert_eq!(n.values[0].fraction, Some(5));
        assert_eq!(parse_num("01-03").unwrap().values.len(), 3);
        assert_eq!(parse_num("2019").unwrap().year_like, Some(2019));
        assert_eq!(parse_num("1085").unwrap().year_like, None);
        assert!(parse_num("9-1-1").is_none());
        assert!(parse_num("03-01").is_none());
    }

    #[test]
    fn glued_group_split() {
        let t = tags("Show.S01E05.1080p.x265-GROUP");
        assert_eq!(t.last(), Some(&Tag::Free));
        assert_eq!(t[t.len() - 2], Tag::VideoCodec);
    }

    #[test]
    fn weak_words_stay_in_titles() {
        assert_eq!(tags("Web of Lies 2010")[0], Tag::Free);
        assert_eq!(tags("Shogun.S01E01.1080p.WEB.h264")[3], Tag::Source);
    }

    #[test]
    fn phrases_and_two_token_patterns() {
        assert_eq!(tags("Movie Director's Cut 1080p")[1], Tag::Edition);
        assert_eq!(tags("Show Season 2 Episode 5")[1], Tag::Season(2));
        assert!(matches!(tags("Show 2nd Season - 01")[1], Tag::Season(2)));
        assert_eq!(tags("Movie Part 2 1080p")[1], Tag::Part(2));
        assert_eq!(tags("Movie Part Two")[1], Tag::Free);
    }
}
