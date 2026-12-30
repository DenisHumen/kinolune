// SPDX-License-Identifier: MPL-2.0
//! The menu of a Blu-ray (PLAY-018, ADR-0140): HDMV menus, made of buttons
//! over a clip and of commands. [`DiscMenu`] runs the disc's program and
//! says what to play and draw; the player plays the clips, draws the
//! pictures over them and passes keys and time back.
//!
//! - What comes before the menu (warnings, logos, trailers) is skipped: the
//!   menu opens at once.
//! - A playlist with buttons of its own is a menu; any other longer than
//!   [`EXTRA_MIN_MS`](super::EXTRA_MIN_MS) or the main film is a title: the
//!   usual player plays it. Pop-up menus over a film are not shown: the
//!   player has its own.
//! - Menus of Java programs (BD-J) are not opened (PLAY-019), and neither
//!   are those of protected discs.

pub mod fixture;
pub mod graphics;
pub mod program;

use std::sync::Arc;

use pa_vfs::{Vfs, VfsPath};

use self::graphics::{Button, Effect, Menu, NONE, Page, Palette};
use self::program::{
    Entry, Event, From, Index, Languages, MAX_PROGRAM_BYTES, Object, Vm, parse_index,
    parse_objects, psr,
};
use super::{BluRay, DiscTitle, EXTRA_MIN_MS, children, ticks_ms};
use crate::mpls::{Playlist, StreamKind};

/// Playlists passed over before a menu, and commands of buttons run in a
/// row, before the disc counts as one without a menu.
const MAX_SKIPPED: u32 = 64;
/// Menus kept in memory.
const KEPT: usize = 4;
/// A pressed button is seen at least this long.
const PRESSED_MS: u64 = 120;

/// What to do when a clip ends.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AtEnd {
    /// Call [`DiscMenu::ended`].
    GoOn,
    /// Keep the last picture this many seconds, then the same.
    Hold(u16),
    /// Keep the last picture.
    Stay,
}

/// A clip of the menu.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Clip {
    pub title: DiscTitle,
    pub start_ms: u64,
    pub at_end: AtEnd,
    /// Has buttons; else a clip between them that the viewer may skip.
    pub menu: bool,
    /// The clip that just ended plays again: from its start, without
    /// opening it anew.
    pub again: bool,
}

/// A title chosen in the menu.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Choice {
    pub title: DiscTitle,
    pub start_ms: u64,
    /// The film of the disc (or another cut of it), not an extra.
    pub film: bool,
    /// The sound the viewer chose in the menu: a stream id.
    pub audio: Option<u16>,
    /// The subtitles chosen there; `Some(None)`: none.
    pub subtitle: Option<Option<u16>>,
    /// Counted from 0.
    pub angle: usize,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Step {
    /// Go on as before.
    Stay,
    Play(Clip),
    /// Another place of the clip that plays.
    Seek(u64),
    Title(Choice),
    /// Nothing more comes from the menu.
    Finished,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Key {
    Up,
    Down,
    Left,
    Right,
    Enter,
}

/// A picture on the screen.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Piece {
    /// For [`DiscMenu::image`]; the same picture keeps its number.
    pub image: u64,
    pub x: u16,
    pub y: u16,
    pub width: u16,
    pub height: u16,
}

/// The buttons drawn over the clip, in the pixels of `width` × `height`.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Picture {
    pub width: u16,
    pub height: u16,
    pub pieces: Vec<Piece>,
}

/// An animation between pages.
#[derive(Debug)]
struct Running {
    steps: Vec<Effect>,
    at: usize,
    until: u64,
    /// The page (and button) to go to after the leaving effects.
    next: Option<(usize, Option<u16>)>,
}

/// The menu on the screen.
#[derive(Debug)]
struct Screen {
    number: u64,
    menu: Arc<Menu>,
    appears_ms: u64,
    visible: bool,
    page: usize,
    /// The button shown of each group.
    enabled: Vec<u16>,
    selected: u16,
    /// When the pictures of the buttons began to move.
    since: u64,
    pressed: Option<(u16, u64)>,
    /// The selected button ran by itself already.
    ran: bool,
    running: Option<Running>,
}

impl Screen {
    fn page(&self) -> &Page {
        &self.menu.pages[self.page]
    }

    fn button(&self, id: u16) -> Option<&Button> {
        if id == NONE || !self.enabled.contains(&id) {
            return None;
        }
        self.page()
            .groups
            .iter()
            .flat_map(|g| &g.buttons)
            .find(|b| b.id == id)
    }

    fn first_enabled(&self) -> u16 {
        self.enabled
            .iter()
            .copied()
            .find(|id| *id != NONE)
            .unwrap_or(NONE)
    }

    fn select(&mut self, id: u16, clock: u64) {
        if self.selected != id {
            self.selected = id;
            self.since = clock;
        }
        self.ran = false;
    }

    fn enter(&mut self, page: usize, button: Option<u16>, effects: bool, clock: u64) {
        self.page = page;
        self.enabled = self.page().groups.iter().map(|g| g.default).collect();
        self.pressed = None;
        self.ran = false;
        self.since = clock;
        let wanted = [button.unwrap_or(NONE), self.page().default_selected];
        self.selected = wanted
            .into_iter()
            .find(|id| self.button(*id).is_some())
            .unwrap_or_else(|| self.first_enabled());
        let steps = self.page().enter.clone();
        self.running = (effects && !steps.is_empty()).then(|| Running {
            until: clock + steps[0].ms,
            steps,
            at: 0,
            next: None,
        });
    }

    /// Goes to another page, after the leaving effects of this one.
    fn leave(&mut self, page: usize, button: Option<u16>, effects: bool, clock: u64) {
        let steps = self.page().leave.clone();
        if effects && !steps.is_empty() {
            self.pressed = None;
            self.running = Some(Running {
                until: clock + steps[0].ms,
                steps,
                at: 0,
                next: Some((page, button)),
            });
        } else {
            self.enter(page, button, effects, clock);
        }
    }

    /// Moves the animation of the page on; true while it runs.
    fn animate(&mut self, clock: u64) -> bool {
        while let Some(r) = &mut self.running {
            if clock < r.until {
                return true;
            }
            r.at += 1;
            if let Some(step) = r.steps.get(r.at) {
                r.until += step.ms;
                continue;
            }
            let next = r.next.take();
            self.running = None;
            self.since = clock;
            if let Some((page, button)) = next {
                self.enter(page, button, true, clock);
            }
        }
        false
    }

    /// Number of the picture of an animation at `clock`.
    fn frame(&self, clock: u64) -> u64 {
        let step = self.menu.frame_us * u64::from(self.page().frame_rate);
        clock
            .saturating_sub(self.since)
            .saturating_mul(1000)
            .checked_div(step)
            .unwrap_or(0)
    }

    fn piece(&self, palette: u8, object: u16, x: u16, y: u16) -> Option<Piece> {
        let o = self.menu.objects.get(&object)?;
        Some(Piece {
            image: self.number << 24 | u64::from(palette) << 16 | u64::from(object),
            x,
            y,
            width: o.width,
            height: o.height,
        })
    }

    fn picture(&self, clock: u64) -> Picture {
        let mut out = Picture {
            width: self.menu.width,
            height: self.menu.height,
            pieces: Vec::new(),
        };
        if !self.visible {
            return out;
        }
        if let Some(r) = &self.running {
            let step = &r.steps[r.at];
            out.pieces = step
                .objects
                .iter()
                .filter_map(|p| self.piece(step.palette, p.object, p.x, p.y))
                .collect();
            return out;
        }
        let frame = self.frame(clock);
        let palette = self.page().palette;
        out.pieces = self
            .enabled
            .iter()
            .filter_map(|id| {
                let b = self.button(*id)?;
                let frames = match self.pressed {
                    Some((pressed, _)) if pressed == b.id && !b.activated.is_empty() => {
                        &b.activated
                    }
                    _ if self.selected == b.id => &b.selected,
                    _ => &b.normal,
                };
                self.piece(palette, frames.at(frame)?, b.x, b.y)
            })
            .collect();
        out
    }

    /// The button under a point.
    fn hit(&self, x: u16, y: u16) -> Option<u16> {
        self.enabled.iter().rev().copied().find(|id| {
            self.button(*id).is_some_and(|b| {
                [&b.selected, &b.normal, &b.activated].iter().any(|f| {
                    f.at(0)
                        .and_then(|o| self.menu.objects.get(&o))
                        .is_some_and(|o| {
                            (b.x..b.x.saturating_add(o.width)).contains(&x)
                                && (b.y..b.y.saturating_add(o.height)).contains(&y)
                        })
                })
            })
        })
    }
}

/// The program of a disc whose top menu can run here.
fn program_of(index: &[u8], objects: &[u8]) -> Option<(Index, Vec<Object>)> {
    let (index, objects) = (parse_index(index)?, parse_objects(objects)?);
    match index.top_menu {
        Entry::Object(id) if usize::from(id) < objects.len() => Some((index, objects)),
        _ => None,
    }
}

/// Whether [`DiscMenu`] can show a menu of this disc: it has a top menu
/// that is not a Java program.
pub(super) fn has_menu(vfs: &dyn Vfs, disc: &BluRay) -> bool {
    let file = |name: &str| disc.navigation(vfs, name, MAX_PROGRAM_BYTES);
    file("index.bdmv")
        .zip(file("MovieObject.bdmv"))
        .is_some_and(|(index, objects)| program_of(&index, &objects).is_some())
}

/// The menu of a disc, from its start to the title the viewer chose.
#[derive(Debug)]
pub struct DiscMenu {
    vfs: Arc<dyn Vfs>,
    disc: BluRay,
    /// The main film and its length.
    film: Option<(String, u64)>,
    language: String,
    vm: Vm,
    /// The playlist that plays and what comes at its end.
    playing: Option<(u32, AtEnd)>,
    /// The last clip of the menu: played again it keeps its buttons.
    last: Option<u32>,
    screen: Option<Screen>,
    screens: u64,
    kept: Vec<(u32, Arc<Menu>, u64)>,
    clock: u64,
    skipping: bool,
}

impl DiscMenu {
    /// The menu of the disc folder `root` (holding `BDMV`); `None`: the disc
    /// has none that can be shown here.
    #[must_use]
    pub fn open(vfs: Arc<dyn Vfs>, root: &VfsPath, languages: &Languages) -> Option<Self> {
        let top = children(vfs.as_ref(), root);
        if top.contains_key("AACS") || top.contains_key("BDSVM") {
            return None;
        }
        let disc = BluRay::open(vfs.as_ref(), root)?;
        let file = |name: &str| disc.navigation(vfs.as_ref(), name, MAX_PROGRAM_BYTES);
        let (index, objects) = program_of(&file("index.bdmv")?, &file("MovieObject.bdmv")?)?;
        Some(Self {
            film: disc.main(vfs.as_ref()),
            vm: Vm::new(index, objects, languages),
            language: languages.menu.clone(),
            vfs,
            disc,
            playing: None,
            last: None,
            screen: None,
            screens: 0,
            kept: Vec::new(),
            clock: 0,
            skipping: false,
        })
    }

    /// Starts the disc and goes to its menu; [`Step::Finished`]: there is
    /// none, the film should play.
    pub fn start(&mut self) -> Step {
        self.skipping = true;
        if self.vm.first_play() {
            let step = self.go();
            if step != Step::Finished {
                return step;
            }
        }
        self.top()
    }

    /// The top menu, called while a title plays at `position_ms`.
    pub fn top_menu(&mut self, position_ms: u64) -> Step {
        self.vm.at(position_ms);
        self.top()
    }

    fn top(&mut self) -> Step {
        self.playing = None;
        self.skipping = true;
        if self.vm.top_menu() {
            self.go()
        } else {
            Step::Finished
        }
    }

    /// The clip or the title ended.
    pub fn ended(&mut self) -> Step {
        match self.playing {
            None | Some((_, AtEnd::Stay)) => Step::Stay,
            Some(_) => {
                self.playing = None;
                self.vm.ended();
                self.go()
            }
        }
    }

    /// Time goes on: `clock_ms` always, `position_ms` with the clip.
    pub fn tick(&mut self, clock_ms: u64, position_ms: u64) -> Step {
        self.clock = clock_ms.max(self.clock);
        self.vm.at(position_ms);
        let clock = self.clock;
        let Some(s) = &mut self.screen else {
            return Step::Stay;
        };
        if !s.visible {
            if position_ms < s.appears_ms {
                return Step::Stay;
            }
            s.visible = true;
            s.enter(0, None, true, clock);
            self.remember();
        }
        self.settle()
    }

    pub fn press(&mut self, key: Key) -> Step {
        let clock = self.clock;
        let Some(s) = self.active() else {
            return Step::Stay;
        };
        let Some(button) = s.button(s.selected) else {
            // Nothing is selected: any key selects.
            let first = s.first_enabled();
            s.select(first, clock);
            return self.settle();
        };
        let to = match key {
            Key::Up => button.around[0],
            Key::Down => button.around[1],
            Key::Left => button.around[2],
            Key::Right => button.around[3],
            Key::Enter => {
                self.push();
                return self.settle();
            }
        };
        if to != s.selected && s.button(to).is_some() {
            s.select(to, clock);
        }
        self.settle()
    }

    /// The pointer is at `x`, `y` of the picture; `click`: it was pressed.
    pub fn point(&mut self, x: u16, y: u16, click: bool) -> Step {
        let clock = self.clock;
        let Some(s) = self.active() else {
            return Step::Stay;
        };
        let Some(id) = s.hit(x, y) else {
            return Step::Stay;
        };
        if id != s.selected {
            s.select(id, clock);
        }
        if click {
            self.push();
        }
        self.settle()
    }

    /// What is drawn over the clip now.
    #[must_use]
    pub fn picture(&self) -> Picture {
        self.screen
            .as_ref()
            .map(|s| s.picture(self.clock))
            .unwrap_or_default()
    }

    /// The pixels of a [`Piece`]: RGBA, not premultiplied.
    #[must_use]
    pub fn image(&self, image: u64) -> Option<Vec<u8>> {
        let s = self.screen.as_ref().filter(|s| s.number == image >> 24)?;
        let object = s.menu.objects.get(&((image & 0xFFFF) as u16))?;
        let palette: &Palette = s.menu.palettes.get(&((image >> 16 & 0xFF) as u8))?;
        Some(object.rgba(palette))
    }

    /// The screen, if it takes keys now.
    fn active(&mut self) -> Option<&mut Screen> {
        self.screen
            .as_mut()
            .filter(|s| s.visible && s.running.is_none() && s.pressed.is_none())
    }

    /// The registers of the menu say what is selected.
    fn remember(&mut self) {
        if let Some(s) = &self.screen {
            self.vm.status[psr::BUTTON] = u32::from(s.selected);
            self.vm.status[psr::PAGE] = u32::from(s.page().id);
        }
    }

    /// Presses the selected button: it is seen pressed, then it runs.
    fn push(&mut self) {
        let clock = self.clock;
        let Some(s) = self.active() else { return };
        let Some(b) = s.button(s.selected) else {
            return;
        };
        let len = u64::from(b.activated.len());
        let frame = s.menu.frame_us * u64::from(s.page().frame_rate) / 1000;
        let shown = len.saturating_sub(1) * frame;
        let shown = match (b.auto, len) {
            (_, 0) => 0,
            (true, _) => shown,
            (false, _) => shown.max(PRESSED_MS),
        };
        s.pressed = Some((s.selected, clock + shown));
        s.ran = true;
        s.since = clock;
    }

    /// Runs what is due: effects, a pressed button, one that runs by itself.
    fn settle(&mut self) -> Step {
        for _ in 0..MAX_SKIPPED {
            let clock = self.clock;
            self.remember();
            let Some(s) = self.screen.as_mut().filter(|s| s.visible) else {
                return Step::Stay;
            };
            if s.animate(clock) {
                return Step::Stay;
            }
            if let Some((id, until)) = s.pressed {
                if clock < until {
                    return Step::Stay;
                }
                let commands = s.button(id).map(|b| Arc::clone(&b.commands));
                s.pressed = None;
                s.since = clock;
                self.remember();
                if let Some(commands) = commands {
                    self.vm.press(commands);
                    let step = self.go();
                    if step != Step::Stay {
                        return step;
                    }
                }
                continue;
            }
            if s.ran || !s.button(s.selected).is_some_and(|b| b.auto) {
                return Step::Stay;
            }
            self.push();
        }
        Step::Stay
    }

    /// Runs the program until it plays something or waits.
    fn go(&mut self) -> Step {
        let clock = self.clock;
        let mut out = Step::Stay;
        let mut skipped = 0;
        loop {
            match self.vm.run() {
                Event::Play(id, from) => {
                    skipped += 1;
                    if skipped > MAX_SKIPPED {
                        return self.finish();
                    }
                    if let Some(step) = self.play(id, from) {
                        return step;
                    }
                }
                Event::Seek(from) => {
                    if let Some((id, _)) = self.playing
                        && let Some(pl) = self.playlist(id)
                    {
                        out = Step::Seek(start_of(&pl, from));
                    }
                }
                Event::Stop => {
                    self.playing = None;
                    self.vm.ended();
                }
                Event::Page {
                    page,
                    button,
                    effects,
                } => {
                    if let Some(s) = &mut self.screen {
                        let page = page.map_or(Some(s.page), |id| {
                            s.menu.pages.iter().position(|p| p.id == id)
                        });
                        match page {
                            Some(p) if p != s.page => s.leave(p, button, effects, clock),
                            Some(_) => {
                                if let Some(id) = button.filter(|id| s.button(*id).is_some()) {
                                    s.select(id, clock);
                                }
                            }
                            None => {}
                        }
                    }
                }
                Event::Enable(id) => {
                    if let Some(s) = &mut self.screen
                        && let Some(g) = group_of(s.page(), id)
                    {
                        let before = std::mem::replace(&mut s.enabled[g], id);
                        if before != id && (s.selected == before || s.selected == NONE) {
                            s.select(id, clock);
                        }
                    }
                }
                Event::Disable(id) => {
                    if let Some(s) = &mut self.screen
                        && let Some(g) = group_of(s.page(), id)
                        && s.enabled[g] == id
                    {
                        s.enabled[g] = NONE;
                        if s.selected == id {
                            let first = s.first_enabled();
                            s.select(first, clock);
                        }
                    }
                }
                Event::ButtonDone => return out,
                Event::End if self.playing.is_some() => return out,
                Event::End | Event::Unsupported => return self.finish(),
            }
        }
    }

    fn finish(&mut self) -> Step {
        self.playing = None;
        self.screen = None;
        self.last = None;
        Step::Finished
    }

    fn playlist(&self, id: u32) -> Option<Playlist> {
        self.disc.playlist(self.vfs.as_ref(), &format!("{id:05}"))
    }

    /// Plays a playlist; `None`: it is passed over.
    fn play(&mut self, id: u32, from: From) -> Option<Step> {
        let name = format!("{id:05}");
        self.playing = None;
        self.vm.started(id);
        let Some(pl) = self.playlist(id) else {
            self.vm.ended();
            return None;
        };
        let film = self.film.as_ref().is_some_and(|(f, _)| *f == name);
        let menu = if film { None } else { self.menu(id, &pl) };
        if self.skipping && menu.is_none() {
            self.vm.ended();
            return None;
        }
        self.skipping = false;
        let title = self.disc.title(self.vfs.as_ref(), &name, &pl);
        let start_ms = start_of(&pl, from);
        let ms = pl.duration_ms();
        let again = self.last == Some(id);
        if menu.is_none() && (film || ms > EXTRA_MIN_MS) {
            self.playing = Some((id, AtEnd::GoOn));
            self.screen = None;
            self.last = None;
            let nth = |n: u32, subtitles: bool| {
                let n = usize::try_from(n).ok()?.checked_sub(1)?;
                let wanted = |k: StreamKind| match k {
                    StreamKind::Audio => !subtitles,
                    StreamKind::Subtitle | StreamKind::TextSubtitle => subtitles,
                    StreamKind::Video => false,
                };
                pl.streams
                    .iter()
                    .filter(|s| wanted(s.kind))
                    .nth(n)
                    .map(|s| s.pid)
            };
            let angle = self.vm.status[psr::ANGLE].saturating_sub(1);
            return Some(Step::Title(Choice {
                start_ms,
                film: film
                    || self
                        .film
                        .as_ref()
                        .is_some_and(|(_, main)| ms * 10 >= main * 8),
                audio: self.vm.audio().and_then(|n| nth(n, false)),
                subtitle: self.vm.subtitle().map(|n| nth(n, true)),
                angle: usize::try_from(angle)
                    .unwrap_or(0)
                    .min(title.angles.len().saturating_sub(1)),
                title,
            }));
        }
        let last_item = pl.items.len() - 1;
        let at_end = match pl.stills.iter().find(|s| usize::from(s.item) == last_item) {
            Some(s) => s.seconds.map_or(AtEnd::Stay, AtEnd::Hold),
            None => AtEnd::GoOn,
        };
        self.playing = Some((id, at_end));
        self.last = Some(id);
        let has_menu = menu.is_some();
        if !(again && self.screen.is_some()) {
            self.screen = menu.map(|(menu, appears_ms)| {
                self.screens += 1;
                Screen {
                    number: self.screens,
                    menu,
                    appears_ms,
                    visible: false,
                    page: 0,
                    enabled: Vec::new(),
                    selected: NONE,
                    since: self.clock,
                    pressed: None,
                    ran: false,
                    running: None,
                }
            });
        }
        Some(Step::Play(Clip {
            title,
            start_ms,
            at_end,
            menu: has_menu,
            again,
        }))
    }

    /// The buttons of a playlist and when they appear.
    fn menu(&mut self, id: u32, pl: &Playlist) -> Option<(Arc<Menu>, u64)> {
        if let Some((_, menu, at)) = self.kept.iter().find(|(k, ..)| *k == id) {
            return Some((Arc::clone(menu), *at));
        }
        let set = usize::try_from(self.vm.status[psr::MENU_STREAM])
            .ok()
            .and_then(|n| n.checked_sub(1));
        let stream = pl
            .menus
            .iter()
            .find(|m| !m.lang.is_empty() && m.lang == self.language)
            .or_else(|| pl.menus.get(set?))
            .or_else(|| pl.menus.first())?;
        let first = pl.items.first()?;
        let clip = stream.clip.as_deref().unwrap_or(&first.clip_id);
        let (path, _) = self.disc.clip(clip)?;
        let file = self.vfs.open(path).ok()?;
        let menu = graphics::read_menu(file.as_ref(), stream.pid)?;
        if menu.popup || !menu.pages.iter().any(|p| !p.groups.is_empty()) {
            return None;
        }
        let at = match stream.clip {
            None => ticks_ms(menu.appears.saturating_sub(first.in_time)),
            Some(_) => 0,
        };
        // One that would come after the clip ends is there from its start.
        let at = if at < pl.duration_ms() { at } else { 0 };
        let menu = Arc::new(menu);
        if self.kept.len() >= KEPT {
            self.kept.remove(0);
        }
        self.kept.push((id, Arc::clone(&menu), at));
        Some((menu, at))
    }
}

fn group_of(page: &Page, button: u16) -> Option<usize> {
    page.groups
        .iter()
        .position(|g| g.buttons.iter().any(|b| b.id == button))
}

/// Where `from` is on the timeline of the playlist, in milliseconds.
fn start_of(pl: &Playlist, from: From) -> u64 {
    let item_start = |n: usize| -> u64 {
        pl.items
            .iter()
            .take(n)
            .map(crate::mpls::PlayItem::duration_ms)
            .sum()
    };
    let at = match from {
        From::Start => 0,
        From::Time(ms) => ms,
        From::Item(n) => item_start(usize::try_from(n).unwrap_or(usize::MAX)),
        From::Mark(n) => usize::try_from(n)
            .ok()
            .and_then(|n| pl.marks.get(n))
            .and_then(|m| {
                let n = usize::from(m.item);
                let item = pl.items.get(n)?;
                Some(item_start(n) + ticks_ms(m.time.saturating_sub(item.in_time)))
            })
            .unwrap_or(0),
    };
    if at < pl.duration_ms() { at } else { 0 }
}

#[cfg(test)]
mod tests;
