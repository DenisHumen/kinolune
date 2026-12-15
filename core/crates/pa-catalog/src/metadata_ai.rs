// SPDX-License-Identifier: MPL-2.0
//! The LLM fallback of recognition (META-020, ADR-NNNN): a work the search
//! could not decide on its own asks a model which of our candidates it is.
//!
//! - **Opt-in only.** It runs only with an [`AiFallback`] in the
//!   [`MetadataProviders`](super::MetadataProviders), a model the user
//!   turned on (a local OpenAI-compatible endpoint or their own key,
//!   `pa_ai::AiGate`) and their consent to send file names. Otherwise no
//!   request is made ([`pa_ai::rank::RankAssistant`]).
//! - **Only undecided works:** no result reached [`REVIEW`] untied (the
//!   `p < 0.70` works of the manual queue), the local anime database did
//!   not know it either, and there are candidates to choose from. Decided
//!   works never reach the model.
//! - **What goes out:** the name of one of the work's files with at most
//!   two parent folders (never the full path) and our candidates' titles,
//!   years and kinds; at most [`pa_ai::rank::MAX_CANDIDATES`].
//! - **A feature, not the decision.** The model answers an index into our
//!   list and a confidence. That adds at most [`AI_WEIGHT`] to the
//!   candidate's own score; a candidate the title search ranked below
//!   [`AI_FLOOR`] is never lifted, and the result stays below [`AUTO`]
//!   ([`AI_CAP`]): a match the model helped with is always `auto_review`
//!   («check this»), so a wrong answer is never a silent error.

use std::sync::Arc;

use pa_ai::rank::{Candidate, RankAssistant};
use pa_ai::{AiError, AiProvider, AiSettings};
use pa_metadata::tmdb::MediaKind;

use super::{AUTO, MatchSignals, REVIEW, ScoredResult, SearchMatch, round3};

/// Most the model's answer adds to a candidate's score (at confidence 1).
pub const AI_WEIGHT: f64 = 0.15;

/// Lowest model confidence that counts.
pub const AI_MIN_CONFIDENCE: f64 = 0.6;

/// Lowest score of the title search a candidate needs before the model's
/// answer may lift it: the model picks among plausible works, it does not
/// bring in a work the names do not support.
pub const AI_FLOOR: f64 = 0.55;

/// Highest confidence of a match the model helped with: below [`AUTO`],
/// so it is `auto_review`.
pub const AI_CAP: f64 = 0.89;

const _: () = assert!(AI_CAP < AUTO && AI_FLOOR + AI_WEIGHT >= REVIEW);

/// The model of the recognition fallback and the user's settings (the
/// consent to send file names among them).
#[derive(Clone)]
pub struct AiFallback {
    provider: Arc<dyn AiProvider>,
    settings: AiSettings,
}

impl std::fmt::Debug for AiFallback {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("AiFallback")
            .field("kind", &self.provider.kind())
            .field("share_names", &self.settings.share_names)
            .finish()
    }
}

impl AiFallback {
    /// The app's gate: its settings decide what may be sent.
    pub fn gate(gate: pa_ai::AiGate) -> Self {
        let settings = gate.settings().clone();
        Self {
            provider: Arc::new(gate),
            settings,
        }
    }

    /// Any provider (a fake in tests) with `settings`.
    pub fn new(provider: Arc<dyn AiProvider>, settings: AiSettings) -> Self {
        Self { provider, settings }
    }

    /// The assistant that sends the requests.
    pub fn assistant(&self) -> RankAssistant<'_> {
        RankAssistant::new(self.provider.as_ref(), &self.settings)
    }

    /// True when a request may be sent (a model is on, names allowed).
    pub fn is_on(&self) -> bool {
        self.assistant().is_on()
    }
}

/// What the model was asked about a work (explanations and logs).
#[derive(Debug, Clone, PartialEq)]
pub enum AiOutcome {
    /// Nothing was sent: the fallback is off, has no consent or no
    /// candidates.
    NotAsked,
    /// The model chose a candidate that we took as `auto_review`.
    Chosen {
        /// Position in the candidates.
        pick: usize,
        /// The model's confidence.
        confidence: f64,
    },
    /// The model answered, but its answer did not decide anything (none
    /// fits, too unsure, a candidate below [`AI_FLOOR`], unreadable).
    Ignored,
    /// The request failed (network, key); the work stays undecided.
    Failed(AiError),
}

/// The fallback for a work the search left undecided: asks the model about
/// `path` (one of the work's files) and `candidates` (the search's best,
/// best first) and returns the match it supports, if any. The model's
/// confidence is written into the chosen candidate's signals
/// ([`MatchSignals::ai`]).
pub fn ai_choose(
    ai: &AiFallback,
    path: &str,
    kind: MediaKind,
    candidates: &mut [ScoredResult],
) -> (Option<SearchMatch>, AiOutcome) {
    let assistant = ai.assistant();
    if !assistant.is_on() || candidates.is_empty() {
        return (None, AiOutcome::NotAsked);
    }
    let list: Vec<Candidate> = candidates
        .iter()
        .take(pa_ai::rank::MAX_CANDIDATES)
        .map(|c| candidate(c, kind))
        .collect();
    let hint = match assistant.rank(path, &list) {
        Ok(Some(hint)) => hint,
        Ok(None) => return (None, AiOutcome::Ignored),
        Err(e) if e.nothing_sent() => return (None, AiOutcome::NotAsked),
        Err(e) => {
            tracing::info!(error = %e, "AI fallback failed");
            return (None, AiOutcome::Failed(e));
        }
    };
    let confidence = f64::from(hint.confidence);
    let Some(pick) = hint.pick else {
        return (None, AiOutcome::Ignored);
    };
    let Some(c) = candidates.get_mut(pick) else {
        return (None, AiOutcome::Ignored);
    };
    if confidence < AI_MIN_CONFIDENCE || c.score < AI_FLOOR {
        return (None, AiOutcome::Ignored);
    }
    let score = (c.score + AI_WEIGHT * confidence).min(AI_CAP);
    if score < REVIEW {
        return (None, AiOutcome::Ignored);
    }
    c.signals.ai = Some(round3(confidence));
    let signals = MatchSignals {
        provider: "ai".to_owned(),
        ..c.signals.clone()
    };
    let chosen = SearchMatch {
        result: c.result.clone(),
        score,
        tier: c.signals.tier.clone(),
        query: c.signals.query.clone().unwrap_or_default(),
        signals,
    };
    (Some(chosen), AiOutcome::Chosen { pick, confidence })
}

/// A search result as the model sees it: title (with the original one
/// when it differs), year, kind.
fn candidate(c: &ScoredResult, kind: MediaKind) -> Candidate {
    let r = &c.result;
    let title = r.title.clone().unwrap_or_default();
    let title = match r.original_title.as_deref() {
        Some(o) if !o.is_empty() && o != title => format!("{title} / {o}"),
        _ => title,
    };
    let mut out = Candidate::new(&title).kind(match kind {
        MediaKind::Movie => "movie",
        MediaKind::Tv => "series",
    });
    if let Some(y) = r.year().and_then(|y| u16::try_from(y).ok()) {
        out = out.year(y);
    }
    out
}

#[cfg(test)]
mod tests {
    use std::sync::Mutex;

    use pa_ai::{AiReply, AiRequest, ProviderKind};
    use pa_metadata::tmdb::SearchResult;

    use super::*;

    /// Answers a fixed text and records what it was asked.
    struct Scripted {
        answer: String,
        asked: Mutex<Vec<String>>,
    }

    impl AiProvider for Scripted {
        fn kind(&self) -> ProviderKind {
            ProviderKind::Local
        }

        fn complete(&self, request: &AiRequest) -> Result<AiReply, AiError> {
            self.asked.lock().unwrap().push(request.user_text());
            Ok(AiReply {
                text: self.answer.clone(),
                via: ProviderKind::Local,
            })
        }
    }

    fn fallback(answer: &str, names: bool) -> (AiFallback, Arc<Scripted>) {
        let p = Arc::new(Scripted {
            answer: answer.to_owned(),
            asked: Mutex::new(Vec::new()),
        });
        let settings = AiSettings::local("http://localhost:11434/v1", "m").with_names(names);
        (AiFallback::new(p.clone(), settings), p)
    }

    fn result(id: u64, title: &str, year: &str, score: f64) -> ScoredResult {
        ScoredResult {
            result: serde_json::from_value::<SearchResult>(serde_json::json!({
                "id": id,
                "title": title,
                "release_date": format!("{year}-01-01"),
            }))
            .unwrap(),
            score,
            signals: MatchSignals {
                tier: "fuzzy".to_owned(),
                ..Default::default()
            },
        }
    }

    const PATH: &str = "/home/bob/Media/Films/Dekster/Dekster.2006.mkv";

    #[test]
    fn a_confident_answer_is_a_review_match() {
        let (ai, p) = fallback(r#"{"pick": 2, "confidence": 0.9}"#, true);
        let mut c = vec![
            result(1, "Dextera", "2006", 0.6),
            result(2, "Dexter", "2006", 0.62),
        ];
        let (m, outcome) = ai_choose(&ai, PATH, MediaKind::Tv, &mut c);
        let m = m.unwrap();
        assert_eq!(m.result.id, 2);
        assert!(m.score >= REVIEW && m.score < AUTO, "{}", m.score);
        assert_eq!(m.signals.ai, Some(0.9));
        assert_eq!(m.signals.provider, "ai");
        assert_eq!(c[1].signals.ai, Some(0.9));
        assert!(matches!(outcome, AiOutcome::Chosen { pick: 1, .. }));
        let asked = p.asked.lock().unwrap();
        assert_eq!(asked.len(), 1);
        assert!(asked[0].contains("Films/Dekster/Dekster.2006.mkv"));
        assert!(!asked[0].contains("/home") && !asked[0].contains("bob"));
        assert!(
            asked[0].contains("2. Dexter (2006) [series]"),
            "{}",
            asked[0]
        );
    }

    #[test]
    fn nothing_is_asked_without_consent() {
        let (ai, p) = fallback(r#"{"pick": 1, "confidence": 1}"#, false);
        let mut c = vec![result(1, "Dexter", "2006", 0.6)];
        let (m, outcome) = ai_choose(&ai, PATH, MediaKind::Tv, &mut c);
        assert!(m.is_none());
        assert_eq!(outcome, AiOutcome::NotAsked);
        assert!(p.asked.lock().unwrap().is_empty());
    }

    #[test]
    fn the_answer_never_decides_alone() {
        // Too unsure, none fits, a candidate the names do not support, a
        // number we did not send: nothing is chosen.
        for answer in [
            r#"{"pick": 1, "confidence": 0.4}"#,
            r#"{"pick": 0, "confidence": 1}"#,
            r#"{"pick": 2, "confidence": 1}"#,
            r#"{"pick": 7, "confidence": 1}"#,
            "I think it is Dexter",
        ] {
            let (ai, _) = fallback(answer, true);
            let mut c = vec![
                result(1, "Dexter", "2006", 0.6),
                result(2, "Lexx", "1997", 0.3),
            ];
            let (m, _) = ai_choose(&ai, PATH, MediaKind::Tv, &mut c);
            assert!(m.is_none(), "{answer}");
            assert!(c.iter().all(|c| c.signals.ai.is_none()), "{answer}");
        }
        // A top candidate and full confidence still stay «check this».
        let (ai, _) = fallback(r#"{"pick": 1, "confidence": 1}"#, true);
        let mut c = vec![result(1, "Dexter", "2006", 0.84)];
        let (m, _) = ai_choose(&ai, PATH, MediaKind::Tv, &mut c);
        assert_eq!(m.unwrap().score, AI_CAP);
    }
}
