// SPDX-License-Identifier: MPL-2.0
//! Conversations through files: Kinolune+ cloud and the user's own folder
//! (TWI-053, [`pa_sync::pages`]).
//!
//! Every device writes what it saw into its own file and reads the others'.
//! A line that is in somebody's file already is not written again. A round
//! goes «read, apply what was deleted, write»: a device that was away for a
//! year learns of a deletion before it writes anything.
//!
//! A deletion does not wait for the device whose file holds the text: any
//! device of the family cleans any file ([`Round::sweep`]). The owner of the
//! file sees that it is not the one it wrote and goes on from there.

use std::collections::{BTreeMap, BTreeSet};

use pa_library::rusqlite::Connection;
use pa_library::twitch_chat::{self as chat, Dest, Forget, Line, Origin};
use pa_sync::backend::BackendError;
use pa_sync::folder::{FolderError, FolderTrust, Refusal};
use pa_sync::pages::{self, PageCursor, PageFile};
use pa_sync::seal::SealKey;
use pa_vfs::{ErrorKind, Vfs};
use serde::{Deserialize, Serialize};

use super::wipe_copies;
use crate::{Catalog, Error, now_ms};

/// Lines of one page.
const PAGE_LINES: usize = 64;
/// Lines merged in one transaction: the app writes in between.
const MERGE_LINES: usize = 256;
/// Forgets of one page.
const PAGE_FORGETS: usize = 1000;
/// Most lines added to a file; more of them start it anew.
const APPEND_LINES: usize = 2000;
/// A line that came over the home network is left to the device that saw it
/// for this long.
const PROMISE_MS: i64 = 60 * 60 * 1000;
/// A device that has not written for this long does not clean its own file:
/// another one does.
const AWAY_MS: i64 = 24 * 60 * 60 * 1000;

/// How large the files may get. Beyond it the oldest lines leave the file;
/// on the devices they stay.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ChatLimits {
    /// One device's file.
    pub file: u64,
    /// All of a family.
    pub family: u64,
    /// The file is written anew once this much was added to it.
    pub added: u64,
    /// Most lines considered for a file.
    pub lines: usize,
}

impl Default for ChatLimits {
    fn default() -> Self {
        Self {
            file: 6 << 20,
            family: 24 << 20,
            added: 256 << 10,
            lines: 100_000,
        }
    }
}

/// What a page says about one profile.
#[derive(Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
struct Sheet {
    /// Sync id of the profile.
    p: String,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    l: Vec<Line>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    f: Vec<Forget>,
    /// «Keep conversations» and when it was changed.
    #[serde(skip_serializing_if = "Option::is_none")]
    k: Option<(bool, i64)>,
    /// Lines up to this time did not fit into the file.
    #[serde(skip_serializing_if = "is_zero")]
    floor: i64,
}

#[allow(clippy::trivially_copy_pass_by_ref)] // serde's signature
fn is_zero(n: &i64) -> bool {
    *n == 0
}

/// The file of this device as it was left.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(default)]
struct Own {
    #[serde(flatten)]
    at: PageCursor,
    modified_ms: Option<i64>,
    /// `family:epoch` of the key.
    key: String,
    /// Bytes added since it was written anew.
    added: u64,
    /// Its profiles and the time of their `keep`.
    profiles: BTreeMap<String, i64>,
    floor: i64,
}

/// The file of another device as it was read.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(default)]
struct Peer {
    #[serde(flatten)]
    at: PageCursor,
    size: u64,
    modified_ms: Option<i64>,
    floor: i64,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(default)]
struct State {
    own: Option<Own>,
    peers: BTreeMap<String, Peer>,
    /// The profiles and the key the others were read with.
    profiles: BTreeSet<String>,
    key: String,
    /// [`Catalog::restored_at`] of the last round.
    restored: i64,
    at_ms: i64,
    error: Option<String>,
    read_only: bool,
}

/// Where the sync of the conversations through files stands.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ChatFilesStatus {
    /// End of the last round that did its work (Unix ms).
    pub last_ms: Option<i64>,
    /// Stable code ([`pa_sync::backend::codes`]) of the last failure.
    pub error: Option<String>,
    /// The storage is only read.
    pub read_only: bool,
    /// The file of this device has conversations of the active profile;
    /// also after its sync was turned off, until the file could be cleaned.
    pub holds: bool,
    /// What the user deleted is not out of the files yet.
    pub deleting: bool,
    /// Lines up to this time are not in the files: they did not fit.
    pub older_only_here_ms: Option<i64>,
}

#[derive(Debug)]
enum Stop {
    /// The storage; the next round tries again.
    Storage(FolderError),
    /// A file is sealed with a key this device does not have yet.
    NewerKey,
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

fn denied(e: &Stop) -> bool {
    matches!(e, Stop::Storage(FolderError::Vfs(v)) if v.kind() == ErrorKind::PermissionDenied)
}

fn json<T: Serialize>(v: &T) -> Result<Vec<u8>, Stop> {
    serde_json::to_vec(v).map_err(|e| Stop::Local(Error::Sync(e.to_string())))
}

fn load(conn: &Connection, dest: Dest) -> Result<State, Error> {
    Ok(serde_json::from_str(&chat::sync_state(conn, dest)?).unwrap_or_default())
}

impl Catalog {
    /// Syncs the conversations through the files at `dest` on `vfs`, sealed
    /// with the family key; part of a round of cloud or folder sync. Never
    /// fails the round: what went wrong is in [`Catalog::chat_files_status`].
    /// Without a profile that syncs its conversations it asks `vfs` nothing.
    pub(crate) fn chat_round(&self, dest: Dest, trust: &dyn FolderTrust, vfs: &dyn Vfs) {
        let Some(key) = self.seal_key() else { return };
        if let Err(e) = self.chat_files_round(dest, trust, vfs, &key, ChatLimits::default()) {
            tracing::warn!(
                target: "pa_catalog::chat_history",
                dest = dest.as_str(),
                error = %e,
                "conversations not synced"
            );
        }
    }

    /// The round of [`Catalog::run_cloud_sync`] and
    /// [`Catalog::run_folder_sync`] with limits of its own. Returns whether
    /// something changed here.
    pub fn chat_files_round(
        &self,
        dest: Dest,
        trust: &dyn FolderTrust,
        vfs: &dyn Vfs,
        key: &SealKey,
        limits: ChatLimits,
    ) -> Result<bool, Error> {
        let conn = chat::connect(self.path())?;
        let profiles = chat::synced_profiles(&conn)?;
        let st = load(&conn, dest)?;
        if profiles.is_empty() && st.own.is_none() {
            return Ok(false);
        }
        // Lines that are being deleted are not written.
        chat::finish_forgets(&conn)?;
        let mut round = Round {
            conn: &conn,
            vfs,
            dest,
            me: trust.device_id(),
            trust,
            key,
            ours: format!("{}:{}", key.family(), key.epoch()),
            limits,
            profiles,
            st,
            changed: false,
            forgot: false,
            restored: self.restored_at(),
        };
        let done = round.run();
        let (mut st, changed, forgot) = (round.st, round.changed, round.forgot);
        let result = match done {
            Ok(()) => {
                st.at_ms = now_ms();
                (st.error, st.read_only) = (None, false);
                Ok(())
            }
            Err(e) if denied(&e) => {
                st.at_ms = now_ms();
                (st.error, st.read_only) = (None, true);
                Ok(())
            }
            Err(Stop::Storage(e)) => {
                st.error = Some(BackendError::from(e).code().to_owned());
                Ok(())
            }
            // The key comes with the family's letters.
            Err(Stop::NewerKey) => Ok(()),
            Err(Stop::Local(e)) => Err(e),
        };
        let text = serde_json::to_string(&st).map_err(|e| Error::Sync(e.to_string()))?;
        chat::set_sync_state(&conn, dest, &text)?;
        if forgot {
            wipe_copies(&conn, self.path());
        }
        if changed {
            self.chat.changed();
        }
        result.map(|()| changed)
    }

    /// Where the sync of the conversations through `dest` stands.
    pub fn chat_files_status(&self, dest: Dest) -> Result<ChatFilesStatus, Error> {
        let conn = chat::connect(self.path())?;
        let st = load(&conn, dest)?;
        let active = self.active_profile()?.sync_id;
        let own = st.own.iter().flat_map(|o| o.profiles.keys());
        let holds = own.clone().any(|p| *p == active);
        // The profiles that may have something there.
        let mut there: BTreeSet<i64> = chat::synced_profiles(&conn)?
            .into_iter()
            .map(|(id, _)| id)
            .collect();
        for p in own {
            there.extend(chat::profile_id(&conn, p)?);
        }
        let floor = st.floor();
        Ok(ChatFilesStatus {
            deleting: chat::unswept(&conn, dest)?
                .iter()
                .any(|u| there.contains(&u.0)),
            holds,
            last_ms: (st.at_ms > 0).then_some(st.at_ms),
            older_only_here_ms: (floor > 0).then_some(floor),
            error: st.error,
            read_only: st.read_only,
        })
    }
}

impl State {
    /// Lines up to here are in nobody's file because they did not fit.
    fn floor(&self) -> i64 {
        let peers = self.peers.values().map(|p| p.floor).max().unwrap_or(0);
        peers.max(self.own.as_ref().map_or(0, |o| o.floor))
    }
}

struct Round<'a> {
    conn: &'a Connection,
    vfs: &'a dyn Vfs,
    dest: Dest,
    me: &'a str,
    trust: &'a dyn FolderTrust,
    key: &'a SealKey,
    ours: String,
    limits: ChatLimits,
    /// The profiles that sync: `(id, sync id)`.
    profiles: Vec<(i64, String)>,
    st: State,
    changed: bool,
    /// Another device deleted something: the copies of the library too.
    forgot: bool,
    restored: i64,
}

/// What was in the pages of one file.
#[derive(Default)]
struct Taken {
    /// Text that is deleted here.
    dirty: bool,
    profiles: BTreeMap<String, i64>,
    floor: i64,
}

impl Round<'_> {
    fn run(&mut self) -> Result<(), Stop> {
        let mut files = pages::CHAT.list(self.vfs)?;
        let wanted: BTreeSet<String> = self.profiles.iter().map(|(_, p)| p.clone()).collect();
        if !wanted.is_subset(&self.st.profiles) || self.st.key != self.ours {
            // Something in the files was passed over: read them again.
            self.st.peers.clear();
        }
        (self.st.profiles, self.st.key) = (wanted, self.ours.clone());

        if self.profiles.is_empty() {
            // Sync was turned off: what this device wrote goes.
            pages::CHAT.remove(self.vfs, self.me)?;
            self.release(self.me)?;
            self.st.own = None;
            return Ok(());
        }

        self.read_others(&mut files)?;
        let mut anew = self.check_own(&files)?;

        let ids: Vec<i64> = self.profiles.iter().map(|(id, _)| *id).collect();
        let mut todo = chat::unswept(self.conn, self.dest)?;
        todo.retain(|u| ids.contains(&u.0));
        let erased = chat::erased(self.conn, self.dest)?;
        let me = self.me;
        for f in files.iter().filter(|f| f.device != me) {
            let away = f.modified_ms.is_some_and(|ms| ms < now_ms() - AWAY_MS);
            if !todo.is_empty() || (away && erased.contains(&f.device)) {
                self.sweep(&f.device)?;
            }
        }

        anew |= !todo.is_empty() || erased.iter().any(|d| d == self.me);
        anew |= self.st.own.as_ref().is_some_and(|o| {
            o.key != self.ours
                || o.added >= self.limits.added
                || o.profiles.keys().any(|p| !self.st.profiles.contains(p))
        });
        let before = now_ms() - PROMISE_MS;
        chat::expire_promises(self.conn, self.dest, before)?;
        if anew || !self.append()? {
            let count = files.iter().filter(|f| f.device != self.me).count() as u64 + 1;
            self.rewrite(self.limits.file.min(self.limits.family / count))?;
        }
        chat::set_swept(self.conn, self.dest, &todo)?;
        Ok(())
    }

    fn release(&self, device: &str) -> Result<(), Stop> {
        chat::release(self.conn, self.dest, device)?;
        Ok(())
    }

    fn save(&self) -> Result<(), Stop> {
        let text = serde_json::to_string(&self.st).map_err(|e| Error::Sync(e.to_string()))?;
        Ok(chat::set_sync_state(self.conn, self.dest, &text)?)
    }

    /// Reads what is new in the files of the others. Files of strangers
    /// leave `files`.
    fn read_others(&mut self, files: &mut Vec<PageFile>) -> Result<(), Stop> {
        let mut kept = Vec::new();
        for f in files.drain(..) {
            if f.device == self.me {
                kept.push(f);
                continue;
            }
            match self.trust.check_device(&f.device) {
                Ok(()) => {
                    self.read_other(&f)?;
                    kept.push(f);
                }
                Err(Refusal::Revoked) => {
                    // The key has changed since, nobody can read it.
                    self.release(&f.device)?;
                    self.st.peers.remove(&f.device);
                    match pages::CHAT.remove(self.vfs, &f.device).map_err(Stop::from) {
                        Err(e) if !denied(&e) => return Err(e),
                        _ => {}
                    }
                }
                Err(_) => {}
            }
        }
        *files = kept;
        let gone: Vec<String> = self
            .st
            .peers
            .keys()
            .filter(|d| !files.iter().any(|f| f.device == **d))
            .cloned()
            .collect();
        for device in gone {
            self.release(&device)?;
            self.st.peers.remove(&device);
        }
        Ok(())
    }

    fn read_other(&mut self, f: &PageFile) -> Result<(), Stop> {
        let known = self.st.peers.get(&f.device);
        if known.is_some_and(|p| {
            p.size == f.size && p.modified_ms.is_some() && p.modified_ms == f.modified_ms
        }) {
            return Ok(());
        }
        let floor = known.map_or(0, |p| p.floor);
        let r = pages::CHAT.read(self.vfs, self.key, &f.device, known.map(|p| &p.at))?;
        if r.other_epoch.is_some_and(|e| e > self.key.epoch()) {
            return Err(Stop::NewerKey);
        }
        if r.anew {
            self.release(&f.device)?;
            chat::set_erased(self.conn, self.dest, &f.device, false)?;
        }
        let taken = self.take(&r.pages, &f.device)?;
        if taken.dirty {
            chat::set_erased(self.conn, self.dest, &f.device, true)?;
        }
        self.st.peers.insert(
            f.device.clone(),
            Peer {
                at: r.cursor,
                size: f.size,
                modified_ms: f.modified_ms,
                floor: if r.anew {
                    taken.floor
                } else {
                    taken.floor.max(floor)
                },
            },
        );
        self.save()
    }

    /// Merges the pages of the file of `device`.
    fn take(
        &mut self,
        pages: &[impl std::ops::Deref<Target = Vec<u8>>],
        device: &str,
    ) -> Result<Taken, Stop> {
        let mut out = Taken::default();
        for page in pages {
            // A page of a newer build that does not fit is passed over.
            let Ok(sheet) = serde_json::from_slice::<Sheet>(page) else {
                continue;
            };
            out.floor = out.floor.max(sheet.floor);
            let keep_at = sheet.k.map_or(0, |(_, at)| at);
            let told = out.profiles.entry(sheet.p.clone()).or_default();
            *told = keep_at.max(*told);
            let Some(profile) = self.profile(&sheet.p) else {
                continue;
            };
            if !sheet.f.is_empty() && !chat::forget(self.conn, profile, &sheet.f)?.is_empty() {
                (self.changed, self.forgot) = (true, true);
            }
            if let Some((keep, at)) = sheet.k {
                self.changed |= chat::merge_keep(self.conn, profile, keep, at)?;
            }
            let origin = Origin::File {
                dest: self.dest,
                device,
            };
            for lines in sheet.l.chunks(MERGE_LINES) {
                let merged = chat::merge(self.conn, profile, lines, origin)?;
                self.changed |= merged.any();
                out.dirty |= merged.refused;
            }
        }
        Ok(out)
    }

    fn profile(&self, sync_id: &str) -> Option<i64> {
        self.profiles
            .iter()
            .find(|(_, p)| p == sync_id)
            .map(|(id, _)| *id)
    }

    /// Compares the own file with what was left there. Another one — the
    /// library went back in time, another device cleaned it — is read like
    /// a file of the others and carried on. `true`: write it anew.
    fn check_own(&mut self, files: &[PageFile]) -> Result<bool, Stop> {
        let Some(f) = files.iter().find(|f| f.device == self.me) else {
            // Never written, or the storage lost it.
            if self.st.own.take().is_some() {
                self.release(self.me)?;
            }
            self.st.restored = self.restored;
            return Ok(false);
        };
        if let Some(own) = &mut self.st.own
            && self.st.restored == self.restored
            && own.at.offset == f.size
            && ((own.modified_ms.is_some() && own.modified_ms == f.modified_ms)
                || pages::CHAT.generation(self.vfs, self.me)? == Some(own.at.generation))
        {
            own.modified_ms = f.modified_ms;
            return Ok(false);
        }
        let r = pages::CHAT.read(self.vfs, self.key, self.me, None)?;
        if r.other_epoch.is_some_and(|e| e > self.key.epoch()) {
            return Err(Stop::NewerKey);
        }
        self.release(self.me)?;
        let taken = self.take(&r.pages, self.me)?;
        let whole = r.other_epoch.is_none() && r.broken == 0 && r.cursor.offset == f.size;
        self.st.own = Some(Own {
            at: r.cursor,
            modified_ms: f.modified_ms,
            key: self.ours.clone(),
            added: 0,
            profiles: taken.profiles,
            floor: taken.floor,
        });
        self.st.restored = self.restored;
        self.save()?;
        Ok(taken.dirty || !whole)
    }

    /// Takes everything deleted here out of the file of `device`: what the
    /// user deleted in any profile, and the text a moderator deleted. The
    /// rest of the file stays, also what this device cannot use.
    fn sweep(&mut self, device: &str) -> Result<(), Stop> {
        let r = pages::CHAT.read(self.vfs, self.key, device, None)?;
        match r.other_epoch {
            Some(e) if e > self.key.epoch() => return Err(Stop::NewerKey),
            // Of a key nobody has any more: nothing in it can be read.
            Some(_) => {
                pages::CHAT.remove(self.vfs, device)?;
                self.release(device)?;
                self.st.peers.remove(device);
                return Ok(());
            }
            None => {}
        }
        let mut dirty = false;
        let mut out: Vec<Vec<u8>> = Vec::new();
        for page in &r.pages {
            let sheet = serde_json::from_slice::<Sheet>(page).ok();
            let profile = match &sheet {
                Some(s) => chat::profile_id(self.conn, &s.p)?,
                None => None,
            };
            let (Some(mut sheet), Some(profile)) = (sheet, profile) else {
                out.push(page.to_vec());
                continue;
            };
            let forgets = chat::forgets(self.conn, profile)?;
            let mut lines = Vec::with_capacity(sheet.l.len());
            for line in &sheet.l {
                let clean = self.clean(profile, line, &forgets)?;
                dirty |= clean.as_ref() != Some(line);
                lines.extend(clean);
            }
            sheet.l = lines;
            if !sheet.l.is_empty() || !sheet.f.is_empty() || sheet.k.is_some() || sheet.floor > 0 {
                out.push(json(&sheet)?);
            }
        }
        if dirty {
            let generation = next_generation(r.cursor.generation);
            pages::CHAT.rewrite(self.vfs, self.key, device, generation, &out)?;
            // Read again by the next round, like any file written anew.
            self.st.peers.remove(device);
        }
        Ok(chat::set_erased(self.conn, self.dest, device, false)?)
    }

    fn clean(&self, profile: i64, line: &Line, forgets: &[Forget]) -> Result<Option<Line>, Stop> {
        let Some(clean) = chat::scrub(line, forgets) else {
            return Ok(None);
        };
        // As it is here, if this device knows better.
        Ok(Some(
            match chat::get(self.conn, profile, &clean.message_id)? {
                Some(here)
                    if (here.deleted && !clean.deleted)
                        || (here.reply_text.is_empty() && !clean.reply_text.is_empty()) =>
                {
                    here
                }
                _ => clean,
            },
        ))
    }

    /// The first page of a profile: everything deleted, and `keep`.
    fn heads(&self, profile: i64, sync_id: &str, floor: i64) -> Result<Vec<Vec<u8>>, Stop> {
        let forgets = chat::forgets(self.conn, profile)?;
        let prefs = chat::prefs(self.conn, profile)?;
        let mut out = vec![json(&Sheet {
            p: sync_id.to_owned(),
            k: Some((prefs.keep, prefs.keep_at_ms)),
            floor,
            ..Sheet::default()
        })?];
        for f in forgets.chunks(PAGE_FORGETS) {
            out.push(json(&Sheet {
                p: sync_id.to_owned(),
                f: f.to_vec(),
                ..Sheet::default()
            })?);
        }
        Ok(out)
    }

    /// Adds what is new to the own file. `false`: it has to be written anew.
    fn append(&mut self) -> Result<bool, Stop> {
        let floor = self.st.floor();
        let mut out = Vec::new();
        let mut rows = Vec::new();
        let mut told = BTreeMap::new();
        for (id, sync_id) in &self.profiles {
            let lines = chat::lines_to_write(
                self.conn,
                self.dest,
                self.me,
                *id,
                floor,
                false,
                APPEND_LINES,
            )?;
            if lines.len() >= APPEND_LINES {
                return Ok(false);
            }
            let keep_at = chat::prefs(self.conn, *id)?.keep_at_ms;
            let known = self.st.own.as_ref().and_then(|o| o.profiles.get(sync_id));
            if known.map_or(!lines.is_empty() || keep_at > 0, |at| keep_at > *at) {
                out.extend(self.heads(*id, sync_id, 0)?);
                told.insert(sync_id.clone(), keep_at);
            }
            for page in lines.chunks(PAGE_LINES) {
                out.push(json(&sheet_of(sync_id, page))?);
            }
            rows.extend(lines);
        }
        if out.is_empty() {
            return Ok(true);
        }
        let Some(own) = self.st.own.clone() else {
            return Ok(false);
        };
        let at = pages::CHAT.append(self.vfs, self.key, self.me, &own.at, &out)?;
        let mut profiles = own.profiles;
        profiles.extend(told);
        self.st.own = Some(Own {
            added: own.added + (at.offset - own.at.offset),
            at,
            modified_ms: None,
            profiles,
            ..own
        });
        self.wrote(&rows, false)?;
        Ok(true)
    }

    /// Writes the own file anew: everything deleted, then the lines that no
    /// other file has, the newest first, up to `limit` bytes.
    fn rewrite(&mut self, limit: u64) -> Result<(), Stop> {
        let old = self.st.own.clone().unwrap_or_default();
        let mut floor = self.st.floor();
        let mut lines: Vec<(usize, i64, Line)> = Vec::new();
        for (n, (id, _)) in self.profiles.iter().enumerate() {
            let max = self.limits.lines;
            let found = chat::lines_to_write(self.conn, self.dest, self.me, *id, floor, true, max)?;
            if found.len() >= max
                && let Some((_, last)) = found.last()
            {
                floor = floor.max(last.ts_ms);
            }
            lines.extend(found.into_iter().map(|(row, l)| (n, row, l)));
        }
        lines.sort_by_key(|(_, row, _)| std::cmp::Reverse(*row));

        let mut size = 0;
        for (id, sync_id) in &self.profiles {
            for head in self.heads(*id, sync_id, floor)? {
                size += pages::CHAT.page_size(self.key, &head)?;
            }
        }
        let mut pages = Vec::new();
        let mut rows = Vec::new();
        let mut open: Vec<Vec<(i64, Line)>> = vec![Vec::new(); self.profiles.len()];
        let mut close = |n: usize, open: &mut Vec<Vec<(i64, Line)>>| -> Result<bool, Stop> {
            let lines = std::mem::take(&mut open[n]);
            if lines.is_empty() {
                return Ok(true);
            }
            let page = json(&sheet_of(&self.profiles[n].1, &lines))?;
            size += pages::CHAT.page_size(self.key, &page)?;
            if size > limit {
                open[n] = lines;
                return Ok(false);
            }
            pages.push(page);
            rows.extend(lines);
            Ok(true)
        };
        let mut fits = true;
        for (n, row, line) in lines {
            open[n].push((row, line));
            if open[n].len() == PAGE_LINES {
                fits = close(n, &mut open)?;
                if !fits {
                    break;
                }
            }
        }
        for n in 0..open.len() {
            fits = fits && close(n, &mut open)?;
        }
        if !fits {
            let newest = open.iter().flatten().map(|(_, l)| l.ts_ms).max();
            floor = floor.max(newest.unwrap_or(0));
        }

        let mut out = Vec::new();
        let mut profiles = BTreeMap::new();
        for (id, sync_id) in &self.profiles {
            out.extend(self.heads(*id, sync_id, floor)?);
            profiles.insert(sync_id.clone(), chat::prefs(self.conn, *id)?.keep_at_ms);
        }
        out.extend(pages);
        if self.st.own.is_none()
            && rows.is_empty()
            && out.len() == self.profiles.len()
            && profiles.values().all(|at| *at == 0)
        {
            // Nothing to tell yet.
            return Ok(());
        }
        let generation = next_generation(old.at.generation);
        let at = pages::CHAT.rewrite(self.vfs, self.key, self.me, generation, &out)?;
        self.st.own = Some(Own {
            at,
            modified_ms: None,
            key: self.ours.clone(),
            added: 0,
            profiles,
            floor,
        });
        self.wrote(&rows, true)
    }

    /// Notes that the own file has `rows` now; `anew`: only these.
    fn wrote(&self, rows: &[(i64, Line)], anew: bool) -> Result<(), Stop> {
        let tx = self
            .conn
            .unchecked_transaction()
            .map_err(pa_library::Error::from)?;
        if anew {
            chat::release(&tx, self.dest, self.me)?;
        }
        // A line deleted while the file went out: once more, next time.
        let same = chat::written(&tx, self.dest, self.me, rows)?;
        if anew || !same {
            chat::set_erased(&tx, self.dest, self.me, !same)?;
        }
        self.save()?;
        tx.commit().map_err(pa_library::Error::from)?;
        Ok(())
    }
}

fn sheet_of(sync_id: &str, lines: &[(i64, Line)]) -> Sheet {
    Sheet {
        p: sync_id.to_owned(),
        l: lines.iter().map(|(_, l)| l.clone()).collect(),
        ..Sheet::default()
    }
}

/// Another one than `old`, also with a clock that went back.
fn next_generation(old: u64) -> u64 {
    u64::try_from(now_ms()).unwrap_or(0).max(old + 1)
}
