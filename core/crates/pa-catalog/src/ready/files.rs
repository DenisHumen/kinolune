// SPDX-License-Identifier: MPL-2.0
//! The ready library through files: `<device>.library` in the cloud or the
//! user's folder ([`pa_sync::pages::LIBRARY`]), sealed with the key of the
//! family. A device writes what nobody's file holds yet, so a library is
//! there once however many devices have it. When a file goes, the others
//! find what it held missing and write it.

use std::collections::BTreeMap;

use pa_library::twitch_chat::Dest;
use pa_sync::folder::{FolderError, FolderTrust, Refusal};
use pa_sync::pages::{LIBRARY, PageCursor, PageFile};
use pa_sync::seal::SealKey;
use pa_vfs::Vfs;
use serde::{Deserialize, Serialize};

use super::store::Store;
use super::{Mine, Parcel, Place, Reading, by_worth, fetch, lives, now_s, open_cache, weight};
use crate::{Catalog, Error, now_ms};

/// Read at once.
const READ: u64 = 1 << 20;
/// JSON in one page: it packs at least three times smaller.
const PAGE: usize = 380 * 1024;
/// Sealed bytes written at once.
const WRITE: u64 = 1 << 20;
/// Writes in one round; the next one goes on. The journal waits meanwhile.
const WRITES: usize = 4;
/// The largest file of a device (the cloud takes 16 MB).
const MAX_FILE: u64 = 12 << 20;
/// All of them together: the journals need room too.
const MAX_ALL: u64 = 48 << 20;
/// A file is written anew when this much of it is of no use any more, and
/// that is half of it.
const WASTE: usize = 500;

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
struct Peer {
    at: PageCursor,
    size: u64,
    #[serde(default)]
    modified_ms: Option<i64>,
}

#[derive(Debug, Default, Serialize, Deserialize)]
struct State {
    /// The family key the files are read with.
    #[serde(default)]
    key: String,
    #[serde(default)]
    peers: BTreeMap<String, Peer>,
    /// The end of the own file.
    #[serde(default)]
    own: Option<PageCursor>,
    /// Everything was there when the library and the files were like this.
    #[serde(default)]
    done: String,
}

enum Stop {
    Storage(FolderError),
    Local(Error),
}

impl From<FolderError> for Stop {
    fn from(e: FolderError) -> Self {
        Self::Storage(e)
    }
}

impl From<Error> for Stop {
    fn from(e: Error) -> Self {
        Self::Local(e)
    }
}

impl From<pa_library::Error> for Stop {
    fn from(e: pa_library::Error) -> Self {
        Self::Local(e.into())
    }
}

struct Round<'a> {
    catalog: &'a Catalog,
    store: Store,
    cache: pa_metadata::cache::SqliteCache,
    place: &'static str,
    trust: &'a dyn FolderTrust,
    vfs: &'a dyn Vfs,
    key: &'a SealKey,
    st: State,
}

impl Catalog {
    /// Takes what the files of the other devices at `dest` hold about the
    /// library. Before the ops of a round: a source they bring is scanned at
    /// once, and its files need not be read then. Never fails the round.
    pub(crate) fn ready_take(&self, dest: Dest, trust: &dyn FolderTrust, vfs: &dyn Vfs) {
        let _reading = Reading::new(&self.ready.reading);
        self.ready_round(dest, trust, vfs, "not taken", |r| {
            if r.take()? {
                r.catalog.ready_show()?;
            }
            Ok(())
        });
    }

    /// Writes what this device knows about the library and no file at `dest`
    /// holds. Never fails the round.
    pub(crate) fn ready_give(&self, dest: Dest, trust: &dyn FolderTrust, vfs: &dyn Vfs) {
        self.ready_round(dest, trust, vfs, "not passed on", |r| r.give());
    }

    fn ready_round(
        &self,
        dest: Dest,
        trust: &dyn FolderTrust,
        vfs: &dyn Vfs,
        failed: &'static str,
        run: impl FnOnce(&mut Round<'_>) -> Result<(), Stop>,
    ) {
        let Some(dir) = super::lock(&self.ready.dir).clone() else {
            return;
        };
        let Some(key) = self.seal_key() else { return };
        let done = (|| -> Result<(), Stop> {
            let store = Store::open(&dir)?;
            let place = dest.as_str();
            let st = store
                .round(place)?
                .and_then(|t| serde_json::from_str(&t).ok())
                .unwrap_or_default();
            let mut round = Round {
                catalog: self,
                store,
                cache: open_cache(&dir)?,
                place,
                trust,
                vfs,
                key: &key,
                st,
            };
            run(&mut round)
        })();
        // The next round tries again.
        let why = match done {
            Ok(()) => return,
            Err(Stop::Storage(e)) => e.to_string(),
            Err(Stop::Local(e)) => e.to_string(),
        };
        tracing::warn!(target: "pa_catalog::ready", dest = dest.as_str(), "ready library {failed}: {why}");
    }
}

impl Round<'_> {
    fn save(&self) -> Result<(), Stop> {
        let text = serde_json::to_string(&self.st).map_err(|e| Error::Sync(e.to_string()))?;
        Ok(self.store.set_round(self.place, &text)?)
    }

    /// The files of the others. Returns whether files of sources came.
    fn take(&mut self) -> Result<bool, Stop> {
        let files = LIBRARY.list(self.vfs)?;
        let ours = format!("{}:{}", self.key.family(), self.key.epoch());
        if self.st.key != ours {
            // Nobody reads what was sealed with another key.
            self.store.forget_there(self.place, None)?;
            self.st = State {
                key: ours,
                ..State::default()
            };
        }
        let me = self.trust.device_id();
        let own = files.iter().find(|f| f.device == me).map(|f| f.size);
        if self.st.own.as_ref().map(|c| c.offset) != own {
            // Lost, or written and not noted: written anew.
            self.store.forget_there(self.place, Some(me))?;
            self.st.own = None;
            self.st.done.clear();
        }
        let gone: Vec<String> = self
            .st
            .peers
            .keys()
            .filter(|d| !files.iter().any(|f| f.device == **d))
            .cloned()
            .collect();
        for device in gone {
            self.forget(&device)?;
        }
        let mut came = false;
        for f in files.iter().filter(|f| f.device != me) {
            match self.trust.check_device(&f.device) {
                Ok(()) => came |= self.take_file(f)?,
                Err(Refusal::Revoked) => {
                    self.forget(&f.device)?;
                    // A storage that is only read keeps it.
                    if let Err(e) = LIBRARY.remove(self.vfs, &f.device) {
                        tracing::debug!(target: "pa_catalog::ready", "an old file stays: {e}");
                    }
                }
                Err(_) => {}
            }
        }
        self.save()?;
        Ok(came)
    }

    fn forget(&mut self, device: &str) -> Result<(), Stop> {
        self.store.forget_there(self.place, Some(device))?;
        self.st.peers.remove(device);
        self.st.done.clear();
        Ok(())
    }

    fn take_file(&mut self, f: &PageFile) -> Result<bool, Stop> {
        let known = self.st.peers.get(&f.device);
        if known.is_some_and(|p| {
            p.size == f.size && p.modified_ms.is_some() && p.modified_ms == f.modified_ms
        }) {
            return Ok(false);
        }
        let mut at = known.map(|p| p.at.clone());
        let (mut facts, mut answers) = (0, 0);
        loop {
            let r = LIBRARY.read_some(self.vfs, self.key, &f.device, at.as_ref(), READ)?;
            if r.anew {
                self.store.forget_there(self.place, Some(&f.device))?;
            }
            for page in &r.pages {
                // Of a newer build: passed over.
                let Ok(parcel) = serde_json::from_slice::<Parcel>(page) else {
                    continue;
                };
                self.store
                    .add_there(self.place, &f.device, &parcel.items())?;
                let new = self
                    .catalog
                    .ready_take_parcel(&mut self.store, &self.cache, parcel)?;
                facts += new.0;
                answers += new.1;
            }
            let on = at.as_ref().is_none_or(|a| a.offset < r.cursor.offset);
            let end = r.cursor.offset >= f.size || r.other_epoch.is_some();
            at = Some(r.cursor);
            // Whole only when it was read to its end: cut off, the next
            // round goes on from here.
            let whole = end || !on;
            self.st.peers.insert(
                f.device.clone(),
                Peer {
                    at: at.clone().unwrap_or_default(),
                    size: if whole { f.size } else { 0 },
                    modified_ms: f.modified_ms.filter(|_| whole),
                },
            );
            self.save()?;
            if whole {
                break;
            }
        }
        if facts + answers > 0 {
            tracing::info!(
                target: "pa_catalog::ready",
                place = self.place,
                files = facts,
                answers,
                "ready library taken"
            );
        }
        Ok(facts > 0)
    }

    fn give(&mut self) -> Result<(), Stop> {
        let conn = pa_library::open(self.catalog.path())?;
        let peers: Vec<String> = self
            .st
            .peers
            .iter()
            .map(|(d, p)| format!("{d}:{}:{}", p.at.generation, p.at.offset))
            .collect();
        let stamp = format!(
            "{}|{}",
            self.catalog.ready_stamp(&conn, &self.cache)?,
            peers.join(",")
        );
        if self.st.done == stamp {
            return Ok(());
        }
        let mine = self.catalog.ready_mine(&conn, &self.cache)?;
        let me = self.trust.device_id().to_owned();
        let now = now_s();
        let own = self.store.there_of(self.place, &me)?;
        let used = own
            .iter()
            .filter(|(id, until)| lives(*until, now) && mine.contains_key(id))
            .count();
        let waste = own.len() - used;
        if waste > WASTE && waste > used {
            self.store.forget_there(self.place, Some(&me))?;
            self.st.own = None;
        }
        let there = self.store.there(self.place, now)?;
        let missing = mine
            .keys()
            .filter(|id| !there.contains(id))
            .copied()
            .collect();
        let mut missing = by_worth(&mine, missing).into_iter().peekable();
        let others: u64 = self.st.peers.values().map(|p| p.at.offset).sum();
        for _ in 0..WRITES {
            let size = self.st.own.as_ref().map_or(0, |o| o.offset);
            let room = MAX_FILE
                .min(MAX_ALL.saturating_sub(others))
                .saturating_sub(size);
            if missing.peek().is_none() || room < WRITE {
                break;
            }
            let (pages, items) = self.pages(&conn, &mine, &mut missing)?;
            if pages.is_empty() {
                break;
            }
            let at = match &self.st.own {
                Some(at) => LIBRARY.append(self.vfs, self.key, &me, at, &pages)?,
                None => {
                    let generation = u64::try_from(now_ms()).unwrap_or(0);
                    LIBRARY.rewrite(self.vfs, self.key, &me, generation, &pages)?
                }
            };
            self.st.own = Some(at);
            self.store.add_there(self.place, &me, &items)?;
            self.save()?;
            tracing::info!(
                target: "pa_catalog::ready",
                place = self.place,
                things = items.len(),
                "ready library passed on"
            );
        }
        if missing.peek().is_none() {
            self.st.done = stamp;
            self.save()?;
        }
        Ok(())
    }

    /// Pages of about [`WRITE`] bytes of the next things, and what is in
    /// them.
    #[expect(clippy::type_complexity, reason = "pages and their items")]
    fn pages(
        &self,
        conn: &pa_library::rusqlite::Connection,
        mine: &Mine,
        missing: &mut std::iter::Peekable<std::vec::IntoIter<i64>>,
    ) -> Result<(Vec<Vec<u8>>, Vec<(i64, u64)>), Stop> {
        let (mut pages, mut items, mut bytes) = (Vec::new(), Vec::new(), 0);
        while bytes < WRITE && missing.peek().is_some() {
            let (mut part, mut size): (Vec<&Place>, usize) = (Vec::new(), 0);
            while let Some(id) = missing.peek() {
                let Some((_, place)) = mine.get(id) else {
                    missing.next();
                    continue;
                };
                if !part.is_empty() && size + weight(place) > PAGE {
                    break;
                }
                size += weight(place);
                part.push(place);
                missing.next();
            }
            let mut parcels = vec![fetch(conn, &self.cache, &part)?];
            while let Some(parcel) = parcels.pop() {
                if parcel.is_empty() {
                    continue;
                }
                let plain = serde_json::to_vec(&parcel).map_err(|e| Error::Sync(e.to_string()))?;
                match LIBRARY.page_size(self.key, &plain) {
                    Ok(n) => {
                        bytes += n;
                        items.extend(parcel.items());
                        pages.push(plain);
                    }
                    Err(_) if parcel.items().len() > 1 => parcels.extend(halves(parcel)),
                    // One thing too big for a page is not passed on; noted
                    // as there, or it would be tried every time.
                    Err(_) => items.extend(parcel.items()),
                }
            }
        }
        Ok((pages, items))
    }
}

fn halves(mut p: Parcel) -> [Parcel; 2] {
    let facts = p.facts.split_off(p.facts.len() / 2);
    let answers = p.answers.split_off(p.answers.len().div_ceil(2));
    [p, Parcel { facts, answers }]
}
