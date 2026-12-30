// SPDX-License-Identifier: MPL-2.0

use pa_vfs::ByteSource;
use pa_vfs::iso::IsoFs;
use pa_vfs::iso::build::{ImageBuilder, Layout};

use super::fixture::{self as f, cmd};
use super::program::Command;
use super::*;
use crate::mpls::{Mark, MenuStream, PlayItem, Still, Stream};

#[derive(Debug)]
struct Mem(Vec<u8>);

impl ByteSource for Mem {
    fn size(&self) -> u64 {
        self.0.len() as u64
    }
    fn read_at(&self, offset: u64, buf: &mut [u8]) -> pa_vfs::Result<usize> {
        let rest = self.0.get(offset as usize..).unwrap_or_default();
        let n = rest.len().min(buf.len());
        buf[..n].copy_from_slice(&rest[..n]);
        Ok(n)
    }
}

const T0: u32 = 27_000_000;

fn playlist(clip: &str, secs: u32) -> Playlist {
    Playlist {
        items: vec![PlayItem {
            clip_id: clip.into(),
            in_time: T0,
            out_time: T0 + secs * 45_000,
            angles: Vec::new(),
        }],
        ..Playlist::default()
    }
}

fn with_buttons(clip: &str, secs: u32) -> Playlist {
    Playlist {
        menus: vec![MenuStream {
            pid: 0x1400,
            lang: "eng".into(),
            clip: None,
        }],
        ..playlist(clip, secs)
    }
}

/// Two pages: the first plays the film, opens the second and plays an
/// extra; the second chooses the languages.
fn buttons() -> f::Menu {
    let mut hidden = f::Button::new(13, (400, 500), 1, vec![]);
    hidden.hidden = true;
    f::Menu {
        width: 1280,
        height: 720,
        pages: vec![
            f::Page {
                id: 0,
                enter: vec![(200, 7, (10, 20)), (200, 7, (30, 20))],
                buttons: vec![
                    f::Button::new(1, (100, 200), 1, vec![cmd::jump_title(1)]),
                    f::Button::new(2, (100, 300), 4, vec![cmd::page(5)]),
                    f::Button::new(3, (100, 400), 1, vec![cmd::jump_object(3)]),
                ],
            },
            f::Page {
                id: 5,
                enter: vec![],
                buttons: vec![
                    f::Button::new(
                        11,
                        (100, 200),
                        1,
                        vec![cmd::streams(Some(2), Some(1)), cmd::enable(13)],
                    ),
                    f::Button::new(12, (100, 300), 4, vec![cmd::disable(13), cmd::page(0)]),
                    hidden,
                ],
            },
        ],
        pictures: (1..=7).map(|id| (id, 200, 40, 1)).collect(),
        colors: vec![(1, [235, 128, 128, 255])],
    }
}

fn film() -> Playlist {
    let stream = |kind, pid, coding, lang: &str| Stream {
        kind,
        pid,
        coding,
        lang: lang.into(),
    };
    Playlist {
        streams: vec![
            stream(StreamKind::Video, 0x1011, 0x1B, ""),
            stream(StreamKind::Audio, 0x1100, 0x81, "eng"),
            stream(StreamKind::Audio, 0x1101, 0x81, "ukr"),
            stream(StreamKind::Subtitle, 0x1200, 0x90, "ukr"),
        ],
        marks: vec![
            Mark { item: 0, time: T0 },
            Mark {
                item: 0,
                time: T0 + 600 * 45_000,
            },
        ],
        ..playlist("00010", 7200)
    }
}

struct Disc {
    index: Vec<u8>,
    objects: Vec<Vec<Command>>,
    playlists: Vec<(&'static str, Playlist)>,
    menu: f::Menu,
}

/// A logo, the menu, the film and an extra.
fn disc() -> Disc {
    Disc {
        index: f::index_bytes(Some(0), Some(1), &[Entry::Object(2)]),
        objects: vec![
            vec![cmd::play(99), cmd::jump_title(0)],
            vec![cmd::play(1), cmd::go_to(0)],
            vec![cmd::play_mark(800, 1), cmd::jump_title(0)],
            vec![cmd::play(2), cmd::play(810), cmd::jump_title(0)],
        ],
        playlists: vec![
            ("00099", playlist("00099", 10)),
            ("00001", with_buttons("00001", 20)),
            ("00002", playlist("00002", 3)),
            ("00800", film()),
            ("00810", playlist("00020", 300)),
        ],
        menu: buttons(),
    }
}

fn open(d: &Disc) -> Option<DiscMenu> {
    let objects: Vec<(bool, &[Command])> = d.objects.iter().map(|o| (true, o.as_slice())).collect();
    let mut image = ImageBuilder::new(Layout::BluRay, "MENU")
        .file("BDMV/index.bdmv", d.index.clone())
        .file("BDMV/MovieObject.bdmv", f::object_bytes(&objects));
    for (id, pl) in &d.playlists {
        let clip = &pl.items[0].clip_id;
        let data = if pl.menus.is_empty() {
            f::padding(4)
        } else {
            f::with_menu(&f::padding(4), 0x1400, T0 + 45_000, &d.menu)
        };
        image = image
            .file(&format!("BDMV/PLAYLIST/{id}.mpls"), pl.to_bytes())
            .file(&format!("BDMV/STREAM/{clip}.m2ts"), data);
    }
    let fs = IsoFs::open(Arc::new(Mem(image.build()))).unwrap();
    DiscMenu::open(
        Arc::new(fs),
        &VfsPath::root(),
        &Languages {
            menu: "ukr".into(),
            ..Languages::default()
        },
    )
}

/// The disc is started and its menu is on the screen, at 2 s.
fn started(d: &Disc) -> DiscMenu {
    let mut menu = open(d).unwrap();
    let Step::Play(clip) = menu.start() else {
        panic!("no menu");
    };
    assert_eq!(clip.title.id, "00001");
    assert!(clip.menu && !clip.again);
    menu.tick(500, 500);
    assert_eq!(menu.picture().pieces, [], "it appears at 1 s");
    menu.tick(1000, 1000);
    menu
}

fn selected(menu: &DiscMenu) -> u16 {
    menu.screen.as_ref().unwrap().selected
}

/// Presses the selected button and waits until it runs.
fn enter(menu: &mut DiscMenu) -> Step {
    assert_eq!(menu.press(Key::Enter), Step::Stay);
    menu.tick(menu.clock + 200, 2000)
}

#[test]
fn the_menu_opens_and_plays_the_film() {
    let mut menu = started(&disc());
    // The page comes in: two steps of 200 ms.
    let places = |m: &DiscMenu| -> Vec<(u16, u16)> {
        m.picture().pieces.iter().map(|p| (p.x, p.y)).collect()
    };
    assert_eq!(places(&menu), [(10, 20)]);
    assert_eq!(menu.press(Key::Enter), Step::Stay, "not yet");
    menu.tick(1200, 1200);
    assert_eq!(places(&menu), [(30, 20)]);
    menu.tick(1400, 1400);
    assert_eq!(places(&menu), [(100, 200), (100, 300), (100, 400)]);
    let picture = menu.picture();
    assert_eq!((picture.width, picture.height), (1280, 720));
    // The first is selected: its picture is not the one of the third,
    // which has the same three.
    assert_ne!(picture.pieces[0].image, picture.pieces[2].image);
    let pixels = menu.image(picture.pieces[0].image).unwrap();
    assert_eq!(pixels.len(), 200 * 40 * 4);

    let Step::Title(choice) = enter(&mut menu) else {
        panic!("no film");
    };
    assert_eq!(choice.title.id, "00800");
    assert_eq!(choice.start_ms, 600_000, "from the second mark");
    assert!(choice.film);
    assert_eq!(
        (choice.audio, choice.subtitle, choice.angle),
        (None, None, 0)
    );
    assert_eq!(menu.picture().pieces, []);
    // The menu is called from the film.
    let Step::Play(clip) = menu.top_menu(900_000) else {
        panic!("no menu");
    };
    assert_eq!(clip.title.id, "00001");
}

#[test]
fn keys_and_the_pointer_select() {
    let mut menu = started(&disc());
    menu.tick(1400, 1400);
    assert_eq!(selected(&menu), 1);
    menu.press(Key::Up);
    assert_eq!(selected(&menu), 1, "nothing above");
    menu.press(Key::Down);
    menu.press(Key::Down);
    assert_eq!(selected(&menu), 3);
    menu.press(Key::Down);
    assert_eq!(selected(&menu), 3, "nothing below");
    menu.point(150, 310, false);
    assert_eq!(selected(&menu), 2);
    menu.point(5, 5, true);
    assert_eq!(selected(&menu), 2, "not on a button");
    menu.point(150, 210, true);
    assert!(matches!(menu.tick(1700, 1700), Step::Title(_)));
}

#[test]
fn languages_are_chosen_on_another_page() {
    let mut menu = started(&disc());
    menu.tick(1400, 1400);
    menu.press(Key::Down);
    assert_eq!(enter(&mut menu), Step::Stay);
    assert_eq!(selected(&menu), 11);
    assert_eq!(menu.picture().pieces.len(), 2);
    assert_eq!(enter(&mut menu), Step::Stay);
    assert_eq!(menu.picture().pieces.len(), 3, "the hidden mark is shown");
    menu.press(Key::Down);
    assert_eq!(enter(&mut menu), Step::Stay);
    assert_eq!(selected(&menu), 1);
    let Step::Title(choice) = enter(&mut menu) else {
        panic!("no film");
    };
    assert_eq!(choice.audio, Some(0x1101));
    assert_eq!(choice.subtitle, Some(Some(0x1200)));
}

#[test]
fn a_clip_that_repeats_keeps_the_choice() {
    let mut menu = started(&disc());
    menu.tick(1400, 1400);
    menu.press(Key::Down);
    let Step::Play(clip) = menu.ended() else {
        panic!("no loop");
    };
    assert!(clip.again && clip.menu);
    assert_eq!(selected(&menu), 2);
    menu.tick(1500, 0);
    assert_eq!(menu.picture().pieces.len(), 3);
}

#[test]
fn an_extra_comes_back_to_the_menu() {
    let mut menu = started(&disc());
    menu.tick(1400, 1400);
    menu.press(Key::Down);
    menu.press(Key::Down);
    // A short clip on the way: played, without buttons.
    let Step::Play(clip) = enter(&mut menu) else {
        panic!("no clip");
    };
    assert_eq!(clip.title.id, "00002");
    assert!(!clip.menu && !clip.again);
    assert_eq!(menu.picture().pieces, []);
    let Step::Title(choice) = menu.ended() else {
        panic!("no extra");
    };
    assert_eq!(choice.title.id, "00810");
    assert!(!choice.film);
    let Step::Play(clip) = menu.ended() else {
        panic!("no menu");
    };
    assert_eq!(clip.title.id, "00001");
}

#[test]
fn a_still_waits() {
    let mut d = disc();
    d.playlists[1].1.stills = vec![Still {
        item: 0,
        seconds: None,
    }];
    let mut menu = started(&d);
    assert_eq!(menu.ended(), Step::Stay);
    menu.tick(1400, 20_000);
    assert!(matches!(enter(&mut menu), Step::Title(_)));
    d.playlists[1].1.stills[0].seconds = Some(15);
    let Step::Play(clip) = open(&d).unwrap().start() else {
        panic!("no menu");
    };
    assert_eq!(clip.at_end, AtEnd::Hold(15));
}

#[test]
fn a_button_runs_by_itself() {
    let mut d = disc();
    d.menu.pages[0].enter.clear();
    d.menu.pages[0].buttons[0].auto = true;
    let mut menu = open(&d).unwrap();
    menu.start();
    assert!(matches!(menu.tick(1000, 1000), Step::Title(_)));
    // One that does nothing does not run for ever.
    d.menu.pages[0].buttons[0].commands.clear();
    let mut menu = started(&d);
    assert_eq!(menu.tick(1100, 1100), Step::Stay);
    assert_eq!(selected(&menu), 1);
    menu.press(Key::Down);
    assert_eq!(selected(&menu), 2);
}

#[test]
fn discs_without_a_menu() {
    // The top menu is a Java program.
    let mut d = disc();
    d.index = f::index_bytes(Some(0), None, &[Entry::Java]);
    assert!(open(&d).is_none());
    // No playlist has buttons: the film plays at once.
    let mut d = disc();
    d.playlists[1].1.menus.clear();
    assert_eq!(open(&d).unwrap().start(), Step::Finished);
    // The first play is a Java program, the menu is not.
    let mut d = disc();
    d.objects[0] = vec![cmd::jump_title(7)];
    assert!(matches!(open(&d).unwrap().start(), Step::Play(_)));
    // Broken navigation files.
    let mut d = disc();
    d.index.truncate(90);
    assert!(open(&d).is_none());
}
