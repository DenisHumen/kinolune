// SPDX-License-Identifier: MPL-2.0
//! Cloud sync goes on by itself for a subscriber whose devices are together,
//! but never against the user (SUB-043, ADR-0263 §10).
//!
//! `sync_cloud_choice` holds what the user said. An install from before it
//! cannot tell «switched off» from «never touched»: there the app shows the
//! line with the switch first, and nothing is sent until the user agrees or
//! the app starts the next time.

use std::sync::atomic::Ordering;

use pa_library::rusqlite::OptionalExtension;

use crate::{Catalog, Error};

/// What the app tells the user about cloud sync now.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CloudNews {
    /// Nothing: it does not go on by itself, or the user knows.
    None,
    /// It went on just now: «Синхронизация через облако Kinolune+ включена»
    /// with the switch.
    TurnedOn,
    /// The same line with the switch, but nothing is sent yet: «Понятно» is
    /// [`Catalog::set_cloud_sync`] with `true`, the switch with `false`.
    Ask,
}

impl Catalog {
    pub(crate) fn cloud_choice(&self) -> Result<String, Error> {
        Ok(self
            .lock()
            .query_row(
                "SELECT choice FROM sync_cloud_choice WHERE id = 1",
                [],
                |r| r.get(0),
            )
            .optional()?
            .unwrap_or_else(|| "auto".to_owned()))
    }

    pub(crate) fn set_cloud_choice(&self, choice: &str) -> Result<(), Error> {
        self.lock().execute(
            "INSERT INTO sync_cloud_choice (id, choice) VALUES (1, ?1)
             ON CONFLICT (id) DO UPDATE SET choice = excluded.choice",
            [choice],
        )?;
        Ok(())
    }

    /// Turns cloud sync on when the user never said anything about it.
    /// `may`: Kinolune+, signed in, and another device in the family; the
    /// caller knows that. Call it at start and whenever one of them changes.
    pub fn cloud_by_itself(&self, may: bool, device_id: &str) -> Result<CloudNews, Error> {
        if !may {
            return Ok(CloudNews::None);
        }
        // Asked in this run: the next start counts as an answer.
        if self.cloud_asked.load(Ordering::Acquire) {
            return Ok(match self.cloud_choice()?.as_str() {
                "auto" => CloudNews::Ask,
                _ => CloudNews::None,
            });
        }
        match self.cloud_choice()?.as_str() {
            "auto" => {
                self.set_cloud_sync(true, device_id)?;
                Ok(CloudNews::TurnedOn)
            }
            "ask" => {
                self.cloud_asked.store(true, Ordering::Release);
                self.set_cloud_choice("auto")?;
                Ok(CloudNews::Ask)
            }
            _ => Ok(CloudNews::None),
        }
    }
}
