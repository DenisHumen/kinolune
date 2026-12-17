// SPDX-License-Identifier: MPL-2.0
//! The list of definitions: built in, or a public signed file.

use std::collections::HashSet;
use std::sync::LazyLock;

use pa_remote_config::TrustedKey;
use serde::{Deserialize, Serialize};

use crate::Error;
use crate::model::{Definition, is_valid_id};

/// The newest shape of the document this build reads. New conditions do not
/// raise it: an older build skips them.
pub const SCHEMA: u32 = 1;
/// No set is near this; a bigger download is not one.
pub const MAX_DOCUMENT_BYTES: usize = 4 * 1024 * 1024;
/// Name in the trusted comment of the signature.
const FILE_NAME: &str = "achievements.json";

const BUILTIN: &str = include_str!("../builtin/achievements.json");

/// Definitions, in the order they are shown.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Document {
    pub schema: u32,
    /// Grows with every release; an older document never replaces a newer
    /// one.
    pub serial: u64,
    pub achievements: Vec<Definition>,
}

impl Document {
    /// Reads a document and checks it whole: a set with a mistake is
    /// refused, so its author sees it, not a user.
    pub fn parse(json: &[u8]) -> Result<Self, Error> {
        if json.len() > MAX_DOCUMENT_BYTES {
            return Err(Error::TooLarge);
        }
        let doc: Self = serde_json::from_slice(json).map_err(|e| Error::Invalid(e.to_string()))?;
        if doc.schema != SCHEMA {
            return Err(Error::Invalid(format!("schema {}", doc.schema)));
        }
        let mut ids = HashSet::new();
        for a in &doc.achievements {
            let fail = |why: &str| Err(Error::Invalid(format!("{}: {why}", a.id)));
            if !is_valid_id(&a.id) {
                return fail("not an id");
            }
            if !ids.insert(a.id.as_str()) {
                return fail("twice");
            }
            for texts in [&a.title, &a.text] {
                if texts.get("en").is_none_or(|t| t.trim().is_empty()) {
                    return fail("no English text");
                }
            }
            if let Some(why) = a.when.problem() {
                return fail(why);
            }
        }
        Ok(doc)
    }

    /// Reads a downloaded document after checking its minisign signature
    /// with `key` ([`TrustedKey::production`]).
    pub fn verify(json: &[u8], signature: &str, key: &TrustedKey) -> Result<Self, Error> {
        if json.len() > MAX_DOCUMENT_BYTES {
            return Err(Error::TooLarge);
        }
        key.verify(FILE_NAME, json, signature)
            .map_err(|_| Error::Signature)?;
        Self::parse(json)
    }

    pub fn get(&self, id: &str) -> Option<&Definition> {
        self.achievements.iter().find(|a| a.id == id)
    }
}

/// The definitions compiled into the app.
pub fn builtin() -> &'static Document {
    static DOC: LazyLock<Document> = LazyLock::new(|| {
        Document::parse(BUILTIN.as_bytes()).expect("the built-in set is checked by the tests")
    });
    &DOC
}
