// SPDX-License-Identifier: MPL-2.0
//! UI-085: what cannot be played while a server is off. A film with a copy
//! elsewhere can; a show with one episode elsewhere can, its other episodes
//! cannot; a server that is off loses nothing in a scan.

use std::path::Path;

use pa_catalog::{Catalog, FolderAccess, ItemKind, ProfileSettings};
use pa_scanner::CancelToken;

fn media(root: &Path, rel: &str, seed: u8) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let data: Vec<u8> = (0..150_000u32)
        .map(|i| (i as u8).wrapping_mul(31).wrapping_add(seed))
        .collect();
    std::fs::write(path, data).unwrap();
}

#[test]
fn only_what_nobody_else_has_is_out_of_reach() {
    let dir = tempfile::tempdir().unwrap();
    let (nas, disk) = (dir.path().join("nas"), dir.path().join("disk"));
    media(&nas, "Movies/Dune (2021)/Dune.2021.2160p.mkv", 1);
    media(&nas, "Movies/Heat (1995)/Heat.1995.1080p.mkv", 2);
    media(&disk, "Movies/Heat (1995)/Heat.1995.720p.mkv", 3);
    media(&nas, "Shows/Dark/Season 1/Dark.S01E01.mkv", 4);
    media(&disk, "Shows/Dark/Season 1/Dark.S01E02.mkv", 5);
    media(&nas, "Shows/Lost/Season 1/Lost.S01E01.mkv", 6);
    let cat = Catalog::open(dir.path().join("library.db")).unwrap();
    let add = |name: &str, root: &Path| {
        cat.add_source(None, "local", name, root.to_str().unwrap(), None)
            .unwrap()
            .id
    };
    let (nas_id, disk_id) = (add("NAS", &nas), add("Disk", &disk));
    let scan = || {
        cat.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
    };
    scan();

    let names = |down: &[i64]| {
        let mut out: Vec<String> = cat
            .unreachable(down)
            .unwrap()
            .into_iter()
            .map(|id| {
                let i = cat.item(id).unwrap().unwrap();
                match i.kind {
                    ItemKind::Episode => format!("e{}", i.episode.unwrap()),
                    _ => i.title,
                }
            })
            .collect();
        out.sort();
        out
    };
    assert!(names(&[]).is_empty());
    assert_eq!(names(&[nas_id]), ["Dune", "Lost", "e1", "e1"]);
    assert_eq!(names(&[disk_id]), ["e2"]);
    assert_eq!(names(&[nas_id, disk_id]).len(), 7);

    // The server is off while the library is scanned: everything stays.
    std::fs::rename(&nas, dir.path().join("off")).unwrap();
    scan();
    assert_eq!(names(&[nas_id]), ["Dune", "Lost", "e1", "e1"]);
}

#[test]
fn a_child_is_not_told_of_a_server_it_does_not_see() {
    let dir = tempfile::tempdir().unwrap();
    let (nas, disk) = (dir.path().join("nas"), dir.path().join("disk"));
    media(&nas, "Movies/Dune (2021)/Dune.2021.2160p.mkv", 1);
    media(&nas, "Shows/Lost/Season 1/Lost.S01E01.mkv", 2);
    media(&disk, "Movies/Heat (1995)/Heat.1995.720p.mkv", 3);
    let cat = Catalog::open(dir.path().join("library.db")).unwrap();
    let add = |name: &str, root: &Path| {
        cat.add_source(None, "local", name, root.to_str().unwrap(), None)
            .unwrap()
            .id
    };
    let (nas_id, disk_id) = (add("NAS", &nas), add("Disk", &disk));
    cat.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();
    // The film, the show and its episode.
    assert_eq!(cat.unreachable(&[nas_id]).unwrap().len(), 3);

    let kid = cat
        .create_profile(
            &ProfileSettings {
                name: "Kid".into(),
                is_kid: true,
                restrict_folders: true,
                ..ProfileSettings::default()
            },
            None,
        )
        .unwrap();
    cat.set_profile_folders(kid.id, &[FolderAccess::new(disk_id, "Movies")], None)
        .unwrap();
    cat.switch_profile(kid.id, None, None).unwrap();
    assert!(cat.unreachable(&[nas_id]).unwrap().is_empty());
    // Its own disk is another matter.
    assert_eq!(cat.unreachable(&[disk_id]).unwrap().len(), 1);
}

/// BUG-476: a copy counts in every source that has one, and a source with
/// nothing to play says so.
#[test]
fn each_source_knows_what_it_holds() {
    let dir = tempfile::tempdir().unwrap();
    let root = |name: &str| dir.path().join(name);
    media(&root("nas"), "Dune (2021)/Dune.2021.2160p.mkv", 1);
    media(&root("nas"), "Heat (1995)/Heat.1995.1080p.mkv", 2);
    media(&root("disk"), "Heat (1995)/Heat.1995.720p.mkv", 3);
    media(&root("disk"), "Dark/Season 1/Dark.S01E01.mkv", 4);
    std::fs::create_dir_all(root("empty").join("cdrom")).unwrap();
    let cat = Catalog::open(dir.path().join("library.db")).unwrap();
    for name in ["nas", "disk", "empty"] {
        cat.add_source(None, "local", name, root(name).to_str().unwrap(), None)
            .unwrap();
    }
    cat.scan(None, &CancelToken::new(), &mut |_| {}).unwrap();

    let held: Vec<(u64, Vec<String>)> = cat
        .source_holdings()
        .unwrap()
        .into_iter()
        .map(|h| {
            let mut titles: Vec<String> = h
                .titles
                .into_iter()
                .map(|id| cat.item(id).unwrap().unwrap().title)
                .collect();
            titles.sort();
            (h.files, titles)
        })
        .collect();
    assert_eq!(
        held,
        [
            (2, vec!["Dune".to_owned(), "Heat".to_owned()]),
            (2, vec!["Dark".to_owned(), "Heat".to_owned()]),
            (0, vec![]),
        ]
    );
}
