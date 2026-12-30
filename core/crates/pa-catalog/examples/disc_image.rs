// SPDX-License-Identifier: MPL-2.0
//! Writes a Blu-ray image, a Blu-ray folder and a DVD image out of real
//! clips, for checks of the app with a disc that has a picture (PLAY-017):
//!
//! ```text
//! cargo run -p pa-catalog --example disc_image -- CLIPS_DIR OUT_DIR
//! ```
//!
//! `CLIPS_DIR` holds `film.m2ts`, `angle1.m2ts`, `angle2.m2ts` and
//! `extra.m2ts` (streams on the PIDs 0x1011, 0x1100–0x1102, 0x1200–0x1201)
//! and `film.vob`, made with FFmpeg; `SECS_*` are their lengths. The disc:
//! the film is `film` + `angle1` or `angle2`, with 3 audio and 2 subtitle
//! streams and 4 chapters; `extra` is another title.

use std::error::Error;
use std::path::Path;

use pa_scanner::disc::clpi_bytes;
use pa_scanner::disc::fixture::ifo_bytes;
use pa_scanner::mpls::{Mark, PlayItem, Playlist, Stream, StreamKind};
use pa_vfs::iso::build::{ImageBuilder, Layout};

const T0: u32 = 27_000_000;
const TICKS: u32 = 45_000;
const SECS_FILM: u32 = 180;
const SECS_ANGLE: u32 = 60;
const SECS_EXTRA: u32 = 150;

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
