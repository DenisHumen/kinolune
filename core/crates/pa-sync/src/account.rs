// SPDX-License-Identifier: MPL-2.0
//! What a round needs of the family to keep the account in it (SUB-051): a
//! device that signs in with Kinolune+ joins the family through the account
//! while the others are off (`pa_pairing::account`). The transport and the
//! library are not known here; `pa_catalog::cloud_rounds` puts it together.

use serde::{Deserialize, Serialize};
use zeroize::Zeroizing;

use crate::folder::CloudPeer;

/// How this device and the account stand.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct AccountState {
    /// The family of this device, also one of it alone.
    pub family: Option<String>,
    /// The id the account has in it.
    pub account: Option<String>,
    /// This device made the keys of that one.
    pub made: bool,
    /// Ids it had before: their keys open nothing any more.
    pub gone: Vec<String>,
    /// The account's keys have to be replaced: a device was removed.
    pub stale: bool,
    /// Every device that is or was in it, by id, and the ids this device
    /// had before a reinstall (BUG-724).
    pub devices: Vec<String>,
    /// Other devices of the family, the account and this device before a
    /// reinstall not counted.
    pub others: usize,
    /// All the others came in the last two days and none is a server: a
    /// family begun by the way, not the one with the library.
    pub fresh: bool,
    /// This device was removed from a family the account was in: it goes back
    /// only when the user asks for it.
    pub removed: bool,
}

/// The account's keys for the backend.
#[derive(Clone)]
pub struct AccountOffer {
    pub id: String,
    pub text: Zeroizing<String>,
}

impl std::fmt::Debug for AccountOffer {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("AccountOffer")
            .field("id", &self.id)
            .finish_non_exhaustive()
    }
}

/// The account at the backend the family was last looked up for (BUG-724):
/// the roster does not say which one its account member is of, and the user
/// may sign in with another one.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AccountTie {
    /// A hash of the account's id.
    pub account: String,
    /// The keys there are of this family. `false`: there are none.
    pub settled: bool,
    /// Not written yet: the cloud was read-only when this device joined.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub letter: Option<AccountLetter>,
}

/// What tells the others of a device that joined through the account.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AccountLetter {
    /// Name of its file.
    pub file: String,
    pub text: String,
}

/// The family of this device for [`AccountState`]. What changes it has two
/// steps: made ready, and [`account_done`](Self::account_done) once the
/// backend has its part. Without the second nothing has changed.
pub trait AccountPeer: CloudPeer {
    fn account_state(&self) -> AccountState;
    /// Makes ready: the account comes into the family (founded if there is
    /// none), in place of an earlier one.
    fn account_offer(&self) -> Result<AccountOffer, String>;
    /// Whether the family of `text`, whose devices left `letters`, has no
    /// device but this one any more.
    fn account_empty(&self, text: &str, letters: &[String]) -> Result<bool, String>;
    /// Makes ready: this device joins the family of `text`, whose devices
    /// left `letters`, and leaves its own. Returns the letter that tells them.
    fn account_join(&self, text: &str, letters: &[String]) -> Result<String, String>;
    /// Takes the account into the family at once from `text`, a key of the
    /// same family, and the `letters` left for it. `false`: that key opens
    /// nothing any more. A device that was removed leaves the family.
    fn account_take(&self, text: &str, letters: &[String]) -> Result<bool, String>;
    /// Makes ready: the account leaves the family. `false`: it is not there.
    fn account_drop(&self) -> Result<bool, String>;
    /// Does what was made ready last.
    fn account_done(&self) -> Result<(), String>;
}
