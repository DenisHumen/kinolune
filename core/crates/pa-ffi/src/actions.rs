// SPDX-License-Identifier: MPL-2.0
//! What a person does with a title on Apple TV (TV-024): favourites, the
//! watched mark and «Delete», from the menu of a card and its page. The same
//! calls of `pa-catalog` as the phone app (`pa-frb`) makes.

use std::sync::{PoisonError, Weak};
use std::time::{SystemTime, UNIX_EPOCH};

use pa_catalog as c;
use pa_sources::pa_remote;
use pa_sync::lan::service::SyncService;

use crate::library::{CoreLibraryBrowser, LibraryBrowseError, LibraryItem, LibraryItemKind};

/// Why a title cannot be deleted.
#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum MediaDeleteError {
    /// The source only reads; `folder` is the one it named.
    #[error("read only")]
    ReadOnly { folder: Option<String> },
    /// The owner of the server switched deleting off.
    #[error("deleting is off")]
    Off,
    /// Only the owner of the server may: [`CoreLibraryBrowser::delete_as_owner`].
    #[error("owner only")]
    OwnerOnly,
    /// The source refused the access.
    #[error("denied: {details}")]
    Denied { details: String },
    /// The session of the source ended.
    #[error("signed out")]
    SignedOut,
    /// The server is too old to delete.
    #[error("outdated")]
    Outdated,
    /// Somebody has the file open.
    #[error("in use")]
    InUse,
    /// The title is no longer in the library.
    #[error("gone")]
    Gone,
    /// The source does not answer, or anything else.
    #[error("failed: {details}")]
    Failed { details: String },
}

impl From<c::Error> for MediaDeleteError {
    fn from(e: c::Error) -> Self {
        match e {
            c::Error::ReadOnly { folder } => Self::ReadOnly { folder },
            c::Error::DeleteOff => Self::Off,
            c::Error::SignedOut(_) => Self::SignedOut,
            c::Error::Denied(details) => Self::Denied { details },
            c::Error::Outdated(_) => Self::Outdated,
            c::Error::FileInUse(_) => Self::InUse,
            c::Error::NotFound(_) => Self::Gone,
            e => Self::Failed {
                details: e.to_string(),
            },
        }
    }
}

/// What «Delete» takes, for the confirmation.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct MediaDeletePlan {
    /// The films and episodes. 0: the files are gone already, the library only
    /// forgets the title.
    pub files: u32,
    /// Subtitles, covers and what else goes along included.
    pub size_bytes: u64,
}

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| i64::try_from(d.as_millis()).unwrap_or(i64::MAX))
}

pub(crate) fn item_ref(id: &str) -> Result<c::ItemRef, LibraryBrowseError> {
    id.parse().map_err(|_| LibraryBrowseError::Invalid {
        details: format!("item id {id:?}"),
    })
}

fn to_delete(id: &str) -> Result<c::ItemRef, MediaDeleteError> {
    item_ref(id).map_err(|e| MediaDeleteError::Failed {
        details: e.to_string(),
    })
}

impl CoreLibraryBrowser {
    /// The other devices hear of a change at once, not with the next round.
    pub(crate) fn tell_family(&self) {
        let family: Weak<SyncService> = self
            .family
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone();
        if let Some(service) = family.upgrade() {
            service.flush();
        }
    }

    /// A child's profile changes nothing at the sources (UI-063).
    fn may_delete(&self) -> Result<(), MediaDeleteError> {
        let p = self.catalog.active_profile()?;
        if p.is_kid || p.is_restricted() {
            return Err(MediaDeleteError::Denied {
                details: "a restricted profile".into(),
            });
        }
        Ok(())
    }

    /// A refused deletion at an own server is for its owner.
    fn refusal(&self, item: c::ItemRef, e: c::Error) -> MediaDeleteError {
        match e {
            c::Error::Denied(_)
                if self
                    .catalog
                    .media_sources(item)
                    .is_ok_and(|s| s.iter().any(|m| m.own_server)) =>
            {
                MediaDeleteError::OwnerOnly
            }
            e => e.into(),
        }
    }
}

#[uniffi::export]
impl CoreLibraryBrowser {
    /// The favourite movies and shows, the last added first.
    pub fn favorites(&self) -> Result<Vec<LibraryItem>, LibraryBrowseError> {
        Ok(self
            .catalog
            .favorites(false)?
            .into_iter()
            .map(LibraryItem::from)
            .filter(|i| matches!(i.kind, LibraryItemKind::Movie | LibraryItemKind::Show))
            .collect())
    }

    /// Puts a title into the favourites or takes it out.
    pub fn set_favorite(&self, item_id: String, on: bool) -> Result<bool, LibraryBrowseError> {
        let changed = self.catalog.set_favorite(item_ref(&item_id)?, on)?;
        if changed {
            self.tell_family();
        }
        Ok(changed)
    }

    /// Marks movies and episodes watched or not, in one transaction; a show
    /// is all its episodes. `false`: nothing changed.
    pub fn set_watched(
        &self,
        item_ids: Vec<String>,
        watched: bool,
    ) -> Result<bool, LibraryBrowseError> {
        let mut items = Vec::with_capacity(item_ids.len());
        for id in &item_ids {
            match item_ref(id)? {
                show @ c::ItemRef::Show(_) => {
                    items.extend(self.catalog.episodes(show)?.into_iter().map(|e| e.id));
                }
                other => items.push(other),
            }
        }
        let changed = self.catalog.set_watched_many(&items, watched, now_ms())?;
        if changed.is_empty() {
            return Ok(false);
        }
        self.tell_family();
        Ok(true)
    }

    /// What «Delete» takes from the sources. Asks them, changes nothing.
    pub fn delete_plan(&self, item_id: String) -> Result<MediaDeletePlan, MediaDeleteError> {
        self.may_delete()?;
        let item = to_delete(&item_id)?;
        let plans = self
            .catalog
            .plan_delete(&[item])
            .map_err(|e| self.refusal(item, e))?;
        let sources = self.catalog.media_sources(item)?;
        let mut out = MediaDeletePlan {
            files: 0,
            size_bytes: 0,
        };
        for s in &plans {
            if !self.catalog.source_deletes(s.source_id)?
                && !self.catalog.source_writable(s.source_id)?
            {
                return Err(MediaDeleteError::ReadOnly { folder: None });
            }
            if s.plan.entries.is_empty() {
                continue;
            }
            out.size_bytes = s
                .plan
                .entries
                .iter()
                .fold(out.size_bytes, |sum, e| sum.saturating_add(e.size));
            let known = sources.iter().find(|m| m.source_id == s.source_id);
            let files = known.map_or(1, |m| m.files.max(1));
            out.files = out
                .files
                .saturating_add(u32::try_from(files).unwrap_or(u32::MAX));
        }
        Ok(out)
    }

    /// Deletes the files of a title: to the trash of the source for 30 days,
    /// or for good. The library forgets it, the watch history stays.
    pub fn delete_media(&self, item_id: String, permanent: bool) -> Result<(), MediaDeleteError> {
        self.may_delete()?;
        let item = to_delete(&item_id)?;
        self.opener
            .delete_items(&[item], permanent)
            .map_err(|e| self.refusal(item, e))?;
        Ok(())
    }

    /// Signs in as the owner of the own servers that have the title, over the
    /// way each source itself uses now (BUG-904); deletions go through this
    /// session until the app ends. The source stays signed in as it is, the
    /// password is not kept. `false`: no server took the name and the password,
    /// or they are not its owner's.
    pub fn delete_as_owner(
        &self,
        item_id: String,
        name: String,
        password: String,
    ) -> Result<bool, MediaDeleteError> {
        self.may_delete()?;
        let failed = |details: String| MediaDeleteError::Failed { details };
        let Some(manager) = self.manager() else {
            return Err(failed("sources are not connected".into()));
        };
        let mut accepted = false;
        for source in self.catalog.media_sources(to_delete(&item_id)?)? {
            if !source.own_server {
                continue;
            }
            let id = source.source_id;
            let fs = manager.kinolune(id).map_err(|e| failed(e.to_string()))?;
            let own = fs.client();
            // Another server of the title has an owner of its own: this name
            // is not for the one that is open already.
            if own.has_owner() {
                continue;
            }
            let client = own.without_session().map_err(|e| failed(e.to_string()))?;
            match client.login(name.trim(), &password) {
                Ok(_) => {}
                Err(pa_remote::Error::Unauthorized(_) | pa_remote::Error::Forbidden(_)) => {
                    continue;
                }
                Err(e) => return Err(failed(e.to_string())),
            }
            // Somebody of the household: they may not delete either.
            if !client.manages().map_err(|e| failed(e.to_string()))? {
                client.logout();
                continue;
            }
            accepted = true;
            let client = std::sync::Arc::new(client);
            pa_remote::keep_owner(&client);
            self.owners
                .lock()
                .unwrap_or_else(PoisonError::into_inner)
                .push(client);
        }
        Ok(accepted)
    }
}
