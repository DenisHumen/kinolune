// SPDX-License-Identifier: MPL-2.0
//! Several equal servers in one library (SRV-022, ADR-0193 «Семья
//! серверов»): the catalogs of the servers are united on the client
//! ([`crate::family::Family`] reads them and calls [`unite`]).
//!
//! Rules: a work with the same provider id (TMDB today) on several servers
//! is one entry with several [`ItemSource`]s; anything without a provider
//! id stays per server (keyed by its global id `<server_id>:<id>`). The
//! sources of servers that are offline are dropped silently, and an entry
//! disappears only when it has no sources left. No server is a leader:
//! the order of the catalogs only picks which copy's metadata is shown.

use std::collections::HashMap;

use crate::model::{Item, ItemKind, ItemSource};

/// The catalog of one server: its id and its items.
#[derive(Debug, Clone)]
pub struct ServerCatalog {
    /// Stable id of the server ([`crate::Client::server_id`]).
    pub server_id: String,
    /// Its items (one kind or mixed).
    pub items: Vec<Item>,
}

/// An entry of the united catalog.
#[derive(Debug, Clone, PartialEq)]
pub struct UnitedItem {
    /// Key of the entry: `tmdb:<kind>:<id>`, or the global id of the item.
    pub key: String,
    /// Metadata of the first online copy.
    pub item: Item,
    /// Every online copy, in catalog order.
    pub sources: Vec<ItemSource>,
}

fn key(item: &Item, server_id: &str) -> String {
    match (item.kind, item.tmdb_id) {
        (ItemKind::Movie, Some(id)) => format!("tmdb:movie:{id}"),
        (ItemKind::Show, Some(id)) => format!("tmdb:tv:{id}"),
        _ => item.global_id(server_id),
    }
}

fn sources(item: &Item, server_id: &str) -> Vec<ItemSource> {
    if item.sources.is_empty() {
        vec![ItemSource {
            server_id: server_id.to_owned(),
            library_id: item.library_id,
            path: item.path.clone(),
            content_id: None,
        }]
    } else {
        item.sources.clone()
    }
}

/// Unites the catalogs of several servers; `online` tells which servers
/// answer now. Entries keep the order of first appearance.
#[must_use]
pub fn unite(catalogs: &[ServerCatalog], online: impl Fn(&str) -> bool) -> Vec<UnitedItem> {
    let mut out: Vec<UnitedItem> = Vec::new();
    let mut at: HashMap<String, usize> = HashMap::new();
    for catalog in catalogs {
        for item in &catalog.items {
            let live: Vec<_> = sources(item, &catalog.server_id)
                .into_iter()
                .filter(|s| online(&s.server_id))
                .collect();
            if live.is_empty() {
                continue;
            }
            let key = key(item, &catalog.server_id);
            if let Some(&i) = at.get(&key) {
                for s in live {
                    let at = |o: &ItemSource| (o.server_id.clone(), o.library_id, o.path.clone());
                    if !out[i].sources.iter().any(|o| at(o) == at(&s)) {
                        out[i].sources.push(s);
                    }
                }
            } else {
                at.insert(key.clone(), out.len());
                out.push(UnitedItem {
                    key,
                    item: item.clone(),
                    sources: live,
                });
            }
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn movie(id: &str, title: &str, tmdb: Option<i64>, path: &str) -> Item {
        serde_json::from_value(serde_json::json!({
            "id": id, "kind": "movie", "title": title, "library_id": 1,
            "path": path, "tmdb_id": tmdb,
        }))
        .unwrap()
    }

    fn catalogs() -> Vec<ServerCatalog> {
        vec![
            ServerCatalog {
                server_id: "nas".into(),
                items: vec![
                    movie("m1", "Dune", Some(438_631), "Dune.mkv"),
                    movie("m2", "Home video", None, "home.mkv"),
                ],
            },
            ServerCatalog {
                server_id: "pc".into(),
                items: vec![
                    movie("m7", "Dune", Some(438_631), "Movies/Dune 4K.mkv"),
                    movie("m8", "Home video", None, "home.mkv"),
                ],
            },
        ]
    }

    #[test]
    fn same_work_on_two_servers_is_one_entry_with_two_sources() {
        let all = unite(&catalogs(), |_| true);
        assert_eq!(all.len(), 3, "Dune once, two different home videos");
        assert_eq!(all[0].key, "tmdb:movie:438631");
        let servers: Vec<_> = all[0].sources.iter().map(|s| &s.server_id).collect();
        assert_eq!(servers, ["nas", "pc"]);
        assert_eq!(all[1].key, "nas:m2");
        assert_eq!(all[2].key, "pc:m8");
    }

    #[test]
    fn offline_server_drops_only_its_sources() {
        let all = unite(&catalogs(), |s| s != "nas");
        let keys: Vec<_> = all.iter().map(|u| u.key.as_str()).collect();
        assert_eq!(keys, ["tmdb:movie:438631", "pc:m8"]);
        assert_eq!(all[0].sources.len(), 1);
        assert_eq!(all[0].sources[0].path, "Movies/Dune 4K.mkv");
        assert!(unite(&catalogs(), |_| false).is_empty());
    }

    #[test]
    fn sources_from_the_server_are_kept() {
        let mut c = catalogs();
        c[0].items[0] = serde_json::from_value(serde_json::json!({
            "id": "m1", "kind": "movie", "title": "Dune", "library_id": 3,
            "path": "a.mkv", "tmdb_id": 438_631, "uid": "nas:m1",
            "sources": [{"server_id": "nas", "library_id": 3, "path": "a.mkv"}],
        }))
        .unwrap();
        let all = unite(&c, |_| true);
        assert_eq!(all[0].sources[0].library_id, 3);
        assert_eq!(all[0].item.global_id("ignored"), "nas:m1");
    }
}
