// SPDX-License-Identifier: MPL-2.0
//! The Markdown subset of panel texts and the link check (TWI-037).
//!
//! Twitch renders panel descriptions as Markdown. We keep only what reads
//! well in the app and cannot surprise the viewer:
//!
//! - paragraphs (blank lines) and line breaks;
//! - bullet (`-`, `*`, `+`) and numbered (`1.`) lists, one level;
//! - `**bold**` and `__bold__`;
//! - links `[text](url)`, `<url>` and bare `http(s)://` URLs;
//! - headings `#`… become bold paragraphs, `---` rules are dropped;
//! - images `![alt](url)` and HTML tags are dropped; their text is kept
//!   where there is some (the alt text, the text between tags).
//!
//! Anything else (italics, code, tables, quotes) stays as plain text without
//! its markers where that is easy (`>`, backticks) or as typed.

/// A link the app may open: `http` or `https`, a real host, no user info.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SafeLink {
    /// The URL as written (trimmed).
    pub url: String,
    /// The host the browser will open, lower case, without `www.`: shown as
    /// «откроется в браузере · example.com».
    pub domain: String,
}

impl SafeLink {
    /// Most characters of a URL we accept.
    pub const MAX_LEN: usize = 2048;

    /// `Some` only for an `http`/`https` URL with a host made of letters,
    /// digits, `-` and `.` (at least one dot or `localhost` is refused), an
    /// optional port, and no user info, spaces or control characters.
    pub fn parse(raw: &str) -> Option<SafeLink> {
        let url = raw.trim();
        if url.is_empty() || url.len() > Self::MAX_LEN {
            return None;
        }
        if url.chars().any(|c| c.is_whitespace() || c.is_control()) {
            return None;
        }
        let lower = url.to_ascii_lowercase();
        let rest = if lower.starts_with("https://") {
            &url["https://".len()..]
        } else if lower.starts_with("http://") {
            &url["http://".len()..]
        } else {
            return None;
        };
        let authority_end = rest.find(['/', '?', '#', '\\']).unwrap_or(rest.len());
        let authority = &rest[..authority_end];
        if authority.contains('@') {
            return None;
        }
        let host = match authority.rsplit_once(':') {
            Some((host, port)) => {
                if port.is_empty() || port.len() > 5 || !port.bytes().all(|b| b.is_ascii_digit()) {
                    return None;
                }
                host
            }
            None => authority,
        };
        let host = host.trim_end_matches('.').to_lowercase();
        let labels_ok = host
            .split('.')
            .all(|l| !l.is_empty() && !l.starts_with('-') && !l.ends_with('-'));
        let chars_ok = host
            .chars()
            .all(|c| c.is_alphanumeric() || c == '-' || c == '.');
        if host.is_empty() || !host.contains('.') || !labels_ok || !chars_ok {
            return None;
        }
        let domain = host.strip_prefix("www.").unwrap_or(&host).to_owned();
        Some(SafeLink {
            url: url.to_owned(),
            domain,
        })
    }
}

/// A run of text in a paragraph or list item.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Inline {
    /// Plain text.
    Text {
        /// The text.
        text: String,
        /// Shown bold.
        bold: bool,
    },
    /// A link that passed [`SafeLink::parse`].
    Link {
        /// What the viewer reads (the URL itself for a bare link).
        text: String,
        /// Where it leads.
        link: SafeLink,
        /// Shown bold.
        bold: bool,
    },
    /// A line break inside the paragraph or item.
    Break,
}

/// A block of a panel text.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Block {
    /// A paragraph.
    Paragraph(Vec<Inline>),
    /// A list; `ordered` lists are numbered from 1.
    List {
        /// Numbered (`1.`) rather than bullets.
        ordered: bool,
        /// The items.
        items: Vec<Vec<Inline>>,
    },
}

impl Block {
    /// The links of the block, in order.
    pub fn links(&self) -> Vec<&SafeLink> {
        let runs: Vec<&Inline> = match self {
            Block::Paragraph(runs) => runs.iter().collect(),
            Block::List { items, .. } => items.iter().flatten().collect(),
        };
        runs.into_iter()
            .filter_map(|r| match r {
                Inline::Link { link, .. } => Some(link),
                _ => None,
            })
            .collect()
    }
}

/// Most characters of a panel text we parse (Twitch allows 1000).
const MAX_TEXT: usize = 10_000;

/// Parses a panel text into blocks (see the module docs).
pub fn parse_markdown(text: &str) -> Vec<Block> {
    let text = cut(text, MAX_TEXT)
        .replace("\r\n", "\n")
        .replace('\r', "\n");
    let text = strip_html(&text);
    let mut blocks = Vec::new();
    let mut para: Vec<String> = Vec::new();
    let mut list: Option<(bool, Vec<String>)> = None;

    fn flush_para(para: &mut Vec<String>, blocks: &mut Vec<Block>) {
        if para.is_empty() {
            return;
        }
        let runs = join_lines(para, false);
        para.clear();
        if !runs.is_empty() {
            blocks.push(Block::Paragraph(runs));
        }
    }
    fn flush_list(list: &mut Option<(bool, Vec<String>)>, blocks: &mut Vec<Block>) {
        if let Some((ordered, items)) = list.take() {
            let items: Vec<Vec<Inline>> = items
                .iter()
                .map(|i| parse_inline(i, false))
                .filter(|i| !i.is_empty())
                .collect();
            if !items.is_empty() {
                blocks.push(Block::List { ordered, items });
            }
        }
    }

    for raw in text.lines() {
        let line = raw.trim();
        if line.is_empty() {
            flush_para(&mut para, &mut blocks);
            flush_list(&mut list, &mut blocks);
            continue;
        }
        if is_rule(line) {
            flush_para(&mut para, &mut blocks);
            flush_list(&mut list, &mut blocks);
            continue;
        }
        if let Some(heading) = heading(line) {
            flush_para(&mut para, &mut blocks);
            flush_list(&mut list, &mut blocks);
            let runs = parse_inline(heading, true);
            if !runs.is_empty() {
                blocks.push(Block::Paragraph(runs));
            }
            continue;
        }
        if let Some((ordered, item)) = list_item(line) {
            flush_para(&mut para, &mut blocks);
            match &mut list {
                Some((o, items)) if *o == ordered => items.push(item.to_owned()),
                _ => {
                    flush_list(&mut list, &mut blocks);
                    list = Some((ordered, vec![item.to_owned()]));
                }
            }
            continue;
        }
        let line = line.strip_prefix('>').map_or(line, str::trim_start);
        if let Some((_, items)) = &mut list {
            // A wrapped line continues the last item.
            if let Some(last) = items.last_mut() {
                last.push(' ');
                last.push_str(line);
                continue;
            }
        }
        para.push(line.to_owned());
    }
    flush_para(&mut para, &mut blocks);
    flush_list(&mut list, &mut blocks);
    blocks
}

/// The channel description from Helix (plain text, not Markdown) with its
/// bare URLs made clickable: one paragraph per line group.
pub fn description_blocks(text: &str) -> Vec<Block> {
    let text = cut(text, MAX_TEXT).replace("\r\n", "\n");
    text.split("\n\n")
        .filter_map(|p| {
            let lines: Vec<String> = p
                .lines()
                .map(str::trim)
                .filter(|l| !l.is_empty())
                .map(str::to_owned)
                .collect();
            let runs = join_lines(&lines, true);
            (!runs.is_empty()).then_some(Block::Paragraph(runs))
        })
        .collect()
}

fn join_lines(lines: &[String], plain: bool) -> Vec<Inline> {
    let mut runs = Vec::new();
    for (i, line) in lines.iter().enumerate() {
        if i > 0 {
            runs.push(Inline::Break);
        }
        if plain {
            runs.extend(autolink(line, false));
        } else {
            runs.extend(parse_inline(line, false));
        }
    }
    merge_text(runs)
}

fn cut(text: &str, max: usize) -> &str {
    if text.len() <= max {
        return text;
    }
    let mut end = max;
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    &text[..end]
}

fn is_rule(line: &str) -> bool {
    let c: String = line.chars().filter(|c| !c.is_whitespace()).collect();
    c.len() >= 3
        && (c.chars().all(|ch| ch == '-')
            || c.chars().all(|ch| ch == '*')
            || c.chars().all(|ch| ch == '_')
            || c.chars().all(|ch| ch == '='))
}

fn heading(line: &str) -> Option<&str> {
    let hashes = line.chars().take_while(|&c| c == '#').count();
    if (1..=6).contains(&hashes) {
        let rest = &line[hashes..];
        if rest.starts_with(' ') {
            return Some(rest.trim().trim_end_matches('#').trim_end());
        }
    }
    None
}

fn list_item(line: &str) -> Option<(bool, &str)> {
    for marker in ["- ", "* ", "+ ", "• "] {
        if let Some(rest) = line.strip_prefix(marker) {
            return Some((false, rest.trim()));
        }
    }
    let digits = line.chars().take_while(char::is_ascii_digit).count();
    if (1..=3).contains(&digits) {
        let rest = &line[digits..];
        if let Some(rest) = rest.strip_prefix(". ").or_else(|| rest.strip_prefix(") ")) {
            return Some((true, rest.trim()));
        }
    }
    None
}

/// Removes HTML tags (`<b>`, `<br>`, `<a href=…>`), keeping the text
/// between them; `<https://…>` autolinks stay.
fn strip_html(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut rest = text;
    while let Some(start) = rest.find('<') {
        out.push_str(&rest[..start]);
        let after = &rest[start + 1..];
        let Some(end) = after.find('>') else {
            out.push_str(&rest[start..]);
            return out;
        };
        let inner = &after[..end];
        let lower = inner.to_ascii_lowercase();
        let is_tag = inner
            .trim_start_matches('/')
            .chars()
            .next()
            .is_some_and(|c| c.is_ascii_alphabetic() || c == '!')
            && !lower.starts_with("http://")
            && !lower.starts_with("https://");
        if is_tag {
            if lower.starts_with("br")
                || lower.starts_with("/p")
                || lower.starts_with("p ")
                || lower == "p"
            {
                out.push('\n');
            }
        } else {
            out.push('<');
            out.push_str(inner);
            out.push('>');
        }
        rest = &after[end + 1..];
    }
    out.push_str(rest);
    out
}

/// Parses one line: `**bold**`, `[text](url)`, `![alt](url)`, `<url>` and
/// bare URLs.
fn parse_inline(line: &str, bold_all: bool) -> Vec<Inline> {
    let mut runs = Vec::new();
    let mut bold = false;
    let mut buf = String::new();
    let chars: Vec<(usize, char)> = line.char_indices().collect();
    let mut i = 0;
    let flush = |buf: &mut String, runs: &mut Vec<Inline>, bold: bool| {
        if !buf.is_empty() {
            runs.extend(autolink(buf, bold));
            buf.clear();
        }
    };
    while i < chars.len() {
        let (at, c) = chars[i];
        let rest = &line[at..];
        if rest.starts_with("**") || rest.starts_with("__") {
            flush(&mut buf, &mut runs, bold || bold_all);
            bold = !bold;
            i += 2;
            continue;
        }
        if c == '`' {
            i += 1;
            continue;
        }
        let image = rest.starts_with("![");
        if (c == '[' || image)
            && let Some((label, url, used)) = bracket_link(&rest[usize::from(image)..])
        {
            flush(&mut buf, &mut runs, bold || bold_all);
            let skip = used + usize::from(image);
            if image {
                if !label.trim().is_empty() {
                    runs.push(Inline::Text {
                        text: label.trim().to_owned(),
                        bold: bold || bold_all,
                    });
                }
            } else {
                let label = label.replace("**", "").replace("__", "");
                let label = label.trim();
                match SafeLink::parse(url) {
                    Some(link) => runs.push(Inline::Link {
                        text: if label.is_empty() {
                            link.url.clone()
                        } else {
                            label.to_owned()
                        },
                        link,
                        bold: bold || bold_all,
                    }),
                    // A bad link keeps its words, not its target.
                    None if !label.is_empty() => runs.push(Inline::Text {
                        text: label.to_owned(),
                        bold: bold || bold_all,
                    }),
                    None => {}
                }
            }
            let end = at + skip;
            while i < chars.len() && chars[i].0 < end {
                i += 1;
            }
            continue;
        }
        if c == '<'
            && let Some(close) = rest.find('>')
            && let Some(link) = SafeLink::parse(&rest[1..close])
        {
            flush(&mut buf, &mut runs, bold || bold_all);
            runs.push(Inline::Link {
                text: link.url.clone(),
                link,
                bold: bold || bold_all,
            });
            let end = at + close + 1;
            while i < chars.len() && chars[i].0 < end {
                i += 1;
            }
            continue;
        }
        buf.push(c);
        i += 1;
    }
    flush(&mut buf, &mut runs, bold || bold_all);
    merge_text(runs)
}

/// `[label](url)` at the start of `text`: `(label, url, bytes used)`.
fn bracket_link(text: &str) -> Option<(&str, &str, usize)> {
    let text = text.strip_prefix('[')?;
    let close = text.find("](")?;
    let label = &text[..close];
    if label.contains('\n') {
        return None;
    }
    let after = &text[close + 2..];
    // The target may hold balanced parentheses (`…/Foo_(bar)`).
    let mut depth = 0usize;
    let end = after.char_indices().find_map(|(i, c)| match c {
        '(' => {
            depth += 1;
            None
        }
        ')' if depth == 0 => Some(i),
        ')' => {
            depth -= 1;
            None
        }
        _ => None,
    })?;
    let target = after[..end].trim();
    // `[x](url "title")`: drop the title.
    let url = target.split_whitespace().next().unwrap_or("");
    Some((label, url, 1 + close + 2 + end + 1))
}

/// Splits plain text into text and bare-URL links.
fn autolink(text: &str, bold: bool) -> Vec<Inline> {
    let mut runs = Vec::new();
    let mut rest = text;
    loop {
        let lower = rest.to_ascii_lowercase();
        let found = [lower.find("https://"), lower.find("http://")]
            .into_iter()
            .flatten()
            .min();
        let Some(start) = found else { break };
        let tail = &rest[start..];
        let mut end = tail
            .find(|c: char| c.is_whitespace() || matches!(c, '<' | '>' | '"' | '\''))
            .unwrap_or(tail.len());
        // Trailing punctuation belongs to the sentence.
        while end > 0 {
            let last = tail[..end].chars().next_back().unwrap_or(' ');
            let unbalanced =
                last == ')' && tail[..end].matches('(').count() < tail[..end].matches(')').count();
            if matches!(last, '.' | ',' | ';' | ':' | '!' | '?') || unbalanced {
                end -= last.len_utf8();
            } else {
                break;
            }
        }
        let candidate = &tail[..end];
        if start > 0 {
            runs.push(Inline::Text {
                text: rest[..start].to_owned(),
                bold,
            });
        }
        match SafeLink::parse(candidate) {
            Some(link) => runs.push(Inline::Link {
                text: candidate.to_owned(),
                link,
                bold,
            }),
            None => runs.push(Inline::Text {
                text: candidate.to_owned(),
                bold,
            }),
        }
        rest = &tail[end.max(1).min(tail.len())..];
        if end == 0 {
            // Not a URL after all: keep the scheme as text and go on.
            runs.push(Inline::Text {
                text: tail[..1].to_owned(),
                bold,
            });
        }
    }
    if !rest.is_empty() {
        runs.push(Inline::Text {
            text: rest.to_owned(),
            bold,
        });
    }
    runs
}

/// Joins neighbouring text runs of the same weight and drops empty and
/// leading/trailing whitespace-only runs.
fn merge_text(runs: Vec<Inline>) -> Vec<Inline> {
    let mut out: Vec<Inline> = Vec::with_capacity(runs.len());
    for run in runs {
        match (out.last_mut(), run) {
            (_, Inline::Text { text, .. }) if text.is_empty() => {}
            (
                Some(Inline::Text {
                    text: prev,
                    bold: pb,
                }),
                Inline::Text { text, bold },
            ) if *pb == bold => prev.push_str(&text),
            (_, run) => out.push(run),
        }
    }
    if let Some(Inline::Text { text, .. }) = out.first_mut() {
        *text = text.trim_start().to_owned();
    }
    if let Some(Inline::Text { text, .. }) = out.last_mut() {
        *text = text.trim_end().to_owned();
    }
    out.retain(|r| !matches!(r, Inline::Text { text, .. } if text.is_empty()));
    while matches!(out.last(), Some(Inline::Break)) {
        out.pop();
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn text(t: &str) -> Inline {
        Inline::Text {
            text: t.into(),
            bold: false,
        }
    }

    fn bold(t: &str) -> Inline {
        Inline::Text {
            text: t.into(),
            bold: true,
        }
    }

    fn link(t: &str, url: &str) -> Inline {
        Inline::Link {
            text: t.into(),
            link: SafeLink::parse(url).unwrap(),
            bold: false,
        }
    }

    #[test]
    fn only_http_and_https_with_a_real_host() {
        let ok = SafeLink::parse("https://WWW.Example.com/shop?x=1").unwrap();
        assert_eq!(ok.domain, "example.com");
        assert_eq!(
            SafeLink::parse("http://shop.example.org:8080/")
                .unwrap()
                .domain,
            "shop.example.org"
        );
        for bad in [
            "javascript:alert(1)",
            "data:text/html,hi",
            "file:///etc/passwd",
            "ftp://example.com",
            "mailto:me@example.com",
            "https://twitch.tv@evil.example/",
            "https://user:pw@example.com",
            "https://localhost/",
            "https://",
            "https://exa mple.com",
            "https:///path",
            "https://-bad.example",
            "https://example.com:99999999/",
            "//example.com",
            "example.com",
        ] {
            assert_eq!(SafeLink::parse(bad), None, "{bad}");
        }
    }

    #[test]
    fn idn_hosts_keep_their_letters() {
        assert_eq!(
            SafeLink::parse("https://пример.укр/").unwrap().domain,
            "пример.укр"
        );
    }

    #[test]
    fn links_bold_and_lists() {
        let blocks = parse_markdown(
            "**Support me** on [my shop](https://shop.example.com)!\n\n- one\n- [two](https://two.example.com \"t\")\n\n1. first\n2. second",
        );
        assert_eq!(
            blocks,
            vec![
                Block::Paragraph(vec![
                    bold("Support me"),
                    text(" on "),
                    link("my shop", "https://shop.example.com"),
                    text("!"),
                ]),
                Block::List {
                    ordered: false,
                    items: vec![
                        vec![text("one")],
                        vec![link("two", "https://two.example.com")]
                    ],
                },
                Block::List {
                    ordered: true,
                    items: vec![vec![text("first")], vec![text("second")]],
                },
            ]
        );
    }

    #[test]
    fn bad_links_keep_words_only() {
        assert_eq!(
            parse_markdown("[click](javascript:alert(1)) and [x](ftp://a.example)"),
            vec![Block::Paragraph(vec![text("click and x")])]
        );
        assert_eq!(
            parse_markdown("[free](https://twitch.tv@evil.example)"),
            vec![Block::Paragraph(vec![text("free")])]
        );
    }

    #[test]
    fn bare_urls_become_links_without_trailing_punctuation() {
        assert_eq!(
            parse_markdown(
                "Discord: https://discord.example.gg/abc. Twitter (https://x.example.com/me)"
            ),
            vec![Block::Paragraph(vec![
                text("Discord: "),
                link(
                    "https://discord.example.gg/abc",
                    "https://discord.example.gg/abc"
                ),
                text(". Twitter ("),
                link("https://x.example.com/me", "https://x.example.com/me"),
                text(")"),
            ])]
        );
    }

    #[test]
    fn html_images_headings_and_rules_are_cleaned() {
        assert_eq!(
            parse_markdown(
                "# Rules\n---\n<b>Be nice</b><br>![logo](https://img.example.com/a.png) <script>x</script>"
            ),
            vec![
                Block::Paragraph(vec![bold("Rules")]),
                Block::Paragraph(vec![text("Be nice"), Inline::Break, text("logo x")]),
            ]
        );
    }

    #[test]
    fn angle_autolinks_and_line_breaks() {
        assert_eq!(
            parse_markdown("Shop:\n<https://shop.example.com>"),
            vec![Block::Paragraph(vec![
                text("Shop:"),
                Inline::Break,
                link("https://shop.example.com", "https://shop.example.com"),
            ])]
        );
    }

    #[test]
    fn description_is_plain_text_with_links() {
        assert_eq!(
            description_blocks("Hi! **not bold** https://example.com\nline two\n\nsecond"),
            vec![
                Block::Paragraph(vec![
                    text("Hi! **not bold** "),
                    link("https://example.com", "https://example.com"),
                    Inline::Break,
                    text("line two"),
                ]),
                Block::Paragraph(vec![text("second")]),
            ]
        );
    }

    #[test]
    fn huge_text_is_cut_on_a_char_boundary() {
        let text = "я".repeat(MAX_TEXT);
        let blocks = parse_markdown(&text);
        assert_eq!(blocks.len(), 1);
    }

    #[test]
    fn empty_and_whitespace_give_nothing() {
        assert!(parse_markdown("").is_empty());
        assert!(parse_markdown("  \n\n ---\n").is_empty());
        assert!(description_blocks("\n\n").is_empty());
    }
}
