// SPDX-License-Identifier: MPL-2.0
//! The app's own folder on iPhone, iPad and Apple TV (BUG-215).
//!
//! iOS and tvOS keep an app in `…/Containers/Data/Application/<UUID>/` and
//! may give it a new `<UUID>` when a new version is installed: the files
//! move along, the full paths stored in the database do not. The database is
//! in that folder too, so its own path tells the current name.

use rusqlite::{Connection, params};

const MARK: &str = "/Containers/Data/Application/";

/// The `<UUID>` in a path or `file://` URI of an app's folder.
fn container(path: &str) -> Option<&str> {
    let start = path.find(MARK)? + MARK.len();
    let id = path[start..].split('/').next()?;
    (id.len() == 36 && id.bytes().all(|b| b.is_ascii_hexdigit() || b == b'-')).then_some(id)
}

/// Points folders inside the app's folder (sources, download folders) at
/// where the app is now, by the path of the database. Returns how many
/// moved. Does nothing outside such a folder.
pub(crate) fn follow(conn: &Connection, database: &str) -> rusqlite::Result<usize> {
    let Some(now) = container(database) else {
        return Ok(0);
    };
    let mut moved = 0;
    for (table, column) in [("sources", "uri"), ("storage_targets", "path")] {
        let stored: Vec<(i64, String)> = conn
            .prepare(&format!("SELECT rowid, {column} FROM {table}"))?
            .query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?
            .collect::<Result<_, _>>()?;
        for (id, path) in stored {
            let Some(old) = container(&path).filter(|old| *old != now) else {
                continue;
            };
            moved += conn.execute(
                &format!("UPDATE {table} SET {column} = ?2 WHERE rowid = ?1"),
                params![id, path.replacen(old, now, 1)],
            )?;
        }
    }
    Ok(moved)
}

#[cfg(test)]
mod tests {
    use super::*;

    const OLD: &str = "76EDE476-83C2-495C-9467-C21CC3AEAE29";
    #[cfg(unix)]
    const NEW: &str = "91675F91-56A4-4480-82C7-786E1E2D3FB2";

    #[test]
    fn finds_the_container() {
        let phone = format!("/var/mobile{MARK}{OLD}/Documents");
        assert_eq!(container(&phone), Some(OLD));
        assert_eq!(container(&format!("file://{phone}/Movies")), Some(OLD));
        for other in [
            "/Users/me/Movies".to_owned(),
            format!("/var/mobile/Containers/Shared/AppGroup/{OLD}/x"),
            format!("/x{MARK}short/Documents"),
            "smb://nas/share".to_owned(),
        ] {
            assert_eq!(container(&other), None, "{other}");
        }
    }

    // Apple paths: on Windows the database would lie behind `\`.
    #[cfg(unix)]
    #[test]
    fn folders_move_with_the_app_and_others_stay() {
        // A real file: `open` learns the container from its path.
        let root = std::env::temp_dir().join(format!("pa-container-{}", std::process::id()));
        let at = |id: &str| root.join(format!("Containers/Data/Application/{id}/Library"));
        std::fs::create_dir_all(at(OLD)).unwrap();
        let uri = |id: &str| format!("file:///var/mobile{MARK}{id}/Documents");
        {
            let conn = crate::open(at(OLD).join("k.db")).unwrap();
            for (name, uri) in [
                ("own", uri(OLD)),
                (
                    "cloud",
                    "file:///var/mobile/Library/Mobile%20Documents/x".to_owned(),
                ),
            ] {
                conn.execute(
                    "INSERT INTO sources (kind, name, uri, created_at_ms) VALUES ('local', ?1, ?2, 1)",
                    params![name, uri],
                )
                .unwrap();
            }
        }
        std::fs::create_dir_all(at(NEW)).unwrap();
        std::fs::rename(at(OLD).join("k.db"), at(NEW).join("k.db")).unwrap();

        let conn = crate::open(at(NEW).join("k.db")).unwrap();
        let uris: Vec<String> = conn
            .prepare("SELECT uri FROM sources ORDER BY id")
            .unwrap()
            .query_map([], |r| r.get(0))
            .unwrap()
            .collect::<Result<_, _>>()
            .unwrap();
        assert_eq!(uris[0], uri(NEW));
        assert_eq!(uris[1], "file:///var/mobile/Library/Mobile%20Documents/x");
        drop(conn);
        std::fs::remove_dir_all(&root).unwrap();
    }
}
