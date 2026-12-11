// SPDX-License-Identifier: MPL-2.0
//! In-app updates (PKG-018, `pa-update`): the check of a downloaded release
//! asset against the release's `SHA256SUMS` and, once the owner publishes a
//! release key in the signed remote config, its minisign signature.
//!
//! Dart downloads and installs; the core says which release is the newest
//! of a channel (the signed `releases.json` on Pages, SITE-004) and whether
//! a file on disk is the one the release lists.

use pa_update as up;

/// Why a download was refused; Dart receives it as an exception and
/// deletes the file.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UpdateVerifyError {
    pub kind: UpdateVerifyErrorKind,
    /// `kind` as a stable code (CORE-009): `malformed`, `not_listed`,
    /// `mismatch`, `signature_missing`, `bad_signature`, `bad_key`, `io`.
    pub code: String,
    /// Human-readable detail for logs (no secrets: public files only).
    pub message: String,
}

/// What [`UpdateVerifyError`] is about.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum UpdateVerifyErrorKind {
    /// `SHA256SUMS` is not `sha256sum` output.
    Malformed,
    /// The asset is not listed in `SHA256SUMS`.
    NotListed,
    /// The file hashes to something else (corrupt, truncated, replaced).
    Mismatch,
    /// A release key is configured but the release is not signed.
    SignatureMissing,
    /// The signature does not verify with the release key.
    BadSignature,
    /// The configured release key does not parse.
    BadKey,
    /// The download cannot be read.
    Io,
}

impl From<up::Error> for UpdateVerifyError {
    fn from(e: up::Error) -> Self {
        let kind = match &e {
            up::Error::Malformed(_) => UpdateVerifyErrorKind::Malformed,
            up::Error::NotListed(_) => UpdateVerifyErrorKind::NotListed,
            up::Error::Mismatch { .. } => UpdateVerifyErrorKind::Mismatch,
            up::Error::SignatureMissing => UpdateVerifyErrorKind::SignatureMissing,
            up::Error::BadSignature(_) => UpdateVerifyErrorKind::BadSignature,
            up::Error::BadKey(_) => UpdateVerifyErrorKind::BadKey,
            up::Error::Io(_) => UpdateVerifyErrorKind::Io,
        };
        Self {
            kind,
            code: update_code(kind).into(),
            message: e.to_string(),
        }
    }
}

fn update_code(kind: UpdateVerifyErrorKind) -> &'static str {
    use UpdateVerifyErrorKind as K;
    match kind {
        K::Malformed => "malformed",
        K::NotListed => "not_listed",
        K::Mismatch => "mismatch",
        K::SignatureMissing => "signature_missing",
        K::BadSignature => "bad_signature",
        K::BadKey => "bad_key",
        K::Io => "io",
    }
}

/// A download that passed [`update_verify_artifact`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UpdateVerified {
    /// Lowercase hex SHA-256 of the file.
    pub sha256: String,
    /// The checksum file was signed with the release key (false: no key
    /// is configured yet, checksums only).
    pub signed: bool,
}

/// Checks the file at `path`, downloaded as the release asset
/// `asset_name`, against `sha256sums` (the bytes of the release's
/// `SHA256SUMS`). With `release_key` (from
/// `CoreRemoteConfig::release_public_key`) `signature` — the text of
/// `SHA256SUMS.minisig` — must sign the checksums; without one it is
/// ignored. Hashes the whole file: call it off the UI isolate (FRB runs it
/// on its thread pool).
pub fn update_verify_artifact(
    path: String,
    asset_name: String,
    sha256sums: Vec<u8>,
    signature: Option<String>,
    release_key: Option<String>,
) -> Result<UpdateVerified, UpdateVerifyError> {
    let v = up::verify_artifact(
        std::path::Path::new(&path),
        &asset_name,
        &sha256sums,
        signature.as_deref(),
        release_key.as_deref(),
    )?;
    Ok(UpdateVerified {
        sha256: v.sha256,
        signed: v.signature == up::Signature::Verified,
    })
}

/// One file of a release, as the signed manifest lists it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreReleaseAsset {
    pub name: String,
    /// Download URL (GitHub Releases), always `https://`.
    pub url: String,
    pub size: u64,
    /// Lowercase hex SHA-256.
    pub sha256: String,
}

/// The newest release of a channel, from a `releases.json` whose signature
/// and format [`update_latest_manifest`] checked (ADR-0207).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreReleaseManifest {
    /// Semver (`0.1.0-alpha.24`).
    pub version: String,
    /// Git tag (`app-v0.1.0-alpha.24`).
    pub tag: String,
    pub prerelease: bool,
    /// `stable` or `beta`.
    pub channel: String,
    /// RFC 3339 time the manifest was signed.
    pub issued_at: String,
    /// The release page.
    pub url: String,
    pub assets: Vec<CoreReleaseAsset>,
}

impl From<up::manifest::ReleaseManifest> for CoreReleaseManifest {
    fn from(m: up::manifest::ReleaseManifest) -> Self {
        Self {
            version: m.version,
            tag: m.tag,
            prerelease: m.prerelease,
            channel: m.channel.as_str().into(),
            issued_at: m.issued_at,
            url: m.url,
            assets: m
                .assets
                .into_iter()
                .map(|a| CoreReleaseAsset {
                    name: a.name,
                    url: a.url,
                    size: a.size,
                    sha256: a.sha256,
                })
                .collect(),
        }
    }
}

/// Why the channel's manifest cannot be used.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UpdateManifestError {
    /// Stable code (CORE-009): `offline` (no answer), `not_published`
    /// (HTTP 404: the channel has no manifest yet), `status` (another HTTP
    /// answer), and refusals: `bad_key`, `signature_missing`,
    /// `bad_signature`, `invalid`, `unsupported_schema`, `wrong_channel`.
    pub code: String,
    /// Human-readable detail for logs (public files only, no secrets).
    pub message: String,
}

impl From<up::compat::LatestError> for UpdateManifestError {
    fn from(e: up::compat::LatestError) -> Self {
        use up::compat::LatestError as L;
        use up::manifest::ManifestError as M;
        let code = match &e {
            L::Offline(_) => "offline",
            L::Status(404) => "not_published",
            L::Status(_) => "status",
            L::Manifest(M::BadKey(_)) => "bad_key",
            L::Manifest(M::SignatureMissing) => "signature_missing",
            L::Manifest(M::BadSignature(_)) => "bad_signature",
            L::Manifest(M::Invalid(_)) => "invalid",
            L::Manifest(M::UnsupportedSchema(_)) => "unsupported_schema",
            L::Manifest(M::WrongChannel { .. }) => "wrong_channel",
        };
        Self {
            code: code.into(),
            message: e.to_string(),
        }
    }
}

/// Downloads `releases.json` of the channel (`beta`: the beta channel,
/// else stable) and its `.minisig` from GitHub Pages, or from `url` (a
/// mirror or a test server; the signature sits next to it), and returns it
/// only if `release_key` (`CoreRemoteConfig::release_public_key`) signed it
/// and the format checks out (`pa_update::manifest::verify_manifest`). A
/// plain `GET` of two public files: nothing about the device is sent.
/// Blocks on the network (FRB runs it off the UI isolate).
pub fn update_latest_manifest(
    release_key: String,
    beta: bool,
    url: Option<String>,
) -> Result<CoreReleaseManifest, UpdateManifestError> {
    // The same bare User-Agent as the app's other update requests: no
    // version (privacy policy, «Проверка обновлений»).
    let fetcher = pa_remote_config::UreqFetcher::new("Kinolune");
    latest_manifest(&fetcher, &release_key, beta, url.as_deref())
}

fn latest_manifest(
    fetcher: &dyn pa_remote_config::ConfigFetcher,
    release_key: &str,
    beta: bool,
    url: Option<&str>,
) -> Result<CoreReleaseManifest, UpdateManifestError> {
    let channel = if beta {
        up::manifest::Channel::Beta
    } else {
        up::manifest::Channel::Stable
    };
    let url = url.map(str::trim).filter(|u| !u.is_empty());
    Ok(up::compat::fetch_latest(fetcher, url, release_key, channel)?.into())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::api::remote_config::CoreRemoteConfig;

    #[test]
    fn errors_keep_their_kind() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("a.apk");
        std::fs::write(&path, b"tampered").unwrap();
        let sums = format!("{}  a.apk\n", "0".repeat(64)).into_bytes();
        let err = update_verify_artifact(
            path.to_string_lossy().into_owned(),
            "a.apk".into(),
            sums.clone(),
            None,
            None,
        )
        .unwrap_err();
        assert_eq!(err.kind, UpdateVerifyErrorKind::Mismatch);
        let err = update_verify_artifact(
            path.to_string_lossy().into_owned(),
            "b.apk".into(),
            sums,
            None,
            None,
        )
        .unwrap_err();
        assert_eq!(err.kind, UpdateVerifyErrorKind::NotListed);
    }

    #[test]
    fn release_key_comes_from_the_config_in_use() {
        let dir = tempfile::tempdir().unwrap();
        let config = CoreRemoteConfig::open(
            dir.path().to_string_lossy().into_owned(),
            "0.1.0".into(),
            "linux".into(),
        );
        // A fresh client runs on the built-in copy.
        assert_eq!(
            config.release_public_key().as_deref(),
            pa_remote_config::builtin().release_public_key()
        );
    }

    /// Serves fixed files by URL; anything else is "offline".
    struct Files(Vec<(String, u16, Vec<u8>)>);

    impl pa_remote_config::ConfigFetcher for Files {
        fn get(
            &self,
            url: &str,
            _: Option<&str>,
        ) -> Result<pa_remote_config::Fetched, pa_remote_config::FetchError> {
            let (_, status, body) = self
                .0
                .iter()
                .find(|(u, ..)| u == url)
                .ok_or_else(|| pa_remote_config::FetchError("connection failed".into()))?;
            Ok(pa_remote_config::Fetched {
                status: *status,
                etag: None,
                body: body.clone(),
            })
        }
    }

    const MANIFEST: &str = include_str!("../../../pa-update/testdata/releases.json");

    #[test]
    fn manifest_failures_keep_their_code() {
        let key = pa_remote_config::builtin()
            .release_public_key()
            .expect("the built-in config carries the release key")
            .to_owned();
        let url = "https://mirror.example/app/beta/releases.json";
        let sig_url = "https://mirror.example/app/beta/releases.json.minisig";
        let code = |files: Files, key: &str| {
            latest_manifest(&files, key, true, Some(url))
                .unwrap_err()
                .code
        };
        assert_eq!(code(Files(vec![]), &key), "offline");
        assert_eq!(
            code(Files(vec![(url.into(), 404, Vec::new())]), &key),
            "not_published"
        );
        assert_eq!(
            code(Files(vec![(url.into(), 500, Vec::new())]), &key),
            "status"
        );
        // Published but not signed: refused, never trusted.
        let unsigned = Files(vec![
            (url.into(), 200, MANIFEST.as_bytes().to_vec()),
            (sig_url.into(), 404, Vec::new()),
        ]);
        assert_eq!(code(unsigned, &key), "signature_missing");
        // A signature that does not verify: refused.
        let forged = Files(vec![
            (url.into(), 200, MANIFEST.as_bytes().to_vec()),
            (sig_url.into(), 200, b"untrusted comment: x\nRWQ\n".to_vec()),
        ]);
        assert_eq!(code(forged, &key), "bad_signature");
        let files = Files(vec![
            (url.into(), 200, MANIFEST.as_bytes().to_vec()),
            (sig_url.into(), 200, b"untrusted comment: x\nRWQ\n".to_vec()),
        ]);
        assert_eq!(code(files, "not a key"), "bad_key");
    }
}
