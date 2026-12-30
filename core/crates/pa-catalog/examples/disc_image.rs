// SPDX-License-Identifier: MPL-2.0
//! Writes a Blu-ray image, a Blu-ray folder and a DVD image out of real
//! clips, for checks of the app with a disc that has a picture (PLAY-017):
//!
//! ```text
//! cargo run -p pa-catalog --example disc_image -- CLIPS_DIR OUT_DIR
//! ```
//!
//! `CLIPS_DIR` holds `film.m2ts`, `angle1.m2ts`, `angle2.m2ts`,
//! `extra.m2ts`, `logo.m2ts` and `menu.m2ts` (streams on the PIDs 0x1011, 0x1100–0x1102, 0x1200–0x1201)
//! and `film.vob`, made with FFmpeg; `SECS_*` are their lengths. The disc:
//! the film is `film` + `angle1` or `angle2`, with 3 audio and 2 subtitle
//! streams and 4 chapters; `extra` is another title. «Disc Menu» opens with
//! `logo` and a menu over `menu` (PLAY-018): green plays the film, yellow
//! the extra, blue the film in the third audio stream without subtitles.

use std::error::Error;
use std::path::Path;
use std::sync::Arc;

use pa_scanner::disc::clpi_bytes;
use pa_scanner::disc::fixture::ifo_bytes;
use pa_scanner::disc::menu::fixture::{self as f, cmd};
use pa_scanner::disc::menu::program::{Entry, Languages};
use pa_scanner::disc::menu::{DiscMenu, Step};
use pa_scanner::mpls::{Mark, MenuStream, PlayItem, Playlist, Stream, StreamKind};
use pa_vfs::iso::IsoFs;
use pa_vfs::iso::build::{ImageBuilder, Layout};
use pa_vfs::{LocalFs, Vfs, VfsPath};

const T0: u32 = 27_000_000;
const TICKS: u32 = 45_000;
const SECS_FILM: u32 = 180;
const SECS_ANGLE: u32 = 60;
const SECS_EXTRA: u32 = 150;
const SECS_LOGO: u32 = 4;
const SECS_MENU: u32 = 10;

type Files = Vec<(String, Vec<u8>)>;

fn item(clip: &str, secs: u32, angles: &[&str]) -> PlayItem {
    PlayItem {
        clip_id: clip.into(),
        in_time: T0,
        out_time: T0 + secs * TICKS,
        angles: angles.iter().map(|a| (*a).to_owned()).collect(),
    }
}

fn blu_ray(clips: &Path, one_clip: bool) -> Result<Files, Box<dyn Error>> {
    let stream = |kind, pid, coding, lang: &str| Stream {
        kind,
        pid,
        coding,
        lang: lang.into(),
    };
    let mark = |item, secs: u32| Mark {
        item,
        time: T0 + secs * TICKS,
    };
    let mut film = Playlist {
        items: vec![item("00010", SECS_FILM, &[])],
        streams: vec![
            stream(StreamKind::Video, 0x1011, 0x1B, ""),
            stream(StreamKind::Audio, 0x1100, 0x81, "eng"),
            stream(StreamKind::Audio, 0x1101, 0x81, "rus"),
            stream(StreamKind::Audio, 0x1102, 0x81, "ukr"),
            stream(StreamKind::Subtitle, 0x1200, 0x90, "eng"),
            stream(StreamKind::Subtitle, 0x1201, 0x90, "rus"),
        ],
        marks: vec![mark(0, 0), mark(0, 60), mark(0, 120)],
        ..Playlist::default()
    };
    let mut names = vec![("00010", "film"), ("00020", "extra")];
    if !one_clip {
        film.items.push(item("00011", SECS_ANGLE, &["00012"]));
        film.marks.push(mark(1, 0));
        names.extend([("00011", "angle1"), ("00012", "angle2")]);
    }
    let extra = Playlist {
        items: vec![item("00020", SECS_EXTRA, &[])],
        ..Playlist::default()
    };
    let mut files: Files = vec![
        ("BDMV/index.bdmv".into(), b"INDX0200".to_vec()),
        ("BDMV/PLAYLIST/00001.mpls".into(), film.to_bytes()),
        ("BDMV/PLAYLIST/00002.mpls".into(), extra.to_bytes()),
        (
            "BDMV/CLIPINF/00010.clpi".into(),
            clpi_bytes(T0, T0 + SECS_FILM * TICKS),
        ),
    ];
    for (id, name) in names {
        let data = std::fs::read(clips.join(format!("{name}.m2ts")))?;
        files.push((format!("BDMV/STREAM/{id}.m2ts"), data));
    }
    Ok(files)
}

/// The disc of one clip with a menu.
fn with_menu(clips: &Path) -> Result<Files, Box<dyn Error>> {
    let mut files = blu_ray(clips, true)?;
    files.retain(|(path, _)| path != "BDMV/index.bdmv");
    // Buttons are dark, the selected one is bright, the pressed one white.
    let colors = [
        (1, [90, 100, 100, 200]), // green
        (2, [90, 140, 90, 200]),  // yellow
        (3, [60, 110, 170, 200]), // blue
        (4, [145, 54, 34, 255]),
        (5, [210, 146, 16, 255]),
        (6, [100, 110, 210, 255]),
        (7, [235, 128, 128, 255]),
    ];
    let button = |n: u16, commands| f::Button::new(n, (440, 180 + n * 110), n * 3 - 2, commands);
    let menu = f::Menu {
        width: 1280,
        height: 720,
        pages: vec![f::Page {
            buttons: vec![
                button(1, vec![cmd::jump_title(1)]),
                button(2, vec![cmd::jump_title(2)]),
                button(3, vec![cmd::streams(Some(3), None), cmd::jump_title(1)]),
            ],
            ..f::Page::default()
        }],
        pictures: (0..3u8)
            .flat_map(|n| {
                let id = u16::from(n) * 3 + 1;
                [
                    (id, 400, 80, n + 1),
                    (id + 1, 400, 80, n + 4),
                    (id + 2, 400, 80, 7),
                ]
            })
            .collect(),
        colors: colors.to_vec(),
    };
    let list = |clip: &str, secs, menus| Playlist {
        items: vec![item(clip, secs, &[])],
        menus,
        ..Playlist::default()
    };
    let buttons = MenuStream {
        pid: 0x1400,
        lang: "eng".into(),
        clip: None,
    };
    let clip = |name: &str| std::fs::read(clips.join(format!("{name}.m2ts")));
    files.extend([
        (
            "BDMV/index.bdmv".to_owned(),
            f::index_bytes(Some(0), Some(1), &[Entry::Object(2), Entry::Object(3)]),
        ),
        (
            "BDMV/MovieObject.bdmv".into(),
            f::object_bytes(&[
                (false, &[cmd::play(90), cmd::jump_title(0)]),
                (false, &[cmd::play(91), cmd::go_to(0)]),
                (true, &[cmd::play(1), cmd::jump_title(0)]),
                (true, &[cmd::play(2), cmd::jump_title(0)]),
            ]),
        ),
        (
            "BDMV/PLAYLIST/00090.mpls".into(),
            list("00090", SECS_LOGO, Vec::new()).to_bytes(),
        ),
        (
            "BDMV/PLAYLIST/00091.mpls".into(),
            list("00091", SECS_MENU, vec![buttons]).to_bytes(),
        ),
        ("BDMV/STREAM/00090.m2ts".into(), clip("logo")?),
        (
            "BDMV/STREAM/00091.m2ts".into(),
            f::with_menu(&clip("menu")?, 0x1400, T0, &menu),
        ),
    ]);
    Ok(files)
}

/// The menu of the written image opens.
fn check_menu(out: &Path, name: &str) -> Result<(), Box<dyn Error>> {
    let source = LocalFs::new(out)?.open(&VfsPath::parse(name)?)?;
    let disc = Arc::new(IsoFs::open(Arc::from(source))?);
    let mut menu = DiscMenu::open(disc, &VfsPath::root(), &Languages::default())
        .ok_or("the disc has no menu")?;
    let Step::Play(clip) = menu.start() else {
        return Err("the menu does not start".into());
    };
    menu.tick(100, 100);
    println!(
        "{name}: playlist {}, {} buttons",
        clip.title.id,
        menu.picture().pieces.len()
    );
    Ok(())
}

fn image(layout: Layout, volume: &str, files: Files) -> Vec<u8> {
    files
        .into_iter()
        .fold(ImageBuilder::new(layout, volume), |b, (path, data)| {
            b.file(&path, data)
        })
        .build()
}

fn main() -> Result<(), Box<dyn Error>> {
    let mut args = std::env::args().skip(1);
    let (Some(clips), Some(out)) = (args.next(), args.next()) else {
        return Err("usage: disc_image CLIPS_DIR OUT_DIR".into());
    };
    let (clips, out) = (Path::new(&clips), Path::new(&out));
    std::fs::create_dir_all(out)?;
    std::fs::write(
        out.join("Two Angles (2016).iso"),
        image(Layout::BluRay, "TWO_ANGLES", blu_ray(clips, false)?),
    )?;
    std::fs::write(
        out.join("One Clip (2017).iso"),
        image(Layout::BluRay, "ONE_CLIP", blu_ray(clips, true)?),
    )?;
    let menu = "Disc Menu (2019).iso";
    std::fs::write(
        out.join(menu),
        image(Layout::BluRay, "DISC_MENU", with_menu(clips)?),
    )?;
    check_menu(out, menu)?;
    for (path, data) in blu_ray(clips, false)? {
        let path = out.join("Disc Folder (2018)").join(path);
        std::fs::create_dir_all(path.parent().ok_or("no parent")?)?;
        std::fs::write(path, data)?;
    }
    let dvd = vec![
        ("VIDEO_TS/VIDEO_TS.IFO".into(), b"DVDVIDEO-VMG".to_vec()),
        (
            "VIDEO_TS/VTS_01_0.IFO".into(),
            ifo_bytes(&["en", "ru"], &["en"], &[90_000, 90_000]),
        ),
        (
            "VIDEO_TS/VTS_01_1.VOB".into(),
            std::fs::read(clips.join("film.vob"))?,
        ),
    ];
    std::fs::write(
        out.join("Old Dvd (2003).iso"),
        image(Layout::Dvd, "OLD_DVD", dvd),
    )?;
    Ok(())
}
