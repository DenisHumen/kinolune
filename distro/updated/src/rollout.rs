// SPDX-License-Identifier: MPL-2.0

//! The staged rollout of updates (DIST-012): a signed manifest per channel
//! says which image is released, to what share of the devices, and can stop
//! it (halt). The agent installs an update by itself only when the manifest
//! lets this device have it.
//!
//! The manifest `<channel>.json` and its minisign signature
//! `<channel>.json.minisig` lie next to each other (GitHub Pages, SITE-004).
//! The place of a device is sha256(machine id, digest) mod 100: a new release
//! picks new early devices, and within one release a device keeps its place.

use std::collections::{BTreeMap, HashMap};
use std::fs;
use std::path::Path;
use std::sync::{Mutex, PoisonError};
use std::time::Duration;

use async_trait::async_trait;
use jiff::Timestamp;
use minisign_verify::{PublicKey, Signature};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::http::{explain, read_limited};
use crate::json;

/// `<channel>.json`.
#[derive(Clone, Debug, Default, Deserialize)]
#[serde(default)]
pub struct Manifest {
    /// Version of the format: 1.
    version: i64,
    channel: String,
    /// The released image, `sha256:…`.
    digest: String,
    /// Percent of the devices that get it now.
    percent: i64,
    /// No device installs it, not even by hand.
    halt: bool,
    /// Orders manifests: an older one never replaces a newer one, so a
    /// replayed manifest cannot lift a halt.
    issued_at: Option<Timestamp>,
    /// Why, for the log and the web control.
    note: String,
    /// Release notes by language (DIST-036).
    notes: BTreeMap<String, String>,
    /// Size of the download in bytes, 0 when unknown.
    size: i64,
}

const MAX_NOTES_LANGS: usize = 8;
const MAX_NOTES_LEN: usize = 8 << 10;
/// Neither a manifest nor a signature is longer.
const MAX_FILE: usize = 64 << 10;

impl Manifest {
    pub fn parse(data: &[u8]) -> Result<Manifest, String> {
        let m: Manifest = json::parse(data).map_err(|e| format!("manifest: {e}"))?;
        m.check().map_err(|e| format!("manifest: {e}"))?;
        Ok(m)
    }

    fn check(&self) -> Result<(), String> {
        if self.version != 1 {
            return Err(format!("version {} is not supported", self.version));
        }
        if self.channel.is_empty() {
            return Err("no channel".into());
        }
        if !self.digest.starts_with("sha256:") && !self.halt {
            return Err("digest is not sha256:…".into());
        }
        if !(0..=100).contains(&self.percent) {
            return Err(format!("percent {} is not 0–100", self.percent));
        }
        if self.issued_at.is_none() {
            return Err("no issued_at".into());
        }
        if self.size < 0 {
            return Err("negative size".into());
        }
        if self.notes.len() > MAX_NOTES_LANGS {
            return Err(format!(
                "notes in {} languages, at most {MAX_NOTES_LANGS}",
                self.notes.len()
            ));
        }
        for (lang, text) in &self.notes {
            if lang.is_empty() || lang.len() > 8 || text.len() > MAX_NOTES_LEN {
                return Err(format!("notes {lang:?} are too long"));
            }
        }
        Ok(())
    }

    /// Whether the device installs the image `digest` now.
    pub fn decide(&self, machine_id: &str, digest: &str) -> Decision {
        let cohort = cohort(machine_id, digest);
        let released = digest == self.digest;
        let reason = if self.halt {
            Some(Reason::Halted)
        } else if !released {
            Some(Reason::NotReleased)
        } else if cohort >= self.percent {
            Some(Reason::Cohort)
        } else {
            None
        };
        Decision {
            allowed: reason.is_none(),
            reason,
            cohort,
            percent: self.percent,
            digest: self.digest.clone(),
            note: self.note.clone(),
            error: String::new(),
            notes: if released {
                self.notes.clone()
            } else {
                BTreeMap::new()
            },
            size: if released { self.size } else { 0 },
        }
    }
}

/// The place of this device in the rollout of `digest`, 0–99.
pub fn cohort(machine_id: &str, digest: &str) -> i64 {
    let hash = Sha256::digest(format!("{}\n{digest}", machine_id.trim()));
    // The first eight bytes as one big-endian number, mod 100.
    hash.iter()
        .take(8)
        .fold(0, |rest, byte| (rest * 256 + i64::from(*byte)) % 100)
}

/// Why a device does not get an update yet.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "kebab-case")]
pub enum Reason {
    /// The manifest stopped the rollout.
    Halted,
    /// The registry has an image the manifest does not release (yet): the tag
    /// moved before the manifest.
    NotReleased,
    /// Released, but not to this device yet.
    Cohort,
    /// The manifest could not be read or verified.
    NoManifest,
}

/// Whether this device installs an update now; part of the status.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize)]
pub struct Decision {
    pub allowed: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub reason: Option<Reason>,
    pub cohort: i64,
    pub percent: i64,
    #[serde(rename = "released_digest", skip_serializing_if = "String::is_empty")]
    pub digest: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub note: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    pub error: String,
    /// Notes and size of the released image, only when the decision is about it.
    #[serde(skip_serializing_if = "BTreeMap::is_empty")]
    pub notes: BTreeMap<String, String>,
    #[serde(skip_serializing_if = "is_zero")]
    pub size: i64,
}

fn is_zero(n: &i64) -> bool {
    *n == 0
}

impl Decision {
    /// No manifest, no automatic update.
    pub fn no_manifest(machine_id: &str, digest: &str, error: String) -> Decision {
        Decision {
            reason: Some(Reason::NoManifest),
            cohort: cohort(machine_id, digest),
            error,
            ..Default::default()
        }
    }
}

/// Decides whether this device installs an update now.
#[async_trait]
pub trait Rollout: Send + Sync {
    async fn decide(&self, channel: &str, digest: &str) -> Decision;
}

/// Fetches and verifies the manifests.
pub struct Source {
    /// URL of a manifest, `{channel}` stands for the channel.
    url: String,
    keys: Vec<PublicKey>,
    machine_id: String,
    now: fn() -> Timestamp,
    seen: Mutex<HashMap<String, Seen>>,
}

/// The newest manifest of a channel and when it was fetched.
struct Seen {
    manifest: Manifest,
    at: Timestamp,
}

/// A manifest is fetched again after this long.
const MAX_AGE: Duration = Duration::from_secs(15 * 60);
const TIMEOUT: Duration = Duration::from_secs(20);

impl Source {
    /// The rollout by the manifests at `url`, signed with one of the minisign
    /// keys in `key_file` (one a line). An error turns the rollout off.
    pub fn open(url: &str, key_file: &Path, machine_file: &Path) -> Result<Source, String> {
        if url.is_empty() {
            return Err("no manifest URL".into());
        }
        let text = fs::read_to_string(key_file)
            .map_err(|e| format!("no manifest key: {}: {e}", key_file.display()))?;
        let keys = text
            .lines()
            .map(str::trim)
            .filter(|l| {
                !l.is_empty() && !l.starts_with("untrusted comment:") && !l.starts_with('#')
            })
            .map(|l| {
                PublicKey::from_base64(l)
                    .map_err(|_| format!("{}: not a minisign public key", key_file.display()))
            })
            .collect::<Result<Vec<_>, _>>()?;
        if keys.is_empty() {
            return Err(format!("{}: no key", key_file.display()));
        }
        let machine_id = fs::read_to_string(machine_file)
            .unwrap_or_default()
            .trim()
            .to_owned();
        if machine_id.is_empty() {
            return Err(format!("no machine id in {}", machine_file.display()));
        }
        Ok(Source {
            url: url.to_owned(),
            keys,
            machine_id,
            now: Timestamp::now,
            seen: Mutex::default(),
        })
    }

    /// The manifest of a channel: fetched and verified, or seen lately.
    async fn manifest(&self, channel: &str) -> Result<Manifest, String> {
        let now = (self.now)();
        if let Some(seen) = self.seen.lock().unwrap_or_else(PoisonError::into_inner).get(channel)
            // A clock that was set back does not keep an old manifest.
            && Duration::try_from(now.duration_since(seen.at)).is_ok_and(|age| age < MAX_AGE)
        {
            return Ok(seen.manifest.clone());
        }
        let url = self.url.replace("{channel}", channel);
        // An error means that it is set already.
        let _ = crate::http::ring_provider().install_default();
        // Made for these two requests: the certificates of the system that it
        // loads are not kept in memory until the next time.
        let client = reqwest::Client::builder()
            .timeout(TIMEOUT)
            .build()
            .map_err(|e| explain(&e))?;
        let data = get(&client, &url).await?;
        let sig = get(&client, &format!("{url}.minisig")).await?;
        verify(&data, &sig, &self.keys).map_err(|e| format!("manifest {channel}: {e}"))?;
        let manifest = Manifest::parse(&data)?;
        if manifest.channel != channel {
            return Err(format!(
                "manifest: for channel {:?}, not {channel:?}",
                manifest.channel
            ));
        }
        let mut seen = self.seen.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some(newest) = seen.get(channel)
            && manifest.issued_at < newest.manifest.issued_at
        {
            return Ok(newest.manifest.clone()); // a replay or an old cache
        }
        seen.insert(
            channel.to_owned(),
            Seen {
                manifest: manifest.clone(),
                at: now,
            },
        );
        Ok(manifest)
    }
}

#[async_trait]
impl Rollout for Source {
    async fn decide(&self, channel: &str, digest: &str) -> Decision {
        match self.manifest(channel).await {
            Ok(m) => m.decide(&self.machine_id, digest),
            Err(e) => Decision::no_manifest(&self.machine_id, digest, e),
        }
    }
}

async fn get(client: &reqwest::Client, url: &str) -> Result<Vec<u8>, String> {
    let answer = client.get(url).send().await.map_err(|e| explain(&e))?;
    if answer.status() != reqwest::StatusCode::OK {
        return Err(format!("GET {url}: {}", answer.status()));
    }
    read_limited(answer, MAX_FILE)
        .await
        .map_err(|e| explain(&e))
}

/// Checks the minisign signature of `data`, and the one over its trusted
/// comment, against the keys.
fn verify(data: &[u8], sig: &[u8], keys: &[PublicKey]) -> Result<(), &'static str> {
    let sig = std::str::from_utf8(sig)
        .ok()
        .and_then(|text| Signature::decode(text).ok())
        .ok_or("not a minisign signature")?;
    for key in keys {
        match key.verify(data, &sig, true) {
            Ok(()) => return Ok(()),
            Err(minisign_verify::Error::UnexpectedKeyId) => {}
            Err(_) => return Err("minisign signature does not verify"),
        }
    }
    Err("minisign signature does not verify: signed by an unknown key")
}

#[cfg(test)]
pub mod tests;
