// SPDX-License-Identifier: MPL-2.0

//! Why something did not work, in words for the log and in codes that the
//! screens say in the language of the person.

use super::Operation;
use crate::bootc;

#[derive(Clone, Debug, thiserror::Error)]
pub enum Error {
    #[error("another operation is running")]
    Busy(Operation),
    #[error("no update to apply")]
    NoUpdate,
    #[error("no previous deployment to roll back to")]
    NoRollback,
    #[error("invalid request: {0}")]
    Invalid(String),
    /// The rollout of this update is stopped (DIST-012).
    #[error("the rollout of this update is halted")]
    Halted,
    /// The version the person agreed to is not the one that could be
    /// installed now, so nothing is.
    #[error("{}", .0.words(.1))]
    Version(Other, String),
    #[error(transparent)]
    Bootc(#[from] bootc::Error),
    #[error("{0}")]
    Failed(String),
}

/// What is there instead of the chosen version.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Other {
    /// Another version is out: choose again (BUG-380).
    Replaced,
    /// The chosen version is not in the registry any more.
    Withdrawn,
    /// The build of the channel is older than the running one, so it is not
    /// an update (BUG-387).
    Older,
    /// Nothing was published on the channel yet; the system stays on the one
    /// it was on (BUG-776).
    Empty,
}

impl Other {
    fn words(self, version: &str) -> String {
        match self {
            Other::Replaced => {
                format!("the chosen version was replaced by {version}: choose again")
            }
            Other::Withdrawn => format!("version {version} is no longer in the registry"),
            Other::Older => {
                format!("version {version} of the channel is older than the running one")
            }
            Other::Empty => format!("nothing is published on the channel {version} yet"),
        }
    }

    pub fn code(self) -> &'static str {
        match self {
            Other::Replaced => "version-replaced",
            Other::Withdrawn => "version-withdrawn",
            Other::Older => "version-older",
            Other::Empty => "channel-empty",
        }
    }
}

const OFFLINE: &str = "offline";
const NO_SPACE: &str = "no-space";
const SIGNATURE: &str = "signature";

impl Error {
    /// The code and the version that goes with it; both may be "".
    pub fn code(&self) -> (&'static str, &str) {
        match self {
            Error::Version(other, version) => (other.code(), version),
            other => (known_cause(&other.to_string()), ""),
        }
    }
}

/// Names the causes a person can do something about; bootc and the registry
/// client tell them only in English words. "": the words are shown.
fn known_cause(message: &str) -> &'static str {
    const CAUSES: [(&str, &[&str]); 3] = [
        (
            NO_SPACE,
            &["no space left on device", "disk quota exceeded"],
        ),
        (
            SIGNATURE,
            &[
                "signature was required",
                "no signature exists",
                "invalid signature",
                "source image rejected",
            ],
        ),
        (
            OFFLINE,
            &[
                "no such host",
                "dial tcp",
                "network is unreachable",
                "no route to host",
                "connection refused",
                "connection reset",
                "i/o timeout",
                "tls handshake timeout",
                "temporary failure in name resolution",
            ],
        ),
    ];
    let message = message.to_lowercase();
    CAUSES
        .iter()
        .find(|(_, words)| words.iter().any(|w| message.contains(w)))
        .map_or("", |(code, _)| code)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// What bootc and the registry client say when a person can do something.
    #[test]
    fn causes() {
        for (message, want) in [
            (
                r#"get digest: Get "https://ghcr.io/v2/": dial tcp: lookup ghcr.io on 192.0.2.1:53: no such host"#,
                OFFLINE,
            ),
            (
                r#"Get "https://ghcr.io/v2/": net/http: TLS handshake timeout"#,
                OFFLINE,
            ),
            (
                "error: Upgrading: Staging: Importing: No space left on device (os error 28)",
                NO_SPACE,
            ),
            (
                "Source image rejected: A signature was required, but no signature exists",
                SIGNATURE,
            ),
            ("error: Upgrading: something new", ""),
        ] {
            assert_eq!(known_cause(message), want, "{message}");
        }
    }
}
