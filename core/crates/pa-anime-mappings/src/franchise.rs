// SPDX-License-Identifier: MPL-2.0
//! Franchises of anime (META-044): which entries of anime-offline-database
//! are parts of one story told under several titles («Toaru Majutsu no
//! Index», «Toaru Kagaku no Railgun», «Toaru Kagaku no Accelerator»).
//!
//! Upstream lists the related anime of an entry as links to the sites it
//! merges, without saying how they are related. Taken as they are, they tie
//! 5296 unrelated titles into one knot: a music video or a crossover is a
//! relation too. A link counts here only if several sites confirm it
//! (`docs/research/11-anime-franchises.md` has the measurements):
//!
//! - **same name**: two of AniDB, AniList and MyAnimeList list it, or one
//!   of them and four sites in all, and the titles begin with the same word
//!   (the same two words, if many titles begin with the first one: «Kidou
//!   Senshi Gundam» is not «Kidou Keisatsu Patlabor»);
//! - **other name**: all three and at least six sites in all («Bakemonogatari»
//!   and «Nisemonogatari»). Such links join small groups only
//!   ([`OTHER_NAME_CAP`]), so a crossover film does not make «Meitantei Conan»
//!   and «Lupin III» one franchise.
//!
//! Specials (recaps, commercials, music videos) take no part.

use std::collections::{BTreeMap, HashMap};
use std::hash::{DefaultHasher, Hash, Hasher};

use crate::offline_db::OfflineEntry;

/// Sites whose links are counted; the first three are the ones people edit
/// relations on. simkl.com and animecountdown.com share one database.
const SITES: [&str; 9] = [
    "anidb.net",
    "anilist.co",
    "myanimelist.net",
    "anime-planet.com",
    "animenewsnetwork.com",
    "anisearch.com",
    "kitsu.app",
    "livechart.me",
    "simkl.com",
];
const CORE: u16 = 0b111;

/// Most entries a group joined by links between different names may have.
pub const OTHER_NAME_CAP: usize = 12;
/// A first word more titles begin with than this says nothing by itself.
const COMMON_FIRST_WORD: usize = 60;

/// Words that are not the name of a title.
const STOP_WORDS: &[&str] = &[
    "the",
    "a",
    "an",
    "of",
    "no",
    "to",
    "wo",
    "ga",
    "ni",
    "wa",
    "de",
    "season",
    "movie",
    "ova",
    "ona",
    "special",
    "specials",
    "tv",
    "part",
    "episode",
    "gekijouban",
    "eiga",
    "film",
    "1st",
    "2nd",
    "3rd",
    "second",
    "third",
    "final",
    "in",
    "on",
];

fn site(url: &str) -> Option<u8> {
    let host = url.split('/').nth(2)?;
    let host = host.strip_prefix("www.").unwrap_or(host);
    SITES
        .iter()
        .position(|s| *s == host)
        .and_then(|i| u8::try_from(i).ok())
}

fn key(url: &str) -> u64 {
    let mut h = DefaultHasher::new();
    url.hash(&mut h);
    h.finish()
}

/// The links of the entries, collected while upstream is parsed. URLs are
/// kept as hashes: there are about 750 000 of them.
#[derive(Debug, Default)]
pub(crate) struct Links {
    owner: HashMap<u64, u32>,
    related: Vec<(u32, u64, u8)>,
}

impl Links {
    /// `url` is a page of entry `entry`.
    pub(crate) fn own(&mut self, entry: usize, url: &str) {
        if let (Some(_), Ok(entry)) = (site(url), u32::try_from(entry)) {
            self.owner.insert(key(url), entry);
        }
    }

    /// Entry `entry` lists `url` as related.
    pub(crate) fn relate(&mut self, entry: usize, url: &str) {
        if let (Some(site), Ok(entry)) = (site(url), u32::try_from(entry)) {
            self.related.push((entry, key(url), site));
        }
    }

    /// Pairs of entries with the sites that link them, as bits.
    fn pairs(&self) -> BTreeMap<(u32, u32), u16> {
        let mut pairs: BTreeMap<(u32, u32), u16> = BTreeMap::new();
        for &(from, url, site) in &self.related {
            if let Some(&to) = self.owner.get(&url)
                && to != from
            {
                *pairs.entry((from.min(to), from.max(to))).or_default() |= 1 << site;
            }
        }
        pairs
    }
}

fn words(title: &str) -> impl Iterator<Item = String> + '_ {
    title
        .split(|c: char| !c.is_ascii_alphanumeric())
        .filter(|w| !w.is_empty())
        .map(str::to_ascii_lowercase)
        .filter(|w| !STOP_WORDS.contains(&w.as_str()))
}

fn titles(e: &OfflineEntry) -> impl Iterator<Item = &String> {
    std::iter::once(&e.title).chain(&e.synonyms)
}

/// What the titles of `e` begin with.
fn names(e: &OfflineEntry, first_words: &HashMap<String, usize>) -> Vec<String> {
    let mut out = Vec::new();
    for t in titles(e) {
        let mut w = words(t);
        let Some(first) = w.next() else { continue };
        let common = first_words.get(&first).copied().unwrap_or(0) > COMMON_FIRST_WORD;
        let name = if first.len() >= 4 && !common {
            first
        } else if let Some(second) = w.next() {
            format!("{first} {second}")
        } else {
            continue;
        };
        if !out.contains(&name) {
            out.push(name);
        }
    }
    out
}

/// Disjoint sets with their sizes.
struct Groups {
    parent: Vec<usize>,
    size: Vec<usize>,
}

impl Groups {
    fn new(n: usize) -> Self {
        Self {
            parent: (0..n).collect(),
            size: vec![1; n],
        }
    }

    fn root(&mut self, mut x: usize) -> usize {
        while self.parent[x] != x {
            self.parent[x] = self.parent[self.parent[x]];
            x = self.parent[x];
        }
        x
    }

    fn join(&mut self, a: usize, b: usize, cap: usize) {
        let (a, b) = (self.root(a), self.root(b));
        if a != b && self.size[a] + self.size[b] <= cap {
            let (a, b) = (a.min(b), a.max(b));
            self.parent[b] = a;
            self.size[a] += self.size[b];
        }
    }
}

/// Whether `e` is a part of a story rather than an extra to it.
fn is_part(e: &OfflineEntry) -> bool {
    matches!(e.kind.as_str(), "TV" | "MOVIE" | "OVA" | "ONA")
}

/// Sets [`OfflineEntry::franchise`] of every entry that has company:
/// numbers from 1 in the order of `entries`, meaningful within one
/// database only.
pub(crate) fn assign(entries: &mut [OfflineEntry], links: &Links) {
    let mut first_words: HashMap<String, usize> = HashMap::new();
    for e in entries.iter() {
        let mut firsts: Vec<String> = titles(e).filter_map(|t| words(t).next()).collect();
        firsts.sort_unstable();
        firsts.dedup();
        for w in firsts {
            *first_words.entry(w).or_default() += 1;
        }
    }
    let names: Vec<Vec<String>> = entries.iter().map(|e| names(e, &first_words)).collect();
    let mut groups = Groups::new(entries.len());
    let mut other_name = Vec::new();
    for ((a, b), sites) in links.pairs() {
        let (a, b) = (a as usize, b as usize);
        if !is_part(&entries[a]) || !is_part(&entries[b]) {
            continue;
        }
        let (core, all) = ((sites & CORE).count_ones(), sites.count_ones());
        if names[a].iter().any(|n| names[b].contains(n)) {
            if core >= 2 || (core == 1 && all >= 4) {
                groups.join(a, b, usize::MAX);
            }
        } else if core == 3 && all >= 6 {
            other_name.push((a, b));
        }
    }
    for (a, b) in other_name {
        groups.join(a, b, OTHER_NAME_CAP);
    }
    let mut numbers: HashMap<usize, u32> = HashMap::new();
    for (i, entry) in entries.iter_mut().enumerate() {
        let root = groups.root(i);
        entry.franchise = (groups.size[root] > 1).then(|| {
            let next = u32::try_from(numbers.len()).unwrap_or(u32::MAX - 1) + 1;
            *numbers.entry(root).or_insert(next)
        });
    }
}
