// SPDX-License-Identifier: MPL-2.0
//! The ready library over the home network: bodies of the sealed `chat`
//! messages ([`pa_sync::chat`]), which a build without it passes over.
//!
//! When two devices come within reach each says what it has as the hashes of
//! 256 buckets of ids (`readyhave`). The other asks for the ids of the
//! buckets that differ (`readyask`, `readylist`), then for the things it
//! does not have (`readyget`, `readyitems`), one delivery after another: the
//! next one is asked for when the last is stored, so a slow device is not
//! flooded. Whatever is lost on the way is found by the next comparison.

use std::collections::{BTreeMap, HashMap, HashSet, VecDeque};
use std::time::{Duration, Instant};

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD_NO_PAD;
use pa_sync::pages::{pack, unpack};
use serde::{Deserialize, Serialize};

use super::{
    ARRIVING, Mine, Parcel, Place, by_worth, fetch, lives, lock, now_s, open_cache, weight,
};
use crate::{Catalog, Error};

/// JSON of one delivery before it is packed.
const PARCEL: usize = 400 * 1024;
/// The packed text of a delivery; a message takes 120 KB.
const TEXT: usize = 100 * 1024;
/// Largest delivery taken, unpacked.
const MAX_PARCEL: usize = 4 << 20;
/// Ids in one message.
const IDS: usize = 2500;
/// Ids asked for at once.
const ASK: usize = 400;
/// The others hear of changes this often.
const NEWS: Duration = Duration::from_secs(20);
/// Ids one device may make this one remember.
const MAX_QUEUE: usize = 300_000;

#[derive(Debug, Serialize, Deserialize)]
#[serde(tag = "t", rename_all = "lowercase")]
enum Body {
    /// What the sender has: `(bucket, things, hash)`.
    ReadyHave { b: Vec<(u8, u32, String)> },
    /// Send me the ids of these buckets.
    ReadyAsk { b: Vec<u8> },
    /// Ids and until when each is good. `o` names the sender for the
    /// answers.
    ReadyList { o: String, i: Vec<(i64, u64)> },
    /// Send me these.
    ReadyGet { o: String, i: Vec<i64> },
    /// A packed [`Parcel`], and what was asked for and did not fit.
    ReadyItems {
        o: String,
        z: String,
        #[serde(default)]
        left: Vec<i64>,
    },
    #[serde(other)]
    Unknown,
}

/// What is asked of one device.
#[derive(Debug)]
struct Queue {
    left: VecDeque<i64>,
    asked: HashSet<i64>,
    touched: Instant,
}

#[derive(Debug, Default)]
pub(super) struct Lan {
    queues: HashMap<String, Queue>,
    /// The name of this device in the messages.
    name: String,
    /// What the others were told last.
    told: String,
    told_at: Option<Instant>,
    /// Somebody is there to be told.
    near: bool,
}

impl Lan {
    /// Things are on their way.
    pub(super) fn busy(&self) -> bool {
        self.queues
            .values()
            .any(|q| !(q.asked.is_empty() && q.left.is_empty()) && q.touched.elapsed() < ARRIVING)
    }

    /// The next question to `from`; `None`: it has given everything.
    fn next(&mut self, from: &str) -> Option<Body> {
        let q = self.queues.get_mut(from)?;
        let n = q.left.len().min(ASK);
        let i: Vec<i64> = q.left.drain(..n).collect();
        q.touched = Instant::now();
        q.asked = i.iter().copied().collect();
        if i.is_empty() {
            self.queues.remove(from);
            return None;
        }
        Some(Body::ReadyGet {
            o: from.to_owned(),
            i,
        })
    }

    /// Asked of another device that still answers.
    fn expected(&self) -> HashSet<i64> {
        self.queues
            .values()
            .filter(|q| q.touched.elapsed() < ARRIVING)
            .flat_map(|q| q.left.iter().chain(&q.asked).copied())
            .collect()
    }
}

fn bucket(id: i64) -> u8 {
    id.to_be_bytes()[0]
}

/// The hash does not depend on the order, nor on how old an answer is: two
/// devices that asked a provider on different days have the same.
fn digest(ids: impl Iterator<Item = i64>) -> BTreeMap<u8, (u32, i64)> {
    let mut out: BTreeMap<u8, (u32, i64)> = BTreeMap::new();
    for id in ids {
        let b = out.entry(bucket(id)).or_default();
        b.0 += 1;
        b.1 ^= id.wrapping_mul(0x5851_F42D_4C95_7F2D);
    }
    out
}

fn text(b: &Body) -> Result<String, Error> {
    serde_json::to_string(b).map_err(|e| Error::Sync(e.to_string()))
}

fn have(mine: &Mine) -> Body {
    Body::ReadyHave {
        b: digest(mine.keys().copied())
            .into_iter()
            .map(|(b, (n, h))| (b, n, format!("{h:x}")))
            .collect(),
    }
}

/// Whether `body` is one of the messages here.
pub(crate) fn is_ours(body: &str) -> bool {
    body.starts_with("{\"t\":\"ready")
}

impl Catalog {
    /// What this device has of a ready library, for the devices that came
    /// within reach (SYNC-027).
    pub fn ready_hello(&self) -> Result<Vec<String>, Error> {
        lock(&self.ready.lan).near = true;
        self.ready_tell()
    }

    /// The same again when it has changed since.
    pub fn ready_news(&self) -> Result<Vec<String>, Error> {
        {
            let lan = lock(&self.ready.lan);
            if !lan.near || lan.told_at.is_some_and(|t| t.elapsed() < NEWS) {
                return Ok(Vec::new());
            }
        }
        let Some(dir) = lock(&self.ready.dir).clone() else {
            return Ok(Vec::new());
        };
        let conn = pa_library::open(self.path())?;
        let stamp = self.ready_stamp(&conn, &open_cache(&dir)?)?;
        {
            let mut lan = lock(&self.ready.lan);
            lan.told_at = Some(Instant::now());
            if lan.told == stamp {
                return Ok(Vec::new());
            }
        }
        self.ready_tell()
    }

    fn ready_tell(&self) -> Result<Vec<String>, Error> {
        let Some(dir) = lock(&self.ready.dir).clone() else {
            return Ok(Vec::new());
        };
        let (conn, cache) = (pa_library::open(self.path())?, open_cache(&dir)?);
        let stamp = self.ready_stamp(&conn, &cache)?;
        let mine = self.ready_mine(&conn, &cache)?;
        {
            let mut lan = lock(&self.ready.lan);
            (lan.told, lan.told_at) = (stamp, Some(Instant::now()));
        }
        if mine.is_empty() {
            return Ok(Vec::new());
        }
        Ok(vec![text(&have(&mine))?])
    }

    /// Takes a message of another device; returns the answers for it.
    pub fn ready_receive(&self, body: &str) -> Result<Vec<String>, Error> {
        let Some(dir) = lock(&self.ready.dir).clone() else {
            return Ok(Vec::new());
        };
        let body: Body =
            serde_json::from_str(body).map_err(|_| Error::Invalid("ready message".into()))?;
        let cache = open_cache(&dir)?;
        let answers = match body {
            Body::ReadyHave { b } => {
                let conn = pa_library::open(self.path())?;
                let mine = digest(self.ready_mine(&conn, &cache)?.into_keys());
                let differ: Vec<u8> = b
                    .into_iter()
                    .filter(|(b, n, h)| {
                        mine.get(b)
                            .is_none_or(|(m, x)| m != n || format!("{x:x}") != *h)
                    })
                    .map(|(b, _, _)| b)
                    .collect();
                if differ.is_empty() {
                    Vec::new()
                } else {
                    vec![Body::ReadyAsk { b: differ }]
                }
            }
            Body::ReadyAsk { b } => {
                let conn = pa_library::open(self.path())?;
                let b: HashSet<u8> = b.into_iter().collect();
                let mine = self.ready_mine(&conn, &cache)?;
                let wanted = mine.keys().filter(|i| b.contains(&bucket(**i))).copied();
                let ids: Vec<(i64, u64)> = by_worth(&mine, wanted.collect())
                    .into_iter()
                    .filter_map(|i| Some((i, mine.get(&i)?.0)))
                    .collect();
                let o = self.ready_name();
                ids.chunks(IDS)
                    .map(|i| Body::ReadyList {
                        o: o.clone(),
                        i: i.to_vec(),
                    })
                    .collect()
            }
            Body::ReadyList { o, i } => self.ready_wanted(&cache, o, i)?.into_iter().collect(),
            Body::ReadyGet { i, .. } => vec![self.ready_send(&cache, &i)?],
            Body::ReadyItems { o, z, left } => {
                {
                    let mut lan = lock(&self.ready.lan);
                    let Some(q) = lan.queues.get_mut(&o) else {
                        return Ok(Vec::new());
                    };
                    q.touched = Instant::now();
                    for id in left.into_iter().rev() {
                        if q.asked.remove(&id) {
                            q.left.push_front(id);
                        }
                    }
                }
                self.ready_unpack(&dir, &cache, &z)?;
                let next = lock(&self.ready.lan).next(&o);
                if next.is_none() && !lock(&self.ready.lan).busy() {
                    self.ready_show()?;
                }
                next.into_iter().collect()
            }
            Body::Unknown => Vec::new(),
        };
        answers.iter().map(text).collect()
    }

    fn ready_name(&self) -> String {
        let mut lan = lock(&self.ready.lan);
        if lan.name.is_empty() {
            let seed = format!(
                "{}:{:?}",
                self.path().display(),
                std::time::SystemTime::now()
            );
            lan.name = format!("{:x}", super::id_of(&["name", &seed]));
        }
        lan.name.clone()
    }

    /// Queues what is not here yet of `ids`.
    fn ready_wanted(
        &self,
        cache: &pa_metadata::cache::SqliteCache,
        from: String,
        ids: Vec<(i64, u64)>,
    ) -> Result<Option<Body>, Error> {
        let Some(store) = self.ready_store()? else {
            return Ok(None);
        };
        let conn = pa_library::open(self.path())?;
        let mine = self.ready_mine(&conn, cache)?;
        let facts = store.fact_ids()?;
        let now = now_s();
        let mut lan = lock(&self.ready.lan);
        let expected = lan.expected();
        let wanted = ids
            .into_iter()
            .filter(|(id, until)| {
                lives(*until, now)
                    && !mine.contains_key(id)
                    && !facts.contains(id)
                    && !expected.contains(id)
            })
            .map(|(id, _)| id);
        let q = lan.queues.entry(from.clone()).or_insert_with(|| Queue {
            left: VecDeque::new(),
            asked: HashSet::new(),
            touched: Instant::now(),
        });
        q.left.extend(wanted);
        q.left.truncate(MAX_QUEUE);
        // A delivery is on its way: the rest is asked for after it.
        if !q.asked.is_empty() && q.touched.elapsed() < ARRIVING {
            return Ok(None);
        }
        Ok(lan.next(&from))
    }

    /// A delivery of `ids`, as many as fit in a message.
    fn ready_send(
        &self,
        cache: &pa_metadata::cache::SqliteCache,
        ids: &[i64],
    ) -> Result<Body, Error> {
        let conn = pa_library::open(self.path())?;
        let mine = self.ready_mine(&conn, cache)?;
        let known: Vec<(i64, &Place)> = ids
            .iter()
            .take(ASK)
            .filter_map(|i| Some((*i, &mine.get(i)?.1)))
            .collect();
        let mut n = 0;
        let mut size = 0;
        for (_, place) in &known {
            size += weight(place);
            if n > 0 && size > PARCEL {
                break;
            }
            n += 1;
        }
        loop {
            let part: Vec<&Place> = known[..n].iter().map(|(_, p)| *p).collect();
            let parcel = fetch(&conn, cache, &part)?;
            let plain = serde_json::to_vec(&parcel).map_err(|e| Error::Sync(e.to_string()))?;
            let packed = pack(&plain).map_err(|e| Error::Io(e.to_string()))?;
            let mut z = STANDARD_NO_PAD.encode(packed);
            if z.len() > TEXT {
                if n > 1 {
                    n /= 2;
                    continue;
                }
                // One thing too big for a message: without it.
                z.clear();
            }
            return Ok(Body::ReadyItems {
                o: self.ready_name(),
                z,
                left: known[n..].iter().map(|(i, _)| *i).collect(),
            });
        }
    }

    fn ready_unpack(
        &self,
        dir: &std::path::Path,
        cache: &pa_metadata::cache::SqliteCache,
        z: &str,
    ) -> Result<(), Error> {
        if z.is_empty() {
            return Ok(());
        }
        let parcel: Parcel = STANDARD_NO_PAD
            .decode(z)
            .ok()
            .and_then(|p| unpack(&p, MAX_PARCEL))
            .and_then(|p| serde_json::from_slice(&p).ok())
            .ok_or_else(|| Error::Invalid("ready message".into()))?;
        let mut store = super::Store::open(dir)?;
        self.ready_take_parcel(&mut store, cache, parcel)?;
        Ok(())
    }
}
