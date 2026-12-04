// SPDX-License-Identifier: MPL-2.0
//! Several equal servers as one library (SRV-022, ADR-0193 «Семья
//! серверов», step 1: the union on the client).
//!
//! [`Family`] holds a signed-in [`Client`] per server of the user and
//! builds one catalog of all of them with [`crate::union::unite`]: a work on
//! two servers is one entry with two sources. A server that does not answer
//! (switched off, no network, a timeout) is left out **silently**: its
//! sources disappear, an entry disappears only when no source is left, and
//! everything comes back on the next [`Family::catalog`] once the server
//! answers again. Only a server that wants a new sign-in is reported apart
//! ([`FamilyCatalog::needs_sign_in`]): the user has to act on it.
//!
//! No server is a leader; the order of the clients only picks whose
//! metadata an entry shows. Every call blocks on the network (ADR-0013).

use std::sync::Arc;

use crate::model::{ItemQuery, ListKind};
use crate::union::{ServerCatalog, UnitedItem, unite};
use crate::{Client, Error, Result};

/// Largest page asked for while reading a whole catalog.
const PAGE: u64 = 500;

/// The servers of one user.
#[derive(Clone, Default)]
pub struct Family {
    members: Vec<Arc<Client>>,
}

/// One catalog of every server that answered.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct FamilyCatalog {
    /// The united entries, in order of first appearance.
    pub items: Vec<UnitedItem>,
    /// Servers that answered (their ids).
    pub online: Vec<String>,
    /// Servers that did not answer (their addresses): left out silently,
    /// for a status badge in settings, not for an error on screen.
    pub offline: Vec<String>,
    /// Servers that want a new sign-in or whose certificate changed (their
    /// addresses): the user has to act, so this is not hidden.
    pub needs_sign_in: Vec<String>,
    /// Address of each server that answered, by server id (SRV-025: the
    /// app finds its source of a server by the address).
    pub addresses: std::collections::BTreeMap<String, String>,
}

impl Family {
    /// A family of the signed-in `clients`, one per server.
    #[must_use]
    pub fn new(clients: Vec<Arc<Client>>) -> Self {
        Self { members: clients }
    }

    /// The clients, in order.
    #[must_use]
    pub fn members(&self) -> &[Arc<Client>] {
        &self.members
    }

    /// Adds the client of another server.
    pub fn add(&mut self, client: Arc<Client>) {
        self.members.push(client);
    }

    /// Movies or shows of every server that answers, united. Servers are
    /// asked in parallel; one that fails is left out without an error.
    #[must_use]
    pub fn catalog(&self, kind: ListKind) -> FamilyCatalog {
        self.gather(|client| read_catalog(client, kind))
    }

    /// Search on every server that answers, united (SRV-025): a work found
    /// on two servers is one entry with two sources.
    #[must_use]
    pub fn search(&self, text: &str, limit: u32) -> FamilyCatalog {
        self.gather(|client| {
            Ok(ServerCatalog {
                server_id: client.server_id()?,
                items: client.search(text, limit)?,
            })
        })
    }

    fn gather(&self, read: impl Fn(&Client) -> Result<ServerCatalog> + Sync) -> FamilyCatalog {
        let read = &read;
        let answers: Vec<_> = std::thread::scope(|scope| {
            let tasks: Vec<_> = self
                .members
                .iter()
                .map(|client| scope.spawn(move || read(client)))
                .collect();
            tasks
                .into_iter()
                .map(|t| {
                    t.join()
                        .unwrap_or_else(|_| Err(Error::Network("panicked".into())))
                })
                .collect()
        });
        let mut out = FamilyCatalog::default();
        let mut catalogs = Vec::new();
        for (client, answer) in self.members.iter().zip(answers) {
            match answer {
                Ok(catalog) => {
                    out.online.push(catalog.server_id.clone());
                    out.addresses
                        .insert(catalog.server_id.clone(), client.address().to_owned());
                    catalogs.push(catalog);
                }
                Err(Error::Unauthorized(_) | Error::Untrusted(_)) => {
                    out.needs_sign_in.push(client.address().to_owned());
                }
                Err(_) => out.offline.push(client.address().to_owned()),
            }
        }
        // Only answering servers are in `catalogs`, and an item copy of
        // one server can name a source on another one (a server that
        // already merged): keep only sources of servers that answered.
        let online = out.online.clone();
        out.items = unite(&catalogs, |id| online.iter().any(|o| o == id));
        out
    }
}

/// The whole catalog of one server.
fn read_catalog(client: &Client, kind: ListKind) -> Result<ServerCatalog> {
    let server_id = client.server_id()?;
    let mut items = Vec::new();
    loop {
        let page = client.items(ItemQuery {
            kind,
            offset: items.len() as u64,
            limit: PAGE,
            ..ItemQuery::default()
        })?;
        let got = page.items.len();
        items.extend(page.items);
        if got == 0 || items.len() as u64 >= page.total {
            break;
        }
    }
    Ok(ServerCatalog { server_id, items })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{Config, Trust};

    #[test]
    fn a_server_that_does_not_answer_is_left_out_silently() {
        // Nothing listens on port 9 of loopback (discard is never served).
        let client = Client::new(
            &Config::new(
                "https://127.0.0.1:9",
                Trust::Pinned(crate::Fingerprint::of_der(b"x")),
            )
            .unwrap(),
        )
        .unwrap()
        // Signed in earlier: the call goes to the network.
        .with_refresh_token("an old refresh token", None);
        let family = Family::new(vec![Arc::new(client)]);
        let catalog = family.catalog(ListKind::Movies);
        assert!(catalog.items.is_empty());
        assert_eq!(catalog.offline, ["https://127.0.0.1:9"]);
        assert!(catalog.online.is_empty() && catalog.needs_sign_in.is_empty());
    }

    #[test]
    fn an_empty_family_has_an_empty_catalog() {
        assert_eq!(
            Family::default().catalog(ListKind::Shows),
            FamilyCatalog::default()
        );
    }
}
