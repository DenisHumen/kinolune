// SPDX-License-Identifier: MPL-2.0
//! «Дальше по франшизе» (META-044) for Dart: a method of [`CoreLibrary`];
//! the core is `pa_catalog::franchise`.

use crate::api::library::{CoreItem, CoreLibrary, LibraryError, item_ref};

/// The next title of a franchise.
#[derive(Debug, Clone)]
pub struct CoreFranchiseNext {
    /// The movie or the show.
    pub title: CoreItem,
    /// What to play: the movie itself or an episode of the show.
    pub play: CoreItem,
}

impl CoreLibrary {
    /// The next unfinished title of the franchise of `item_id`, by release
    /// date; `None` while the show itself goes on, and without a franchise.
    pub fn franchise_next(
        &self,
        item_id: String,
    ) -> Result<Option<CoreFranchiseNext>, LibraryError> {
        Ok(self
            .catalog()
            .franchise_next(item_ref(&item_id)?)?
            .map(|n| CoreFranchiseNext {
                title: n.title.into(),
                play: n.play.into(),
            }))
    }
}
