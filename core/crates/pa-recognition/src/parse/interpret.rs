// SPDX-License-Identifier: MPL-2.0
//! From classified tokens to N-best [`ParsedName`] hypotheses.
//!
//! Classification leaves only a few genuinely ambiguous tokens: a bare
//! number (`- 05`: episode, absolute or part of the title) and year-like
//! numbers (`1917`: title or year). Each becomes an *ambiguity point* with
//! weighted options; hypotheses are the combinations of options, weighted by
//! the product of option weights.

use std::borrow::Cow;

use super::classify::{Classified, NumTok, Tag};
use super::lexicon;
use super::token::Bracket;
use super::types::{EpisodeKind, EpisodeNumber, ExtraKind, MediaHint, ParsedName};

/// Role chosen for an ambiguous number.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Role {
    Title,
    Episode,
    Absolute,
    Year,
    /// `117` → season 1, episode 17 (scene releases without a marker).
    SeasonEpisode,
}

impl Role {
    fn reason(self) -> &'static str {
        match self {
            Role::Title => "title",
            Role::Episode => "episode",
            Role::Absolute => "absolute",
            Role::Year => "year",
            Role::SeasonEpisode => "season_episode",
        }
    }
}

/// One ambiguous token and its weighted roles.
#[derive(Debug, Clone)]
pub(crate) struct Point {
    pub token: usize,
    pub options: Vec<(Role, f32)>,
}

/// Context that changes weights (from folders).
#[derive(Debug, Clone, Copy, Default)]
pub(crate) struct Context {
    /// A season is known from a folder.
    pub season_known: bool,
}

/// Result of the analysis of one name.
#[derive(Debug, Clone)]
pub(crate) struct Analysis {
    pub toks: Vec<Classified>,
    pub brackets: Vec<Bracket>,
    pub points: Vec<Point>,
    /// Bracket index of the leading release-group bracket.
    pub group_bracket: Option<usize>,
    pub group: Option<String>,
    pub crc_or_fansub: bool,
    /// A leading number that is the episode (`01 - Title`): the title starts after it.
    pub leading_episode: Option<usize>,
    /// The name as parsed.
    pub name: String,
}

fn num(t: &Classified) -> Option<&NumTok> {
    match &t.tag {
        Tag::Num(n) => Some(n),
        _ => None,
    }
}

fn plain(t: &Classified) -> bool {
    t.tok.bracket.is_none()
}

/// `(500) Days of Summer`: the name starts with a number in parentheses that
/// is too big and too plain to be an episode (`(01) Pilot`, `(001) Pilot`).
fn number_opens_title(toks: &[Classified], brackets: &[Bracket]) -> bool {
    let (Some(b), Some(t)) = (brackets.first(), toks.first()) else {
        return false;
    };
    let digits = &t.tok.text;
    b.open == '('
        && b.tokens == (0..1)
        && matches!(t.tag, Tag::Num(_))
        && digits.len() == 3
        && !digits.starts_with('0')
        && digits.bytes().all(|c| c.is_ascii_digit())
}

/// Finds the release group and the ambiguity points.
pub(crate) fn analyze(
    name: &str,
    mut toks: Vec<Classified>,
    brackets: Vec<Bracket>,
    ctx: Context,
) -> Analysis {
    let inner_text = |b: &Bracket| name[b.inner.clone()].trim().to_string();
    // Tags that never occur inside a release-group bracket.
    let hard = |t: &Classified| {
        matches!(
            t.tag,
            Tag::Num(_)
                | Tag::Year(_)
                | Tag::Resolution
                | Tag::VideoCodec
                | Tag::AudioCodec
                | Tag::Crc(_)
                | Tag::SeasonEp { .. }
                | Tag::Season(_)
                | Tag::Kind(..)
                | Tag::Date(_)
                | Tag::Part(_)
                | Tag::Edition
                | Tag::Version(_)
        )
    };
    // --- Release group -------------------------------------------------
    let mut group = None;
    let mut group_bracket = None;
    if let Some(b0) = brackets.first()
        && b0.inner.start == b0.open.len_utf8()
        && !b0.tokens.is_empty()
        && toks.first().is_some_and(|t| t.tok.bracket == Some(0))
        && (!toks[b0.tokens.clone()].iter().any(hard)
            || (!name[b0.inner.clone()].contains([' ', '_'])
                && toks[b0.tokens.clone()]
                    .iter()
                    .all(|t| matches!(t.tag, Tag::Free | Tag::Num(_)))
                && toks[b0.tokens.clone()].iter().any(|t| t.tag == Tag::Free)))
        && toks[b0.tokens.clone()]
            .iter()
            .any(|t| matches!(t.tag, Tag::Free | Tag::Group | Tag::Dub))
        && b0.tokens.len() <= 6
    {
        // Leading `[Group]`: everything in it (`[SubsPlus+]` → `SubsPlus`).
        group = Some(inner_text(b0).trim_end_matches(['+', '.']).to_owned());
        group_bracket = Some(0);
        for t in &mut toks[b0.tokens.clone()] {
            if t.tag != Tag::Consumed {
                t.tag = Tag::Group;
            }
        }
    }
    let first_marker = toks.iter().position(|t| {
        plain(t)
            && (t.tag.is_release_info()
                || t.tag.is_episode_marker()
                || matches!(t.tag, Tag::Season(_)))
    });
    if group.is_none() {
        // `x264-GROUP` glued after a release token: the last plain token,
        // not counting trailing `CD1`/`Part 2` markers and repost tails
        // (`.eng`, `-sample`, `.nzb`). The position decides, so a flag word
        // there (`-iNTERNAL`) is the group too.
        let last_plain = toks.iter().rposition(|t| {
            plain(t)
                && !matches!(t.tag, Tag::Part(_) | Tag::Consumed)
                && !is_tail_junk(&t.tok.text)
                && t.tok.text.chars().any(char::is_alphanumeric)
                && !(matches!(t.tag, Tag::Lang(_) | Tag::Extra(ExtraKind::Sample))
                    && !t.tok.glued_hyphen)
        });
        let after_info = |k: usize| first_marker.is_some_and(|f| k > f);
        if let Some(k) = last_plain {
            let t = &toks[k];
            let prev = (0..k).rev().find(|&j| toks[j].tag != Tag::Consumed);
            let prev_info = prev.is_some_and(|j| {
                toks[j].tag.is_release_info()
                    && toks[j].tag != Tag::Group
                    // `[720p,HDTV,x264,DTS]-FlexGet`, `[MKV,AC3,5.1].Ehhhh`
                    && (plain(&toks[j]) || t.tok.dash_before || k + 1 == toks.len())
            });
            let by = prev.is_some_and(|j| toks[j].tok.text.eq_ignore_ascii_case("by"));
            let name = strip_tail_junk(&t.display);
            let take = if t.tok.glued_hyphen
                && matches!(t.tag, Tag::Free | Tag::Group | Tag::Other | Tag::Source)
            {
                true
            } else if t.tag == Tag::Free && (after_info(k) || prev_info) && !name.is_empty() {
                // `Etc-Group` after release info; `- Group` or a lone
                // word right after the last release token (`x264 Group`);
                // `DLMux by Group`.
                (t.tok.text.contains('-') && prev_info)
                    || (prev_info && t.tok.text.chars().any(char::is_alphabetic))
                    || by
            } else {
                false
            };
            if take && !name.is_empty() {
                // A tracker tag glued after it (`LOL[ettv]`) is not part of
                // the group: the project keeps the group alone.
                group = Some(name);
                toks[k].tag = Tag::Group;
            }
        }
    }
    if group.is_none() {
        // `(1080p AMZN WEB-DL x265 LION)`: the last word of a closing bracket
        // of release info.
        if let Some((bi, b)) = brackets.iter().enumerate().next_back()
            && Some(bi) != group_bracket
            && b.tokens.end == toks.len()
            && b.tokens.len() >= 3
        {
            let last = b.tokens.end - 1;
            let t = &toks[last];
            let infos = toks[b.tokens.start..last]
                .iter()
                .filter(|t| t.tag.is_release_info())
                .count();
            if t.tag == Tag::Free
                && t.tok.text.chars().any(char::is_alphabetic)
                && toks[last - 1].tag.is_release_info()
                && infos >= 2
            {
                group = Some(t.display.clone());
                toks[last].tag = Tag::Group;
            }
        }
    }
    if group.is_none() {
        // A known group in any bracket: `[HorribleSubs][WEBRip]`.
        if let Some(t) = toks
            .iter_mut()
            .find(|t| t.tag == Tag::Group && t.tok.bracket.is_some())
        {
            group = Some(t.display.clone());
        }
    }
    if group.is_none() {
        // A known group word after the first marker.
        if let Some(k) = toks
            .iter()
            .enumerate()
            .position(|(k, t)| t.tag == Tag::Group && first_marker.is_some_and(|f| k > f))
        {
            group = Some(toks[k].display.clone());
        }
    }
    if group.is_none() {
        // A trailing bracket of free words after release info: `[YTS]`.
        if let Some((bi, b)) = brackets.iter().enumerate().next_back()
            && Some(bi) != group_bracket
            && b.tokens.start > 0
            && !b.tokens.is_empty()
            && b.tokens.len() <= 2
            && toks[..b.tokens.start].iter().any(|t| {
                t.tag.is_release_info()
                    || t.tag.is_episode_marker()
                    || matches!(t.tag, Tag::Year(_))
            })
            && toks[b.tokens.clone()]
                .iter()
                .all(|t| matches!(t.tag, Tag::Free | Tag::Group))
            && b.tokens.end == toks.len()
        {
            group = Some(inner_text(b));
            for t in &mut toks[b.tokens.clone()] {
                t.tag = Tag::Group;
            }
        }
    }
    // Known group words in plain text that did not become *the* group are title words.
    for (k, t) in toks.iter_mut().enumerate() {
        if t.tag == Tag::Group && plain(t) && !first_marker.is_some_and(|f| k > f) {
            t.tag = Tag::Free;
        }
    }

    let crc_or_fansub = group_bracket.is_some()
        || toks
            .iter()
            .any(|t| t.tok.text.to_lowercase().contains("fansub"))
        || toks.iter().any(|t| matches!(t.tag, Tag::Crc(_)))
        || group.as_deref().is_some_and(|g| {
            lexicon::lookup(&g.to_lowercase()).is_some_and(|e| e.lex == lexicon::Lex::Group)
        });

    // --- Ambiguity points ----------------------------------------------
    let mut points = Vec::new();
    let explicit_ep = toks.iter().any(|t| t.tag.is_episode_marker());
    let has_season = ctx.season_known || toks.iter().any(|t| matches!(t.tag, Tag::Season(_)));
    let has_kind = toks.iter().any(|t| matches!(t.tag, Tag::Kind(_, None)));
    let strong_year = toks.iter().any(|t| matches!(t.tag, Tag::Year(_)));
    let plain_idx: Vec<usize> = (0..toks.len()).filter(|&k| plain(&toks[k])).collect();
    let first_plain = plain_idx.first().copied();
    let has_free_words = plain_idx.iter().any(|&k| toks[k].tag == Tag::Free);
    let is_end_of_title = |k: usize| {
        // Next non-consumed token is a bracket, release info, marker or end.
        let next = (k + 1..toks.len()).find(|&j| toks[j].tag != Tag::Consumed);
        match next {
            None => true,
            Some(j) => {
                let t = &toks[j];
                !plain(t)
                    || t.tok.dash_before
                    || t.tag.is_release_info()
                    || matches!(t.tag, Tag::Kind(..) | Tag::Version(_) | Tag::Part(_))
            }
        }
    };

    // Year: the last year-like number that is not the first token.
    let year_tok = if strong_year {
        None
    } else {
        plain_idx.iter().copied().rfind(|&k| {
            num(&toks[k]).is_some_and(|n| n.year_like.is_some()) && Some(k) != first_plain
        })
    };
    if let Some(k) = year_tok {
        let followed_by_release = (k + 1..toks.len())
            .find(|&j| toks[j].tag != Tag::Consumed)
            .is_some_and(|j| {
                !plain(&toks[j])
                    || toks[j].tag.is_release_info()
                    || toks[j].tag.is_episode_marker()
                    || matches!(toks[j].tag, Tag::Part(_))
            });
        let w = if followed_by_release { 0.93 } else { 0.8 };
        points.push(Point {
            token: k,
            options: vec![(Role::Year, w), (Role::Title, 1.0 - w)],
        });
    }
    // Leading year-like number with nothing else to be the year.
    if let Some(k) = first_plain
        && year_tok.is_none()
        && !strong_year
        && num(&toks[k]).is_some_and(|n| n.year_like.is_some())
    {
        let more_title = plain_idx
            .iter()
            .any(|&j| j > k && matches!(toks[j].tag, Tag::Free));
        if !explicit_ep {
            let w = if more_title { 0.9 } else { 0.6 };
            points.push(Point {
                token: k,
                options: vec![(Role::Title, w), (Role::Year, 1.0 - w)],
            });
        } else if more_title
            && next_real_tok(&toks, k).is_some_and(|j| toks[j].tag == Tag::Free && plain(&toks[j]))
        {
            // `1923.Foo.S01E01`: a year before the words of the title.
            points.push(Point {
                token: k,
                options: vec![(Role::Year, 0.6), (Role::Title, 0.4)],
            });
        }
    }

    let next_real = |k: usize| (k + 1..toks.len()).find(|&j| toks[j].tag != Tag::Consumed);
    // The next token is release info (`Show.13.HDTV`), not the end.
    let followed_by_info = |k: usize| {
        next_real(k).is_some_and(|j| {
            plain(&toks[j]) && toks[j].tag.is_release_info() && toks[j].tag != Tag::Group
        }) || next_real(k).is_some_and(|j| !plain(&toks[j]) && toks[j].tag.is_release_info())
    };
    let tv_source = toks.iter().any(|t| {
        t.tag == Tag::Source
            && matches!(
                t.tok.text.to_ascii_lowercase().as_str(),
                "hdtv" | "pdtv" | "sdtv" | "dsr" | "dsrip" | "hdtvrip" | "tvrip" | "dvb" | "ahdtv"
            )
    });
    let mut leading_episode = None;

    // `Show - 313-315 - s16e03-05`: a 3-digit number next to an explicit
    // marker is the absolute number.
    if explicit_ep {
        for &k in &plain_idx {
            let Some(n) = num(&toks[k]) else { continue };
            if n.year_like.is_some() || n.values[0].number < 100 || n.values[0].fraction.is_some() {
                continue;
            }
            let prev = (0..k).rev().find(|&j| toks[j].tag != Tag::Consumed);
            let next = next_real_tok(&toks, k);
            let near = |j: Option<usize>| {
                j.is_some_and(|j| {
                    matches!(
                        toks[j].tag,
                        Tag::SeasonEp {
                            season: Some(_),
                            ..
                        }
                    )
                })
            };
            // `The 100 S03E05` keeps a plain number before the marker.
            if near(prev) || (near(next) && (n.range || toks[k].tok.dash_before)) {
                points.push(Point {
                    token: k,
                    options: vec![(Role::Absolute, 0.8), (Role::Title, 0.2)],
                });
                break;
            }
        }
    }

    // Episode number.
    if !explicit_ep {
        let candidate = |k: usize| {
            num(&toks[k]).is_some_and(|n| {
                n.year_like.is_none() && Some(k) != year_tok && n.values[0].number < 100_000
            })
        };
        let after_dash = plain_idx
            .iter()
            .copied()
            .rfind(|&k| candidate(k) && toks[k].tok.dash_before);
        let in_bracket = || {
            brackets.iter().enumerate().find_map(|(bi, b)| {
                (Some(bi) != group_bracket
                    && b.tokens.len() == 1
                    && candidate(b.tokens.start)
                    && !(bi == 0 && number_opens_title(&toks, &brackets)))
                .then_some(b.tokens.start)
            })
        };
        let at_title_end = || {
            plain_idx.iter().copied().rfind(|&k| {
                candidate(k) && (Some(k) != first_plain || !has_free_words) && is_end_of_title(k)
            })
        };
        // `[AniDUB] 86 [01]`: when the only plain number is the whole title,
        // the lone bracketed number is the episode.
        let numeric_title_only = !has_free_words
            && plain_idx
                .iter()
                .all(|&j| !candidate(j) || Some(j) == first_plain);
        // `14 of 21`, `5 de 12`: a number with its total is the episode.
        let of_total = plain_idx.iter().copied().find(|&k| {
            candidate(k)
                && toks.get(k + 1).is_some_and(|t| {
                    t.tag == Tag::Consumed
                        && matches!(
                            t.tok.text.to_lowercase().as_str(),
                            "of" | "из" | "de" | "di" | "van" | "din" | "von"
                        )
                })
        });
        // `Neverwhere.05.Down.Street`: a zero-padded number between title
        // words and an episode title.
        let padded_mid = || {
            plain_idx.iter().copied().find(|&k| {
                candidate(k)
                    && Some(k) != first_plain
                    && num(&toks[k]).is_some_and(|n| n.digits == 2 && !n.range)
                    && toks[k].tok.text.starts_with('0')
                    && !toks[k].tok.dash_before
                    && (0..k)
                        .rev()
                        .find(|&j| toks[j].tag != Tag::Consumed)
                        .is_some_and(|j| toks[j].tag == Tag::Free)
                    && next_real_tok(&toks, k).is_some_and(|j| {
                        plain(&toks[j]) && toks[j].tag == Tag::Free && !toks[j].tok.dash_before
                    })
            })
        };
        let (cand, style) = match (of_total, after_dash) {
            (Some(k), _) => (Some(k), 3),
            (None, Some(k)) => (Some(k), 0),
            (None, None) => match in_bracket() {
                Some(k)
                    if plain_idx.is_empty()
                        || !plain_idx.iter().any(|&j| candidate(j))
                        || numeric_title_only =>
                {
                    (Some(k), 1)
                }
                _ => match at_title_end() {
                    Some(k) => (Some(k), 2),
                    None => match year_tok.and_then(|y| next_real_tok(&toks, y)).filter(|&j| {
                        plain(&toks[j])
                            && candidate(j)
                            && num(&toks[j]).is_some_and(|n| n.digits == 3 && !n.range)
                    }) {
                        Some(j) => (Some(j), 2),
                        None => (padded_mid(), 4),
                    },
                },
            },
        };
        // `01 - Title`, `003. Title - Name`, `[Group] 06 Title`: a leading
        // number before the words is the episode when nothing else is.
        let leading = first_plain.filter(|&k| {
            cand.is_none_or(|c| c == k)
                && num(&toks[k]).is_some_and(|n| {
                    n.year_like.is_none()
                        && n.digits <= 3
                        && n.version.is_none()
                        && n.values[0].fraction.is_none()
                })
                && plain_idx.iter().any(|&j| j > k && toks[j].tag == Tag::Free)
                && {
                    let text = &toks[k].tok.text;
                    let padded = text.starts_with('0') && text.len() >= 2;
                    let dotted = text.ends_with('.');
                    let dash_next = next_real(k).is_some_and(|j| toks[j].tok.dash_before);
                    (dotted && padded)
                        || (dash_next && (padded || group_bracket.is_some()))
                        || (group_bracket.is_some() && padded)
                }
        });
        if let Some(k) = leading {
            leading_episode = Some(k);
            points.push(Point {
                token: k,
                options: vec![(Role::Episode, 0.75), (Role::Title, 0.25)],
            });
        }
        let cand = if leading.is_some() { None } else { cand };
        if let Some(k) = cand {
            let n = num(&toks[k]).expect("candidate is a number");
            let big = n.digits >= 3 || n.values[0].number >= 100;
            let structured = n.range || n.version.is_some() || n.values[0].fraction.is_some();
            let movie_like = style == 2 && (strong_year || year_tok.is_some());
            // `86 - NCOP`: a number right before a dash-delimited kind or
            // episode marker names the work, the marker is the episode.
            let before_dash_marker = style == 2
                && (k + 1..toks.len())
                    .find(|&j| toks[j].tag != Tag::Consumed)
                    .is_some_and(|j| {
                        toks[j].tok.dash_before
                            && matches!(toks[j].tag, Tag::Kind(..) | Tag::SeasonEp { .. })
                    });
            // `Blade Runner 2049`: a 4-digit number ending a title without
            // fansub signs is part of the title.
            // `07` is padded, a lone `0` (`Jujutsu Kaisen 0`) is not.
            let padded = toks[k].tok.text.starts_with('0') && n.digits >= 2;
            let title_number = style == 2 && n.digits == 4 && !crc_or_fansub && !n.range && !padded;
            // `Show.Name.117.HDTV`, `FooBar.0307.PDTV`: scene releases write
            // season and episode as one number.
            let see = style == 2
                && !crc_or_fansub
                && !toks[k].tok.dash_before
                && !n.range
                && n.version.is_none()
                && n.values[0].fraction.is_none()
                && ((n.digits == 3 && !padded)
                    || (n.digits == 4 && padded)
                    // `the.simpsons.2401.hdtv`
                    || (n.digits == 4 && tv_source && n.year_like.is_none() && followed_by_info(k)))
                && (1..=30).contains(&(n.values[0].number / 100))
                && Some(k) != first_plain
                // `Agent 327 (2017)`: a number before the year is the title.
                && !toks[k + 1..]
                    .iter()
                    .any(|t| matches!(t.tag, Tag::Year(_)) || num(t).is_some_and(|n| n.year_like.is_some()));
            if see && !has_season && !has_kind {
                let w = if followed_by_info(k) {
                    [0.62, 0.20, 0.08, 0.10]
                } else {
                    [0.45, 0.35, 0.08, 0.12]
                };
                points.push(Point {
                    token: k,
                    options: vec![
                        (Role::SeasonEpisode, w[0]),
                        (Role::Absolute, w[1]),
                        (Role::Episode, w[2]),
                        (Role::Title, w[3]),
                    ],
                });
                return Analysis {
                    toks,
                    brackets,
                    points,
                    group_bracket,
                    group,
                    crc_or_fansub,
                    leading_episode,
                    name: name.to_owned(),
                };
            }
            let mut w = if style == 3 {
                [0.90, 0.05, 0.05]
            } else if style == 4 {
                [0.60, 0.05, 0.35]
            } else if before_dash_marker {
                [0.08, 0.02, 0.90]
            } else if title_number && !has_season && !has_kind {
                [0.10, 0.10, 0.80]
            } else if has_season || has_kind {
                [0.86, 0.04, 0.10]
            } else if movie_like {
                [0.12, 0.03, 0.85]
            } else if big {
                [0.22, 0.70, 0.08]
            } else if style == 0 || style == 1 {
                [0.70, 0.20, 0.10]
            } else if crc_or_fansub {
                [0.60, 0.15, 0.25]
            } else if strong_year || year_tok.is_some() {
                [0.12, 0.03, 0.85]
            } else if followed_by_info(k)
                && (padded || n.values[0].number >= 10)
                && Some(k) != first_plain
            {
                // `Test.13.HDTV`, `FooBar.07.PDTV`: a sequel number is a
                // single digit without a zero.
                [0.62, 0.08, 0.30]
            } else if padded && n.digits == 2 && Some(k) != first_plain {
                [0.55, 0.10, 0.35]
            } else {
                [0.40, 0.15, 0.45]
            };
            if structured {
                w[2] = 0.0;
            }
            if n.values[0].fraction.is_some() {
                w = [0.95, 0.05, 0.0];
            }
            let options = [
                (Role::Episode, w[0]),
                (Role::Absolute, w[1]),
                (Role::Title, w[2]),
            ]
            .into_iter()
            .filter(|&(_, w)| w > 0.0)
            .collect();
            points.push(Point { token: k, options });
        }
    }

    Analysis {
        toks,
        brackets,
        points,
        group_bracket,
        group,
        crc_or_fansub,
        leading_episode,
        name: name.to_owned(),
    }
}

fn next_real_tok(toks: &[Classified], k: usize) -> Option<usize> {
    (k + 1..toks.len()).find(|&j| toks[j].tag != Tag::Consumed)
}

/// Repost and indexer tails after a release group (`-xpost`, `.sample`,
/// `.nzb`), never part of it.
const TAIL_JUNK: &[&str] = &[
    "xpost",
    "postbot",
    "asrequested",
    "obfuscated",
    "scrambled",
    "sample",
    "proof",
    "repost",
    "rp",
    "nzb",
    "rar",
    "zip",
    "7z",
    "par2",
    "sfv",
    "nfo",
    "eng",
    "hebsubs",
];

fn is_tail_junk(text: &str) -> bool {
    let l = text.to_lowercase();
    TAIL_JUNK.contains(&l.as_str())
        || matches!(
            l.as_str(),
            "english" | "french" | "german" | "spanish" | "italian"
        )
}

/// `PLUTONiUM-AsRequested` → `PLUTONiUM`, `edhd-sample` → `edhd`.
fn strip_tail_junk(name: &str) -> String {
    let mut s = name;
    while let Some((head, tail)) = s.rsplit_once('-') {
        if head.is_empty() || !is_tail_junk(tail) {
            break;
        }
        s = head;
    }
    s.to_owned()
}

/// A title piece: text and whether a dash delimiter precedes it.
type Piece<'a> = (Cow<'a, str>, bool);

fn piece(t: &Classified) -> Piece<'_> {
    (Cow::Borrowed(t.tok.text.as_str()), t.tok.dash_before)
}

/// `Simpsons, The` → `The Simpsons`: a library-sorted title.
fn article_first(title: &str) -> String {
    for art in ["The", "A", "An", "Les", "Le", "La", "Der", "Die", "Das"] {
        for sep in [", ", ","] {
            let suffix = format!("{sep}{art}");
            if let Some(head) = title.strip_suffix(suffix.as_str())
                && !head.trim().is_empty()
            {
                return format!("{art} {}", head.trim());
            }
        }
    }
    title.to_owned()
}

/// `S H I E L D` → `S.H.I.E.L.D.` when the name writes the letters with
/// dots (`S.H.I.E.L.D.S01E06`); a dot after the last letter stays.
fn restore_acronyms(title: &str, name: &str) -> String {
    let words: Vec<&str> = title.split(' ').collect();
    // The last letter may still have its dot (`D O A.` of `D.O.A. (1950)`).
    let letter = |w: &str| w.strip_suffix('.').unwrap_or(w).to_owned();
    let single = |w: &str| {
        let l = letter(w);
        l.chars().count() == 1 && l.chars().all(char::is_uppercase)
    };
    let mut out: Vec<String> = Vec::with_capacity(words.len());
    let mut i = 0;
    while i < words.len() {
        let mut j = i;
        while j < words.len() && single(words[j]) {
            j += 1;
        }
        if j - i >= 2 {
            let letters: Vec<String> = words[i..j].iter().map(|w| letter(w)).collect();
            let dotted = letters.join(".");
            if let Some(pos) = name.find(&dotted) {
                let mut w = dotted.clone();
                if name[pos + dotted.len()..].starts_with('.') {
                    w.push('.');
                }
                out.push(w);
                i = j;
                continue;
            }
        }
        out.push(words[i].to_owned());
        i += 1;
    }
    out.join(" ")
}

/// Latin and Cyrillic letters of a title: `(latin, cyrillic)`.
fn scripts(s: &str) -> (bool, bool) {
    (
        s.chars().any(|c| c.is_ascii_alphabetic()),
        s.chars().any(|c| matches!(c, '\u{0400}'..='\u{04FF}')),
    )
}

/// The title in another script written in its own bracket next to the
/// main one (`12 Monkeys [Двенадцать обезьян] (1995)`, META-033): an
/// alternative title, a search title of its own, not part of the main one.
fn other_script_titles(a: &Analysis, title: Option<&str>) -> Vec<String> {
    let Some(title) = title else {
        return Vec::new();
    };
    let main = scripts(title);
    let mut out = Vec::new();
    for (bi, b) in a.brackets.iter().enumerate() {
        if Some(bi) == a.group_bracket || b.tokens.is_empty() {
            continue;
        }
        let ts = &a.toks[b.tokens.clone()];
        if !ts.iter().all(|t| t.tag == Tag::Free) {
            continue;
        }
        let text = join_title(&ts.iter().map(piece).collect::<Vec<_>>());
        let alt = scripts(&text);
        let other = match main {
            (true, false) => alt == (false, true),
            (false, true) => alt == (true, false),
            _ => false,
        };
        if other && text != title && !out.contains(&text) {
            out.push(text);
        }
    }
    out
}

fn join_title(parts: &[Piece<'_>]) -> String {
    let mut s = String::new();
    for (i, (text, dash)) in parts.iter().enumerate() {
        if i > 0 {
            s.push_str(if *dash { " - " } else { " " });
        }
        s.push_str(text);
    }
    s.trim_matches(|c: char| c.is_whitespace() || matches!(c, '-' | ',' | ':' | '–' | '—'))
        .trim_start_matches(['.', ' '])
        .to_string()
}

/// Tokens that stay in the title although they carry a tag, with their text.
///
/// - Season, part and kind qualifiers between the title and a dash-delimited
///   episode marker: `Title 2nd Season - 05`, `Title OVA - 02`,
///   `Title Part 2 - NCED`. This is the anime convention: AniDB and fansub
///   groups name later seasons this way, so the qualifier is part of the
///   work's name. The season, part and kind fields are still filled.
/// - A year in parentheses in the same place: `Hunter x Hunter (2011) - 26`.
/// - A parenthesized phrase of plain words inside a title run:
///   `You Are (Not) Alone`, and a big number in front of it:
///   `(500) Days of Summer`. `(01) Pilot` and `(001) Pilot` are episodes.
///
/// The flag is `true` for qualifiers (the title without them becomes an
/// alternative title) and `false` for phrases that are just title words.
fn title_qualifiers(a: &Analysis, marker: &dyn Fn(usize) -> bool) -> Vec<Option<(String, bool)>> {
    let toks = &a.toks;
    let mut keep: Vec<Option<(String, bool)>> = vec![None; toks.len()];
    // `S2` and `TV-2` are release markers, `2nd Season` / `Season 2` are names.
    let short_season = |t: &Classified| {
        let l = t.tok.text.to_lowercase();
        l.starts_with("tv")
            || l.starts_with("тв")
            || l.strip_prefix('s')
                .is_some_and(|d| !d.is_empty() && d.bytes().all(|b| b.is_ascii_digit()))
    };
    let paren = |k: usize| {
        toks[k]
            .tok
            .bracket
            .map(|b| &a.brackets[b])
            .filter(|b| b.open == '(')
    };
    // Qualifiers before ` - <marker>`.
    if let Some(m) = (0..toks.len()).find(|&k| toks[k].tok.dash_before && marker(k)) {
        let mut k = m;
        let mut quals = Vec::new();
        let mut words = false;
        while k > 0 {
            k -= 1;
            let t = &toks[k];
            let qual = match &t.tag {
                Tag::Season(_) => plain(t) && !short_season(t),
                Tag::Part(_) | Tag::Kind(_, None) => plain(t),
                // `Hunter x Hunter (2011) - 26` names the entry; before
                // `- S06E01` the year is just the year.
                Tag::Year(_) => {
                    paren(k).is_some_and(|b| b.tokens.len() == 1)
                        && !matches!(
                            toks[m].tag,
                            Tag::SeasonEp {
                                season: Some(_),
                                ..
                            }
                        )
                }
                Tag::Consumed => true,
                _ => false,
            };
            if qual {
                quals.push(k);
                continue;
            }
            words = plain(t) && matches!(t.tag, Tag::Free | Tag::Num(_)) && !marker(k);
            break;
        }
        if words && quals.iter().any(|&q| toks[q].tag != Tag::Consumed) {
            for q in quals {
                let text = match toks[q].tag {
                    Tag::Year(y) => format!("({y})"),
                    _ => toks[q].tok.text.clone(),
                };
                keep[q] = Some((text, true));
            }
        }
    }
    // `(Not)` between title words.
    for (bi, b) in a.brackets.iter().enumerate() {
        if b.open != '(' || b.tokens.is_empty() || Some(bi) == a.group_bracket {
            continue;
        }
        let (s, e) = (b.tokens.start, b.tokens.end);
        let inner_words = e - s <= 3
            && toks[s..e].iter().all(|t| {
                t.tag == Tag::Free && t.tok.text.chars().all(|c| c.is_alphabetic() || c == '\'')
            });
        let inner_number = bi == 0 && number_opens_title(toks, &a.brackets);
        let before = s > 0 && plain(&toks[s - 1]) && toks[s - 1].tag == Tag::Free;
        let after = toks
            .get(e)
            .is_some_and(|t| plain(t) && t.tag == Tag::Free && !t.tok.dash_before);
        if after && (inner_number || (inner_words && before)) {
            for (k, slot) in keep.iter_mut().enumerate().take(e).skip(s) {
                let mut text = toks[k].tok.text.clone();
                if k == s {
                    text.insert(0, '(');
                }
                if k + 1 == e {
                    text.push(')');
                }
                *slot = Some((text, false));
            }
        }
    }
    keep
}

/// Builds one hypothesis for a choice of roles (`choice[i]` indexes `points[i].options`).
pub(crate) fn build(a: &Analysis, choice: &[usize]) -> (ParsedName, Vec<String>) {
    let toks = &a.toks;
    let mut roles: Vec<Option<Role>> = vec![None; toks.len()];
    let mut reasons = Vec::new();
    for (p, &c) in a.points.iter().zip(choice) {
        let role = p.options[c].0;
        roles[p.token] = Some(role);
        reasons.push(format!(
            "number {}:{}",
            toks[p.token].tok.text,
            role.reason()
        ));
    }
    if let Some(k) = a.leading_episode
        && roles[k] == Some(Role::Episode)
    {
        reasons.push("episode:leading".into());
    }
    let mut out = ParsedName::default();

    let titlish = |k: usize| -> bool {
        match &toks[k].tag {
            Tag::Free => true,
            Tag::Num(_) => matches!(roles[k], None | Some(Role::Title)),
            _ => false,
        }
    };
    let marker = |k: usize| -> bool {
        toks[k].tag.is_episode_marker()
            || matches!(
                roles[k],
                Some(Role::Episode | Role::Absolute | Role::SeasonEpisode)
            )
            || matches!(toks[k].tag, Tag::Season(_) | Tag::Kind(..))
    };

    let keep = title_qualifiers(a, &marker);

    // Title runs over plain tokens.
    let mut titles: Vec<Vec<Piece<'_>>> = Vec::new();
    let mut episode_title: Vec<Piece<'_>> = Vec::new();
    let mut state = 0; // 0: looking for title, 1: in title, 2: title done
    let mut seen_marker_before_title = false;
    let mut after_marker = false;
    let mut in_ep_title = false;
    // Title without its qualifiers: `Title` for `Title 2nd Season`.
    let mut base_title: Option<String> = None;
    #[allow(clippy::needless_range_loop)] // `k` also indexes `roles`
    for k in 0..toks.len() {
        let t = &toks[k];
        if let Some((text, qualifier)) = &keep[k] {
            // Kept in the title (`2nd Season`, `(2011)`, `(Not)`).
            if state == 0 && !qualifier && !seen_marker_before_title {
                // `(500) Days of Summer`.
                state = 1;
                titles.push(vec![(Cow::Owned(text.clone()), false)]);
            } else if state == 1 {
                let title = titles.last_mut().expect("title started");
                if *qualifier && base_title.is_none() {
                    base_title = Some(join_title(title));
                }
                title.push((Cow::Owned(text.clone()), t.tok.dash_before));
            }
            continue;
        }
        if t.tag == Tag::Consumed {
            continue;
        }
        if !plain(t) {
            if state == 1 {
                state = 2;
            }
            in_ep_title = false;
            continue;
        }
        if titlish(k) {
            match state {
                0 if !seen_marker_before_title => {
                    state = 1;
                    titles.push(vec![piece(t)]);
                }
                1 if a.leading_episode.is_some() && t.tok.dash_before => {
                    // `003. Title - Episode Name`.
                    state = 2;
                    after_marker = true;
                    in_ep_title = true;
                    episode_title.push(piece(t));
                }
                1 => {
                    if t.tok.slash_before {
                        titles.push(vec![piece(t)]);
                    } else {
                        titles.last_mut().expect("title started").push(piece(t));
                    }
                }
                _ => {
                    if after_marker && (episode_title.is_empty() || in_ep_title) {
                        in_ep_title = true;
                        episode_title.push(piece(t));
                    }
                }
            }
        } else {
            if state == 0 && marker(k) && a.leading_episode != Some(k) {
                seen_marker_before_title = true;
            }
            if state == 1 {
                state = 2;
            }
            in_ep_title = false;
            after_marker = marker(k);
            if after_marker {
                episode_title.clear();
            }
        }
    }
    // Title in its own bracket: `[Group][Title][05]`.
    if titles.is_empty() && !seen_marker_before_title {
        for (bi, b) in a.brackets.iter().enumerate() {
            if Some(bi) == a.group_bracket || b.tokens.is_empty() {
                continue;
            }
            let ts = &toks[b.tokens.clone()];
            if ts
                .iter()
                .all(|t| matches!(t.tag, Tag::Free | Tag::Consumed))
                && ts
                    .iter()
                    .any(|t| t.tag == Tag::Free && t.tok.text.chars().any(char::is_alphabetic))
            {
                titles.push(ts.iter().map(piece).collect());
                reasons.push("title:bracket".into());
                break;
            }
        }
    }
    let mut titles = titles
        .into_iter()
        .map(|p| join_title(&p))
        .filter(|s| !s.is_empty());
    out.title = titles
        .next()
        .map(|t| restore_acronyms(&t, &a.name))
        .map(|t| article_first(&t));
    let other_script = other_script_titles(a, out.title.as_deref());
    out.alt_titles = base_title
        .filter(|b| !b.is_empty() && out.title.as_ref() != Some(b))
        .into_iter()
        .chain(titles)
        .chain(other_script)
        .collect();
    if !episode_title.is_empty() {
        let s = join_title(&episode_title);
        if !s.is_empty() {
            out.episode_title = Some(s);
        }
    }

    // Tags.
    let mut langs: Vec<String> = Vec::new();
    let mut dub_seen = false;
    // Episodes came with their season in one marker (`S01E101`).
    let mut eps_with_season = false;
    for (k, t) in toks.iter().enumerate() {
        let first = |slot: &mut Option<String>| {
            if slot.is_none() {
                *slot = Some(t.display.clone());
            }
        };
        match &t.tag {
            Tag::Num(n) => match roles[k] {
                Some(Role::Episode) => {
                    out.episodes.extend(n.values.iter().copied());
                    out.version = out.version.or(n.version);
                }
                Some(Role::Absolute) => {
                    out.absolute.extend(n.values.iter().copied());
                    out.version = out.version.or(n.version);
                }
                Some(Role::Year) => out.year = out.year.or(n.year_like),
                Some(Role::SeasonEpisode) => {
                    let v = n.values[0].number;
                    out.season = out.season.or(Some(v / 100));
                    out.episodes.push(EpisodeNumber::whole(v % 100));
                }
                _ => {}
            },
            Tag::Year(y) => out.year = out.year.or(Some(*y)),
            Tag::SeasonEp {
                season,
                episodes,
                version,
            } => {
                if out.season.is_none() {
                    out.season = *season;
                }
                if out.episodes.is_empty() {
                    out.episodes.extend(episodes.iter().copied());
                    eps_with_season |= season.is_some();
                } else if (season.is_none()
                    && t.covers.len() == 1
                    && t.tok.text.to_ascii_lowercase().starts_with('e'))
                    || (season.is_some() && *season == out.season)
                {
                    // `S01E02.S01E03`, `1x02 - 1x03`, `S01E00 & S01E01`.
                    for e in episodes {
                        if !out.episodes.contains(e) {
                            out.episodes.push(*e);
                        }
                    }
                }
                out.version = out.version.or(*version);
            }
            Tag::Season(s) => {
                if out.season.is_none() && out.seasons.is_empty() {
                    out.seasons = t.seasons.clone();
                }
                out.season = out.season.or(Some(*s));
            }
            Tag::Kind(kind, n) => {
                if out.episode_kind.is_none() {
                    out.episode_kind = Some(*kind);
                }
                if let Some(n) = n
                    && out.episodes.is_empty()
                {
                    out.episodes.push(*n);
                }
                match kind {
                    EpisodeKind::Ncop => out.extra = out.extra.or(Some(ExtraKind::Opening)),
                    EpisodeKind::Nced => out.extra = out.extra.or(Some(ExtraKind::Ending)),
                    _ => {}
                }
            }
            Tag::Part(p) => out.part = out.part.or(Some(*p)),
            Tag::Date(d) => out.date = out.date.or(Some(*d)),
            Tag::Resolution => first(&mut out.resolution),
            Tag::Source => first(&mut out.source),
            Tag::VideoCodec => first(&mut out.video_codec),
            Tag::AudioCodec => first(&mut out.audio_codec),
            Tag::Hdr => first(&mut out.hdr),
            Tag::Edition => first(&mut out.edition),
            Tag::Lang(l) => {
                if l.is_empty() {
                    push_unique(&mut out.other, "MULTI".into());
                } else {
                    push_unique(&mut langs, (*l).to_string());
                }
            }
            Tag::Other => push_unique(&mut out.other, t.display.to_uppercase()),
            Tag::Extra(e) => out.extra = out.extra.or(Some(*e)),
            Tag::Crc(c) => out.crc32 = out.crc32.clone().or(Some(c.clone())),
            Tag::Version(v) => out.version = out.version.or(Some(*v)),
            Tag::Dub => {
                if out.dub_studio.is_none() {
                    out.dub_studio = Some(t.display.clone());
                }
                dub_seen = true;
            }
            Tag::Group if t.tok.bracket.is_some() && t.tok.bracket == a.group_bracket => {
                // Dub studio as release group: `[AniLibria]`.
                let l = t.display.to_lowercase();
                if lexicon::is_dub_studio(&l) || lexicon::is_dub_studio(l.trim_end_matches(".tv")) {
                    if out.dub_studio.is_none() {
                        out.dub_studio = a.group.clone();
                    }
                    dub_seen = true;
                }
            }
            Tag::Free | Tag::Group | Tag::Consumed => {}
        }
    }
    // `Pawn.Stars.S2014E18`: a season numbered by year is also the year.
    if out.year.is_none()
        && let Some(sn) = out.season.filter(|s| (1900..=2039).contains(s))
    {
        out.year = Some(sn as u16);
    }
    // `2160p 4K UHD 10bit BluRay`: a Blu-ray source written apart from its
    // UHD mark is a UHD Blu-ray.
    if let Some(src) = &out.source {
        let l = src.to_ascii_lowercase();
        let blu = matches!(
            l.as_str(),
            "bluray" | "blu-ray" | "bdrip" | "brrip" | "bdremux" | "remux"
        );
        let uhd = toks.iter().any(|t| {
            matches!(
                t.tok.text.to_ascii_lowercase().as_str(),
                "uhd" | "ultrahd" | "4k" | "4kuhd" | "2160p"
            )
        });
        if blu && uhd {
            out.source = Some(format!("UHD {src}"));
        } else if l == "uhd"
            && let Some(b) = toks.iter().find(|t| {
                t.tag == Tag::Source
                    && matches!(
                        t.tok.text.to_ascii_lowercase().as_str(),
                        "bluray" | "blu-ray" | "bdrip" | "brrip" | "bdremux"
                    )
            })
        {
            out.source = Some(format!("UHD {}", b.tok.text));
        }
    }
    // `Temporada 4 … Cap.408`: an episode number that starts with the
    // season written elsewhere is season × 100 + episode.
    if let Some(s) = out.season
        && s > 0
        && !eps_with_season
        && !out.episodes.is_empty()
        && out.episodes.iter().all(|e| {
            e.fraction.is_none()
                && e.number >= 100
                && e.number / 100 == s
                && !e.number.is_multiple_of(100)
        })
    {
        for e in &mut out.episodes {
            e.number %= 100;
        }
    }
    if dub_seen {
        push_unique(&mut langs, "rus".into());
    }
    out.languages = langs;
    out.release_group = a.group.clone();

    out.anime_hint = a.crc_or_fansub
        || roles
            .iter()
            .any(|r| matches!(r, Some(Role::Episode | Role::Absolute)))
            && a.leading_episode.is_none()
            && a.toks.iter().any(|t| t.tok.dash_before)
        || matches!(
            out.episode_kind,
            Some(EpisodeKind::Ncop | EpisodeKind::Nced | EpisodeKind::Ova | EpisodeKind::Ona)
        )
        || out.title.as_deref().is_some_and(|t| t.chars().any(is_cjk));
    out.media = media_hint(&out);
    (out, reasons)
}

pub(crate) fn media_hint(p: &ParsedName) -> MediaHint {
    if p.extra.is_some() {
        MediaHint::Extra
    } else if p.season.is_some()
        || !p.episodes.is_empty()
        || !p.absolute.is_empty()
        || p.date.is_some()
        || p.episode_kind.is_some()
    {
        MediaHint::Episode
    } else if p.year.is_some() || p.disc.is_some() || p.part.is_some() {
        MediaHint::Movie
    } else {
        MediaHint::Unknown
    }
}

fn is_cjk(c: char) -> bool {
    matches!(c as u32, 0x3040..=0x30FF | 0x4E00..=0x9FFF | 0xAC00..=0xD7AF)
}

fn push_unique(v: &mut Vec<String>, s: String) {
    if !v.contains(&s) {
        v.push(s);
    }
}

/// Enumerates all choices (cartesian product of point options) with weights.
pub(crate) fn choices(points: &[Point]) -> Vec<(Vec<usize>, f32)> {
    let mut out = vec![(Vec::new(), 1.0f32)];
    for p in points {
        let mut next = Vec::with_capacity(out.len() * p.options.len());
        for (c, w) in &out {
            for (i, &(_, ow)) in p.options.iter().enumerate() {
                let mut c2 = c.clone();
                c2.push(i);
                next.push((c2, w * ow));
            }
        }
        out = next;
    }
    out
}

/// Episode numbers helper for tests.
#[allow(dead_code)]
pub(crate) fn eps(v: &[u32]) -> Vec<EpisodeNumber> {
    v.iter().copied().map(EpisodeNumber::whole).collect()
}
