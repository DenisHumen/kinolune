// SPDX-License-Identifier: MPL-2.0
//! Signed release manifests on GitHub Pages (SITE-004, ADR-0207).
//!
//! Every app release carries `releases.json` — what was released, the
//! asset names, sizes and SHA-256 digests — and its minisign signature
//! `releases.json.minisig`, made in the `sign` job of `release-app.yml` with
//! the release key (protected environment `release`). The Pages workflow
//! copies the newest signed pair of each channel byte for byte to
//! [`manifest_url`] without re-signing: Pages never holds a key.
//!
//! A client trusts a manifest only through [`verify_manifest`]: the
//! signature must verify with the release key from the signed remote config
//! (`updates.release_public_key`) and name `releases.json` in its trusted
//! comment, the document must be for the app, and a stable client refuses a
//! pre-release. GitHub Pages answers with `Access-Control-Allow-Origin: *`,
//! so a browser client can read the same files.

use serde::{Deserialize, Serialize};

use pa_remote_config::TrustedKey;

/// The manifest's file name (and the `file:` field of its trusted comment).
pub const MANIFEST_FILE: &str = "releases.json";

/// Its detached minisign signature.
pub const MANIFEST_SIGNATURE_FILE: &str = "releases.json.minisig";

/// Format version this build understands.
pub const MANIFEST_SCHEMA: u32 = 1;

/// Largest manifest accepted (a release lists a few dozen assets).
pub const MAX_MANIFEST_BYTES: usize = 256 * 1024;

/// Root of the project's GitHub Pages (`pa-endpoints`, ADR-0226).
pub use pa_endpoints::PAGES_BASE;

/// Update channel of a client.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Channel {
    /// Releases without a pre-release suffix.
    Stable,
    /// The newest release of any kind.
    Beta,
}

impl Channel {
    /// The path segment: `stable` or `beta`.
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Stable => "stable",
            Self::Beta => "beta",
        }
    }
}

/// Where the manifest of `channel` lives (`pa_endpoints::UPDATES_BASE`:
/// Pages today, `pa_endpoints::planned::UPDATE` once its DNS is live); the signature is
/// the same URL plus `.minisig`.
pub fn manifest_url(channel: Channel) -> String {
    format!(
        "{}/app/{}/{MANIFEST_FILE}",
        pa_endpoints::UPDATES_BASE,
        channel.as_str()
    )
}

/// One release asset.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ManifestAsset {
    /// File name, as in `SHA256SUMS`.
    pub name: String,
    /// Lowercase hex SHA-256.
    pub sha256: String,
    /// Size in bytes.
    pub size: u64,
    /// Download URL (GitHub Releases).
    pub url: String,
    /// Build flavor, `store` or `full` (ADR-0007, PKG-014). Absent for the
    /// SBOM and the licences, and in manifests written before PKG-014.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub flavor: Option<String>,
}

/// The signed `releases.json` of one release.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ReleaseManifest {
    pub schema: u32,
    /// Always `app` for now.
    pub product: String,
    /// `stable` for a release without a suffix, `beta` otherwise.
    pub channel: Channel,
    /// Semver (`0.1.0-alpha.24`).
    pub version: String,
    /// Git tag (`app-v0.1.0-alpha.24`).
    pub tag: String,
    pub prerelease: bool,
    /// RFC 3339 time the manifest was signed.
    pub issued_at: String,
    /// The release page.
    pub url: String,
    pub assets: Vec<ManifestAsset>,
    /// What the release speaks (PKG-001): server API and sync protocol.
    /// Absent in manifests written before PKG-001.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub compat: Option<crate::compat::Compat>,
}

impl ReleaseManifest {
    /// The asset called `name`.
    pub fn asset(&self, name: &str) -> Option<&ManifestAsset> {
        self.assets.iter().find(|a| a.name == name)
    }

    /// `SHA256SUMS` text equivalent to the manifest, so a download can be
    /// checked with [`crate::verify_artifact`] (signature already checked:
    /// pass no release key).
    pub fn sha256sums(&self) -> String {
        self.assets
            .iter()
            .map(|a| format!("{}  {}\n", a.sha256, a.name))
            .collect()
    }
}

/// Why a manifest was refused.
#[derive(Debug, thiserror::Error)]
pub enum ManifestError {
    /// The release key does not parse.
    #[error("bad release key: {0}")]
    BadKey(String),
    /// No signature next to the manifest.
    #[error("the manifest is not signed")]
    SignatureMissing,
    /// The signature does not verify, or names another file.
    #[error("bad manifest signature: {0}")]
    BadSignature(String),
    /// Signed, but not a manifest this build can use.
    #[error("invalid manifest: {0}")]
    Invalid(String),
    /// A newer format: the app must be updated by hand.
    #[error("manifest schema {0} is not supported")]
    UnsupportedSchema(u32),
    /// A pre-release served to a stable client.
    #[error("{version} is a pre-release, not for the stable channel")]
    WrongChannel { version: String },
}

/// Checks the signature of `body` (the bytes of `releases.json`) with
/// `release_key` (`updates.release_public_key`) and only then parses it.
/// `channel` is the client's channel: a stable client accepts only stable
/// releases, a beta client accepts both.
pub fn verify_manifest(
    body: &[u8],
    signature: Option<&str>,
    release_key: &str,
    channel: Channel,
) -> Result<ReleaseManifest, ManifestError> {
    if body.len() > MAX_MANIFEST_BYTES {
        return Err(ManifestError::Invalid(format!(
            "larger than {MAX_MANIFEST_BYTES} bytes"
        )));
    }
    let key = TrustedKey::from_base64(release_key.trim())
        .map_err(|e| ManifestError::BadKey(e.to_string()))?;
    let signature = signature
        .filter(|s| !s.trim().is_empty())
        .ok_or(ManifestError::SignatureMissing)?;
    key.verify(MANIFEST_FILE, body, signature)
        .map_err(|e| ManifestError::BadSignature(e.to_string()))?;

    // Signed by us; still check the shape, so a bug in the generator never
    // reaches an installer.
    let schema = serde_json::from_slice::<serde_json::Value>(body)
        .ok()
        .and_then(|v| v.get("schema").and_then(serde_json::Value::as_u64))
        .ok_or_else(|| ManifestError::Invalid("no schema".into()))?;
    if schema != u64::from(MANIFEST_SCHEMA) {
        return Err(ManifestError::UnsupportedSchema(
            u32::try_from(schema).unwrap_or(u32::MAX),
        ));
    }
    let m: ReleaseManifest =
        serde_json::from_slice(body).map_err(|e| ManifestError::Invalid(e.to_string()))?;
    validate(&m)?;
    if channel == Channel::Stable && (m.prerelease || m.channel != Channel::Stable) {
        return Err(ManifestError::WrongChannel { version: m.version });
    }
    Ok(m)
}

fn validate(m: &ReleaseManifest) -> Result<(), ManifestError> {
    let invalid = |s: String| Err(ManifestError::Invalid(s));
    if m.product != "app" {
        return invalid(format!("product {:?}", m.product));
    }
    let version_ok = !m.version.is_empty()
        && m.version.split('-').next().is_some_and(|core| {
            core.split('.').count() == 3
                && core
                    .split('.')
                    .all(|p| !p.is_empty() && p.bytes().all(|b| b.is_ascii_digit()))
        })
        && m.version
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'.' || b == b'-');
    if !version_ok {
        return invalid(format!("version {:?}", m.version));
    }
    if m.tag != format!("app-v{}", m.version) {
        return invalid(format!("tag {:?} does not match the version", m.tag));
    }
    if m.prerelease != m.version.contains('-') {
        return invalid("prerelease does not match the version".into());
    }
    if (m.channel == Channel::Stable) == m.prerelease {
        return invalid("channel does not match the version".into());
    }
    if m.assets.is_empty() {
        return invalid("no assets".into());
    }
    let mut names = std::collections::BTreeSet::new();
    for a in &m.assets {
        let name_ok = !a.name.is_empty()
            && !a.name.contains(['/', '\\'])
            && !a.name.starts_with('.')
            && a.name.chars().all(|c| !c.is_control());
        if !name_ok {
            return invalid(format!("asset name {:?}", a.name));
        }
        if !names.insert(a.name.as_str()) {
            return invalid(format!("{} is listed twice", a.name));
        }
        if a.sha256.len() != 64
            || !a
                .sha256
                .bytes()
                .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
        {
            return invalid(format!("sha256 of {}", a.name));
        }
        if !a.url.starts_with("https://") {
            return invalid(format!("url of {}", a.name));
        }
    }
    if !m.url.starts_with("https://") {
        return invalid("release url".into());
    }
    if let Some(c) = &m.compat {
        c.validate().map_err(ManifestError::Invalid)?;
    }
    Ok(())
}

#[cfg(test)]
mod tests;
