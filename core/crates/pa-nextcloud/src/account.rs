// SPDX-License-Identifier: MPL-2.0
//! A signed-in Nextcloud user: user id, WebDAV address, shares, previews.

use std::fmt;
use std::time::Duration;

use pa_vfs::{ErrorKind, Result, VfsError};
use pa_vfs_webdav::{Credentials, TlsTrust, WebDavConfig, WebDavFs};
use serde::Deserialize;
use serde_json::Value;

use crate::{MAX_JSON, OCS_HEADER, encode_path, encode_segment};

/// A folder or file someone shared with the user ("Shared with me").
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SharedFolder {
    /// Where it shows in the user's files (`/Shared/Movies`), relative to
    /// the WebDAV root of the source.
    pub path: String,
    /// Who shared it (display name).
    pub owner: String,
    /// A folder (else a single file).
    pub is_folder: bool,
}

/// An external storage mounted into the user's files by the admin or the
/// user (SMB, S3, another WebDAV …).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ExternalStorage {
    /// Where it shows in the user's files (`/NAS`).
    pub path: String,
    /// The backend's name (`SMB/CIFS`, `Amazon S3`, `Local`).
    pub backend: String,
}

/// A Nextcloud user signed in with an app password. `Debug` hides the
/// password.
#[derive(Clone)]
pub struct Account {
    /// Where Nextcloud lives, no trailing slash.
    pub base_url: String,
    /// What the user signs in with.
    pub login_name: String,
    /// The user id (the WebDAV path uses it; it may differ from the login
    /// name, e.g. with e-mail or LDAP logins).
    pub user_id: String,
    /// Display name, for the source name.
    pub display_name: String,
    /// The WebDAV root of the user's files
    /// (`…/remote.php/dav/files/<user>/`).
    pub dav_url: String,
    app_password: String,
    tls: TlsTrust,
    http: WebDavFs,
}

impl fmt::Debug for Account {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Account")
            .field("base_url", &self.base_url)
            .field("user_id", &self.user_id)
            .field("dav_url", &self.dav_url)
            .finish_non_exhaustive()
    }
}

#[derive(Deserialize)]
struct Ocs<T> {
    ocs: OcsBody<T>,
}

#[derive(Deserialize)]
struct OcsBody<T> {
    data: T,
}

/// The WebDAV client of a source at `dav_url` signed in as `login_name`:
/// ETags in listings, Basic sent at once (app passwords never need
/// Digest).
pub(crate) fn dav_config(
    dav_url: &str,
    login_name: &str,
    app_password: &str,
    tls: TlsTrust,
) -> WebDavConfig {
    WebDavConfig::new(dav_url)
        .with_credentials(Credentials::new(login_name, app_password))
        .with_tls(tls)
        .with_etags()
        .with_preemptive_basic()
}

impl Account {
    /// Signs in to the Nextcloud at `base_url` (from
    /// [`ServerInfo::base_url`](crate::ServerInfo::base_url) or
    /// [`LoginGrant::server`](crate::LoginGrant::server)) with an app
    /// password, and finds the user id. A wrong password is
    /// [`ErrorKind::AuthenticationFailed`].
    pub fn connect(
        base_url: &str,
        login_name: &str,
        app_password: &str,
        tls: TlsTrust,
    ) -> Result<Self> {
        let base_url = base_url.trim_end_matches('/').to_owned();
        let mut c = dav_config(&format!("{base_url}/"), login_name, app_password, tls);
        c.timeout = Duration::from_secs(30);
        let http = WebDavFs::new(c)?;
        let resp = http.request(
            "GET",
            "ocs/v2.php/cloud/user?format=json",
            &[OCS_HEADER, ("Accept", "application/json")],
            None,
            MAX_JSON,
        )?;
        match resp.status {
            200 => {}
            401 | 403 => {
                return Err(VfsError::new(
                    ErrorKind::AuthenticationFailed,
                    format!("{base_url}: the server rejected the app password"),
                ));
            }
            s => {
                return Err(VfsError::new(
                    crate::login::status_kind(s),
                    format!("{base_url}: user info: HTTP {s}"),
                ));
            }
        }
        let user: Ocs<Value> = serde_json::from_slice(&resp.body)
            .map_err(|e| VfsError::new(ErrorKind::Other, format!("bad user info: {e}")))?;
        let data = user.ocs.data;
        let user_id = data
            .get("id")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
            .unwrap_or(login_name)
            .to_owned();
        let display_name = ["display-name", "displayname"]
            .iter()
            .find_map(|k| data.get(*k).and_then(Value::as_str))
            .filter(|s| !s.is_empty())
            .unwrap_or(&user_id)
            .to_owned();
        let dav_url = format!(
            "{base_url}/remote.php/dav/files/{}/",
            encode_segment(&user_id)
        );
        Ok(Self {
            base_url,
            login_name: login_name.to_owned(),
            user_id,
            display_name,
            dav_url,
            app_password: app_password.to_owned(),
            tls,
            http,
        })
    }

    /// The app password (to keep in the secret store).
    #[must_use]
    pub fn app_password(&self) -> &str {
        &self.app_password
    }

    /// The WebDAV client of the user's files (ETags on).
    pub fn files(&self) -> Result<WebDavFs> {
        WebDavFs::new(dav_config(
            &self.dav_url,
            &self.login_name,
            &self.app_password,
            self.tls,
        ))
    }

    /// The source's [`NextcloudFs`] (chunked uploads unless the server is
    /// ownCloud or older than Nextcloud 26: pass `chunked`).
    pub fn fs(&self, chunked: bool) -> Result<crate::NextcloudFs> {
        crate::NextcloudFs::new(
            dav_config(
                &self.dav_url,
                &self.login_name,
                &self.app_password,
                self.tls,
            ),
            chunked,
        )
    }

    fn ocs(&self, path: &str) -> Result<Option<Value>> {
        let resp = self.http.request(
            "GET",
            path,
            &[OCS_HEADER, ("Accept", "application/json")],
            None,
            MAX_JSON,
        )?;
        // 404: the app (sharing, external storages) is disabled.
        if resp.status == 404 {
            return Ok(None);
        }
        if !resp.is_success() {
            return Err(VfsError::new(
                if resp.status == 401 {
                    ErrorKind::AuthenticationFailed
                } else {
                    ErrorKind::Other
                },
                format!("{path}: HTTP {}", resp.status),
            ));
        }
        let v: Ocs<Value> = serde_json::from_slice(&resp.body)
            .map_err(|e| VfsError::new(ErrorKind::Other, format!("{path}: bad reply: {e}")))?;
        Ok(Some(v.ocs.data))
    }

    /// What others shared with the user (accepted shares).
    pub fn shared_with_me(&self) -> Result<Vec<SharedFolder>> {
        let Some(data) = self
            .ocs("ocs/v2.php/apps/files_sharing/api/v1/shares?shared_with_me=true&format=json")?
        else {
            return Ok(Vec::new());
        };
        Ok(parse_shares(&data))
    }

    /// External storages the user sees.
    pub fn external_storages(&self) -> Result<Vec<ExternalStorage>> {
        let Some(data) = self.ocs("ocs/v2.php/apps/files_external/api/v1/mounts?format=json")?
        else {
            return Ok(Vec::new());
        };
        Ok(parse_mounts(&data))
    }

    /// A preview (JPEG or PNG) of the photo or video at `path` (relative to
    /// the WebDAV root), at most `size`×`size`, aspect kept. `None` when
    /// the server has none (an unsupported type, previews off).
    pub fn preview(&self, path: &str, size: u32) -> Result<Option<Vec<u8>>> {
        preview(&self.http, path, size)
    }
}

/// `GET /index.php/core/preview.png?file=…` through `http` (a client of
/// the server root).
pub(crate) fn preview(http: &WebDavFs, path: &str, size: u32) -> Result<Option<Vec<u8>>> {
    let path = if path.starts_with('/') {
        path.to_owned()
    } else {
        format!("/{path}")
    };
    let size = size.clamp(16, 4096);
    let url = format!(
        "index.php/core/preview.png?file={}&x={size}&y={size}&a=1&forceIcon=0",
        encode_path(&path).replace('/', "%2F")
    );
    let resp = http.request("GET", &url, &[("Accept", "image/*")], None, 32 << 20)?;
    let image = resp
        .header("content-type")
        .is_some_and(|t| t.starts_with("image/"));
    match resp.status {
        200 if image => Ok(Some(resp.body)),
        200 | 404 | 403 => Ok(None),
        401 => Err(VfsError::new(
            ErrorKind::AuthenticationFailed,
            format!("{path}: preview: HTTP 401"),
        )),
        s => Err(VfsError::new(
            ErrorKind::Other,
            format!("{path}: preview: HTTP {s}"),
        )),
    }
}

fn str_of<'a>(v: &'a Value, key: &str) -> &'a str {
    v.get(key).and_then(Value::as_str).unwrap_or_default()
}

fn parse_shares(data: &Value) -> Vec<SharedFolder> {
    let mut out: Vec<SharedFolder> = Vec::new();
    for s in data.as_array().into_iter().flatten() {
        let path = str_of(s, "file_target");
        if path.is_empty() || out.iter().any(|o| o.path == path) {
            continue;
        }
        let owner = match str_of(s, "displayname_owner") {
            "" => str_of(s, "uid_owner"),
            d => d,
        };
        out.push(SharedFolder {
            path: path.to_owned(),
            owner: owner.to_owned(),
            is_folder: str_of(s, "item_type") == "folder",
        });
    }
    out.sort_by(|a, b| a.path.cmp(&b.path));
    out
}

fn parse_mounts(data: &Value) -> Vec<ExternalStorage> {
    let mut out: Vec<ExternalStorage> = data
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|m| {
            let name = str_of(m, "name");
            if name.is_empty() {
                return None;
            }
            let dir = str_of(m, "path").trim_end_matches('/');
            Some(ExternalStorage {
                path: format!("{dir}/{name}"),
                backend: str_of(m, "backend").to_owned(),
            })
        })
        .collect();
    out.sort_by(|a, b| a.path.cmp(&b.path));
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn shares_from_ocs() {
        let data: Value = serde_json::from_str(
            r#"[{"id":"1","item_type":"folder","file_target":"/Movies","uid_owner":"bob","displayname_owner":"Bob"},
                {"id":"2","item_type":"file","file_target":"/clip.mp4","uid_owner":"eve","displayname_owner":""},
                {"id":"3","item_type":"folder","file_target":"/Movies","uid_owner":"bob"}]"#,
        )
        .unwrap();
        let s = parse_shares(&data);
        assert_eq!(s.len(), 2);
        assert_eq!(s[0].path, "/Movies");
        assert_eq!(s[0].owner, "Bob");
        assert!(s[0].is_folder);
        assert_eq!(s[1].owner, "eve");
        assert!(!s[1].is_folder);
    }

    #[test]
    fn mounts_from_ocs() {
        let data: Value = serde_json::from_str(
            r#"[{"name":"NAS","path":"/","type":"dir","backend":"SMB/CIFS"},
                {"name":"Old","path":"/Archive/","backend":"Local"}]"#,
        )
        .unwrap();
        let m = parse_mounts(&data);
        assert_eq!(m[0].path, "/Archive/Old");
        assert_eq!(m[1].path, "/NAS");
        assert_eq!(m[1].backend, "SMB/CIFS");
    }
}
