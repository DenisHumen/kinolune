// SPDX-License-Identifier: MPL-2.0
//! Achievements, computed on the device (SUB-020, ADR-0256).
//!
//! A [`Document`] lists the definitions. The app has a built-in one
//! ([`builtin`]); newer ones are a public signed file, checked with the same
//! key as the remote config ([`Document::verify`]), so a new set appears
//! without an update and without an account. A [`Definition`] is a condition
//! ([`When`]) over the [`History`] of a profile: what is watched, and when it
//! was played. [`evaluate`] gives the [`Progress`] towards it. Nothing here
//! stores anything or talks to the network; the catalog keeps what is
//! unlocked (`pa_catalog::achievements`).
//!
//! Two kinds of facts, on purpose:
//!
//! - **what is watched** counts whoever marked it: the player, the user, or
//!   another device. So a library with a past has achievements on day one;
//! - **when it was played** comes only from the player on this device:
//!   marking a season by hand is no marathon.
//!
//! ```
//! use pa_achievements::{History, Kind, Seen, Work, builtin, evaluate};
//!
//! let history = History {
//!     works: vec![Work { kind: Kind::Movie, ..Work::default() }],
//!     seen: vec![Seen { work: 0, episode: None }],
//!     plays: Vec::new(),
//! };
//! let first = builtin().get("first-film").unwrap();
//! assert!(evaluate(&first.when, &history).is_done());
//! ```

mod document;
mod eval;
mod history;
mod model;

pub use document::{Document, MAX_DOCUMENT_BYTES, SCHEMA, builtin};
pub use eval::{Progress, evaluate};
pub use history::{History, Kind, Play, Season, Seen, Work};
pub use model::{Definition, Filter, Level, Texts, What, When, is_valid_id};

/// Why a document of definitions is refused.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("the signature of the achievements does not match")]
    Signature,
    #[error("the document of achievements is larger than allowed")]
    TooLarge,
    #[error("not a document of achievements: {0}")]
    Invalid(String),
}
