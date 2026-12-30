// SPDX-License-Identifier: MPL-2.0
//! The program of an HDMV disc (PLAY-018): `index.bdmv` names the movie
//! object of the first play, the top menu and every title,
//! `MovieObject.bdmv` holds their commands, and [`Vm`] runs them. The
//! layout follows the public descriptions of the format; no code of other
//! projects is used.

use std::sync::Arc;

/// Largest navigation file read; real ones are below 1 MiB.
pub const MAX_PROGRAM_BYTES: usize = 8 * 1024 * 1024;

/// Commands run without playing anything before the disc counts as broken.
const MAX_STEPS: u32 = 200_000;

/// What an entry of the index starts.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Entry {
    /// A movie object.
    Object(u16),
    /// A Java program (BD-J): not run here (PLAY-019).
    Java,
    None,
}

/// `index.bdmv`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Index {
    pub first_play: Entry,
    pub top_menu: Entry,
    /// Title 1, 2, …
    pub titles: Vec<Entry>,
}

/// One 12-byte command.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Command {
    pub code: u32,
    pub dst: u32,
    pub src: u32,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Object {
    /// The object goes on after a menu call: the film can be resumed.
    pub resumable: bool,
    pub commands: Arc<[Command]>,
}

fn be16(b: &[u8], at: usize) -> Option<u16> {
    Some(u16::from_be_bytes(b.get(at..at + 2)?.try_into().ok()?))
}

fn be32(b: &[u8], at: usize) -> Option<u32> {
    Some(u32::from_be_bytes(b.get(at..at + 4)?.try_into().ok()?))
}

/// Reads `index.bdmv`; `None` if it is not one or is cut short.
#[must_use]
pub fn parse_index(b: &[u8]) -> Option<Index> {
    if b.get(..4)? != b"INDX" {
        return None;
    }
    let at = usize::try_from(be32(b, 8)?).ok()?;
    let entry = |at: usize| -> Option<Entry> {
        let object = b.get(at..at + 12)?;
        Some(match object[0] >> 6 {
            1 => match be16(object, 6)? {
                0xFFFF => Entry::None,
                id => Entry::Object(id),
            },
            2 => Entry::Java,
            _ => Entry::None,
        })
    };
    let count = usize::from(be16(b, at + 28)?);
    Some(Index {
        first_play: entry(at + 4)?,
        top_menu: entry(at + 16)?,
        titles: (0..count)
            .map(|n| entry(at + 30 + n * 12))
            .collect::<Option<_>>()?,
    })
}

/// Commands of `b`, as in a movie object and in a button.
pub(super) fn commands(b: &[u8]) -> Arc<[Command]> {
    let word = |c: &[u8; 12], i: usize| u32::from_be_bytes([c[i], c[i + 1], c[i + 2], c[i + 3]]);
    b.as_chunks::<12>()
        .0
        .iter()
        .map(|c| Command {
            code: word(c, 0),
            dst: word(c, 4),
            src: word(c, 8),
        })
        .collect()
}

/// Reads `MovieObject.bdmv`; `None` if it is not one or is cut short.
#[must_use]
pub fn parse_objects(b: &[u8]) -> Option<Vec<Object>> {
    if b.get(..4)? != b"MOBJ" {
        return None;
    }
    let count = be16(b, 48)?;
    let mut at = 50;
    let mut out = Vec::with_capacity(usize::from(count));
    for _ in 0..count {
        let len = usize::from(be16(b, at + 2)?) * 12;
        out.push(Object {
            resumable: b[at] & 0x80 != 0,
            commands: commands(b.get(at + 4..at + 4 + len)?),
        });
        at += 4 + len;
    }
    Some(out)
}

/// Player status registers the menu reads and sets.
pub(super) mod psr {
    pub const MENU_STREAM: usize = 0;
    pub const AUDIO: usize = 1;
    pub const SUBTITLE: usize = 2;
    pub const ANGLE: usize = 3;
    pub const TITLE: usize = 4;
    pub const CHAPTER: usize = 5;
    pub const PLAYLIST: usize = 6;
    pub const PLAY_ITEM: usize = 7;
    pub const TIME: usize = 8;
    pub const BUTTON: usize = 10;
    pub const PAGE: usize = 11;
    pub const AUDIO_LANGUAGE: usize = 16;
    pub const SUBTITLE_LANGUAGE: usize = 17;
    pub const MENU_LANGUAGE: usize = 18;
}

/// Where a playlist starts.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum From {
    Start,
    Item(u32),
    Mark(u32),
    /// Where a menu call interrupted it.
    Time(u64),
}

/// What the program wants from the player.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Event {
    /// Play this playlist; the object goes on when it ends.
    Play(u32, From),
    /// Go to another place of the playlist that plays.
    Seek(From),
    /// Stop the playlist that plays.
    Stop,
    /// Show a page (or select a button of this one).
    Page {
        page: Option<u8>,
        button: Option<u16>,
        effects: bool,
    },
    Enable(u16),
    Disable(u16),
    /// The commands of a button are done; the menu goes on.
    ButtonDone,
    /// Nothing is left to run.
    End,
    /// The disc wants a Java program or is broken.
    Unsupported,
}

#[derive(Debug, Clone)]
struct Frame {
    commands: Arc<[Command]>,
    at: usize,
    resumable: bool,
}

#[derive(Debug, Clone)]
struct Suspended {
    frame: Frame,
    /// The playlist that played and where.
    playing: Option<(u32, u64)>,
    registers: [u32; 5],
}

/// Runs the commands of the disc.
#[derive(Debug)]
pub struct Vm {
    index: Index,
    objects: Vec<Object>,
    registers: Box<[u32]>,
    pub(super) status: [u32; 128],
    object: Option<Frame>,
    button: Option<Frame>,
    suspended: Option<Suspended>,
    /// The playlist that plays now and its position, for a call.
    playing: Option<(u32, u64)>,
    audio_set: bool,
    subtitle_set: bool,
    random: u64,
}

const REGISTERS: usize = 4096;

/// Three letters of a language as a register holds them.
fn language(code: &str) -> u32 {
    let b = code.as_bytes();
    if b.len() == 3 && b.iter().all(u8::is_ascii_lowercase) {
        u32::from_be_bytes([0, b[0], b[1], b[2]])
    } else {
        0xFF_FFFF
    }
}

/// Languages of the viewer, ISO 639-2 (`ukr`); empty: not known.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Languages {
    pub audio: String,
    pub subtitle: String,
    pub menu: String,
}

impl Vm {
    #[must_use]
    pub fn new(index: Index, objects: Vec<Object>, languages: &Languages) -> Self {
        let mut status = [0; 128];
        status[psr::MENU_STREAM] = 1;
        status[psr::AUDIO] = 1;
        status[psr::SUBTITLE] = 1;
        status[psr::ANGLE] = 1;
        status[psr::TITLE] = 0xFFFF;
        status[psr::CHAPTER] = 0xFFFF;
        status[psr::BUTTON] = 0xFFFF;
        status[12] = 0xFF; // text subtitle style
        status[13] = 0xFF; // no parental limit
        status[14] = 0xFFFF; // no second picture
        status[15] = 0xFFFF; // every kind of sound
        status[psr::AUDIO_LANGUAGE] = language(&languages.audio);
        status[psr::SUBTITLE_LANGUAGE] = language(&languages.subtitle);
        status[psr::MENU_LANGUAGE] = language(&languages.menu);
        status[19] = 0xFFFF; // country
        status[20] = 7; // every region
        status[29] = 3; // 50 Hz video is fine
        status[30] = 0x1_FFFF; // text subtitles of every script
        status[31] = 0x8_0200; // a player of discs without a network
        Self {
            index,
            objects,
            registers: vec![0; REGISTERS].into_boxed_slice(),
            status,
            object: None,
            button: None,
            suspended: None,
            playing: None,
            audio_set: false,
            subtitle_set: false,
            random: 0x9E37_79B9_7F4A_7C15,
        }
    }

    fn frame(&self, id: u32) -> Option<Frame> {
        let o = self.objects.get(usize::try_from(id).ok()?)?;
        Some(Frame {
            commands: Arc::clone(&o.commands),
            at: 0,
            resumable: o.resumable,
        })
    }

    fn enter(&mut self, frame: Option<Frame>) -> bool {
        self.button = None;
        self.playing = None;
        self.object = frame;
        self.object.is_some()
    }

    /// Starts the first play of the disc; false: it has none.
    pub fn first_play(&mut self) -> bool {
        self.title(0xFFFF)
    }

    /// Starts the top menu. A film that plays is kept, if its object
    /// allows it, so the menu can resume it.
    pub fn top_menu(&mut self) -> bool {
        if let (Some(frame), Some(_)) = (&self.object, self.playing) {
            if frame.resumable {
                self.suspend();
            } else {
                self.suspended = None;
            }
        }
        self.title(0)
    }

    /// Title 0 is the top menu, 0xFFFF the first play.
    fn title(&mut self, title: u32) -> bool {
        let entry = match title {
            0 => self.index.top_menu,
            0xFFFF => self.index.first_play,
            n => usize::try_from(n - 1)
                .ok()
                .and_then(|n| self.index.titles.get(n).copied())
                .unwrap_or(Entry::None),
        };
        let Entry::Object(id) = entry else {
            return self.enter(None);
        };
        self.status[psr::TITLE] = title;
        self.status[psr::CHAPTER] = 0xFFFF;
        let frame = self.frame(u32::from(id));
        self.enter(frame)
    }

    fn suspend(&mut self) {
        let Some(frame) = self.object.take() else {
            return;
        };
        let mut registers = [0; 5];
        registers.copy_from_slice(&self.status[psr::TITLE..=psr::TIME]);
        self.suspended = Some(Suspended {
            frame,
            playing: self.playing,
            registers,
        });
    }

    fn resume(&mut self) -> Option<Event> {
        let s = self.suspended.take()?;
        self.button = None;
        self.object = Some(s.frame);
        self.status[psr::TITLE..=psr::TIME].copy_from_slice(&s.registers);
        self.playing = s.playing;
        s.playing.map(|(id, ms)| Event::Play(id, From::Time(ms)))
    }

    /// Runs the commands of a button over the menu that plays.
    pub fn press(&mut self, commands: Arc<[Command]>) {
        self.button = Some(Frame {
            commands,
            at: 0,
            resumable: false,
        });
    }

    /// Playlist `id` plays.
    pub fn started(&mut self, id: u32) {
        self.playing = Some((id, 0));
        self.status[psr::PLAYLIST] = id;
        self.status[psr::PLAY_ITEM] = 0;
        self.status[psr::TIME] = 0;
    }

    /// Where the playlist that plays is.
    pub fn at(&mut self, ms: u64) {
        if let Some((_, at)) = &mut self.playing {
            *at = ms;
            self.status[psr::TIME] = u32::try_from(ms * 45).unwrap_or(u32::MAX);
        }
    }

    /// The playlist ended: the object goes on after it.
    pub fn ended(&mut self) {
        self.playing = None;
        self.button = None;
    }

    fn read(&self, operand: u32, immediate: bool) -> u32 {
        if immediate {
            operand
        } else if operand & 0x8000_0000 != 0 {
            self.status[(operand & 0x7F) as usize]
        } else {
            self.registers[(operand & 0xFFF) as usize]
        }
    }

    /// Commands set the general registers; those of the player are
    /// changed by their own commands only.
    fn write(&mut self, operand: u32, value: u32) {
        if operand & 0x8000_0000 == 0 {
            self.registers[(operand & 0xFFF) as usize] = value;
        }
    }

    fn random_to(&mut self, n: u32) -> u32 {
        self.random ^= self.random << 13;
        self.random ^= self.random >> 7;
        self.random ^= self.random << 17;
        u32::try_from(self.random % u64::from(n.max(1))).unwrap_or(0) + 1
    }

    /// Runs until the program wants something.
    pub fn run(&mut self) -> Event {
        for _ in 0..MAX_STEPS {
            let in_button = self.button.is_some();
            let Some(frame) = self.button.as_mut().or(self.object.as_mut()) else {
                return Event::End;
            };
            let Some(command) = frame.commands.get(frame.at).copied() else {
                if in_button {
                    self.button = None;
                    return Event::ButtonDone;
                }
                self.object = None;
                return Event::End;
            };
            frame.at += 1;
            if let Some(event) = self.step(command) {
                return event;
            }
        }
        Event::Unsupported
    }

    fn step(&mut self, c: Command) -> Option<Event> {
        let field = |shift: u32, bits: u32| (c.code >> shift) & ((1 << bits) - 1);
        let operands = field(29, 3);
        let dst = self.read(c.dst, field(23, 1) != 0);
        let src = if operands > 1 {
            self.read(c.src, field(22, 1) != 0)
        } else {
            0
        };
        match (field(27, 2), field(24, 3)) {
            (0, 0) => {
                self.go_to(field(16, 4), dst);
                None
            }
            (0, 1) => self.jump(field(16, 4), dst),
            (0, 2) => self.play(field(16, 4), dst, src),
            (1, _) => {
                let holds = match field(8, 4) {
                    1 => dst & !src == 0,
                    2 => dst == src,
                    3 => dst != src,
                    4 => dst >= src,
                    5 => dst > src,
                    6 => dst <= src,
                    7 => dst < src,
                    _ => true,
                };
                // The next command runs only if the comparison holds.
                if !holds && let Some(f) = self.button.as_mut().or(self.object.as_mut()) {
                    f.at += 1;
                }
                None
            }
            (2, 0) => {
                self.set(field(0, 5), c, dst, src);
                None
            }
            (2, 1) => self.set_system(field(0, 5), dst, src),
            _ => None,
        }
    }

    fn go_to(&mut self, option: u32, dst: u32) {
        let Some(f) = self.button.as_mut().or(self.object.as_mut()) else {
            return;
        };
        match option {
            1 => f.at = usize::try_from(dst).unwrap_or(usize::MAX),
            2 => f.at = f.commands.len(),
            _ => {}
        }
    }

    fn jump(&mut self, option: u32, dst: u32) -> Option<Event> {
        let entered = match option {
            0 => {
                let frame = self.frame(dst);
                self.enter(frame)
            }
            1 => self.title(dst),
            2 => {
                self.suspend();
                let frame = self.frame(dst);
                self.enter(frame)
            }
            3 => {
                self.suspend();
                self.title(dst)
            }
            4 => {
                // Nothing to resume: the command does nothing.
                return self.resume();
            }
            _ => return None,
        };
        (!entered).then_some(Event::Unsupported)
    }

    fn play(&mut self, option: u32, dst: u32, src: u32) -> Option<Event> {
        let event = match option {
            0 => Event::Play(dst, From::Start),
            1 => Event::Play(dst, From::Item(src)),
            2 => Event::Play(dst, From::Mark(src)),
            3 => Event::Stop,
            4 => Event::Seek(From::Item(dst)),
            5 => Event::Seek(From::Mark(dst)),
            _ => return None,
        };
        // Another playlist ends the menu whose button started it.
        if matches!(event, Event::Play(..)) {
            self.button = None;
        }
        Some(event)
    }

    fn set(&mut self, option: u32, c: Command, dst: u32, src: u32) {
        let value = match option {
            1 => src,
            2 => {
                self.write(c.src, dst);
                src
            }
            3 => dst.saturating_add(src),
            4 => dst.saturating_sub(src),
            5 => dst.saturating_mul(src),
            6 => dst.checked_div(src).unwrap_or(u32::MAX),
            7 => dst.checked_rem(src).unwrap_or(u32::MAX),
            8 => self.random_to(src),
            9 => dst & src,
            10 => dst | src,
            11 => dst ^ src,
            12 => dst | 1u32.checked_shl(src).unwrap_or(0),
            13 => dst & !1u32.checked_shl(src).unwrap_or(0),
            14 => dst.checked_shl(src).unwrap_or(0),
            15 => dst.checked_shr(src).unwrap_or(0),
            _ => return,
        };
        self.write(c.dst, value);
    }

    fn set_system(&mut self, option: u32, dst: u32, src: u32) -> Option<Event> {
        match option {
            1 => {
                // Audio and subtitles in `dst`, menu and angle in `src`.
                if dst & 0x8000_0000 != 0 {
                    self.status[psr::AUDIO] = (dst >> 16) & 0xFFF;
                    self.audio_set = true;
                }
                let shown = (dst & 0x4000) << 17;
                let stream = if dst & 0x8000 != 0 {
                    dst & 0xFFF
                } else {
                    self.status[psr::SUBTITLE] & 0xFFF
                };
                self.status[psr::SUBTITLE] = shown | stream;
                self.subtitle_set = true;
                if src & 0x8000_0000 != 0 {
                    self.status[psr::MENU_STREAM] = (src >> 16) & 0xFF;
                }
                if src & 0x8000 != 0 {
                    self.status[psr::ANGLE] = src & 0xFF;
                }
                None
            }
            3 => Some(Event::Page {
                page: (src & 0x8000_0000 != 0).then_some((src & 0xFF) as u8),
                button: (dst & 0x8000_0000 != 0).then_some((dst & 0xFFFF) as u16),
                effects: src & 0x4000_0000 != 0,
            }),
            4 => Some(Event::Enable((dst & 0xFFFF) as u16)),
            5 => Some(Event::Disable((dst & 0xFFFF) as u16)),
            // The navigation timer, the second picture, pop-up menus, stills
            // and the 3D output have nothing to do in a menu of ours.
            _ => None,
        }
    }

    /// The sound the program chose, counted from 1.
    #[must_use]
    pub fn audio(&self) -> Option<u32> {
        self.audio_set.then_some(self.status[psr::AUDIO])
    }

    /// The subtitles the program chose, counted from 1; 0: none.
    #[must_use]
    pub fn subtitle(&self) -> Option<u32> {
        let chosen = self.status[psr::SUBTITLE];
        self.subtitle_set.then_some(if chosen & 0x8000_0000 != 0 {
            chosen & 0xFFF
        } else {
            0
        })
    }
}

#[cfg(test)]
mod tests {
    use super::super::fixture::{self as f, cmd};
    use super::*;

    fn vm(objects: &[&[Command]]) -> Vm {
        let index = f::index_bytes(Some(0), Some(1), &[Entry::Object(2), Entry::Java]);
        let objects: Vec<(bool, &[Command])> = objects.iter().map(|c| (true, *c)).collect();
        Vm::new(
            parse_index(&index).unwrap(),
            parse_objects(&f::object_bytes(&objects)).unwrap(),
            &Languages {
                menu: "ukr".into(),
                ..Languages::default()
            },
        )
    }

    #[test]
    fn files_round_trip() {
        let index = parse_index(&f::index_bytes(None, Some(7), &[Entry::Java])).unwrap();
        assert_eq!(
            index,
            Index {
                first_play: Entry::None,
                top_menu: Entry::Object(7),
                titles: vec![Entry::Java],
            }
        );
        let list = [cmd::play(800), cmd::jump_title(0)];
        let objects = parse_objects(&f::object_bytes(&[(true, &list), (false, &[])])).unwrap();
        assert_eq!(objects.len(), 2);
        assert!(objects[0].resumable && !objects[1].resumable);
        assert_eq!(*objects[0].commands, list);
        // Cut short anywhere: no panic.
        let bytes = f::object_bytes(&[(true, &list)]);
        for n in 0..bytes.len() {
            assert_eq!(parse_objects(&bytes[..n]), None, "{n}");
        }
        let bytes = f::index_bytes(Some(0), Some(1), &[Entry::Java]);
        for n in 0..bytes.len() {
            assert_eq!(parse_index(&bytes[..n]), None, "{n}");
        }
    }

    #[test]
    fn counts_compares_and_jumps() {
        // r1 = 3; do { r2 += 5; r1 -= 1 } while r1 != 0; play r2.
        let mut vm = vm(&[&[
            cmd::set(1, 1, 3),
            cmd::set(3, 2, 5),
            cmd::set(4, 1, 1),
            cmd::compare(3, 1, 0),
            cmd::go_to(1),
            cmd::play_register(2),
            cmd::jump_object(1),
        ]]);
        assert!(vm.first_play());
        assert_eq!(vm.run(), Event::Play(15, From::Start));
        vm.started(15);
        vm.ended();
        // Object 1 is not on the disc.
        assert_eq!(vm.run(), Event::Unsupported);
    }

    #[test]
    fn the_language_of_the_menu_is_read() {
        let ukr = u32::from_be_bytes([0, b'u', b'k', b'r']);
        let mut vm = vm(&[&[
            Command {
                dst: 0x8000_0012,
                ..cmd::compare(2, 0, ukr)
            },
            cmd::play(2),
            cmd::play(1),
        ]]);
        vm.first_play();
        assert_eq!(vm.run(), Event::Play(2, From::Start));
    }

    #[test]
    fn a_film_is_resumed_from_the_menu() {
        let mut vm = vm(&[
            &[cmd::jump_title(1)],
            &[cmd::play(1), cmd::RESUME, cmd::play(9)],
            &[cmd::play(800), cmd::jump_title(0)],
        ]);
        vm.first_play();
        assert_eq!(vm.run(), Event::Play(800, From::Start));
        vm.started(800);
        vm.at(61_000);
        assert!(vm.top_menu());
        assert_eq!(vm.run(), Event::Play(1, From::Start));
        vm.started(1);
        vm.ended();
        assert_eq!(vm.run(), Event::Play(800, From::Time(61_000)));
        vm.started(800);
        vm.ended();
        // The film's object goes on: the menu again, with nothing to resume.
        assert_eq!(vm.run(), Event::Play(1, From::Start));
        vm.started(1);
        vm.ended();
        assert_eq!(vm.run(), Event::Play(9, From::Start));
    }

    #[test]
    fn a_program_that_never_plays_ends() {
        let mut vm = vm(&[&[cmd::go_to(0)]]);
        vm.first_play();
        assert_eq!(vm.run(), Event::Unsupported);
        // Title 2 is a Java program.
        let mut vm = super::tests::vm(&[&[cmd::jump_title(2)]]);
        vm.first_play();
        assert_eq!(vm.run(), Event::Unsupported);
    }

    #[test]
    fn any_command_is_survived() {
        let mut seed = 1u32;
        let mut next = || {
            seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            seed ^ (seed >> 13)
        };
        for _ in 0..300 {
            let list: Vec<Command> = (0..20)
                .map(|_| Command {
                    code: next(),
                    dst: next() & 0x8000_00FF,
                    src: next() & 0x8000_00FF,
                })
                .collect();
            let mut vm = vm(&[&list, &list, &list]);
            vm.first_play();
            for _ in 0..20 {
                match vm.run() {
                    Event::Play(id, _) => vm.started(id),
                    Event::End | Event::Unsupported => break,
                    _ => {}
                }
            }
        }
    }

    #[test]
    fn streams_are_chosen() {
        let mut vm = vm(&[&[cmd::streams(Some(2), Some(1)), cmd::play(1)]]);
        assert_eq!((vm.audio(), vm.subtitle()), (None, None));
        vm.first_play();
        vm.run();
        assert_eq!((vm.audio(), vm.subtitle()), (Some(2), Some(1)));
        let mut vm = super::tests::vm(&[&[cmd::streams(None, None), cmd::play(1)]]);
        vm.first_play();
        vm.run();
        assert_eq!((vm.audio(), vm.subtitle()), (None, Some(0)));
    }
}
