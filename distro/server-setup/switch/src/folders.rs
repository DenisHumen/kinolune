// SPDX-License-Identifier: MPL-2.0

//! Folders of people in the server. The home of a person is closed to
//! everybody else, and the media server never gets into it: the one folder the
//! person chose is mounted into Media while the server is on.

use crate::people::Person;
use crate::settings::{Folder, Settings};
use crate::{Failure, Paths};
use rustix::fs::{AtFlags, Mode, OFlags, ResolveFlags};
use rustix::mount::{MountFlags, MoveMountFlags, OpenTreeFlags, UnmountFlags};
use std::fs;
use std::io::ErrorKind;
use std::os::fd::{AsRawFd, OwnedFd};
use std::os::unix::fs::MetadataExt;
use std::path::{Component, Path, PathBuf};

/// Checks the folder a person chose and gives it a free name in Media.
/// `caller` is who asked; without one (root at the shell) any person's will do.
pub fn choose(
    paths: &Paths,
    people: &[Person],
    had: &[Folder],
    path: &Path,
    content: &str,
    caller: Option<u32>,
) -> Result<Folder, Failure> {
    let bad = |code| Failure::new(code, path.display());
    let real = fs::canonicalize(path).map_err(|_| bad("folder_missing"))?;
    let person = people
        .iter()
        .filter(|p| caller.is_none_or(|u| u == p.uid))
        .find(|p| fs::canonicalize(&p.home).is_ok_and(|h| real.starts_with(&h) && real != h))
        .ok_or_else(|| bad("folder_not_yours"))?;
    let home = fs::canonicalize(&person.home)?;
    let inside = real
        .strip_prefix(&home)
        .map_err(|_| bad("folder_not_yours"))?;
    // Keys, passwords and settings of programs are in folders with a dot.
    if inside
        .components()
        .any(|c| c.as_os_str().to_string_lossy().starts_with('.'))
    {
        return Err(bad("folder_hidden"));
    }
    open(person, &real)?;
    if had
        .iter()
        .any(|f| f.path.starts_with(&real) || real.starts_with(&f.path))
    {
        return Err(bad("folder_twice"));
    }
    let own = real
        .file_name()
        .and_then(|n| n.to_str())
        .filter(|n| n.chars().count() <= 100 && !n.chars().any(char::is_control))
        .ok_or_else(|| bad("folder_name"))?;
    let free = |n: &str| had.iter().all(|f| f.name != n) && !paths.media.join(n).exists();
    let name = [own.to_string(), format!("{own} ({})", person.name)]
        .into_iter()
        .chain((2..100).map(|i| format!("{own} {i}")))
        .find(|n| free(n))
        .ok_or_else(|| bad("folder_name"))?;
    Ok(Folder {
        path: real,
        name,
        owner: person.uid,
        content: if content == "music" { "music" } else { "video" }.into(),
    })
}

/// Opens the folder without following a link on the way: its owner may have
/// put one there since, to a place that is not theirs.
fn open(person: &Person, path: &Path) -> Result<OwnedFd, Failure> {
    let away =
        |e: rustix::io::Errno| Failure::new("folder_missing", format!("{}: {e}", path.display()));
    let home = fs::canonicalize(&person.home)?;
    let inside = path
        .strip_prefix(&home)
        .ok()
        .filter(|p| {
            p.components().all(|c| matches!(c, Component::Normal(_)))
                && p.components().next().is_some()
        })
        .ok_or_else(|| Failure::new("folder_not_yours", path.display()))?;
    let dir = OFlags::DIRECTORY | OFlags::CLOEXEC;
    let top = rustix::fs::open(&home, dir | OFlags::PATH, Mode::empty()).map_err(away)?;
    let fd = rustix::fs::openat2(
        &top,
        inside,
        dir | OFlags::RDONLY,
        Mode::empty(),
        ResolveFlags::BENEATH | ResolveFlags::NO_SYMLINKS | ResolveFlags::NO_MAGICLINKS,
    )
    .map_err(away)?;
    let owner = rustix::fs::fstat(&fd).map_err(away)?.st_uid;
    if owner != person.uid {
        return Err(Failure::new("folder_not_yours", path.display()));
    }
    Ok(fd)
}

/// Shows the folder in Media. Nothing is done when it is there already.
pub fn mount(paths: &Paths, people: &[Person], f: &Folder) -> Result<(), Failure> {
    if is_mounted(&paths.media.join(&f.name)) {
        return Ok(());
    }
    let person = people
        .iter()
        .find(|p| p.uid == f.owner)
        .ok_or_else(|| Failure::new("folder_missing", f.path.display()))?;
    let fd = open(person, &f.path)?;
    // The server reads as somebody else. Who cannot pass the home does not get
    // here by this; what is inside keeps its own rights.
    let mode = rustix::fs::fstat(&fd).map_err(io)?.st_mode;
    if mode & 0o005 != 0o005 {
        rustix::fs::fchmod(&fd, Mode::from_raw_mode(mode & 0o7777 | 0o005)).map_err(io)?;
    }
    let at = place(paths, &f.name)?;
    // By descriptors to the end: people of the server may write in Media, and a
    // link put in the place of the folder now would lead the mount anywhere.
    let tree = rustix::mount::open_tree(
        &fd,
        c"",
        OpenTreeFlags::OPEN_TREE_CLONE
            | OpenTreeFlags::OPEN_TREE_CLOEXEC
            | OpenTreeFlags::AT_EMPTY_PATH,
    )
    .map_err(io)?;
    rustix::mount::move_mount(
        &tree,
        c"",
        &at,
        c"",
        MoveMountFlags::MOVE_MOUNT_F_EMPTY_PATH | MoveMountFlags::MOVE_MOUNT_T_EMPTY_PATH,
    )
    .map_err(io)?;
    let mounted = format!("/proc/self/fd/{}", tree.as_raw_fd());
    rustix::mount::mount_remount(
        &mounted,
        MountFlags::BIND | MountFlags::NOSUID | MountFlags::NODEV | MountFlags::NOEXEC,
        c"",
    )
    .map_err(|e| {
        let _ = rustix::mount::unmount(&mounted, UnmountFlags::DETACH);
        io(e)
    })
}

/// The empty folder in Media that a folder of a person is mounted on.
fn place(paths: &Paths, name: &str) -> Result<OwnedFd, Failure> {
    let taken = |_| Failure::new("folder_name", paths.media.join(name).display());
    let dir = OFlags::DIRECTORY | OFlags::NOFOLLOW | OFlags::CLOEXEC;
    let media = rustix::fs::open(&paths.media, dir, Mode::empty()).map_err(io)?;
    match rustix::fs::mkdirat(&media, name, Mode::from_raw_mode(0o755)) {
        // Left by a power cut; with anything in it, it belongs to somebody.
        Ok(()) | Err(rustix::io::Errno::EXIST) => {}
        Err(e) => return Err(io(e)),
    }
    let fd = rustix::fs::openat(&media, name, dir, Mode::empty()).map_err(taken)?;
    for entry in rustix::fs::Dir::read_from(&fd).map_err(io)? {
        if !matches!(entry.map_err(io)?.file_name().to_bytes(), b"." | b"..") {
            return Err(taken(rustix::io::Errno::NOTEMPTY));
        }
    }
    rustix::fs::fchmod(&fd, Mode::from_raw_mode(0o755)).map_err(io)?;
    Ok(fd)
}

/// Takes the folder out of Media; the files stay where they are.
pub fn unmount(paths: &Paths, f: &Folder) -> Result<(), Failure> {
    let at = paths.media.join(&f.name);
    while is_mounted(&at) {
        rustix::mount::unmount(&at, UnmountFlags::DETACH | UnmountFlags::NOFOLLOW).map_err(io)?;
    }
    // Only an empty folder goes this way. Without it the library is away,
    // with an empty one in its place every film would look deleted.
    match fs::remove_dir(&at) {
        Err(e) if e.kind() != ErrorKind::NotFound => Err(e.into()),
        _ => Ok(()),
    }
}

/// Mounts all of them; one that is away does not stop the others.
pub fn mount_all(paths: &Paths, people: &[Person], s: &Settings) -> Vec<Failure> {
    s.folders
        .iter()
        .filter_map(|f| mount(paths, people, f).err())
        .collect()
}

fn is_mounted(at: &Path) -> bool {
    let (Ok(here), Some(Ok(above))) = (
        rustix::fs::statx(
            rustix::fs::CWD,
            at,
            AtFlags::SYMLINK_NOFOLLOW,
            rustix::fs::StatxFlags::MNT_ID,
        ),
        at.parent().map(|p| {
            rustix::fs::statx(
                rustix::fs::CWD,
                p,
                AtFlags::SYMLINK_NOFOLLOW,
                rustix::fs::StatxFlags::MNT_ID,
            )
        }),
    ) else {
        return false;
    };
    here.stx_mnt_id != above.stx_mnt_id
}

fn io(e: rustix::io::Errno) -> Failure {
    Failure::new("failed", e)
}

/// Folders worth offering: those of the desktop for video and music, and the
/// usual names of a folder with films.
pub fn suggest(home: &Path, user_dirs: &str) -> Vec<(PathBuf, &'static str)> {
    let mut out: Vec<(PathBuf, &str)> = vec![];
    let mut add = |p: PathBuf, content| {
        if p != home
            && fs::metadata(&p)
                .is_ok_and(|m| m.is_dir() && m.uid() == fs::metadata(home).map_or(0, |h| h.uid()))
            && !out.iter().any(|(o, _)| *o == p)
        {
            out.push((p, content));
        }
    };
    let of = |key: &str| {
        user_dirs.lines().find_map(|l| {
            let v = l
                .trim()
                .strip_prefix(key)?
                .strip_prefix('=')?
                .trim_matches('"');
            Some(match v.strip_prefix("$HOME/") {
                Some(rest) => home.join(rest),
                None => PathBuf::from(v),
            })
        })
    };
    add(
        of("XDG_VIDEOS_DIR").unwrap_or_else(|| home.join("Videos")),
        "video",
    );
    for name in ["Фильмы", "Фільми", "Films", "Movies"] {
        add(home.join(name), "video");
    }
    add(
        of("XDG_MUSIC_DIR").unwrap_or_else(|| home.join("Music")),
        "music",
    );
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::symlink;

    fn computer(name: &str) -> (Paths, Vec<Person>, PathBuf) {
        let dir = crate::run::tests::folder(name);
        let home = dir.join("home/anna");
        for d in ["Видео/Сериалы", "Музыка", ".ssh", "Work/.git"] {
            fs::create_dir_all(home.join(d)).unwrap();
        }
        let uid = fs::metadata(&home).unwrap().uid();
        // A link on the way to the homes, as /home is in the image.
        symlink(dir.join("home"), dir.join("homes")).unwrap();
        let anna = Person {
            name: "anna".into(),
            uid,
            home: dir.join("homes/anna"),
        };
        let boris = Person {
            name: "boris".into(),
            uid: uid + 1,
            home: dir.join("homes/boris"),
        };
        fs::create_dir_all(dir.join("home/boris/Видео")).unwrap();
        (Paths::below(&dir), vec![anna, boris], home)
    }

    #[test]
    fn a_folder_is_taken_or_refused() {
        let (paths, people, home) = computer("choose");
        let uid = people[0].uid;
        let take =
            |had: &[Folder], p: PathBuf| choose(&paths, &people, had, &p, "video", Some(uid));
        let video = take(&[], people[0].home.join("Видео")).unwrap();
        assert_eq!(
            (video.name.as_str(), &video.path),
            ("Видео", &home.join("Видео"))
        );
        let code = |r: Result<Folder, Failure>| r.unwrap_err().code;
        assert_eq!(code(take(&[], home.clone())), "folder_not_yours");
        assert_eq!(
            code(take(&[], home.join("../boris/Видео"))),
            "folder_not_yours"
        );
        assert_eq!(code(take(&[], "/etc".into())), "folder_not_yours");
        assert_eq!(code(take(&[], home.join("Nothing"))), "folder_missing");
        assert_eq!(code(take(&[], home.join(".ssh"))), "folder_hidden");
        assert_eq!(code(take(&[], home.join("Work/.git"))), "folder_hidden");
        let had = [video];
        assert_eq!(code(take(&had, home.join("Видео"))), "folder_twice");
        assert_eq!(code(take(&had, home.join("Видео/Сериалы"))), "folder_twice");
        // Root at the shell gives a folder of anybody, but it has to be theirs.
        assert_eq!(
            code(choose(
                &paths,
                &people,
                &[],
                &paths.media.join("../home/boris/Видео"),
                "video",
                None
            )),
            "folder_not_yours"
        );
        // A name that is taken.
        fs::create_dir(paths.media.join("Музыка")).unwrap();
        assert_eq!(
            take(&had, home.join("Музыка")).unwrap().name,
            "Музыка (anna)"
        );
    }

    #[test]
    fn a_link_put_there_later_is_not_followed() {
        let (_, people, home) = computer("link");
        fs::rename(home.join("Видео"), home.join("old")).unwrap();
        symlink("/etc", home.join("Видео")).unwrap();
        assert_eq!(
            open(&people[0], &home.join("Видео")).unwrap_err().code,
            "folder_missing"
        );
        assert_eq!(
            open(&people[0], &home.join("Видео/ssh")).unwrap_err().code,
            "folder_missing"
        );
        assert!(open(&people[0], &home.join("old")).is_ok());
    }

    #[test]
    fn a_link_in_media_is_no_place() {
        let (paths, _, home) = computer("place");
        let mode = |p: &Path| fs::metadata(p).unwrap().mode() & 0o7777;
        let victim = home.join(".ssh");
        fs::set_permissions(&victim, std::os::unix::fs::PermissionsExt::from_mode(0o700)).unwrap();
        symlink(&victim, paths.media.join("a")).unwrap();
        assert_eq!(place(&paths, "a").unwrap_err().code, "folder_name");
        assert_eq!(mode(&victim), 0o700);
        // New, left empty by a power cut, and with something in it.
        assert!(place(&paths, "b").is_ok() && place(&paths, "b").is_ok());
        assert_eq!(mode(&paths.media.join("b")), 0o755);
        fs::write(paths.media.join("b/film"), "").unwrap();
        assert_eq!(place(&paths, "b").unwrap_err().code, "folder_name");
    }

    #[test]
    fn folders_that_are_offered() {
        let (_, _, home) = computer("suggest");
        fs::create_dir(home.join("Фильмы")).unwrap();
        let dirs = "# comment\nXDG_VIDEOS_DIR=\"$HOME/Видео\"\nXDG_MUSIC_DIR=\"$HOME/\"\n";
        let names = |d: &str| {
            suggest(&home, d)
                .iter()
                .map(|(p, c)| format!("{} {c}", p.file_name().unwrap().to_str().unwrap()))
                .collect::<Vec<_>>()
        };
        assert_eq!(names(dirs), ["Видео video", "Фильмы video"]);
        assert_eq!(names(""), ["Фильмы video"]);
    }
}
