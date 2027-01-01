// SPDX-License-Identifier: MPL-2.0
//! Posters and backdrops from the user's own servers (SRV-036): a picture
//! the server at home has is not fetched from its provider by every device.
//!
//! A server that is silent or slow is left alone for a minute, and away from
//! home behind a relay it is not asked at all: the provider is nearer.

use std::collections::HashMap;
use std::sync::mpsc::{RecvTimeoutError, sync_channel};
use std::sync::{Arc, Mutex, PoisonError, Weak};
use std::time::{Duration, Instant};

use pa_metadata::shared::{AnswerSource, is_shared_picture};

use crate::Catalog;

/// A picture that takes the server longer comes from the provider.
const PATIENCE: Duration = Duration::from_secs(4);
/// A server that did not answer is left alone for this long.
const SILENT: Duration = Duration::from_secs(60);
/// How long the list of servers is taken as it was.
const SERVERS: Duration = Duration::from_secs(10);

type Servers = Vec<(i64, Arc<dyn AnswerSource>)>;

/// Pictures the servers of a library have. Cheap to ask when there is none.
pub struct ServerPictures {
    catalog: Weak<Catalog>,
    servers: Mutex<Option<(Instant, Servers)>>,
    silent: Mutex<HashMap<i64, Instant>>,
    patience: Duration,
}

impl ServerPictures {
    /// For the servers among the sources of `catalog`, which may be closed
    /// meanwhile.
    #[must_use]
    pub fn new(catalog: &Arc<Catalog>) -> Self {
        Self {
            catalog: Arc::downgrade(catalog),
            servers: Mutex::default(),
            silent: Mutex::default(),
            patience: PATIENCE,
        }
    }

    fn servers(&self) -> Servers {
        let mut known = self.servers.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some((at, servers)) = &*known
            && at.elapsed() < SERVERS
        {
            return servers.clone();
        }
        let Some(catalog) = self.catalog.upgrade() else {
            return Vec::new();
        };
        let connector = catalog.connector();
        let servers: Servers = catalog
            .sources()
            .unwrap_or_default()
            .iter()
            .filter_map(|s| Some((s.id, connector.answers(s)?)))
            .collect();
        *known = Some((Instant::now(), servers.clone()));
        servers
    }

    /// The picture at `url` of a provider. `None`: ask the provider. Blocks
    /// on the network, but not for long.
    #[must_use]
    pub fn get(&self, url: &str) -> Option<Vec<u8>> {
        if !is_shared_picture(url) {
            return None;
        }
        for (id, server) in self.servers() {
            let rests =
                |m: &HashMap<i64, Instant>| m.get(&id).is_some_and(|t| t.elapsed() < SILENT);
            if rests(&self.silent.lock().unwrap_or_else(PoisonError::into_inner)) {
                continue;
            }
            let (tx, rx) = sync_channel(1);
            let asked = url.to_owned();
            let spawned = std::thread::Builder::new()
                .name("server-picture".into())
                .spawn(move || {
                    let _ = tx.send(server.picture(&asked));
                });
            if spawned.is_err() {
                return None;
            }
            match rx.recv_timeout(self.patience) {
                Ok(Ok(Some(body))) => return Some(body),
                Ok(Ok(None)) => {}
                Ok(Err(_)) | Err(RecvTimeoutError::Timeout | RecvTimeoutError::Disconnected) => {
                    tracing::debug!("own server not asked for pictures for a while");
                    self.silent
                        .lock()
                        .unwrap_or_else(PoisonError::into_inner)
                        .insert(id, Instant::now());
                }
            }
        }
        None
    }
}

#[cfg(test)]
mod tests {
    use std::collections::HashMap;
    use std::sync::atomic::{AtomicUsize, Ordering};

    use pa_metadata::cache::{CacheEntry, CacheError};
    use pa_vfs::Vfs;

    use super::*;
    use crate::{Connector, Error, Source};

    const POSTER: &str = "https://image.tmdb.org/t/p/w342/a.jpg";

    /// A server: what it says about every picture (`None`: it is off), and
    /// after how long.
    #[derive(Debug)]
    struct Server {
        says: Option<Option<Vec<u8>>>,
        after: Duration,
        asked: AtomicUsize,
    }

    #[derive(Debug, Clone)]
    struct At(Arc<Server>);

    impl AnswerSource for At {
        fn answers(&self, _: &[String]) -> Result<HashMap<String, CacheEntry>, CacheError> {
            Ok(HashMap::new())
        }

        fn picture(&self, _: &str) -> Result<Option<Vec<u8>>, CacheError> {
            self.0.asked.fetch_add(1, Ordering::SeqCst);
            std::thread::sleep(self.0.after);
            self.0.says.clone().ok_or_else(|| CacheError("off".into()))
        }
    }

    impl Connector for At {
        fn connect(&self, _: &Source) -> Result<Arc<dyn Vfs>, Error> {
            Err(Error::Io("not here".into()))
        }

        fn answers(&self, _: &Source) -> Option<Arc<dyn AnswerSource>> {
            Some(Arc::new(self.clone()))
        }
    }

    fn home(
        says: Option<Option<Vec<u8>>>,
        after: Duration,
    ) -> (
        (Arc<Catalog>, tempfile::TempDir),
        ServerPictures,
        Arc<Server>,
    ) {
        let dir = tempfile::tempdir().unwrap();
        let catalog = Arc::new(Catalog::open(dir.path().join("l.db")).unwrap());
        catalog
            .add_source(None, "local", "Home", dir.path().to_str().unwrap(), None)
            .unwrap();
        let server = Arc::new(Server {
            says,
            after,
            asked: AtomicUsize::new(0),
        });
        catalog.set_connector(Arc::new(At(Arc::clone(&server))));
        let pictures = ServerPictures {
            patience: Duration::from_millis(100),
            ..ServerPictures::new(&catalog)
        };
        ((catalog, dir), pictures, server)
    }

    #[test]
    fn the_server_gives_what_it_has() {
        let (_catalog, pictures, server) = home(Some(Some(vec![1, 2])), Duration::ZERO);
        assert_eq!(pictures.get(POSTER), Some(vec![1, 2]));
        // Not a picture that may be told on: nobody is asked.
        assert_eq!(pictures.get("https://assets.fanart.tv/a.jpg"), None);
        assert_eq!(server.asked.load(Ordering::SeqCst), 1);
    }

    #[test]
    fn a_picture_it_does_not_have_does_not_silence_it() {
        let (_catalog, pictures, server) = home(Some(None), Duration::ZERO);
        assert_eq!(pictures.get(POSTER), None);
        assert_eq!(pictures.get(POSTER), None);
        assert_eq!(server.asked.load(Ordering::SeqCst), 2);
    }

    #[test]
    fn a_silent_or_slow_server_is_left_alone() {
        for (says, after) in [
            (None, Duration::ZERO),
            (Some(Some(vec![1])), Duration::from_millis(600)),
        ] {
            let (_catalog, pictures, server) = home(says, after);
            assert_eq!(pictures.get(POSTER), None);
            assert_eq!(pictures.get(POSTER), None);
            assert_eq!(server.asked.load(Ordering::SeqCst), 1);
        }
    }

    #[test]
    fn a_closed_library_has_no_servers() {
        let (catalog, pictures, _) = home(Some(Some(vec![1])), Duration::ZERO);
        drop(catalog.0);
        assert_eq!(pictures.get(POSTER), None);
    }
}
