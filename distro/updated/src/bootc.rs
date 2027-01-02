// SPDX-License-Identifier: MPL-2.0

//! Drives the bootc program: status, check, download, unlock, switch and
//! rollback. Everything goes through a `Runner`, so tests use a fake bootc.

use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;

use async_trait::async_trait;
use chrono::{DateTime, FixedOffset};
use serde::Deserialize;
use tokio::process::Command;
use tokio_util::sync::CancellationToken;

use crate::json;
use crate::process::{self, Stop};

#[derive(Debug, Clone, thiserror::Error)]
pub enum Error {
    /// A failed call; `message` is the end of its stderr.
    #[error("bootc {args}: exit {code}: {message}")]
    Exec {
        args: String,
        code: i32,
        message: String,
    },
    #[error("parse bootc status: {0}")]
    Status(String),
    #[error("bootc switch: bad image reference {0:?}")]
    BadImage(String),
}

impl Error {
    /// The registry answered, and it has no image under this tag.
    pub fn no_such_image(&self) -> bool {
        matches!(self, Error::Exec { message, .. } if message.to_lowercase().contains("manifest unknown"))
    }
}

/// Runs bootc with the given arguments and returns its stdout.
#[async_trait]
pub trait Runner: Send + Sync {
    async fn run(&self, cancel: &CancellationToken, args: &[&str]) -> Result<Vec<u8>, Error>;
}

/// The real program, normally /usr/bin/bootc.
pub struct Exec(pub PathBuf);

/// Keeps messages short enough for the log and the API.
const MAX_STDERR: usize = 2048;

/// A stop of the agent asks bootc to end and gives it time to close its
/// ostree transaction.
const GRACE: Duration = Duration::from_secs(60);

#[async_trait]
impl Runner for Exec {
    async fn run(&self, cancel: &CancellationToken, args: &[&str]) -> Result<Vec<u8>, Error> {
        let fail = |code, message| Error::Exec {
            args: args.join(" "),
            code,
            message,
        };
        let mut cmd = Command::new(&self.0);
        cmd.args(args);
        let out = process::output(cmd, cancel, Stop::Gently(GRACE))
            .await
            .map_err(|e| fail(-1, format!("{}: {e}", self.0.display())))?;
        if out.status.success() {
            return Ok(out.stdout);
        }
        let tail = &out.stderr[out.stderr.len().saturating_sub(MAX_STDERR)..];
        let said = String::from_utf8_lossy(tail).trim().to_owned();
        let message = if said.is_empty() {
            process::describe(out.status)
        } else {
            said
        };
        Err(fail(out.status.code().unwrap_or(-1), message))
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(default)]
pub struct ImageReference {
    pub image: String,
}

/// A pulled image.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct ImageStatus {
    pub image: ImageReference,
    pub version: String,
    pub timestamp: String,
    pub image_digest: String,
}

impl ImageStatus {
    /// When the image was built; `None` when it does not say.
    pub fn built(&self) -> Option<DateTime<FixedOffset>> {
        DateTime::parse_from_rfc3339(&self.timestamp)
            .ok()
            .filter(|t| t.timestamp() > 0)
    }
}

/// One deployment: booted, staged or rollback.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct BootEntry {
    pub image: Option<ImageStatus>,
    pub cached_update: Option<ImageStatus>,
    pub pinned: bool,
    /// Made by `bootc upgrade --download-only`: a restart does not install it
    /// until `--from-downloaded` unlocks it. Older bootc does not say.
    pub download_only: bool,
    ostree: Option<Ostree>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(default)]
struct Ostree {
    checksum: String,
}

impl BootEntry {
    /// The image digest or "".
    pub fn digest(&self) -> &str {
        self.image.as_ref().map_or("", |i| &i.image_digest)
    }

    /// The ostree checksum of the deployment or "".
    pub fn checksum(&self) -> &str {
        self.ostree.as_ref().map_or("", |o| &o.checksum)
    }

    /// The version of the image or "".
    pub fn version(&self) -> &str {
        self.image.as_ref().map_or("", |i| &i.version)
    }
}

/// What `bootc status` tells about this machine.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Host {
    /// The image the system follows; "" when it follows none.
    pub tracking: String,
    pub booted: BootEntry,
    pub staged: Option<BootEntry>,
    pub rollback: Option<BootEntry>,
    pub rollback_queued: bool,
}

impl Host {
    /// Reads `bootc status --format=json` (org.containers.bootc/v1).
    pub fn parse(data: &[u8]) -> Result<Host, Error> {
        #[derive(Default, Deserialize)]
        #[serde(default)]
        struct Doc {
            kind: String,
            spec: Spec,
            status: Status,
        }
        #[derive(Default, Deserialize)]
        #[serde(default)]
        struct Spec {
            image: ImageReference,
        }
        #[derive(Default, Deserialize)]
        #[serde(default, rename_all = "camelCase")]
        struct Status {
            staged: Option<BootEntry>,
            booted: Option<BootEntry>,
            rollback: Option<BootEntry>,
            rollback_queued: bool,
        }
        let doc: Doc = json::parse(data).map_err(|e| Error::Status(e.to_string()))?;
        if !doc.kind.is_empty() && doc.kind != "BootcHost" {
            return Err(Error::Status(format!("unexpected kind {:?}", doc.kind)));
        }
        let Some(booted) = doc.status.booted else {
            return Err(Error::Status(
                "no booted deployment (not a bootc system?)".into(),
            ));
        };
        Ok(Host {
            tracking: doc.spec.image.image,
            booted,
            staged: doc.status.staged,
            rollback: doc.status.rollback,
            rollback_queued: doc.status.rollback_queued,
        })
    }

    pub fn staged_digest(&self) -> &str {
        self.staged.as_ref().map_or("", BootEntry::digest)
    }

    pub fn rollback_digest(&self) -> &str {
        self.rollback.as_ref().map_or("", BootEntry::digest)
    }

    /// The update the last check found that is neither booted nor staged.
    ///
    /// bootc records what a check found on the image it pulled last: on the
    /// staged one when something is staged, on the booted one otherwise. With
    /// an update waiting, the record of the booted image is that same update,
    /// or an older one, and says nothing about newer versions (BUG-380).
    pub fn available(&self) -> Option<&ImageStatus> {
        let mut found = self
            .staged
            .as_ref()
            .unwrap_or(&self.booted)
            .cached_update
            .as_ref()?;
        // Back from an update that did not hold: the image pulled last is the
        // one behind the running system, and what came out after it is
        // recorded there. The running one still names the version that failed
        // (BUG-392).
        if self.staged.is_none()
            && let Some(behind) = &self.rollback
            && found.image_digest == behind.digest()
            && let Some(later) = &behind.cached_update
        {
            found = later;
        }
        let digest = found.image_digest.as_str();
        (!digest.is_empty() && digest != self.booted.digest() && digest != self.staged_digest())
            .then_some(found)
    }
}

/// The bootc commands the agent uses.
#[derive(Clone)]
pub struct Client {
    pub runner: Arc<dyn Runner>,
    /// Adds --enforce-container-sigpolicy to `switch`: without it bootc writes
    /// the unverified transport into the origin and a change of the channel
    /// would turn signature checks off. Only when the booted image has our
    /// policy (ALPHA_SIGNATURE_POLICY=enforce): under the stock policy bootc
    /// refuses the signed transport (BUG-031).
    pub enforce_signature_policy: bool,
}

impl Client {
    async fn call(&self, cancel: &CancellationToken, args: &[&str]) -> Result<(), Error> {
        self.runner.run(cancel, args).await.map(drop)
    }

    pub async fn status(&self, cancel: &CancellationToken) -> Result<Host, Error> {
        Host::parse(
            &self
                .runner
                .run(cancel, &["status", "--format=json"])
                .await?,
        )
    }

    /// Asks the registry; only the manifest is fetched and recorded.
    pub async fn check(&self, cancel: &CancellationToken) -> Result<(), Error> {
        self.call(cancel, &["upgrade", "--check"]).await
    }

    /// Pulls the update and stages it locked: a restart does not install it.
    pub async fn download(&self, cancel: &CancellationToken) -> Result<(), Error> {
        self.call(cancel, &["upgrade", "--download-only"]).await
    }

    /// Lets the next restart install what was downloaded. bootc does not
    /// restart the machine here, the agent does.
    pub async fn unlock(&self, cancel: &CancellationToken) -> Result<(), Error> {
        self.call(cancel, &["upgrade", "--from-downloaded"]).await
    }

    /// Follows another image: pulls and stages it.
    pub async fn switch(&self, cancel: &CancellationToken, image: &str) -> Result<(), Error> {
        if image.is_empty() || image.starts_with('-') {
            return Err(Error::BadImage(image.to_owned()));
        }
        if self.enforce_signature_policy {
            self.call(cancel, &["switch", "--enforce-container-sigpolicy", image])
                .await
        } else {
            self.call(cancel, &["switch", image]).await
        }
    }

    /// The previous deployment boots next time.
    pub async fn rollback(&self, cancel: &CancellationToken) -> Result<(), Error> {
        self.call(cancel, &["rollback"]).await
    }
}

/// Splits an image reference into the repository and the tag; the tag is ""
/// when there is none or the image is named by its digest.
pub fn split_reference(reference: &str) -> (&str, &str) {
    let (name, by_digest) = reference
        .split_once('@')
        .map_or((reference, false), |(name, _)| (name, true));
    let after_slash = name.rfind('/').map_or(0, |i| i + 1);
    match name[after_slash..].rfind(':') {
        Some(colon) => {
            let colon = after_slash + colon;
            (
                &name[..colon],
                if by_digest { "" } else { &name[colon + 1..] },
            )
        }
        None => (name, ""),
    }
}

#[cfg(test)]
mod tests {
    use std::sync::Mutex;

    use super::*;
    use crate::testing::script;

    const STAGED: &[u8] = include_bytes!("../testdata/status-staged.json");

    #[test]
    fn parse_status_staged() {
        let mut h = Host::parse(STAGED).unwrap();
        assert_eq!(h.tracking, "ghcr.io/denishumen/alpha-os:stable");
        assert_eq!(
            (h.booted.version(), h.booted.checksum()),
            ("45.20261113.1", "a1b2")
        );
        assert!(h.staged.as_ref().unwrap().download_only);
        assert!(h.rollback_digest().starts_with("sha256:1111"));
        // The cached update is staged already: nothing new.
        assert_eq!(h.available(), None);
        h.staged = None;
        assert_eq!(h.available().unwrap().version, "45.20261120.3");
    }

    #[test]
    fn parse_status_errors() {
        for body in [
            "{",
            r#"{"kind":"Something","status":{"booted":{}}}"#,
            r#"{"apiVersion":"org.containers.bootc/v1","kind":"BootcHost","status":{"booted":null}}"#,
        ] {
            assert!(Host::parse(body.as_bytes()).is_err(), "{body}");
        }
    }

    /// bootc writes null for what an image does not say.
    #[test]
    fn parse_status_with_nulls() {
        let h = Host::parse(
            br#"{"kind":"BootcHost","spec":{"image":null},"status":{"staged":null,"booted":{"image":{"image":
            {"image":"a:b","transport":"registry"},"version":null,"timestamp":null,"imageDigest":"sha256:1"},
            "cachedUpdate":null,"ostree":null},"rollback":null,"rollbackQueued":false}}"#,
        )
        .unwrap();
        assert_eq!(
            (h.tracking.as_str(), h.booted.digest(), h.booted.version()),
            ("", "sha256:1", "")
        );
    }

    fn image(digest: &str) -> Option<ImageStatus> {
        Some(ImageStatus {
            image_digest: digest.into(),
            ..Default::default()
        })
    }

    fn found(h: &Host) -> Option<&str> {
        h.available().map(|i| i.image_digest.as_str())
    }

    #[test]
    fn available_same_as_booted() {
        let booted = BootEntry {
            image: image("sha256:aa"),
            cached_update: image("sha256:aa"),
            ..Default::default()
        };
        assert_eq!(
            Host {
                booted,
                ..Default::default()
            }
            .available(),
            None
        );
    }

    /// The update before came back; the one after it is recorded on the image
    /// that failed, behind the running one.
    #[test]
    fn available_after_a_failed_update() {
        let booted = BootEntry {
            image: image("sha256:v1"),
            cached_update: image("sha256:v2"),
            ..Default::default()
        };
        let behind = BootEntry {
            image: image("sha256:v2"),
            ..Default::default()
        };
        let mut h = Host {
            booted,
            rollback: Some(behind.clone()),
            ..Default::default()
        };
        assert_eq!(found(&h), Some("sha256:v2"));
        h.rollback = Some(BootEntry {
            cached_update: image("sha256:v3"),
            ..behind.clone()
        });
        assert_eq!(found(&h), Some("sha256:v3"));
        // The channel went back to what runs: nothing to do.
        h.rollback = Some(BootEntry {
            cached_update: image("sha256:v1"),
            ..behind
        });
        assert_eq!(found(&h), None);
    }

    #[test]
    fn built() {
        for (timestamp, known) in [
            ("2026-12-25T09:25:03.034584739Z", true),
            ("2026-11-27T09:14:20Z", true),
            ("", false),
            ("yesterday", false),
            ("1970-01-01T00:00:00Z", false),
        ] {
            let img = ImageStatus {
                timestamp: timestamp.into(),
                ..Default::default()
            };
            assert_eq!(img.built().is_some(), known, "{timestamp}");
        }
    }

    #[test]
    fn repository_and_tag() {
        for (reference, repo, tag) in [
            (
                "ghcr.io/denishumen/alpha-os:stable",
                "ghcr.io/denishumen/alpha-os",
                "stable",
            ),
            (
                "localhost:5000/alpha-os:dev",
                "localhost:5000/alpha-os",
                "dev",
            ),
            ("localhost:5000/alpha-os", "localhost:5000/alpha-os", ""),
            ("ghcr.io/o/alpha-os@sha256:abcd", "ghcr.io/o/alpha-os", ""),
            (
                "ghcr.io/o/alpha-os:beta@sha256:abcd",
                "ghcr.io/o/alpha-os",
                "",
            ),
        ] {
            assert_eq!(split_reference(reference), (repo, tag), "{reference}");
        }
    }

    #[derive(Default)]
    struct Recorder(Mutex<Vec<String>>);

    #[async_trait]
    impl Runner for Recorder {
        async fn run(&self, _: &CancellationToken, args: &[&str]) -> Result<Vec<u8>, Error> {
            self.0.lock().unwrap().push(args.join(" "));
            Ok(if args[0] == "status" {
                STAGED.to_vec()
            } else {
                Vec::new()
            })
        }
    }

    #[tokio::test]
    async fn client_args() {
        let never = CancellationToken::new();
        let r = Arc::new(Recorder::default());
        let mut c = Client {
            runner: r.clone(),
            enforce_signature_policy: false,
        };
        c.check(&never).await.unwrap();
        c.download(&never).await.unwrap();
        c.unlock(&never).await.unwrap();
        c.rollback(&never).await.unwrap();
        c.switch(&never, "ghcr.io/o/alpha-os:beta").await.unwrap();
        c.status(&never).await.unwrap();
        assert!(
            c.switch(&never, "--transport=dir").await.is_err(),
            "an option is not an image"
        );
        c.enforce_signature_policy = true;
        c.switch(&never, "ghcr.io/o/alpha-os:beta").await.unwrap();
        assert_eq!(
            *r.0.lock().unwrap(),
            [
                "upgrade --check",
                "upgrade --download-only",
                "upgrade --from-downloaded",
                "rollback",
                "switch ghcr.io/o/alpha-os:beta",
                "status --format=json",
                "switch --enforce-container-sigpolicy ghcr.io/o/alpha-os:beta",
            ]
        );
    }

    /// Arguments arrive intact, stdout comes back, a failure carries the exit
    /// code and stderr.
    #[tokio::test]
    async fn exec_runner() {
        let never = CancellationToken::new();
        let dir = tempfile::tempdir().unwrap();
        let r = Exec(script(
            dir.path(),
            "bootc",
            r#"if [ "$1" = status ]; then echo '{"kind":"BootcHost","status":{"booted":{"image":null}}}'; exit 0; fi
if [ "$1" = upgrade ] && [ "$2" = --check ]; then echo "error: pulling: connection refused" >&2; exit 3; fi
echo "args: $*"
"#,
        ));
        assert_eq!(
            r.run(&never, &["switch", "a b"]).await.unwrap(),
            b"args: switch a b\n"
        );
        let err = r.run(&never, &["upgrade", "--check"]).await.unwrap_err();
        assert_eq!(
            err.to_string(),
            "bootc upgrade --check: exit 3: error: pulling: connection refused"
        );
        let c = Client {
            runner: Arc::new(r),
            enforce_signature_policy: false,
        };
        c.status(&never).await.unwrap();
        assert!(
            Exec(dir.path().join("missing"))
                .run(&never, &["status"])
                .await
                .is_err()
        );
    }

    /// A stopped operation gets SIGTERM, so bootc can end its transaction.
    #[tokio::test]
    async fn exec_runner_stops_gently() {
        let dir = tempfile::tempdir().unwrap();
        let r = Exec(script(
            dir.path(),
            "bootc",
            "sleep 30 &\npid=$!\ntrap 'kill $pid; echo got-term >&2; exit 7' TERM\nwait\n",
        ));
        let cancel = CancellationToken::new();
        let stop = async {
            tokio::time::sleep(Duration::from_millis(300)).await;
            cancel.cancel();
        };
        let (res, ()) = tokio::join!(r.run(&cancel, &["upgrade", "--download-only"]), stop);
        assert_eq!(
            res.unwrap_err().to_string(),
            "bootc upgrade --download-only: exit 7: got-term"
        );
    }
}
