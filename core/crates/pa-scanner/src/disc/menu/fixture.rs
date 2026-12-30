// SPDX-License-Identifier: MPL-2.0
//! Files of a disc with a menu, written for tests and tools (PLAY-018):
//! no real disc has to be at hand.

use super::program::{Command, Entry};

/// Commands by what they do.
pub mod cmd {
    use super::Command;

    const TWO: u32 = 0x4000_0000;
    const ONE: u32 = 0x2000_0000;
    const DST: u32 = 0x0080_0000;
    const SRC: u32 = 0x0040_0000;

    const fn command(code: u32, dst: u32, src: u32) -> Command {
        Command { code, dst, src }
    }

    /// Back to where the menu was called.
    pub const RESUME: Command = command(0x0104_0000, 0, 0);

    #[must_use]
    pub const fn play(playlist: u32) -> Command {
        command(ONE | DST | 0x0200_0000, playlist, 0)
    }
    /// Plays the playlist whose number is in a register.
    #[must_use]
    pub const fn play_register(register: u32) -> Command {
        command(ONE | 0x0200_0000, register, 0)
    }
    /// Plays from a chapter, counted from 0.
    #[must_use]
    pub const fn play_mark(playlist: u32, mark: u32) -> Command {
        command(TWO | DST | SRC | 0x0202_0000, playlist, mark)
    }
    #[must_use]
    pub const fn go_to(at: u32) -> Command {
        command(ONE | DST | 0x0001_0000, at, 0)
    }
    #[must_use]
    pub const fn jump_object(id: u32) -> Command {
        command(ONE | DST | 0x0100_0000, id, 0)
    }
    #[must_use]
    pub const fn jump_title(title: u32) -> Command {
        command(ONE | DST | 0x0101_0000, title, 0)
    }
    /// The next command runs if the register compares to `value`.
    #[must_use]
    pub const fn compare(option: u32, register: u32, value: u32) -> Command {
        command(TWO | SRC | 0x0800_0000 | option << 8, register, value)
    }
    /// Changes a register: 1 sets, 3 adds, 4 subtracts.
    #[must_use]
    pub const fn set(option: u32, register: u32, value: u32) -> Command {
        command(TWO | SRC | 0x1000_0000 | option, register, value)
    }
    /// Chooses the sound and the subtitles, counted from 1; no subtitles
    /// turns them off.
    #[must_use]
    pub const fn streams(audio: Option<u32>, subtitle: Option<u32>) -> Command {
        let audio = match audio {
            Some(n) => 0x8000_0000 | n << 16,
            None => 0,
        };
        let subtitle = match subtitle {
            Some(n) => 0xC000 | n,
            None => 0,
        };
        command(TWO | DST | SRC | 0x1100_0001, audio | subtitle, 0)
    }
    #[must_use]
    pub const fn page(page: u32) -> Command {
        command(TWO | DST | SRC | 0x1100_0003, 0, 0x8000_0000 | page)
    }
    #[must_use]
    pub const fn enable(button: u32) -> Command {
        command(ONE | DST | 0x1100_0004, button, 0)
    }
    #[must_use]
    pub const fn disable(button: u32) -> Command {
        command(ONE | DST | 0x1100_0005, button, 0)
    }
}

/// `index.bdmv` with these movie objects.
#[must_use]
pub fn index_bytes(first_play: Option<u16>, top_menu: Option<u16>, titles: &[Entry]) -> Vec<u8> {
    let entry = |e: Entry| {
        let mut b = [0u8; 12];
        match e {
            Entry::Object(id) => {
                b[0] = 0x40;
                b[6..8].copy_from_slice(&id.to_be_bytes());
            }
            Entry::Java => b[0] = 0x80,
            Entry::None => {
                b[0] = 0x40;
                b[6..8].copy_from_slice(&[0xFF, 0xFF]);
            }
        }
        b
    };
    let object = |id: Option<u16>| entry(id.map_or(Entry::None, Entry::Object));
    let mut list = [object(first_play), object(top_menu)].concat();
    list.extend_from_slice(&(titles.len() as u16).to_be_bytes());
    for t in titles {
        list.extend_from_slice(&entry(*t));
    }
    let mut b = b"INDX0200".to_vec();
    b.extend_from_slice(&78u32.to_be_bytes());
    b.resize(40, 0);
    b.extend_from_slice(&34u32.to_be_bytes());
    b.resize(78, 0);
    b.extend_from_slice(&(list.len() as u32).to_be_bytes());
    b.extend_from_slice(&list);
    b
}

fn command_bytes(commands: &[Command]) -> Vec<u8> {
    commands
        .iter()
        .flat_map(|c| [c.code, c.dst, c.src])
        .flat_map(u32::to_be_bytes)
        .collect()
}

/// `MovieObject.bdmv`: for each object, whether it can be resumed and its
/// commands.
#[must_use]
pub fn object_bytes(objects: &[(bool, &[Command])]) -> Vec<u8> {
    let mut list = Vec::new();
    for (resumable, commands) in objects {
        list.extend_from_slice(&(u16::from(*resumable) << 15).to_be_bytes());
        list.extend_from_slice(&(commands.len() as u16).to_be_bytes());
        list.extend_from_slice(&command_bytes(commands));
    }
    let mut b = b"MOBJ0200".to_vec();
    b.resize(40, 0);
    b.extend_from_slice(&(6 + list.len() as u32).to_be_bytes());
    b.extend_from_slice(&[0; 4]);
    b.extend_from_slice(&(objects.len() as u16).to_be_bytes());
    b.extend_from_slice(&list);
    b
}

/// A button in a group of its own. Its pictures are `picture` (at rest),
/// `picture + 1` (selected) and `picture + 2` (pressed).
#[derive(Debug, Clone)]
pub struct Button {
    pub id: u16,
    pub place: (u16, u16),
    pub picture: u16,
    pub around: [u16; 4],
    pub auto: bool,
    /// Not shown until a command enables it.
    pub hidden: bool,
    pub commands: Vec<Command>,
}

impl Button {
    /// Up goes to the button before, down to the one after.
    #[must_use]
    pub fn new(id: u16, place: (u16, u16), picture: u16, commands: Vec<Command>) -> Self {
        Self {
            id,
            place,
            picture,
            around: [id - 1, id + 1, id, id],
            auto: false,
            hidden: false,
            commands,
        }
    }
}

#[derive(Debug, Clone, Default)]
pub struct Page {
    pub id: u8,
    /// Milliseconds, picture and place of the steps that bring it in.
    pub enter: Vec<(u32, u16, (u16, u16))>,
    pub buttons: Vec<Button>,
}

/// A menu whose pictures are filled rectangles.
#[derive(Debug, Clone, Default)]
pub struct Menu {
    pub width: u16,
    pub height: u16,
    pub pages: Vec<Page>,
    /// Id, width, height and colour.
    pub pictures: Vec<(u16, u16, u16, u8)>,
    /// Number, then Y, Cr, Cb and opacity.
    pub colors: Vec<(u8, [u8; 4])>,
}

fn segment(kind: u8, body: &[u8]) -> Vec<u8> {
    let mut b = vec![kind];
    b.extend_from_slice(&(body.len() as u16).to_be_bytes());
    b.extend_from_slice(body);
    b
}

/// `data` in pieces a segment can hold, each with its place in the row.
fn pieces(data: &[u8]) -> impl Iterator<Item = (u8, &[u8])> {
    let count = data.len().div_ceil(60_000);
    data.chunks(60_000).enumerate().map(move |(n, part)| {
        let first = u8::from(n == 0) << 7;
        let last = u8::from(n + 1 == count) << 6;
        (first | last, part)
    })
}

impl Menu {
    fn composition(&self) -> Vec<u8> {
        let mut c = vec![0x80, 0, 0, 0, self.pages.len() as u8];
        let put = |c: &mut Vec<u8>, v: u16| c.extend_from_slice(&v.to_be_bytes());
        for page in &self.pages {
            c.extend_from_slice(&[page.id, 0]);
            c.extend_from_slice(&[0; 8]);
            c.push(1); // one window
            c.push(0);
            for v in [0, 0, self.width, self.height] {
                put(&mut c, v);
            }
            c.push(page.enter.len() as u8);
            for (ms, picture, (x, y)) in &page.enter {
                c.extend_from_slice(&(ms * 90).to_be_bytes()[1..]);
                c.extend_from_slice(&[0, 1]);
                put(&mut c, *picture);
                c.extend_from_slice(&[0, 0]);
                put(&mut c, *x);
                put(&mut c, *y);
            }
            c.extend_from_slice(&[0, 0]); // no leaving effects
            c.push(1); // a picture for each video frame
            put(&mut c, 0xFFFF);
            put(&mut c, 0xFFFF);
            c.extend_from_slice(&[0, page.buttons.len() as u8]);
            for b in &page.buttons {
                put(&mut c, if b.hidden { 0xFFFF } else { b.id });
                c.push(1);
                put(&mut c, b.id);
                put(&mut c, 0xFFFF);
                c.push(u8::from(b.auto) << 7);
                put(&mut c, b.place.0);
                put(&mut c, b.place.1);
                for v in b.around {
                    put(&mut c, v);
                }
                let mut state = |n: u16, sound: bool, repeats: bool| {
                    if sound {
                        c.push(0xFF);
                    }
                    put(&mut c, b.picture + n);
                    put(&mut c, b.picture + n);
                    if repeats {
                        c.push(0);
                    }
                };
                state(0, false, true);
                state(1, true, true);
                state(2, true, false);
                put(&mut c, b.commands.len() as u16);
                c.extend_from_slice(&command_bytes(&b.commands));
            }
        }
        let mut out = (c.len() as u32).to_be_bytes()[1..].to_vec();
        out.extend_from_slice(&c);
        out
    }

    /// The segments of the menu in the order of the stream.
    fn segments(&self) -> Vec<Vec<u8>> {
        let mut out = Vec::new();
        for (sequence, part) in pieces(&self.composition()) {
            let mut b = [self.width.to_be_bytes(), self.height.to_be_bytes()].concat();
            b.extend_from_slice(&[0x20, 0, 0, 0x80, sequence]);
            b.extend_from_slice(part);
            out.push(segment(0x18, &b));
        }
        let mut colors = vec![0, 0];
        for (id, color) in &self.colors {
            colors.push(*id);
            colors.extend_from_slice(color);
        }
        out.push(segment(0x14, &colors));
        for (id, width, height, color) in &self.pictures {
            let long = 0xC000 | width;
            let mut row = vec![0];
            row.extend_from_slice(&long.to_be_bytes());
            row.extend_from_slice(&[*color, 0, 0]);
            let mut data = [width.to_be_bytes(), height.to_be_bytes()].concat();
            data.extend_from_slice(&row.repeat(usize::from(*height)));
            let mut whole = (data.len() as u32).to_be_bytes()[1..].to_vec();
            whole.extend_from_slice(&data);
            for (sequence, part) in pieces(&whole) {
                let mut b = id.to_be_bytes().to_vec();
                b.extend_from_slice(&[0, sequence]);
                b.extend_from_slice(part);
                out.push(segment(0x15, &b));
            }
        }
        out.push(segment(0x80, &[]));
        out
    }
}

/// `packets` empty packets of a clip.
#[must_use]
pub fn padding(packets: usize) -> Vec<u8> {
    let mut packet = [0xFF; 192];
    packet[..8].copy_from_slice(&[0, 0, 0, 0, 0x47, 0x1F, 0xFF, 0x10]);
    packet.repeat(packets)
}

/// A clip (`.m2ts`) with `menu` in the stream `pid` at `time` (45 kHz), put
/// before the packets of `clip`.
#[must_use]
pub fn with_menu(clip: &[u8], pid: u16, time: u32, menu: &Menu) -> Vec<u8> {
    let mut out = Vec::new();
    let mut counter = 0u8;
    let ticks = u64::from(time) * 2;
    let bits = |shift: u32, mask: u64| ((ticks >> shift & mask) as u8) << 1 | 1;
    let pts = [
        0x20 | bits(30, 7),
        (ticks >> 22) as u8,
        bits(15, 0x7F),
        (ticks >> 7) as u8,
        bits(0, 0x7F),
    ];
    for segment in menu.segments() {
        let mut pes = vec![0, 0, 1, 0xBD];
        pes.extend_from_slice(&(segment.len() as u16 + 8).to_be_bytes());
        pes.extend_from_slice(&[0x81, 0x80, 5]);
        pes.extend_from_slice(&pts);
        pes.extend_from_slice(&segment);
        for (n, part) in pes.chunks(184).enumerate() {
            let [high, low] = pid.to_be_bytes();
            let start = u8::from(n == 0) << 6;
            let stuffing = 184 - part.len();
            let adaptation = u8::from(stuffing > 0) << 5;
            out.extend_from_slice(&[0, 0, 0, 0, 0x47, start | high, low]);
            out.push(0x10 | adaptation | counter);
            counter = (counter + 1) & 15;
            if stuffing > 0 {
                out.push(stuffing as u8 - 1);
                if stuffing > 1 {
                    out.push(0);
                    out.resize(out.len() + stuffing - 2, 0xFF);
                }
            }
            out.extend_from_slice(part);
        }
    }
    out.extend_from_slice(clip);
    out
}
