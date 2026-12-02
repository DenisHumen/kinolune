// SPDX-License-Identifier: MPL-2.0
//! The AniDB title dump (`anime-titles.xml.gz`): every title of every
//! anime in every language, for the local title index (research 03 §4.3)
//! — so most anime are found without asking anyone.
//!
//! AniDB allows downloading it **at most once a day**. [`TitleDump`]
//! keeps the last copy in a directory together with the time of the last
//! attempt (successful or not) and refuses to download again before a day
//! has passed; [`TitleDump::load`] reads the copy offline.

use std::collections::BTreeMap;
use std::io::Read as _;
use std::path::{Path, PathBuf};
use std::time::Duration;

use quick_xml::Reader;
use quick_xml::events::Event;

use super::http::{AnidbTitle, push_ref};
use crate::http::{HttpRequest, HttpTransport};

/// Where AniDB publishes the dump.
pub const DEFAULT_URL: &str = "http://anidb.net/api/anime-titles.xml.gz";

/// Minimum time between two downloads.
pub const MIN_INTERVAL: Duration = Duration::from_secs(24 * 3600);

/// File of the last copy (gzip, as downloaded).
pub const FILE_NAME: &str = "anidb-anime-titles.xml.gz";

/// File with the Unix time of the last download attempt.
pub const STAMP_NAME: &str = "anidb-anime-titles.stamp";

/// All titles of one anime.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct AnimeTitles {
    /// Anime id.
    pub aid: u32,
    /// Titles in dump order.
    pub titles: Vec<AnidbTitle>,
}

/// Failures of the dump.
#[derive(Debug, thiserror::Error)]
pub enum TitleDumpError {
    /// The last attempt was less than a day ago.
    #[error("the AniDB title dump was asked less than a day ago")]
    TooSoon {
        /// When the next download is allowed, Unix seconds.
        next_unix: u64,
    },
    /// Network or HTTP failure.
    #[error("download: {0}")]
    Download(String),
    /// Bad gzip or XML.
    #[error("parse: {0}")]
    Parse(String),
    /// File system failure.
    #[error(transparent)]
    Io(#[from] std::io::Error),
}

/// The dump in a directory.
#[derive(Debug, Clone)]
pub struct TitleDump {
    dir: PathBuf,
    url: String,
}

impl TitleDump {
    /// The dump kept in `dir`.
    pub fn new(dir: impl Into<PathBuf>) -> Self {
        Self {
            dir: dir.into(),
            url: DEFAULT_URL.to_owned(),
        }
    }

    /// The same with another URL (tests).
    pub fn with_url(mut self, url: &str) -> Self {
        self.url = url.to_owned();
        self
    }

    fn file(&self) -> PathBuf {
        self.dir.join(FILE_NAME)
    }

    fn stamp(&self) -> PathBuf {
        self.dir.join(STAMP_NAME)
    }

    /// Unix time of the last download attempt.
    pub fn last_attempt(&self) -> Option<u64> {
        std::fs::read_to_string(self.stamp())
            .ok()?
            .trim()
            .parse()
            .ok()
    }

    /// `true` if a download is allowed at `now_unix`.
    pub fn may_download(&self, now_unix: u64) -> bool {
        self.last_attempt()
            .is_none_or(|t| now_unix.saturating_sub(t) >= MIN_INTERVAL.as_secs())
    }

    /// Downloads the dump if a day has passed since the last attempt,
    /// replaces the copy atomically and returns the number of anime.
    /// The attempt is recorded before the request, so a failure also
    /// waits a day.
    pub fn refresh(
        &self,
        transport: &dyn HttpTransport,
        now_unix: u64,
    ) -> Result<usize, TitleDumpError> {
        if let Some(t) = self.last_attempt()
            && now_unix.saturating_sub(t) < MIN_INTERVAL.as_secs()
        {
            return Err(TitleDumpError::TooSoon {
                next_unix: t + MIN_INTERVAL.as_secs(),
            });
        }
        std::fs::create_dir_all(&self.dir)?;
        std::fs::write(self.stamp(), now_unix.to_string())?;
        let (base, path) = split_url(&self.url);
        let response = transport
            .get_bytes(&HttpRequest {
                base,
                path,
                query: Vec::new(),
                headers: Vec::new(),
            })
            .map_err(|e| TitleDumpError::Download(e.0))?;
        if !(200..300).contains(&response.status) {
            return Err(TitleDumpError::Download(format!(
                "HTTP {}",
                response.status
            )));
        }
        let parsed = parse_gz(&response.body)?;
        if parsed.is_empty() {
            return Err(TitleDumpError::Parse("no anime in the dump".into()));
        }
        let tmp = self.dir.join(format!("{FILE_NAME}.tmp"));
        std::fs::write(&tmp, &response.body)?;
        std::fs::rename(&tmp, self.file())?;
        Ok(parsed.len())
    }

    /// The last downloaded copy; `None` before the first download.
    pub fn load(&self) -> Result<Option<Vec<AnimeTitles>>, TitleDumpError> {
        match std::fs::read(self.file()) {
            Ok(bytes) => parse_gz(&bytes).map(Some),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
            Err(e) => Err(e.into()),
        }
    }

    /// The directory of the copy.
    pub fn dir(&self) -> &Path {
        &self.dir
    }
}

fn split_url(url: &str) -> (String, String) {
    let after_scheme = url.find("://").map_or(0, |i| i + 3);
    match url[after_scheme..].find('/') {
        Some(i) => (
            url[..after_scheme + i].to_owned(),
            url[after_scheme + i..].to_owned(),
        ),
        None => (url.to_owned(), "/".to_owned()),
    }
}

/// Parses a gzip-compressed dump (or a plain one: AniDB's server sometimes
/// sends it decompressed).
pub fn parse_gz(bytes: &[u8]) -> Result<Vec<AnimeTitles>, TitleDumpError> {
    let xml = if bytes.starts_with(&[0x1f, 0x8b]) {
        let mut s = String::new();
        flate2::read::GzDecoder::new(bytes)
            .read_to_string(&mut s)
            .map_err(|e| TitleDumpError::Parse(e.to_string()))?;
        s
    } else {
        String::from_utf8(bytes.to_vec()).map_err(|e| TitleDumpError::Parse(e.to_string()))?
    };
    parse(&xml).map_err(TitleDumpError::Parse)
}

/// Parses `anime-titles.xml`.
pub fn parse(xml: &str) -> Result<Vec<AnimeTitles>, String> {
    let mut reader = Reader::from_str(xml);
    let mut out: BTreeMap<u32, AnimeTitles> = BTreeMap::new();
    let mut current: Option<AnimeTitles> = None;
    let mut title: Option<AnidbTitle> = None;
    loop {
        let ev = reader
            .read_event()
            .map_err(|e| format!("at byte {}: {e}", reader.buffer_position()))?;
        match ev {
            Event::Start(e) => match e.name().as_ref() {
                "anime" => {
                    let aid = super::http::attr_of(&e, "aid").and_then(|v| v.parse().ok());
                    current = aid.map(|aid| AnimeTitles {
                        aid,
                        titles: Vec::new(),
                    });
                }
                "title" if current.is_some() => {
                    title = Some(AnidbTitle {
                        lang: super::http::attr_of(&e, "xml:lang").unwrap_or_default(),
                        kind: super::http::attr_of(&e, "type").unwrap_or_default(),
                        text: String::new(),
                    });
                }
                _ => {}
            },
            Event::Text(t) => {
                if let Some(ti) = title.as_mut() {
                    ti.text.push_str(&t.xml10_content());
                }
            }
            Event::GeneralRef(r) => {
                if let Some(ti) = title.as_mut() {
                    push_ref(&mut ti.text, &r);
                }
            }
            Event::End(e) => match e.name().as_ref() {
                "title" => {
                    if let (Some(mut t), Some(c)) = (title.take(), current.as_mut()) {
                        t.text = t.text.trim().to_owned();
                        if !t.text.is_empty() {
                            c.titles.push(t);
                        }
                    }
                }
                "anime" => {
                    if let Some(c) = current.take() {
                        out.insert(c.aid, c);
                    }
                }
                _ => {}
            },
            Event::Eof => break,
            _ => {}
        }
    }
    Ok(out.into_values().collect())
}

#[cfg(test)]
mod tests {
    use super::*;

    const SAMPLE: &str = r#"<?xml version="1.0" encoding="UTF-8"?>
<animetitles>
<anime aid="17617">
<title xml:lang="x-jat" type="main">Sousou no Frieren</title>
<title xml:lang="en" type="official">Frieren: Beyond Journey&apos;s End</title>
<title xml:lang="ru" type="official">Провожающая в последний путь Фрирен</title>
</anime>
<anime aid="1"><title xml:lang="x-jat" type="main">Seikai no Monshou</title></anime>
</animetitles>"#;

    #[test]
    fn parses_titles() {
        let all = parse(SAMPLE).unwrap();
        assert_eq!(all.len(), 2);
        let f = all.iter().find(|a| a.aid == 17617).unwrap();
        assert_eq!(f.titles[1].text, "Frieren: Beyond Journey's End");
        assert_eq!(f.titles[2].lang, "ru");
    }

    #[test]
    fn urls_split() {
        assert_eq!(
            split_url("http://anidb.net/api/anime-titles.xml.gz"),
            ("http://anidb.net".into(), "/api/anime-titles.xml.gz".into())
        );
    }
}
