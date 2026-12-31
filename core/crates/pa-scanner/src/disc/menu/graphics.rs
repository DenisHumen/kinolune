// SPDX-License-Identifier: MPL-2.0
//! Interactive graphics of a Blu-ray (PLAY-018): pages of buttons, their
//! pictures and colours, read from the transport stream of a menu clip.
//! The layout follows the public descriptions of the format; no code of
//! other projects is used.

use std::collections::HashMap;
use std::sync::Arc;

use pa_vfs::ByteSource;

use super::program::{Command, commands};

/// How much of a clip is read for its menu: the menu is at its start.
const READ_LIMIT: u64 = 48 * 1024 * 1024;
const CHUNK: usize = 192 * 8192;
/// Largest side of a picture.
const MAX_SIDE: u16 = 4096;

/// No button.
pub const NONE: u16 = 0xFFFF;

/// The pictures of a state of a button: objects `first..=last`, one after
/// another.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Frames {
    pub first: u16,
    pub last: u16,
    pub repeat: bool,
}

impl Frames {
    /// Number of pictures; 0: nothing is drawn.
    #[must_use]
    pub fn len(&self) -> u32 {
        if self.first == NONE {
            0
        } else if self.last == NONE {
            1
        } else {
            u32::from(self.first.abs_diff(self.last)) + 1
        }
    }

    #[must_use]
    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }

    /// The object of picture `n` (the last one stays, or it repeats).
    #[must_use]
    pub fn at(&self, n: u64) -> Option<u16> {
        let len = u64::from(self.len());
        if len == 0 {
            return None;
        }
        let n = if self.repeat { n % len } else { n.min(len - 1) };
        let n = u16::try_from(n).ok()?;
        Some(if self.last >= self.first {
            self.first + n
        } else {
            self.first - n
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Button {
    pub id: u16,
    /// Runs by itself when it is selected.
    pub auto: bool,
    pub x: u16,
    pub y: u16,
    /// Neighbours: up, down, left, right.
    pub around: [u16; 4],
    pub normal: Frames,
    pub selected: Frames,
    pub activated: Frames,
    pub commands: Arc<[Command]>,
}

/// Buttons of which one at a time is shown.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Group {
    pub default: u16,
    pub buttons: Vec<Button>,
}

/// A picture of an effect: object and place.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Placed {
    pub object: u16,
    pub x: u16,
    pub y: u16,
}

/// A step of the animation that brings a page in or takes it away.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Effect {
    pub ms: u64,
    pub palette: u8,
    pub objects: Vec<Placed>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Page {
    pub id: u8,
    pub enter: Vec<Effect>,
    pub leave: Vec<Effect>,
    /// Video frames per picture of an animation; 0: no animation.
    pub frame_rate: u8,
    pub default_selected: u16,
    pub palette: u8,
    pub groups: Vec<Group>,
}

/// A run-length coded picture.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Object {
    pub width: u16,
    pub height: u16,
    rle: Vec<u8>,
}

/// RGBA of the 256 colours.
pub type Palette = Box<[[u8; 4]; 256]>;

/// The menu of a clip.
#[derive(Debug, Clone, Default)]
pub struct Menu {
    pub width: u16,
    pub height: u16,
    /// Opened over the film by a button of the remote; else the menu is
    /// there while the clip plays.
    pub popup: bool,
    /// Milliseconds a video frame lasts, times 1000.
    pub frame_us: u64,
    /// When it appears, 45 kHz clip time.
    pub appears: u32,
    pub pages: Vec<Page>,
    pub palettes: HashMap<u8, Palette>,
    pub objects: HashMap<u16, Object>,
}

/// Big-endian reads that stop at the end.
struct Reader<'a> {
    data: &'a [u8],
    at: usize,
}

impl<'a> Reader<'a> {
    fn bytes(&mut self, n: usize) -> Option<&'a [u8]> {
        let out = self.data.get(self.at..self.at.checked_add(n)?)?;
        self.at += n;
        Some(out)
    }
    fn u8(&mut self) -> Option<u8> {
        Some(self.bytes(1)?[0])
    }
    fn u16(&mut self) -> Option<u16> {
        let b = self.bytes(2)?;
        Some(u16::from_be_bytes([b[0], b[1]]))
    }
    fn u24(&mut self) -> Option<u32> {
        let b = self.bytes(3)?;
        Some(u32::from_be_bytes([0, b[0], b[1], b[2]]))
    }
}

fn effects(r: &mut Reader<'_>) -> Option<Vec<Effect>> {
    let windows = r.u8()?;
    r.bytes(usize::from(windows) * 9)?;
    let count = r.u8()?;
    let mut out = Vec::with_capacity(usize::from(count));
    for _ in 0..count {
        let ticks = r.u24()?;
        let palette = r.u8()?;
        let n = r.u8()?;
        let mut objects = Vec::with_capacity(usize::from(n));
        for _ in 0..n {
            let object = r.u16()?;
            let _window = r.u8()?;
            let flags = r.u8()?;
            objects.push(Placed {
                object,
                x: r.u16()?,
                y: r.u16()?,
            });
            if flags & 0x80 != 0 {
                r.bytes(8)?;
            }
        }
        out.push(Effect {
            ms: u64::from(ticks) / 90,
            palette,
            objects,
        });
    }
    Some(out)
}

fn button(r: &mut Reader<'_>) -> Option<Button> {
    let id = r.u16()?;
    let _number = r.u16()?;
    let auto = r.u8()? & 0x80 != 0;
    let (x, y) = (r.u16()?, r.u16()?);
    let around = [r.u16()?, r.u16()?, r.u16()?, r.u16()?];
    let mut frames = |sound: bool, repeats: bool| -> Option<Frames> {
        if sound {
            r.u8()?;
        }
        Some(Frames {
            first: r.u16()?,
            last: r.u16()?,
            repeat: repeats && r.u8()? & 0x80 != 0,
        })
    };
    let normal = frames(false, true)?;
    let selected = frames(true, true)?;
    let activated = frames(true, false)?;
    let count = usize::from(r.u16()?);
    Some(Button {
        id,
        auto,
        x,
        y,
        around,
        normal,
        selected,
        activated,
        commands: commands(r.bytes(count * 12)?),
    })
}

fn page(r: &mut Reader<'_>) -> Option<Page> {
    let id = r.u8()?;
    let _version = r.u8()?;
    r.bytes(8)?; // what the viewer may not do
    let enter = effects(r)?;
    let leave = effects(r)?;
    let frame_rate = r.u8()?;
    let default_selected = r.u16()?;
    let _default_activated = r.u16()?;
    let palette = r.u8()?;
    let count = r.u8()?;
    let mut groups = Vec::with_capacity(usize::from(count));
    for _ in 0..count {
        let default = r.u16()?;
        let n = r.u8()?;
        groups.push(Group {
            default,
            buttons: (0..n).map(|_| button(r)).collect::<Option<_>>()?,
        });
    }
    Some(Page {
        id,
        enter,
        leave,
        frame_rate,
        default_selected,
        palette,
        groups,
    })
}

/// The interactive composition put together from its segments.
fn composition(data: &[u8]) -> Option<(bool, Vec<Page>)> {
    let mut r = Reader { data, at: 0 };
    let _len = r.u24()?;
    let model = r.u8()?;
    if model & 0x80 == 0 {
        r.bytes(10)?; // when the menu and the choice time out
    }
    let _user_timeout = r.u24()?;
    let count = r.u8()?;
    let pages = (0..count).map(|_| page(&mut r)).collect::<Option<_>>()?;
    Some((model & 0x40 != 0, pages))
}

fn palette(data: &[u8]) -> Palette {
    let mut out = Box::new([[0u8; 4]; 256]);
    for e in data.as_chunks::<5>().0 {
        let (y, cr, cb) = (f32::from(e[1]), f32::from(e[2]), f32::from(e[3]));
        // BT.709, limited range.
        let y = 1.164_4 * (y - 16.0);
        let (cr, cb) = (cr - 128.0, cb - 128.0);
        let channel = |v: f32| v.round().clamp(0.0, 255.0) as u8;
        out[usize::from(e[0])] = [
            channel(y + 1.792_7 * cr),
            channel(y - 0.213_2 * cb - 0.532_9 * cr),
            channel(y + 2.112_4 * cb),
            e[4],
        ];
    }
    out
}

impl Object {
    /// The picture as RGBA, not premultiplied.
    #[must_use]
    pub fn rgba(&self, palette: &Palette) -> Vec<u8> {
        let (w, h) = (usize::from(self.width), usize::from(self.height));
        let mut out = vec![0u8; w * h * 4];
        let (mut x, mut y, mut at) = (0usize, 0usize, 0usize);
        let mut next = || {
            let b = self.rle.get(at).copied();
            at += 1;
            b
        };
        while y < h {
            let Some(b) = next() else { break };
            let (color, run) = if b != 0 {
                (b, 1)
            } else {
                let Some(flags) = next() else { break };
                if flags == 0 {
                    x = 0;
                    y += 1;
                    continue;
                }
                let mut run = usize::from(flags & 0x3F);
                if flags & 0x40 != 0 {
                    let Some(low) = next() else { break };
                    run = run << 8 | usize::from(low);
                }
                let color = if flags & 0x80 != 0 {
                    let Some(c) = next() else { break };
                    c
                } else {
                    0
                };
                (color, run)
            };
            let end = (x + run).min(w);
            for p in out[(y * w + x.min(w)) * 4..(y * w + end) * 4]
                .as_chunks_mut::<4>()
                .0
            {
                *p = palette[usize::from(color)];
            }
            x = end;
        }
        out
    }
}

/// Collects the segments of a menu until it is complete.
#[derive(Debug, Default)]
struct Collector {
    menu: Menu,
    composition: Vec<u8>,
    composed: bool,
    objects: HashMap<u16, (Vec<u8>, bool)>,
    /// Bytes of the stream not read as segments yet.
    pending: Vec<u8>,
    done: bool,
}

/// Microseconds of a video frame by the format's code.
fn frame_us(code: u8) -> u64 {
    match code {
        1 => 41_708,
        2 => 41_667,
        3 => 40_000,
        4 => 33_367,
        6 => 20_000,
        7 => 16_683,
        _ => 41_667,
    }
}

impl Collector {
    fn feed(&mut self, bytes: &[u8], time: Option<u32>) {
        self.pending.extend_from_slice(bytes);
        let pending = std::mem::take(&mut self.pending);
        let mut at = 0;
        while !self.done {
            let Some(head) = pending.get(at..at + 3) else {
                break;
            };
            let len = usize::from(u16::from_be_bytes([head[1], head[2]]));
            let Some(body) = pending.get(at + 3..at + 3 + len) else {
                break;
            };
            self.segment(head[0], body, time);
            at += 3 + len;
        }
        self.pending = pending[at..].to_vec();
    }

    /// A broken segment is left out.
    fn segment(&mut self, kind: u8, body: &[u8], time: Option<u32>) -> Option<()> {
        match kind {
            0x14 => {
                let id = *body.first()?;
                self.menu.palettes.insert(id, palette(body.get(2..)?));
            }
            0x15 => {
                let id = u16::from_be_bytes([*body.first()?, *body.get(1)?]);
                let sequence = *body.get(3)?;
                let (data, complete) = self.objects.entry(id).or_default();
                if sequence & 0x80 != 0 {
                    data.clear();
                }
                data.extend_from_slice(body.get(4..)?);
                *complete = sequence & 0x40 != 0;
            }
            0x18 => {
                let mut r = Reader { data: body, at: 0 };
                let (width, height) = (r.u16()?, r.u16()?);
                let rate = r.u8()? >> 4;
                r.bytes(3)?; // number and state of the composition
                let sequence = r.u8()?;
                if sequence & 0x80 != 0 {
                    self.composition.clear();
                    self.composed = false;
                    self.menu.appears = time.unwrap_or(0);
                }
                self.composition.extend_from_slice(&body[r.at..]);
                if sequence & 0x40 != 0 {
                    let (popup, pages) = composition(&self.composition)?;
                    self.menu.width = width;
                    self.menu.height = height;
                    self.menu.frame_us = frame_us(rate);
                    self.menu.popup = popup;
                    self.menu.pages = pages;
                    self.composed = true;
                }
            }
            0x80 if self.composed => {
                for (id, (data, complete)) in self.objects.drain() {
                    let mut r = Reader { data: &data, at: 0 };
                    let (Some(_), Some(width), Some(height)) = (r.u24(), r.u16(), r.u16()) else {
                        continue;
                    };
                    if complete && width <= MAX_SIDE && height <= MAX_SIDE {
                        let rle = data[r.at..].to_vec();
                        self.menu.objects.insert(id, Object { width, height, rle });
                    }
                }
                self.done = true;
            }
            _ => {}
        }
        Some(())
    }
}

/// The payload of a PES packet and its time, 45 kHz.
fn pes(packet: &[u8]) -> Option<(&[u8], Option<u32>)> {
    if packet.get(..3)? != [0, 0, 1] {
        return None;
    }
    let flags = *packet.get(7)?;
    let header = usize::from(*packet.get(8)?);
    let payload = packet.get(9 + header..)?;
    let time = (flags & 0x80 != 0)
        .then(|| packet.get(9..14))
        .flatten()
        .map(|b| {
            let ticks = u64::from(b[0] >> 1 & 7) << 30
                | u64::from(b[1]) << 22
                | u64::from(b[2] >> 1) << 15
                | u64::from(b[3]) << 7
                | u64::from(b[4] >> 1);
            u32::try_from(ticks / 2).unwrap_or(u32::MAX)
        });
    Some((payload, time))
}

/// Reads the first menu of the stream `pid` of a clip (`.m2ts`); `None` if
/// the start of the clip holds none.
#[must_use]
pub fn read_menu(clip: &dyn ByteSource, pid: u16) -> Option<Menu> {
    let mut collector = Collector::default();
    let mut packet: Vec<u8> = Vec::new();
    let mut buf = vec![0u8; CHUNK];
    let end = clip.size().min(READ_LIMIT);
    let mut at = 0u64;
    let take = |packet: &mut Vec<u8>, collector: &mut Collector| {
        if let Some((payload, time)) = pes(packet) {
            collector.feed(payload, time);
        }
        packet.clear();
    };
    while at < end {
        let n = usize::try_from(end - at).unwrap_or(CHUNK).min(CHUNK);
        clip.read_exact_at(at, &mut buf[..n]).ok()?;
        at += n as u64;
        for ts in buf[..n].as_chunks::<192>().0.iter().map(|p| &p[4..]) {
            if ts[0] != 0x47 {
                return None;
            }
            if u16::from_be_bytes([ts[1] & 0x1F, ts[2]]) != pid || ts[3] & 0x10 == 0 {
                continue;
            }
            let start = match ts[3] & 0x20 {
                0 => 4,
                _ => 5 + usize::from(ts[4]),
            };
            let Some(payload) = ts.get(start..) else {
                continue;
            };
            if ts[1] & 0x40 != 0 {
                take(&mut packet, &mut collector);
            }
            packet.extend_from_slice(payload);
            // A packet that says its length is ready before the next one.
            let len = packet
                .get(4..6)
                .map_or(0, |l| usize::from(u16::from_be_bytes([l[0], l[1]])));
            if len > 0 && packet.len() >= 6 + len {
                packet.truncate(6 + len);
                take(&mut packet, &mut collector);
            }
            if collector.done {
                return Some(collector.menu);
            }
        }
    }
    take(&mut packet, &mut collector);
    collector.done.then_some(collector.menu)
}

#[cfg(test)]
mod tests {
    use super::super::fixture as f;
    use super::*;

    #[derive(Debug)]
    struct Bytes(Vec<u8>);

    impl ByteSource for Bytes {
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

    fn sample() -> f::Menu {
        f::Menu {
            width: 1280,
            height: 720,
            pages: vec![f::Page {
                id: 0,
                buttons: vec![
                    f::Button::new(1, (100, 200), 1, vec![f::cmd::play(800)]),
                    f::Button::new(2, (100, 300), 4, vec![]),
                ],
                ..f::Page::default()
            }],
            // Wider than one segment of a picture can hold.
            pictures: (1..=6).map(|id| (id, 300, 40, id as u8)).collect(),
            colors: vec![(1, [235, 128, 128, 255]), (2, [16, 128, 128, 128])],
        }
    }

    #[test]
    fn a_menu_is_read_from_a_clip() {
        let clip = f::with_menu(&f::padding(50), 0x1400, 27_000_000 + 45_000, &sample());
        let menu = read_menu(&Bytes(clip.clone()), 0x1400).unwrap();
        assert_eq!((menu.width, menu.height), (1280, 720));
        assert!(!menu.popup);
        assert_eq!(menu.appears, 27_045_000);
        assert_eq!(menu.pages.len(), 1);
        let buttons: Vec<_> = menu.pages[0].groups.iter().map(|g| &g.buttons[0]).collect();
        assert_eq!((buttons[0].x, buttons[0].y), (100, 200));
        assert_eq!(*buttons[0].commands, [f::cmd::play(800)]);
        assert_eq!(buttons[1].normal.at(0), Some(4));
        assert_eq!(buttons[1].selected.at(0), Some(5));
        assert_eq!(menu.objects.len(), 6);
        let picture = menu.objects[&1].rgba(&menu.palettes[&0]);
        assert_eq!(picture.len(), 300 * 40 * 4);
        assert_eq!(picture[..4], [255, 255, 255, 255]);
        assert_eq!(picture[picture.len() - 4..], [255, 255, 255, 255]);
        assert_eq!(
            menu.objects[&2].rgba(&menu.palettes[&0])[..4],
            [0, 0, 0, 128]
        );
        // Another stream, no menu; and a clip that is cut short.
        assert!(read_menu(&Bytes(clip.clone()), 0x1401).is_none());
        for n in (0..clip.len()).step_by(997) {
            let _ = read_menu(&Bytes(clip[..n].to_vec()), 0x1400);
        }
    }

    #[test]
    fn broken_bytes_are_survived() {
        let clip = f::with_menu(&[], 0x1400, 0, &sample());
        let mut seed = 7u32;
        for _ in 0..400 {
            let mut bad = clip.clone();
            for _ in 0..8 {
                seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
                let at = seed as usize % bad.len();
                if at % 192 > 7 {
                    bad[at] = (seed >> 24) as u8;
                }
            }
            if let Some(menu) = read_menu(&Bytes(bad), 0x1400) {
                let colors = palette(&[]);
                for o in menu.objects.values() {
                    let _ = o.rgba(menu.palettes.get(&0).unwrap_or(&colors));
                }
            }
        }
    }

    #[test]
    fn frames_run_forward_back_and_again() {
        let frames = |first, last, repeat| Frames {
            first,
            last,
            repeat,
        };
        assert_eq!(frames(NONE, NONE, false).at(0), None);
        assert_eq!(frames(3, NONE, false).at(9), Some(3));
        assert_eq!(frames(3, 5, false).at(9), Some(5));
        assert_eq!(frames(3, 5, true).at(4), Some(4));
        assert_eq!(frames(5, 3, true).at(1), Some(4));
    }
}
