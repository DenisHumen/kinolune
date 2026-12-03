// SPDX-License-Identifier: MPL-2.0
//! Ranking our recognition candidates for a file (the request of META-020).
//!
//! The model sees the [`NameClue`] of the file and at most
//! [`MAX_CANDIDATES`] of our own candidates, numbered. It answers which one
//! fits, with a confidence. The answer is a [`RankHint`]: one more feature
//! for the scorer, never the final decision, and never a title the model
//! made up (only an index into our list).

use crate::{AiRequest, AiTask, NameClue};

/// At most this many candidates go into one request.
pub const MAX_CANDIDATES: usize = 10;

const SYSTEM: &str = "You match a media file name to one of the numbered candidates. \
Use only the file name, its folders and the candidate list. \
Answer with JSON only: {\"pick\": N, \"confidence\": C}, \
where N is the candidate number, or 0 if none fits, and C is from 0 to 1.";

/// One of our candidates, as the model sees it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Candidate {
    /// Title from our metadata.
    pub title: String,
    /// Release year, if known.
    pub year: Option<u16>,
    /// `movie`, `series`, `episode`… if known.
    pub kind: Option<String>,
}

impl Candidate {
    /// A candidate with a title only.
    pub fn new(title: &str) -> Self {
        Self {
            title: title.trim().to_owned(),
            year: None,
            kind: None,
        }
    }

    /// With the release year.
    pub fn year(mut self, year: u16) -> Self {
        self.year = Some(year);
        self
    }

    /// With the kind of item.
    pub fn kind(mut self, kind: &str) -> Self {
        self.kind = Some(kind.to_owned());
        self
    }

    fn line(&self, number: usize) -> String {
        let mut line = format!("{number}. {}", self.title.replace(['\n', '\r'], " "));
        if let Some(year) = self.year {
            line.push_str(&format!(" ({year})"));
        }
        if let Some(kind) = &self.kind {
            line.push_str(&format!(" [{kind}]"));
        }
        line
    }
}

/// The request for `clue` and the first [`MAX_CANDIDATES`] of
/// `candidates`; `None` without candidates.
pub fn rank_request(clue: NameClue, candidates: &[Candidate]) -> Option<AiRequest> {
    if candidates.is_empty() {
        return None;
    }
    let mut request = AiRequest::new(AiTask::RankCandidates, SYSTEM)
        .text("File:")
        .clue(clue)
        .text("Candidates:")
        .max_tokens(64);
    for (i, c) in candidates.iter().take(MAX_CANDIDATES).enumerate() {
        request = request.text(&c.line(i + 1));
    }
    Some(request)
}

/// What the model said: a feature for the scorer.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct RankHint {
    /// Index into the candidates sent (0-based); `None` when the model
    /// said none fits.
    pub pick: Option<usize>,
    /// The model's confidence, 0..=1.
    pub confidence: f32,
}

/// Reads the answer to a [`rank_request`] with `sent` candidates; `None`
/// when it is not the JSON asked for or names a candidate we did not send.
pub fn parse_rank_reply(reply: &str, sent: usize) -> Option<RankHint> {
    let start = reply.find('{')?;
    let end = reply.rfind('}')?;
    let json: serde_json::Value = serde_json::from_str(reply.get(start..=end)?).ok()?;
    let pick = json.get("pick")?.as_u64()?;
    let confidence = json
        .get("confidence")
        .and_then(serde_json::Value::as_f64)
        .unwrap_or(0.0)
        .clamp(0.0, 1.0) as f32;
    let sent = sent.min(MAX_CANDIDATES) as u64;
    match pick {
        0 => Some(RankHint {
            pick: None,
            confidence,
        }),
        n if n <= sent => Some(RankHint {
            pick: Some(n as usize - 1),
            confidence,
        }),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn clue() -> NameClue {
        NameClue::from_path("/srv/media/Movies/Heat.1995.1080p.mkv", 1).unwrap()
    }

    #[test]
    fn request_numbers_at_most_ten_candidates() {
        let candidates: Vec<Candidate> = (0..15)
            .map(|i| {
                Candidate::new(&format!("Heat {i}"))
                    .year(1995)
                    .kind("movie")
            })
            .collect();
        let request = rank_request(clue(), &candidates).unwrap();
        let text = request.user_text();
        assert!(text.contains("Movies/Heat.1995.1080p.mkv"), "{text}");
        assert!(text.contains("1. Heat 0 (1995) [movie]"), "{text}");
        assert!(text.contains("10. Heat 9"), "{text}");
        assert!(!text.contains("11."), "{text}");
        assert!(!text.contains("/srv"), "{text}");
        assert!(!request.has_path());
        assert_eq!(request.task(), AiTask::RankCandidates);
        assert!(rank_request(clue(), &[]).is_none());
    }

    #[test]
    fn reply_is_an_index_into_our_list() {
        assert_eq!(
            parse_rank_reply("{\"pick\": 2, \"confidence\": 0.8}", 3),
            Some(RankHint {
                pick: Some(1),
                confidence: 0.8
            })
        );
        assert_eq!(
            parse_rank_reply("Sure! ```json\n{\"pick\":0,\"confidence\":0.4}\n```", 3),
            Some(RankHint {
                pick: None,
                confidence: 0.4
            })
        );
        assert_eq!(
            parse_rank_reply("{\"pick\": 1, \"confidence\": 7}", 1)
                .unwrap()
                .confidence,
            1.0
        );
        assert_eq!(parse_rank_reply("{\"pick\": 4}", 3), None);
        assert_eq!(parse_rank_reply("{\"pick\": 11}", 15), None);
        assert_eq!(parse_rank_reply("{\"pick\": \"Heat\"}", 3), None);
        assert_eq!(parse_rank_reply("no idea", 3), None);
    }
}
