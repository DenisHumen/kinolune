// SPDX-License-Identifier: MPL-2.0
//! Blu-ray and DVD folders and images for Dart (PLAY-017, ADR-0140): what
//! a disc item plays — its main title with the files of every angle, the
//! chapters and the languages of its streams, the extras — or that it is
//! protected. Files inside an image (`Film.iso/BDMV/STREAM/00010.m2ts`)
//! play through the stream proxy, which reads them from the image in
//! place. Methods of [`CoreLibrary`].

use std::sync::Mutex;

use flutter_rust_bridge::frb;
use pa_catalog::disc as d;

use crate::api::library::{CoreLibrary, LibraryError};
use crate::api::subtitles::CorePlayPart;

type Result<T> = std::result::Result<T, LibraryError>;

/// An audio or subtitle stream of a disc title.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreDiscStream {
    /// `audio` or `subtitle`.
    pub kind: String,
    /// Id of the stream as demuxers report it: the PID of a Blu-ray
    /// stream (`0x1100`), the substream of a DVD stream (`0x80`).
    pub id: u32,
    /// `TrueHD`, `PGS`, `AC-3`, `VobSub`.
    pub codec: String,
    /// ISO 639-2 (`eng`, Blu-ray) or 639-1 (`en`, DVD); empty if unknown.
    pub language: String,
}

/// A title of a disc: the main film or an extra.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreDiscTitle {
    /// Playlist (`00800`) or title set (`VTS_01`).
    pub id: String,
    pub duration_ms: i64,
    /// Files to play back to back for each angle; at least one angle.
    pub angles: Vec<Vec<CorePlayPart>>,
    /// Chapter starts from the start of the title.
    pub chapters_ms: Vec<i64>,
    /// Audio and subtitle streams in the order of the disc.
    pub streams: Vec<CoreDiscStream>,
    pub uhd: bool,
    /// 3D (MVC): plays as 2D.
    pub is_3d: bool,
}

/// What a disc item plays.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreDiscPlayback {
    /// `bluray` or `dvd`.
    pub kind: String,
    /// `aacs`, `bdplus` or `css`: the disc is protected and is not played.
    pub protection: Option<String>,
    /// Volume name of an image, folder name of a disc folder.
    pub volume_id: String,
    /// `None`: no playable title.
    pub main: Option<CoreDiscTitle>,
    /// Other titles longer than about two minutes, longest first.
    pub extras: Vec<CoreDiscTitle>,
    /// The disc has a menu to show ([`CoreLibrary::disc_menu`]).
    pub menu: bool,
}

fn ms(v: u64) -> i64 {
    i64::try_from(v).unwrap_or(i64::MAX)
}

fn part(f: d::DiscFile) -> CorePlayPart {
    CorePlayPart {
        rel_path: f.rel_path,
        local_path: f.local_path,
        size_bytes: ms(f.size),
        duration_ms: f.length_ms.map(ms),
    }
}

fn title(t: d::DiscTitleFiles) -> CoreDiscTitle {
    CoreDiscTitle {
        id: t.id,
        duration_ms: ms(t.duration_ms),
        angles: t
            .angles
            .into_iter()
            .map(|a| a.into_iter().map(part).collect())
            .collect(),
        chapters_ms: t.chapters_ms.into_iter().map(ms).collect(),
        streams: t
            .streams
            .into_iter()
            .filter_map(|s| {
                let kind = match s.kind {
                    d::StreamKind::Audio => "audio",
                    d::StreamKind::Subtitle | d::StreamKind::TextSubtitle => "subtitle",
                    d::StreamKind::Video => return None,
                };
                Some(CoreDiscStream {
                    kind: kind.to_owned(),
                    id: u32::from(s.id),
                    codec: s.codec,
                    language: s.lang,
                })
            })
            .collect(),
        uhd: t.uhd,
        is_3d: t.is_3d,
    }
}

impl From<d::DiscPlayback> for CoreDiscPlayback {
    fn from(p: d::DiscPlayback) -> Self {
        Self {
            kind: match p.kind {
                d::DiscKind::BluRay => "bluray",
                d::DiscKind::Dvd => "dvd",
            }
            .to_owned(),
            protection: p.protection.map(|x| x.code().to_owned()),
            volume_id: p.volume_id,
            main: p.main.map(title),
            extras: p.extras.into_iter().map(title).collect(),
            menu: p.menu,
        }
    }
}

impl CoreLibrary {
    /// What the disc of the file `rel_path` of source `source_id` plays
    /// (as in `CoreItem` and `CoreVersion`: the first clip of a disc
    /// folder or the image itself). `None` for a file that is not on a
    /// disc.
    pub fn disc_playback(
        &self,
        source_id: i64,
        rel_path: String,
    ) -> Result<Option<CoreDiscPlayback>> {
        Ok(self
            .opener()
            .disc_plan(source_id, &rel_path)?
            .map(Into::into))
    }
}

/// A picture of a button over the clip, in the pixels of the menu.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreMenuPiece {
    /// For [`CoreDiscMenu::image`]; the same picture keeps its number.
    pub image: i64,
    pub x: u16,
    pub y: u16,
    pub width: u16,
    pub height: u16,
}

/// The buttons drawn over the clip.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreMenuPicture {
    pub width: u16,
    pub height: u16,
    pub pieces: Vec<CoreMenuPiece>,
}

/// What the player does next (PLAY-018).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CoreMenuStep {
    /// `stay`, `play` (a clip of the menu), `seek` (in that clip), `title`
    /// (the viewer chose what to watch) or `finished` (no more menu).
    pub kind: String,
    /// What to play, for `play` and `title`.
    pub title: Option<CoreDiscTitle>,
    /// Where it starts, for `play`, `seek` and `title`.
    pub start_ms: i64,
    /// `play`: after the clip its last picture stays this many seconds;
    /// `-1`: until the viewer chooses.
    pub hold_seconds: i32,
    /// `play`: the clip has buttons; without them a key goes past it.
    pub menu: bool,
    /// `play`: the clip that just ended, again from its start.
    pub again: bool,
    /// `title`: the film of the disc, not an extra.
    pub film: bool,
    /// `title`: the audio stream chosen in the menu.
    pub audio: Option<u32>,
    /// `title`: the subtitle stream chosen there; `0`: none.
    pub subtitle: Option<u32>,
    /// `title`: counted from 0.
    pub angle: u32,
    /// The buttons, if they changed.
    pub picture: Option<CoreMenuPicture>,
}

/// The menu of a Blu-ray while it is on the screen (PLAY-018).
#[frb(opaque)]
pub struct CoreDiscMenu {
    state: Mutex<(d::DiscMenuSession, d::Picture)>,
}

impl CoreDiscMenu {
    fn run(&self, call: impl FnOnce(&mut d::DiscMenu) -> d::Step) -> CoreMenuStep {
        let mut state = self.state.lock().unwrap_or_else(|e| e.into_inner());
        let (session, shown) = &mut *state;
        let step = session.step(call);
        let picture = session.menu().picture();
        let changed = picture != *shown;
        let mut out = CoreMenuStep {
            kind: "stay".into(),
            title: None,
            start_ms: 0,
            hold_seconds: 0,
            menu: false,
            again: false,
            film: false,
            audio: None,
            subtitle: None,
            angle: 0,
            picture: changed.then(|| CoreMenuPicture {
                width: picture.width,
                height: picture.height,
                pieces: picture
                    .pieces
                    .iter()
                    .map(|p| CoreMenuPiece {
                        image: i64::try_from(p.image).unwrap_or(0),
                        x: p.x,
                        y: p.y,
                        width: p.width,
                        height: p.height,
                    })
                    .collect(),
            }),
        };
        *shown = picture;
        match step {
            d::MenuStep::Stay => {}
            d::MenuStep::Finished => out.kind = "finished".into(),
            d::MenuStep::Seek(to) => {
                out.kind = "seek".into();
                out.start_ms = ms(to);
            }
            d::MenuStep::Play {
                title: t,
                start_ms,
                at_end,
                menu,
                again,
            } => {
                out.kind = "play".into();
                out.title = Some(title(t));
                out.start_ms = ms(start_ms);
                out.hold_seconds = match at_end {
                    d::AtEnd::GoOn => 0,
                    d::AtEnd::Hold(s) => i32::from(s),
                    d::AtEnd::Stay => -1,
                };
                out.menu = menu;
                out.again = again;
            }
            d::MenuStep::Title {
                title: t,
                start_ms,
                film,
                audio,
                subtitle,
                angle,
            } => {
                out.kind = "title".into();
                out.title = Some(title(t));
                out.start_ms = ms(start_ms);
                out.film = film;
                out.audio = audio.map(u32::from);
                out.subtitle = subtitle.map(|s| s.map_or(0, u32::from));
                out.angle = u32::try_from(angle).unwrap_or(0);
            }
        }
        out
    }

    /// Starts the disc: the first step is the clip of its menu, or
    /// `finished` when there is none.
    pub fn start(&self) -> CoreMenuStep {
        self.run(d::DiscMenu::start)
    }

    /// The menu called while a title plays at `position_ms`.
    pub fn top_menu(&self, position_ms: i64) -> CoreMenuStep {
        let at = u64::try_from(position_ms).unwrap_or(0);
        self.run(|m| m.top_menu(at))
    }

    /// The clip or the title ended.
    pub fn ended(&self) -> CoreMenuStep {
        self.run(d::DiscMenu::ended)
    }

    /// Time goes on: `clock_ms` since the menu opened, `position_ms` of
    /// the clip.
    pub fn tick(&self, clock_ms: i64, position_ms: i64) -> CoreMenuStep {
        let clock = u64::try_from(clock_ms).unwrap_or(0);
        let at = u64::try_from(position_ms).unwrap_or(0);
        self.run(|m| m.tick(clock, at))
    }

    /// `up`, `down`, `left`, `right` or `enter`.
    pub fn press(&self, key: String) -> CoreMenuStep {
        let key = match key.as_str() {
            "up" => d::Key::Up,
            "down" => d::Key::Down,
            "left" => d::Key::Left,
            "right" => d::Key::Right,
            _ => d::Key::Enter,
        };
        self.run(|m| m.press(key))
    }

    /// The pointer at a point of the menu's picture; `click`: pressed.
    pub fn point(&self, x: u16, y: u16, click: bool) -> CoreMenuStep {
        self.run(|m| m.point(x, y, click))
    }

    /// The pixels of a picture: RGBA, not premultiplied.
    pub fn image(&self, image: i64) -> Option<Vec<u8>> {
        let state = self.state.lock().unwrap_or_else(|e| e.into_inner());
        state.0.menu().image(u64::try_from(image).ok()?)
    }
}

impl CoreLibrary {
    /// The menu of the disc of the file `rel_path` of source `source_id`;
    /// `None`: the disc has none to show. The languages are ISO 639-2
    /// (`ukr`), empty if not known.
    pub fn disc_menu(
        &self,
        source_id: i64,
        rel_path: String,
        audio: String,
        subtitle: String,
        menu: String,
    ) -> Result<Option<CoreDiscMenu>> {
        let languages = d::Languages {
            audio,
            subtitle,
            menu,
        };
        Ok(self
            .opener()
            .disc_menu(source_id, &rel_path, &languages)?
            .map(|session| CoreDiscMenu {
                state: Mutex::new((session, d::Picture::default())),
            }))
    }
}

/// The files of the first angle of a disc's main title, if `rel_path` is
/// on a playable disc; for `play_parts`.
pub(crate) fn main_parts(
    library: &CoreLibrary,
    source_id: i64,
    rel_path: &str,
) -> Option<Vec<CorePlayPart>> {
    let plan = library.opener().disc_plan(source_id, rel_path).ok()??;
    if plan.protection.is_some() {
        return None;
    }
    let first = plan.main?.angles.into_iter().next()?;
    (!first.is_empty()).then(|| first.into_iter().map(part).collect())
}
