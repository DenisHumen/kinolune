// SPDX-License-Identifier: MPL-2.0
//! Merged state: one last-writer-wins register per field.
//!
//! A register keeps the value of the op with the greatest `(hlc, op_id)`.
//! That order is total, so applying the same set of ops in any order, any
//! number of times, gives the same state (commutative, idempotent). No CRDT
//! library is needed (docs/research/04 §1.8).
//!
//! "Watched" lives in its own register that only [`OpBody::Watched`] and
//! [`OpBody::Unwatch`] write: a progress update from a device that has not
//! seen the mark yet never clears it, and an unwatch wins only with a newer
//! HLC than the mark (monotonic "watched").

use std::collections::BTreeMap;

use pa_model::{MediaKey, MediaKind};

use crate::hlc::Hlc;
use crate::op::{Op, OpBody, OpId, UploadPhase};

/// Order key of a register write.
pub type Stamp = (Hlc, OpId);

/// A last-writer-wins register.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Reg<T> {
    pub value: T,
    pub stamp: Stamp,
}

/// Position part of the playback state of one item.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Position {
    pub kind: MediaKind,
    pub position_ms: u64,
    pub duration_ms: Option<u64>,
}

/// Name and type of a playlist.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PlaylistMeta {
    pub name: String,
    pub video: bool,
}

/// `(profile sync_id, id)`.
pub type ProfileKey<K> = (String, K);

/// The merged sync state of one household. Deleted values stay as `None`
/// tombstones so a late, older write cannot bring them back.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct SyncState {
    pub progress: BTreeMap<ProfileKey<MediaKey>, Reg<Position>>,
    pub watched: BTreeMap<ProfileKey<MediaKey>, Reg<bool>>,
    pub favorites: BTreeMap<ProfileKey<String>, Reg<bool>>,
    pub ratings: BTreeMap<ProfileKey<String>, Reg<Option<u8>>>,
    pub playlists: BTreeMap<ProfileKey<String>, Reg<Option<PlaylistMeta>>>,
    pub playlist_items: BTreeMap<ProfileKey<String>, Reg<Vec<MediaKey>>>,
    pub folder_rules: BTreeMap<String, Reg<Option<String>>>,
    pub settings: BTreeMap<String, Reg<Option<String>>>,
    pub twitch_follows: BTreeMap<ProfileKey<String>, Reg<bool>>,
    /// Synced sources by sync id: `true` while it exists, `false` after a
    /// `source.delete` (SYNC-010). The settings themselves live in the
    /// library (`sources`), which keeps its own stamps across restarts.
    pub sources: BTreeMap<String, Reg<bool>>,
    /// Synced profiles by sync id: `true` while it exists, `false` after a
    /// `profile.delete` (SYNC-009). Settings live in the library.
    pub profiles: BTreeMap<String, Reg<bool>>,
    /// User categories (SYNC-013) by `(profile, category sync id)`: the
    /// name, `None` after a `category.delete`.
    pub categories: BTreeMap<ProfileKey<String>, Reg<Option<String>>>,
    /// Category membership by `(profile, category, target)`.
    pub category_items: BTreeMap<LabelKey, Reg<bool>>,
    /// Tags of items by `(profile, tag name key, target)`.
    pub tags: BTreeMap<LabelKey, Reg<bool>>,
    /// Library uploads (LIB-028) by upload id: the newest step and its
    /// info. The library keeps them in `live_uploads`.
    pub uploads: BTreeMap<String, Reg<(UploadPhase, String)>>,
    /// Shared Twitch sign-in (TWI-045) by profile: the account with its
    /// sealed tokens, `None` after "sign out on all devices".
    pub twitch_auth: BTreeMap<String, Reg<Option<crate::twitch_auth::SharedAccount>>>,
    /// Whether a device takes the shared sign-in, by `(profile, device)`.
    pub twitch_auth_devices: BTreeMap<ProfileKey<String>, Reg<bool>>,
}

/// `(profile sync_id, category sync id or tag name key, item target)`.
pub type LabelKey = (String, String, String);

/// Writes `value` if `stamp` is newer than the register. Returns true if the
/// register changed.
fn lww<K: Ord, V>(map: &mut BTreeMap<K, Reg<V>>, key: K, stamp: &Stamp, value: V) -> bool {
    match map.get(&key) {
        Some(reg) if reg.stamp >= *stamp => false,
        _ => {
            map.insert(
                key,
                Reg {
                    value,
                    stamp: stamp.clone(),
                },
            );
            true
        }
    }
}

impl SyncState {
    /// Applies one op. Returns true if any register changed; false for a
    /// duplicate or an op older than what is already known.
    pub fn apply(&mut self, op: &Op) -> bool {
        let stamp: Stamp = (op.hlc.clone(), op.op_id);
        let s = &stamp;
        match op.body.clone() {
            OpBody::ProgressUpsert {
                profile,
                key,
                kind,
                position_ms,
                duration_ms,
            } => {
                let pos = Position {
                    kind,
                    position_ms,
                    duration_ms,
                };
                lww(&mut self.progress, (profile, key), s, pos)
            }
            OpBody::Watched { profile, key } => lww(&mut self.watched, (profile, key), s, true),
            OpBody::Unwatch { profile, key } => lww(&mut self.watched, (profile, key), s, false),
            OpBody::Favorite {
                profile,
                target,
                favorite,
            } => lww(&mut self.favorites, (profile, target), s, favorite),
            OpBody::Rating {
                profile,
                target,
                rating,
            } => lww(&mut self.ratings, (profile, target), s, rating),
            OpBody::PlaylistUpsert {
                profile,
                playlist,
                name,
                video,
            } => {
                let meta = PlaylistMeta { name, video };
                lww(&mut self.playlists, (profile, playlist), s, Some(meta))
            }
            OpBody::PlaylistDelete { profile, playlist } => {
                lww(&mut self.playlists, (profile, playlist), s, None)
            }
            OpBody::PlaylistItems {
                profile,
                playlist,
                items,
                also: _,
            } => lww(&mut self.playlist_items, (profile, playlist), s, items),
            OpBody::FolderRule { rule_key, rule } => lww(&mut self.folder_rules, rule_key, s, rule),
            OpBody::Setting { key, value } => lww(&mut self.settings, key, s, value),
            OpBody::TwitchFollow {
                profile,
                channel_id,
                followed,
            } => lww(&mut self.twitch_follows, (profile, channel_id), s, followed),
            OpBody::SourceUpsert { source, .. } => lww(&mut self.sources, source, s, true),
            OpBody::SourceDelete { source, .. } => lww(&mut self.sources, source, s, false),
            OpBody::ProfileUpsert { profile, .. } => lww(&mut self.profiles, profile, s, true),
            OpBody::ProfileDelete { profile } => lww(&mut self.profiles, profile, s, false),
            OpBody::CategoryUpsert {
                profile,
                category,
                name,
            } => lww(&mut self.categories, (profile, category), s, Some(name)),
            OpBody::CategoryDelete { profile, category } => {
                lww(&mut self.categories, (profile, category), s, None)
            }
            OpBody::CategoryItem {
                profile,
                category,
                target,
                member,
            } => lww(
                &mut self.category_items,
                (profile, category, target),
                s,
                member,
            ),
            OpBody::TagSet {
                profile,
                tag,
                target,
                tagged,
            } => {
                let key = pa_library::labels::name_key(&tag);
                lww(&mut self.tags, (profile, key, target), s, tagged)
            }
            OpBody::UploadEvent {
                upload,
                phase,
                info,
            } => lww(&mut self.uploads, upload, s, (phase, info)),
            OpBody::TwitchAuthSet {
                profile,
                user_id,
                login,
                secret,
            } => {
                let account = crate::twitch_auth::SharedAccount {
                    user_id,
                    login,
                    sealed: secret,
                };
                lww(&mut self.twitch_auth, profile, s, Some(account))
            }
            OpBody::TwitchAuthClear { profile, .. } => lww(&mut self.twitch_auth, profile, s, None),
            OpBody::TwitchAuthDevice {
                profile,
                device,
                active,
            } => lww(&mut self.twitch_auth_devices, (profile, device), s, active),
        }
    }

    /// Every register with the stamp of the op that won it; the names are
    /// those of [`OpBody::register`] (SYNC-017).
    pub fn registers(&self) -> Vec<(String, &Stamp)> {
        const S: char = '\u{1f}';
        let mut out: Vec<(String, &Stamp)> = Vec::new();
        let mut two = |kind: &str, a: &str, b: &dyn std::fmt::Display, stamp| {
            out.push((format!("{kind}{S}{a}{S}{b}"), stamp));
        };
        for ((p, k), r) in &self.progress {
            two("progress", p, k, &r.stamp);
        }
        for ((p, k), r) in &self.watched {
            two("watched", p, k, &r.stamp);
        }
        for ((p, t), r) in &self.favorites {
            two("favorite", p, t, &r.stamp);
        }
        for ((p, t), r) in &self.ratings {
            two("rating", p, t, &r.stamp);
        }
        for ((p, t), r) in &self.playlists {
            two("playlist", p, t, &r.stamp);
        }
        for ((p, t), r) in &self.playlist_items {
            two("playlist_items", p, t, &r.stamp);
        }
        for (k, r) in &self.folder_rules {
            two("folder_rule", "", k, &r.stamp);
        }
        for (k, r) in &self.settings {
            two("setting", "", k, &r.stamp);
        }
        for ((p, t), r) in &self.twitch_follows {
            two("twitch_follow", p, t, &r.stamp);
        }
        for (k, r) in &self.sources {
            two("source", "", k, &r.stamp);
        }
        for (k, r) in &self.profiles {
            two("profile", "", k, &r.stamp);
        }
        for ((p, t), r) in &self.categories {
            two("category", p, t, &r.stamp);
        }
        for ((p, c, t), r) in &self.category_items {
            out.push((format!("category_item{S}{p}{S}{c}{S}{t}"), &r.stamp));
        }
        for ((p, k, t), r) in &self.tags {
            out.push((format!("tag{S}{p}{S}{k}{S}{t}"), &r.stamp));
        }
        for (k, r) in &self.uploads {
            out.push((format!("upload{S}{S}{k}"), &r.stamp));
        }
        for (k, r) in &self.twitch_auth {
            out.push((format!("twitch_auth{S}{S}{k}"), &r.stamp));
        }
        for ((p, d), r) in &self.twitch_auth_devices {
            out.push((format!("twitch_auth_device{S}{p}{S}{d}"), &r.stamp));
        }
        out
    }

    /// Forgets the registers won by `ops`: tombstones the whole cluster
    /// holds ([`crate::nodelog::Compacted::tombstones`], SYNC-019). Returns
    /// how many registers went.
    pub fn forget(&mut self, ops: &std::collections::BTreeSet<OpId>) -> usize {
        fn drop_in<K: Ord, V>(
            map: &mut BTreeMap<K, Reg<V>>,
            ops: &std::collections::BTreeSet<OpId>,
        ) -> usize {
            let before = map.len();
            map.retain(|_, r| !ops.contains(&r.stamp.1));
            before - map.len()
        }
        if ops.is_empty() {
            return 0;
        }
        drop_in(&mut self.progress, ops)
            + drop_in(&mut self.watched, ops)
            + drop_in(&mut self.favorites, ops)
            + drop_in(&mut self.ratings, ops)
            + drop_in(&mut self.playlists, ops)
            + drop_in(&mut self.playlist_items, ops)
            + drop_in(&mut self.folder_rules, ops)
            + drop_in(&mut self.settings, ops)
            + drop_in(&mut self.twitch_follows, ops)
            + drop_in(&mut self.sources, ops)
            + drop_in(&mut self.profiles, ops)
            + drop_in(&mut self.categories, ops)
            + drop_in(&mut self.category_items, ops)
            + drop_in(&mut self.tags, ops)
            + drop_in(&mut self.uploads, ops)
            + drop_in(&mut self.twitch_auth, ops)
            + drop_in(&mut self.twitch_auth_devices, ops)
    }

    /// Digest of this state (SYNC-017, [`crate::nodelog::Digest`]).
    pub fn digest(&self) -> crate::nodelog::Digest {
        let regs = self.registers();
        crate::nodelog::Digest::from_leaves(regs.iter().map(|(r, s)| (r.as_str(), s.1)))
    }

    /// Whether `key` is watched on `profile`.
    pub fn is_watched(&self, profile: &str, key: &MediaKey) -> bool {
        self.watched
            .get(&(profile.to_owned(), key.clone()))
            .is_some_and(|r| r.value)
    }

    /// Items of a live (not deleted) playlist.
    pub fn playlist(&self, profile: &str, playlist: &str) -> Option<(&PlaylistMeta, &[MediaKey])> {
        let id = (profile.to_owned(), playlist.to_owned());
        let meta = self.playlists.get(&id)?.value.as_ref()?;
        let items = self
            .playlist_items
            .get(&id)
            .map_or(&[][..], |r| r.value.as_slice());
        Some((meta, items))
    }
}
