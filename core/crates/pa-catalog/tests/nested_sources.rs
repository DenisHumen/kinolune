// SPDX-License-Identifier: MPL-2.0
//! BUG-363: a source inside the folder of another one. The app's own folder
//! becomes a source by itself, also when the user has added a folder in it.

use std::path::Path;

use pa_catalog::Catalog;
use pa_library::rusqlite::{Connection, params};
use pa_scanner::CancelToken;
use pa_vfs::files::{self, Conflict};
use pa_vfs::{LocalFs, VfsPath};

fn media(root: &Path, rel: &str, seed: u8) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..150_000u32)
        .map(|i| (i as u8).wrapping_mul(31).wrapping_add(seed))
        .collect();
    std::fs::write(path, data).unwrap();
}

struct Nested {
    dir: tempfile::TempDir,
    cat: Catalog,
    inner: i64,
    outer: i64,
}

impl Nested {
    /// `app/Movies` is a source, then `app` becomes one.
    fn new(outer: &str) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let app = dir.path().join("app");
        media(&app, "Movies/The Matrix 1999.mkv", 1);
        media(&app, "Movies 2/Heat 1995.mkv", 2);
        #[cfg(unix)]
        std::os::unix::fs::symlink(&app, dir.path().join("link")).unwrap();
        let cat = Catalog::open(dir.path().join("db/library.db")).unwrap();
        let add = |name: &str, path: &Path| {
            cat.add_source(None, "local", name, path.to_str().unwrap(), None)
                .unwrap();
            let all = cat.sources().unwrap();
            all.iter().find(|s| s.name == name).unwrap().id
        };
        let inner = add("Movies", &app.join("Movies"));
        let outer = add("App", &dir.path().join(outer));
        Self {
            dir,
            cat,
            inner,
            outer,
        }
    }

    fn sql(&self) -> Connection {
        Connection::open(self.dir.path().join("db/library.db")).unwrap()
    }

    fn scan(&self) {
        self.cat
            .scan(None, &CancelToken::new(), &mut |_| {})
            .unwrap();
    }

    /// Files the library has now: (source, path).
    fn files(&self) -> Vec<(i64, String)> {
        let conn = self.sql();
        let mut stmt = conn
            .prepare("SELECT source_id, path FROM files WHERE missing_since_ms IS NULL ORDER BY 2")
            .unwrap();
        let rows = stmt.query_map([], |r| Ok((r.get(0)?, r.get(1)?))).unwrap();
        rows.map(Result::unwrap).collect()
    }

    fn once(&self) -> Vec<(i64, String)> {
        vec![
            (self.outer, "/Movies 2/Heat 1995.mkv".into()),
            (self.inner, "/The Matrix 1999.mkv".into()),
        ]
    }

    fn twice(&self) -> Vec<(i64, String)> {
        let mut all = self.once();
        all.insert(1, (self.outer, "/Movies/The Matrix 1999.mkv".into()));
        all
    }
}

#[test]
fn a_file_of_a_nested_source_is_there_once() {
    let n = Nested::new("app");
    n.scan();
    assert_eq!(n.files(), n.once());
    // The change watcher and a write in the app's folder do not add it either.
    for folder in ["/", "/Movies"] {
        n.cat
            .rescan_folders(
                n.outer,
                &[VfsPath::parse(folder).unwrap()],
                &CancelToken::new(),
            )
            .unwrap();
        assert_eq!(n.files(), n.once(), "{folder}");
    }
}

#[cfg(unix)]
#[test]
fn another_path_of_the_same_folder_counts_too() {
    let n = Nested::new("link");
    n.scan();
    assert_eq!(n.files(), n.once());
}

#[test]
fn a_library_that_has_doubles_loses_them_and_a_removed_source_comes_back() {
    let n = Nested::new("app");
    let set = |on: bool| {
        n.sql()
            .execute(
                "UPDATE sources SET scan_into_library = ?2 WHERE id = ?1",
                params![n.inner, on],
            )
            .unwrap();
    };
    n.scan();
    // Only for browsing: the outer source has the files, and the inner one
    // has none in the library, whoever scans it (BUG-474).
    set(false);
    n.scan();
    let outer_only = vec![
        (n.outer, "/Movies 2/Heat 1995.mkv".to_owned()),
        (n.outer, "/Movies/The Matrix 1999.mkv".to_owned()),
    ];
    assert_eq!(n.files(), outer_only);
    set(true);
    n.scan();
    assert_eq!(n.files(), n.once());
}

#[test]
fn a_folder_a_profile_is_limited_to_stays() {
    for folder in ["/Movies", "/Movies/2021", "/"] {
        let n = Nested::new("app");
        n.sql()
            .execute(
                "INSERT INTO profile_folders (profile_id, source_id, path)
                 SELECT id, ?1, ?2 FROM profiles LIMIT 1",
                params![n.outer, folder],
            )
            .unwrap();
        n.scan();
        assert_eq!(n.files(), n.twice(), "{folder}");
    }
}

#[test]
fn a_file_in_a_personal_library_stays_there() {
    let n = Nested::new("app");
    let set = |on: bool| {
        n.sql()
            .execute(
                "UPDATE sources SET scan_into_library = ?2 WHERE id = ?1",
                params![n.inner, on],
            )
            .unwrap();
    };
    set(false);
    n.scan();
    n.sql()
        .execute_batch(
            "INSERT INTO personal_libraries (id, profile_id, sync_id, name, created_at_ms, updated_at_ms)
             SELECT 1, id, lower(hex(zeroblob(16))), 'Mine', 0, 0 FROM profiles LIMIT 1;
             INSERT INTO personal_library_files (file_id, library_id, moved_at_ms)
             SELECT id, 1, 0 FROM files WHERE path = '/Movies/The Matrix 1999.mkv';",
        )
        .unwrap();
    set(true);
    n.scan();
    assert_eq!(n.files(), n.twice());
}

#[test]
fn the_outer_source_takes_the_files_back_when_the_inner_one_is_removed() {
    let n = Nested::new("app");
    n.scan();
    assert!(n.cat.sources_to_finish().unwrap().is_empty());
    n.cat.remove_source(n.inner).unwrap();
    // The watcher scans these when it starts, which every change of the
    // sources makes it do.
    assert_eq!(n.cat.sources_to_finish().unwrap(), [n.outer]);
    n.scan();
    assert_eq!(
        n.files(),
        [
            (n.outer, "/Movies 2/Heat 1995.mkv".to_owned()),
            (n.outer, "/Movies/The Matrix 1999.mkv".to_owned()),
        ]
    );
}

#[test]
fn a_file_moved_into_the_nested_folder_shows_up_there_at_once() {
    let n = Nested::new("app");
    n.scan();
    let vfs = LocalFs::new(n.dir.path().join("app")).unwrap();
    let p = |s: &str| VfsPath::parse(s).unwrap();
    let moved = files::move_within(
        &vfs,
        &p("/Movies 2/Heat 1995.mkv"),
        &p("/Movies"),
        None,
        Conflict::KeepBoth,
    )
    .unwrap();
    n.cat
        .refresh_after_write(n.outer, &moved.touched, &CancelToken::new())
        .unwrap();
    assert_eq!(
        n.files(),
        [
            (n.inner, "/Heat 1995.mkv".to_owned()),
            (n.inner, "/The Matrix 1999.mkv".to_owned()),
        ]
    );
}

#[cfg(unix)]
#[test]
fn a_link_out_of_the_folder_that_is_a_source_counts_too() {
    let n = Nested::new("app");
    media(n.dir.path(), "else/Alien 1979.mkv", 3);
    let link = n.dir.path().join("app/Else");
    std::os::unix::fs::symlink(n.dir.path().join("else"), &link).unwrap();
    n.cat
        .add_source(None, "local", "Else", link.to_str().unwrap(), None)
        .unwrap();
    n.scan();
    let found = n.files();
    let aliens = found.iter().filter(|(_, p)| p.contains("Alien")).count();
    assert_eq!(aliens, 1, "{found:?}");
}
