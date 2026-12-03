// SPDX-License-Identifier: MPL-2.0
//! What a feature asks and what it gets back.

use crate::{NameClue, ProviderKind, looks_like_path};

/// What a request is for (logs and, later, quotas of our service).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
#[non_exhaustive]
pub enum AiTask {
    /// Rank our recognition candidates for a file (META-020).
    RankCandidates,
}

impl AiTask {
    /// Stable name (`rank_candidates`).
    pub fn as_str(self) -> &'static str {
        match self {
            Self::RankCandidates => "rank_candidates",
        }
    }
}

/// One piece of the user message.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Part {
    /// Our own text: instructions, candidate titles. Must not contain a
    /// path ([`looks_like_path`]).
    Text(String),
    /// A file name with up to two folders, sent with consent.
    Clue(NameClue),
}

/// A request to a model: one system instruction and one user message.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AiRequest {
    task: AiTask,
    system: String,
    parts: Vec<Part>,
    max_tokens: u32,
}

impl AiRequest {
    /// A request for `task` with the `system` instruction.
    pub fn new(task: AiTask, system: &str) -> Self {
        Self {
            task,
            system: system.to_owned(),
            parts: Vec::new(),
            max_tokens: 256,
        }
    }

    /// Appends a line of our own text.
    pub fn text(mut self, text: &str) -> Self {
        self.parts.push(Part::Text(text.to_owned()));
        self
    }

    /// Appends a name clue (see [`AiGate::name_clue`](crate::AiGate::name_clue)).
    pub fn clue(mut self, clue: NameClue) -> Self {
        self.parts.push(Part::Clue(clue));
        self
    }

    /// Caps the length of the answer.
    pub fn max_tokens(mut self, max_tokens: u32) -> Self {
        self.max_tokens = max_tokens.max(1);
        self
    }

    /// What the request is for.
    pub fn task(&self) -> AiTask {
        self.task
    }

    /// The system instruction.
    pub fn system(&self) -> &str {
        &self.system
    }

    /// The pieces of the user message.
    pub fn parts(&self) -> &[Part] {
        &self.parts
    }

    /// The answer length cap.
    pub fn max_token_limit(&self) -> u32 {
        self.max_tokens
    }

    /// The user message: the parts, one per line.
    pub fn user_text(&self) -> String {
        self.parts
            .iter()
            .map(|p| match p {
                Part::Text(t) => t.clone(),
                Part::Clue(c) => c.text(),
            })
            .collect::<Vec<_>>()
            .join("\n")
    }

    /// True when our own text (the instruction or a text part) looks like
    /// a path; such a request is never sent.
    pub fn has_path(&self) -> bool {
        looks_like_path(&self.system)
            || self.parts.iter().any(|p| match p {
                Part::Text(t) => looks_like_path(t),
                Part::Clue(_) => false,
            })
    }
}

/// The answer of a model.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AiReply {
    /// The text the model answered.
    pub text: String,
    /// Where it came from.
    pub via: ProviderKind,
}
