// SPDX-License-Identifier: MPL-2.0

//! A bootc in memory: it keeps the booted, staged and rollback deployments and
//! a registry, and answers `bootc status --format=json` in the real form.

use std::collections::HashMap;
use std::sync::{Mutex, MutexGuard};

use async_trait::async_trait;
use serde_json::{Value, json};
use tokio_util::sync::CancellationToken;

use crate::bootc::{Error, Runner};

/// An image in the registry.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Image {
    pub digest: &'static str,
    pub version: &'static str,
    /// When it was built; "": bootc says nothing.
    pub built: &'static str,
}

/// An image built when most of the tests have theirs.
pub const fn image(digest: &'static str, version: &'static str) -> Image {
    Image {
        digest,
        version,
        built: "2026-11-20T03:00:00Z",
    }
}

/// The ostree checksum of a deployment of `img`.
pub fn checksum(img: Image) -> String {
    format!("cs-{}", img.digest.trim_start_matches("sha256:"))
}

#[derive(Clone, Debug)]
struct Deployment {
    reference: String,
    img: Image,
    /// --download-only and not yet --from-downloaded.
    locked: bool,
}

#[derive(Default)]
struct Inner {
    registry: HashMap<String, Image>,
    spec: String,
    booted: Option<Deployment>,
    staged: Option<Deployment>,
    rollback: Option<Deployment>,
    queued: bool,
    /// The image each reference was last pulled to. `cached` holds, by the
    /// digest of that image, what a check found after it. bootc keeps it the
    /// same way: with an update staged, a newer one is recorded on the staged
    /// image and the booted one still names the staged (BUG-380).
    pulled: HashMap<String, Image>,
    cached: HashMap<&'static str, Image>,
    old: bool,
    fail: HashMap<String, String>,
    calls: Vec<String>,
    block: Option<CancellationToken>,
}

pub struct FakeBootc(Mutex<Inner>);

impl FakeBootc {
    /// Booted into `reference` with `img`.
    pub fn new(reference: &str, img: Image) -> Self {
        let booted = Deployment {
            reference: reference.into(),
            img,
            locked: false,
        };
        FakeBootc(Mutex::new(Inner {
            registry: [(reference.to_owned(), img)].into(),
            spec: reference.into(),
            booted: Some(booted),
            pulled: [(reference.to_owned(), img)].into(),
            ..Default::default()
        }))
    }

    fn lock(&self) -> MutexGuard<'_, Inner> {
        self.0.lock().unwrap()
    }

    /// A new release on the channel.
    pub fn publish(&self, reference: &str, img: Image) {
        self.lock().registry.insert(reference.into(), img);
    }

    /// Makes a command ("upgrade --check") fail with this text; "" heals it.
    pub fn set_fail(&self, cmd: &str, stderr: &str) {
        let mut f = self.lock();
        f.fail.remove(cmd);
        if !stderr.is_empty() {
            f.fail.insert(cmd.into(), stderr.into());
        }
    }

    /// Does not report downloadOnly, like bootc before that field.
    pub fn be_old(&self) {
        self.lock().old = true;
    }

    /// Everything but the status waits until the token is cancelled.
    pub fn block(&self) -> CancellationToken {
        self.lock().block.insert(CancellationToken::new()).clone()
    }

    /// A restart: a queued rollback wins, then an unlocked staged deployment; a
    /// locked one stays staged.
    pub fn boot(&self) {
        let f = &mut *self.lock();
        if f.queued {
            std::mem::swap(&mut f.booted, &mut f.rollback);
            f.queued = false;
        } else if let Some(staged) = f.staged.take_if(|s| !s.locked) {
            f.rollback = f.booted.replace(staged);
        }
        f.spec = f.booted.as_ref().unwrap().reference.clone();
        f.cached.clear();
    }

    /// The new deployment was started, failed its checks and was left by
    /// greenboot: the old one runs, the failed one stays behind it as the
    /// rollback, and what the last check found is still recorded.
    pub fn greenboot_rollback(&self) {
        let f = &mut *self.lock();
        if let Some(failed) = f.staged.take().filter(|s| !s.locked) {
            f.rollback = Some(failed);
        }
    }

    /// The power went away before the staged deployment was written.
    pub fn power_cut(&self) {
        self.lock().staged = None;
    }

    /// The booted digest.
    pub fn booted(&self) -> &'static str {
        self.lock().booted.as_ref().unwrap().img.digest
    }

    pub fn calls(&self) -> Vec<String> {
        self.lock().calls.clone()
    }

    pub fn count(&self, cmd: &str) -> usize {
        self.calls().iter().filter(|c| *c == cmd).count()
    }

    pub fn called(&self, cmd: &str) -> bool {
        self.count(cmd) > 0
    }
}

impl Inner {
    /// What every contact with the registry does: a digest other than the last
    /// pulled one is recorded on that image. An unchanged one changes nothing,
    /// so an old record outlives the version it names.
    fn look(&mut self) -> Image {
        let img = self.registry.get(&self.spec).copied().unwrap_or_default();
        if let Some(last) = self
            .pulled
            .get(&self.spec)
            .filter(|last| last.digest != img.digest)
        {
            self.cached.insert(last.digest, img);
        }
        img
    }

    fn pull(&mut self) -> Image {
        let img = self.look();
        self.pulled.insert(self.spec.clone(), img);
        img
    }

    fn run(&mut self, args: &[&str]) -> Result<Vec<u8>, String> {
        match args {
            ["status", "--format=json"] => return Ok(self.status().to_string().into_bytes()),
            ["upgrade", "--check"] => {
                self.look();
            }
            ["upgrade", "--download-only"] => {
                let img = self.pull();
                if img.digest == self.booted.as_ref().unwrap().img.digest {
                    return Ok(b"No update available.".to_vec());
                }
                self.staged = Some(Deployment {
                    reference: self.spec.clone(),
                    img,
                    locked: true,
                });
            }
            ["upgrade", "--from-downloaded"] => match &mut self.staged {
                Some(staged) if staged.locked => staged.locked = false,
                _ => return Err("no downloaded deployment".into()),
            },
            ["switch", to] => {
                let img = *self.registry.get(*to).ok_or("manifest unknown")?;
                self.spec = (*to).into();
                self.pulled.insert(self.spec.clone(), img);
                self.staged = Some(Deployment {
                    reference: self.spec.clone(),
                    img,
                    locked: false,
                });
            }
            ["rollback"] => {
                self.rollback.as_ref().ok_or("No rollback available")?;
                self.queued = !self.queued;
            }
            _ => return Err(format!("fakebootc: unknown command {args:?}")),
        }
        Ok(Vec::new())
    }

    fn entry(&self, d: &Option<Deployment>) -> Value {
        let Some(d) = d else { return Value::Null };
        let image = |img: &Image| {
            json!({
                "image": {"image": d.reference, "transport": "registry"},
                "version": img.version,
                "timestamp": Some(img.built).filter(|b| !b.is_empty()),
                "imageDigest": img.digest,
            })
        };
        let mut entry = json!({
            "image": image(&d.img),
            "cachedUpdate": self.cached.get(d.img.digest).map(image),
            "incompatible": false,
            "pinned": false,
            "store": "ostreeContainer",
            "ostree": {"checksum": checksum(d.img), "deploySerial": 0, "stateroot": "default"},
        });
        if d.locked && !self.old {
            entry["downloadOnly"] = true.into();
        }
        entry
    }

    fn status(&self) -> Value {
        json!({
            "apiVersion": "org.containers.bootc/v1",
            "kind": "BootcHost",
            "metadata": {"name": "host"},
            "spec": {"image": {"image": self.spec, "transport": "registry"}, "bootOrder": "default"},
            "status": {
                "staged": self.entry(&self.staged),
                "booted": self.entry(&self.booted),
                "rollback": self.entry(&self.rollback),
                "rollbackQueued": self.queued,
                "type": "bootcHost",
            },
        })
    }
}

#[async_trait]
impl Runner for FakeBootc {
    async fn run(&self, cancel: &CancellationToken, args: &[&str]) -> Result<Vec<u8>, Error> {
        let cmd = args.join(" ");
        let fail = |message: String| Error::Exec {
            args: cmd.clone(),
            code: 1,
            message,
        };
        let block = {
            let mut f = self.lock();
            f.calls.push(cmd.clone());
            f.block.clone().filter(|_| args[0] != "status")
        };
        if let Some(block) = block {
            tokio::select! {
                () = block.cancelled() => {}
                () = cancel.cancelled() => return Err(fail("the agent is stopping".into())),
            }
        }
        let mut f = self.lock();
        if let Some(message) = f.fail.get(&cmd) {
            return Err(fail(message.clone()));
        }
        f.run(args).map_err(fail)
    }
}
