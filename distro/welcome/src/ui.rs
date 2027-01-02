// SPDX-License-Identifier: MPL-2.0
//! The window. At the left what to do, at the right the glass moon of the start screen: the same
//! layout as the first steps in the web control. Every control is drawn here and named for the
//! screen reader (AccessKit); the page heading takes the focus, so that it is read first.

use std::process::Command;
use std::sync::mpsc::{Receiver, channel};

use egui::accesskit::Live;
use egui::{
    Align, Align2, Color32, CornerRadius, Event, FontDefinitions, FontId, Frame, Id, Image, Key,
    Layout, Margin, Pos2, Rect, Response, RichText, Role, ScrollArea, Sense, Shape, Stroke,
    StrokeKind, Ui, UiBuilder, ViewportCommand, WidgetInfo, pos2, vec2,
};

use crate::backend::Worker;
use crate::catalogue::{Program, Purpose};
use crate::look::{Palette, Wishes, medium, text, title};
use crate::model::{Act, JobState, Model, Page};
use crate::moon::{FULL, Moon, REST};
use crate::text::Text;

static ICONS: &[(&str, &[u8])] = include!(concat!(env!("OUT_DIR"), "/icons.rs"));

const ISSUES: &str = "https://github.com/DenisHumen/kinolune/issues";
const SOURCE: &str = "https://github.com/DenisHumen/kinolune";

const BUTTON: f32 = 44.0;
/// Narrower than this the moon makes room for the words.
const WIDE: f32 = 960.0;

pub fn icon_exists(name: &str) -> bool {
    ICONS.iter().any(|(n, _)| *n == name)
}

#[derive(Clone, Copy, PartialEq)]
enum Kind {
    Main,
    Quiet,
}

pub struct Window {
    pub model: Model,
    words: Text,
    colours: Palette,
    still: bool,
    moon: Moon,
    /// Picture of the moon that is shown now.
    light: f32,
    worker: Option<Worker>,
    /// The page whose heading has had the focus.
    announced: Option<Page>,
    /// An address that could not be opened.
    unopened: Option<String>,
    opening: Option<Receiver<String>>,
}

impl Window {
    pub fn new(
        ctx: &egui::Context,
        fonts: FontDefinitions,
        model: Model,
        words: Text,
        wishes: Wishes,
        moon: Moon,
        worker: Option<Worker>,
    ) -> Self {
        egui_extras::install_image_loaders(ctx);
        ctx.set_fonts(fonts);
        ctx.set_zoom_factor(wishes.scale);
        ctx.set_theme(if wishes.light {
            egui::Theme::Light
        } else {
            egui::Theme::Dark
        });
        let colours = if wishes.light {
            Palette::LIGHT
        } else {
            Palette::DARK
        };
        Self {
            model,
            words,
            colours,
            still: wishes.still,
            moon,
            light: if wishes.still { REST } else { 0.0 },
            worker,
            announced: None,
            unopened: None,
            opening: None,
        }
    }

    fn act(&mut self, ctx: &egui::Context, act: Act) {
        match act {
            Act::Nothing => {}
            Act::Install(ids) => {
                if let Some(worker) = &self.worker {
                    worker.install(ids);
                }
            }
            Act::Close => ctx.send_viewport_cmd(ViewportCommand::Close),
        }
    }

    pub fn show(&mut self, ui: &mut Ui) {
        let ctx = ui.ctx().clone();
        while let Some(event) = self.worker.as_ref().and_then(Worker::event) {
            self.model.event(event);
        }
        if let Some(address) = self.opening.as_ref().and_then(|o| o.try_recv().ok()) {
            self.unopened = Some(address);
        }
        // `finish` has already been written down; any other way to close is not a "no".
        if ctx.input(|i| i.viewport().close_requested()) && !self.model.may_close() {
            ctx.send_viewport_cmd(ViewportCommand::CancelClose);
        }

        let all = ui.max_rect();
        ui.painter().rect_filled(all, 0, self.colours.base);
        let wide = all.width() >= WIDE;
        let pane = if wide {
            (all.width() * 0.36).min(440.0)
        } else {
            0.0
        };
        let split = all.right() - pane;

        let margin = if wide { 48.0 } else { 24.0 };
        let left = Rect::from_min_max(
            all.min + vec2(margin, 28.0),
            pos2(split - margin, all.bottom() - 28.0),
        );
        self.header(ui, left);
        let foot = left.bottom() - BUTTON;
        let body = Rect::from_min_max(
            left.min + vec2(0.0, 24.0 + 32.0),
            pos2(left.right(), foot - 24.0),
        );
        let mut inner = ui.new_child(
            UiBuilder::new()
                .max_rect(body)
                .layout(Layout::top_down(Align::Min)),
        );
        inner.set_clip_rect(body.expand(6.0));
        inner.spacing_mut().item_spacing = vec2(0.0, 0.0);
        self.body(&mut inner, body, wide);
        self.footer(ui, Rect::from_min_max(pos2(left.left(), foot), left.max));
        if wide {
            self.pane(ui, Rect::from_min_max(pos2(split, all.top()), all.max));
        }
        if self.model.asks_stop {
            self.stop_question(ui);
        }
        self.keys(&ctx);
    }

    fn keys(&mut self, ctx: &egui::Context) {
        if self.model.asks_stop {
            return;
        }
        let pressed = |key| {
            ctx.input(|i| {
                i.events
                    .iter()
                    .any(|e| matches!(e, Event::Key { key: k, pressed: true, repeat: false, .. } if *k == key))
            })
        };
        // Enter on a page whose heading still has the focus is its main button.
        if self.announced == Some(self.model.page)
            && ctx.memory(|m| m.focused()) == Some(heading_id(self.model.page))
            && pressed(Key::Enter)
        {
            let act = self.model.go_on();
            self.act(ctx, act);
        }
        if pressed(Key::Escape) {
            self.model.back();
        }
    }

    // ---- parts of the window ----

    fn header(&self, ui: &Ui, area: Rect) {
        let c = self.colours;
        ui.painter().text(
            area.min,
            Align2::LEFT_TOP,
            "Kinolune OS",
            medium(15.0),
            c.ink,
        );
        if let Some((n, m)) = self.model.step() {
            let step = self
                .words
                .with("step", &[("n", &n.to_string()), ("m", &m.to_string())]);
            ui.painter().text(
                area.right_top(),
                Align2::RIGHT_TOP,
                step,
                text(15.0),
                c.ink_2,
            );
        }
    }

    fn body(&mut self, ui: &mut Ui, area: Rect, wide: bool) {
        match self.model.page {
            Page::Welcome => self.welcome(ui, area),
            Page::Resume => {
                let names = self
                    .words
                    .with("resume.text", &[("names", &self.model.pending_names())]);
                self.middle(ui, area, 120.0);
                self.heading(ui, "resume.title");
                self.lead(ui, &names);
            }
            Page::Purpose => self.purpose(ui),
            Page::Programs => self.programs(ui),
            Page::NoSource => {
                self.middle(ui, area, 190.0);
                self.heading(ui, "nosource.title");
                self.lead(ui, self.words.get("nosource.text"));
                ui.add_space(16.0);
                self.lead(ui, self.words.get("nosource.later"));
            }
            Page::Install => self.install(ui, wide),
            Page::Done => self.done(ui, area),
        }
    }

    fn footer(&mut self, ui: &mut Ui, area: Rect) {
        let w = &self.words;
        let (mut quiet, mut second, mut main) = (None, None, None);
        match self.model.page {
            Page::Welcome => {
                quiet = Some(w.get("welcome.skip").to_owned());
                main = Some(w.get("next").to_owned());
            }
            Page::Resume => {
                quiet = Some(w.get("resume.skip").to_owned());
                main = Some(w.get("next").to_owned());
            }
            Page::Purpose => {
                quiet = Some(w.get("back").to_owned());
                main = Some(w.get("next").to_owned());
            }
            Page::Programs => {
                quiet = Some(w.get("back").to_owned());
                second = Some(w.get("programs.without").to_owned());
                main = Some(match self.model.chosen().len() {
                    0 => w.get("programs.install.zero").to_owned(),
                    n => w.count("programs.install", n),
                });
            }
            Page::NoSource => {
                quiet = Some(w.get("back").to_owned());
                main = Some(w.get("finish").to_owned());
            }
            Page::Install => quiet = Some(w.get("install.stop").to_owned()),
            Page::Done => {
                if self.model.failed().next().is_some() {
                    second = Some(w.get("done.retry").to_owned());
                }
                main = Some(w.get("finish").to_owned());
            }
        }
        let ctx = ui.ctx().clone();
        let width = |words: &str| {
            ui.painter()
                .layout_no_wrap(words.to_owned(), medium(15.0), Color32::WHITE)
                .size()
                .x
        };
        let main_width = main.as_deref().map_or(0.0, |m| width(m) + 44.0);
        let second_width = second.as_deref().map_or(0.0, |s| width(s) + 32.0);
        let page = self.model.page;

        if let Some(words) = quiet {
            // The words stand on the line of the text above, the button around them is wider.
            let rect = Rect::from_min_size(
                area.min - vec2(16.0, 0.0),
                vec2(width(&words) + 32.0, BUTTON),
            );
            if self.button(ui, rect, &words, Kind::Quiet, true).clicked() {
                match page {
                    Page::Welcome | Page::Resume => {
                        let act = self.model.finish();
                        self.act(&ctx, act);
                    }
                    Page::Install => {
                        self.model.may_close();
                    }
                    _ => self.model.back(),
                }
            }
        }
        if let Some(words) = second {
            let right = area.right() - main_width - 8.0;
            let rect = Rect::from_min_max(
                pos2(right - second_width, area.top()),
                pos2(right, area.bottom()),
            );
            if self.button(ui, rect, &words, Kind::Quiet, true).clicked() {
                let act = if page == Page::Done {
                    self.model.retry()
                } else {
                    self.model.finish()
                };
                self.act(&ctx, act);
            }
        }
        if let Some(words) = main {
            let rect = Rect::from_min_max(pos2(area.right() - main_width, area.top()), area.max);
            if self
                .button(ui, rect, &words, Kind::Main, self.model.can_go_on())
                .clicked()
            {
                let act = self.model.go_on();
                self.act(&ctx, act);
            }
        }
    }

    /// The moon, and under it the line of the start screen while programs are being installed.
    fn pane(&mut self, ui: &mut Ui, area: Rect) {
        // The pictures are drawn on black, the colour of the start screen.
        ui.painter().rect_filled(area, 0, Color32::BLACK);
        let installing = self.model.page == Page::Install;
        let target = match self.model.page {
            Page::Install => REST + (FULL - REST) * self.model.progress(),
            Page::Done if self.model.failed().next().is_none() => FULL,
            Page::Done => REST + (FULL - REST) * 0.6,
            _ => REST,
        };
        if self.still {
            self.light = target;
        } else if (target - self.light).abs() > 0.02 {
            let dt = ui.input(|i| i.stable_dt).min(0.1);
            self.light += (target - self.light) * (1.0 - (-2.2 * dt).exp());
            ui.ctx().request_repaint();
        }
        let side = (area.width() - 72.0).min(340.0);
        let centre = area.center() - vec2(0.0, 28.0);
        self.moon.paint(
            ui,
            Rect::from_center_size(centre, vec2(side, side)),
            self.light,
        );
        if installing {
            let bar = Rect::from_center_size(
                pos2(area.center().x, centre.y + side / 2.0 + 32.0),
                vec2(240.0, 4.0),
            );
            line(ui, bar, self.model.progress(), Palette::DARK);
            self.total(
                ui,
                bar.center_bottom() + vec2(0.0, 20.0),
                Align2::CENTER_TOP,
                Palette::DARK.ink,
            );
        }
    }

    /// "Ready 2 of 5", read out when it changes.
    fn total(&self, ui: &Ui, at: Pos2, align: Align2, colour: Color32) {
        let (n, m) = (
            self.model.done_count().to_string(),
            self.model.jobs.len().to_string(),
        );
        let words = self.words.with("install.total", &[("n", &n), ("m", &m)]);
        let rect = ui.painter().text(at, align, &words, medium(15.0), colour);
        let response = ui.interact(rect, Id::unique("total"), Sense::hover());
        response.widget_info(|| WidgetInfo::labeled(Role::Label, true, &words));
        ui.ctx()
            .accesskit_node_builder(response.id, |node| node.set_live(Live::Polite));
    }

    // ---- pages ----

    fn welcome(&mut self, ui: &mut Ui, area: Rect) {
        self.middle(ui, area, 340.0);
        self.heading(ui, "welcome.title");
        let plain = self.model.source == Some(false);
        self.lead(
            ui,
            self.words.get(if plain {
                "welcome.text_plain"
            } else {
                "welcome.text"
            }),
        );
        ui.add_space(8.0);
        self.lead(ui, self.words.get("welcome.hint"));
        ui.add_space(40.0);
        ui.label(
            RichText::new(self.words.get("welcome.contacts"))
                .font(medium(13.0))
                .color(self.colours.ink_2),
        );
        ui.add_space(8.0);
        for (key, address) in [("welcome.issues", ISSUES), ("welcome.source", SOURCE)] {
            self.link(ui, key, address);
        }
        if let Some(address) = &self.unopened {
            ui.add_space(8.0);
            self.hint(
                ui,
                &self.words.with("link_failed", &[("url", address)]),
                self.colours.warn,
            );
        }
    }

    fn purpose(&mut self, ui: &mut Ui) {
        self.heading(ui, "purpose.title");
        self.lead(ui, self.words.get("purpose.text"));
        ui.add_space(24.0);
        ScrollArea::vertical().auto_shrink(false).show(ui, |ui| {
            // Room for the ring of the focus, which the scroll area would cut off.
            ui.add_space(4.0);
            let (gap, height) = (12.0, 92.0);
            let columns = if ui.available_width() >= 540.0 { 2 } else { 1 };
            let width = (ui.available_width() - gap * (columns - 1) as f32) / columns as f32;
            let rows = Purpose::ALL.len().div_ceil(columns);
            let (area, _) = ui.allocate_exact_size(
                vec2(ui.available_width(), (height + gap) * rows as f32),
                Sense::hover(),
            );
            for (i, purpose) in Purpose::ALL.into_iter().enumerate() {
                let at = vec2(
                    (i % columns) as f32 * (width + gap),
                    (i / columns) as f32 * (height + gap),
                );
                self.tile(
                    ui,
                    Rect::from_min_size(area.min + at, vec2(width, height)),
                    purpose,
                );
            }
        });
    }

    fn tile(&mut self, ui: &Ui, rect: Rect, purpose: Purpose) {
        let c = self.colours;
        let name = self
            .words
            .get(&format!("purpose.{}", purpose.key()))
            .to_owned();
        let about = self
            .words
            .get(&format!("purpose.{}_text", purpose.key()))
            .to_owned();
        let on = self.model.saved.purposes.contains(&purpose);
        let response = ui.interact(rect, Id::unique(("purpose", purpose.key())), Sense::click());
        response.widget_info(|| {
            WidgetInfo::selected(Role::CheckBox, true, on, format!("{name}. {about}"))
        });
        reveal(ui, &response);
        let fill = if on {
            c.selected
        } else if response.hovered() {
            c.hover
        } else {
            c.raised
        };
        ui.painter().rect_filled(rect, 16, fill);
        if on {
            ui.painter()
                .rect_stroke(rect, 16, Stroke::new(1.5, c.ink), StrokeKind::Inside);
        }
        icon(
            ui,
            purpose.icon(),
            pos2(rect.left() + 27.0, rect.center().y),
            22.0,
            c.ink,
        );
        // The name on one line, what it means on one or two.
        let room = rect.width() - 52.0 - 42.0;
        let second = if on { c.ink_on } else { c.ink_2 };
        let name = cut(ui, &name, medium(15.0), c.ink, room);
        let about = ui.painter().layout(about, text(13.0), second, room);
        let top = rect.center().y - (name.size().y + 3.0 + about.size().y) / 2.0;
        let at = pos2(rect.left() + 52.0, top);
        let below = at + vec2(0.0, name.size().y + 3.0);
        ui.painter().galley(at, name, c.ink);
        ui.painter().galley(below, about, second);
        check_box(ui, pos2(rect.right() - 24.0, rect.center().y), on, c);
        ring(ui, &response, rect, 16, c);
        if response.clicked() {
            self.model.toggle_purpose(purpose);
        }
    }

    fn programs(&mut self, ui: &mut Ui) {
        let all = self.model.saved.purposes.is_empty();
        self.heading(ui, "programs.title");
        let source = self.model.catalogue.source.title.clone();
        let key = if all {
            "programs.text_all"
        } else {
            "programs.text"
        };
        self.lead(ui, &self.words.with(key, &[("source", &source)]));
        ui.add_space(20.0);
        if !self.model.online {
            self.notice(ui);
            ui.add_space(16.0);
        }
        let programs = self.model.programs();
        ScrollArea::vertical().auto_shrink(false).show(ui, |ui| {
            let height = 64.0;
            let size = vec2(ui.available_width(), height * programs.len() as f32);
            let (area, _) = ui.allocate_exact_size(size, Sense::hover());
            ui.painter().rect_filled(area, 16, self.colours.raised);
            for (i, program) in programs.iter().enumerate() {
                let top = area.top() + height * i as f32;
                let rect = Rect::from_min_size(pos2(area.left(), top), vec2(area.width(), height));
                self.program(ui, rect, program);
                if i > 0 {
                    ui.painter().hline(
                        rect.left() + 88.0..=rect.right() - 16.0,
                        top,
                        Stroke::new(1.0, self.colours.edge),
                    );
                }
            }
        });
    }

    fn program(&mut self, ui: &Ui, rect: Rect, p: &Program) {
        let c = self.colours;
        let about = p.text(self.words.lang).to_owned();
        let present = self.model.installed.contains(&p.id);
        let on = present || self.model.ticked(p);
        let mut terms = if p.closed() {
            self.words.get("programs.closed").to_owned()
        } else {
            p.licence.clone()
        };
        if !p.verified {
            terms = format!("{terms}, {}", self.words.get("programs.community"));
        }
        let there = self.words.get("programs.installed");
        let spoken = format!(
            "{}. {about}. {}, {}",
            p.name,
            p.publisher,
            if present { there } else { &terms }
        );

        let sense = if present {
            Sense::focusable_noninteractive()
        } else {
            Sense::click()
        };
        let response = ui.interact(rect, Id::unique(("program", &p.id)), sense);
        response.widget_info(|| WidgetInfo::selected(Role::CheckBox, !present, on, &spoken));
        reveal(ui, &response);
        if response.hovered() && !present {
            ui.painter().rect_filled(rect.shrink(4.0), 12, c.hover);
        }
        let middle = rect.center().y;
        if present {
            icon(ui, "check", pos2(rect.left() + 26.0, middle), 18.0, c.ok);
        } else {
            check_box(ui, pos2(rect.left() + 26.0, middle), on, c);
        }
        icon(
            ui,
            &p.icon,
            pos2(rect.left() + 62.0, middle),
            20.0,
            if on { c.ink } else { c.ink_2 },
        );

        // At the right who makes it and on what terms, at the left what it is.
        let right = rect.right() - 16.0;
        let terms = if present { there } else { terms.as_str() };
        let side = (rect.width() * 0.42).max(140.0);
        let a = right_line(
            ui,
            pos2(right, middle - 10.0),
            &p.publisher,
            text(13.0),
            c.ink_on,
            side,
        );
        let lock = p.closed() && !present;
        let b = right_line(
            ui,
            pos2(right, middle + 10.0),
            terms,
            text(13.0),
            if present { c.ok } else { c.ink_2 },
            side,
        );
        if lock {
            icon(
                ui,
                "lock",
                pos2(right - b - 11.0, middle + 9.5),
                13.0,
                c.ink_2,
            );
        }
        let words = rect.left() + 88.0;
        let room = right - words - a.max(b + if lock { 18.0 } else { 0.0 }) - 16.0;
        one_line(
            ui,
            pos2(words, middle - 10.0),
            &p.name,
            medium(15.0),
            c.ink,
            room,
        );
        one_line(
            ui,
            pos2(words, middle + 11.0),
            &about,
            text(13.0),
            c.ink_2,
            room,
        );
        ring(ui, &response, rect.shrink(4.0), 12, c);
        if response.clicked() {
            self.model.toggle_program(&p.id);
        }
    }

    fn notice(&self, ui: &mut Ui) {
        let c = self.colours;
        let (title, words) = (
            self.words.get("offline.title"),
            self.words.get("offline.text"),
        );
        let shown = Frame::new()
            .fill(c.raised)
            .corner_radius(16)
            .inner_margin(Margin::symmetric(16, 14))
            .show(ui, |ui| {
                ui.set_width(ui.available_width());
                ui.horizontal_top(|ui| {
                    let (at, _) = ui.allocate_exact_size(vec2(22.0, 22.0), Sense::hover());
                    icon(ui, "wifi-off", at.center(), 20.0, c.warn);
                    ui.add_space(12.0);
                    ui.vertical(|ui| {
                        ui.label(
                            RichText::new(title)
                                .font(medium(15.0))
                                .color(c.ink)
                                .line_height(Some(22.0)),
                        );
                        self.hint(ui, words, c.ink_on);
                    });
                });
            });
        let id = shown.response.id;
        ui.ctx()
            .accesskit_node_builder(id, |node| node.set_live(Live::Assertive));
    }

    fn install(&mut self, ui: &mut Ui, wide: bool) {
        let c = self.colours;
        self.heading(ui, "install.title");
        self.lead(ui, self.words.get("install.text"));
        ui.add_space(20.0);
        if !wide {
            let (at, _) = ui.allocate_exact_size(vec2(ui.available_width(), 36.0), Sense::hover());
            self.total(ui, at.min, Align2::LEFT_TOP, c.ink);
            line(
                ui,
                Rect::from_min_size(at.min + vec2(0.0, 26.0), vec2(at.width(), 4.0)),
                self.model.progress(),
                c,
            );
            ui.add_space(12.0);
        }
        ScrollArea::vertical().auto_shrink(false).show(ui, |ui| {
            let height = 60.0;
            let size = vec2(ui.available_width(), height * self.model.jobs.len() as f32);
            let (area, _) = ui.allocate_exact_size(size, Sense::hover());
            ui.painter().rect_filled(area, 16, c.raised);
            for (i, job) in self.model.jobs.iter().enumerate() {
                let rect = Rect::from_min_size(
                    area.min + vec2(0.0, height * i as f32),
                    vec2(area.width(), height),
                );
                let name = self.model.name(&job.id);
                let (state, colour) = match job.state {
                    JobState::Waiting => (self.words.get("install.waiting").to_owned(), c.ink_2),
                    JobState::Offline => (self.words.get("install.offline").to_owned(), c.warn),
                    JobState::Going(part) if part < 0.01 => {
                        (self.words.get("install.preparing").to_owned(), c.ink_on)
                    }
                    JobState::Going(part) => {
                        (format!("{:.0}\u{a0}%", (part * 100.0).floor()), c.ink_on)
                    }
                    JobState::Done => (self.words.get("install.done").to_owned(), c.ok),
                    JobState::Failed(f) => (self.words.get(f.key()).to_owned(), c.bad),
                };
                let middle = rect.center().y;
                lamp(ui, pos2(rect.left() + 24.0, middle), job.state, c);
                let right = rect.right() - 16.0;
                let taken = right_line(
                    ui,
                    pos2(right, middle),
                    &state,
                    text(13.0),
                    colour,
                    rect.width() * 0.5,
                );
                let words = rect.left() + 44.0;
                let ink = if job.state == JobState::Waiting {
                    c.ink_on
                } else {
                    c.ink
                };
                one_line(
                    ui,
                    pos2(words, middle),
                    name,
                    medium(15.0),
                    ink,
                    right - taken - words - 16.0,
                );
                if let JobState::Going(part) = job.state {
                    let bar = Rect::from_min_max(
                        pos2(words, rect.bottom() - 10.0),
                        pos2(right, rect.bottom() - 6.0),
                    );
                    line(ui, bar, part, c);
                }
                if i > 0 {
                    ui.painter()
                        .hline(words..=right, rect.top(), Stroke::new(1.0, c.edge));
                }
                let response = ui.interact(
                    rect,
                    Id::unique(("job", &job.id)),
                    Sense::focusable_noninteractive(),
                );
                reveal(ui, &response);
                let part = match job.state {
                    JobState::Going(part) => Some(f64::from(part * 100.0).floor()),
                    _ => None,
                };
                response.widget_info(|| {
                    let role = if part.is_some() {
                        Role::ProgressIndicator
                    } else {
                        Role::Label
                    };
                    let mut info = WidgetInfo::labeled(role, true, format!("{name}, {state}"));
                    info.value = part;
                    info
                });
                ring(ui, &response, rect.shrink(4.0), 12, c);
            }
        });
    }

    fn done(&mut self, ui: &mut Ui, area: Rect) {
        let failed: Vec<_> = self
            .model
            .failed()
            .map(|(n, f)| (n.to_owned(), f))
            .collect();
        self.middle(ui, area, 120.0 + 32.0 * failed.len() as f32);
        self.heading(
            ui,
            if failed.is_empty() {
                "done.title"
            } else {
                "done.partly"
            },
        );
        let n = self.model.done_count();
        if n > 0 {
            self.lead(ui, &self.words.count("done.text", n));
        }
        if failed.is_empty() {
            ui.add_space(8.0);
            self.lead(ui, self.words.get("done.more"));
            return;
        }
        ui.add_space(20.0);
        self.lead(ui, self.words.get("done.partly_text"));
        ui.add_space(12.0);
        // All of them may have failed: more than the window has room for.
        ScrollArea::vertical()
            .auto_shrink([false, true])
            .show(ui, |ui| {
                for (name, failure) in failed {
                    ui.label(
                        RichText::new(format!("{name}: {}", self.words.get(failure.key())))
                            .font(text(15.0))
                            .color(self.colours.bad)
                            .line_height(Some(28.0)),
                    );
                }
            });
    }

    fn stop_question(&mut self, ui: &Ui) {
        let c = self.colours;
        let frame = Frame::new()
            .fill(c.raised)
            .corner_radius(20)
            .inner_margin(Margin {
                left: 28,
                right: 28,
                top: 24,
                bottom: 16,
            })
            .stroke(Stroke::new(1.0, c.edge));
        let veil = Color32::from_rgba_unmultiplied(4, 4, 6, 163);
        let shown = egui::Modal::new(Id::unique("stop"))
            .frame(frame)
            .backdrop_color(veil)
            .show(ui.ctx(), |ui| {
                ui.set_width(400.0);
                ui.spacing_mut().item_spacing = vec2(0.0, 0.0);
                let asked = ui.label(
                    RichText::new(self.words.get("stop.title"))
                        .font(title(20.0))
                        .color(c.ink)
                        .line_height(Some(28.0)),
                );
                // The focus goes to a button: without this the question is not read out.
                ui.ctx()
                    .accesskit_node_builder(asked.id, |node| node.set_live(Live::Assertive));
                ui.add_space(8.0);
                self.lead(ui, self.words.get("stop.text"));
                ui.add_space(24.0);
                let (keep, close) = (self.words.get("stop.keep"), self.words.get("stop.close"));
                let (row, _) =
                    ui.allocate_exact_size(vec2(400.0, BUTTON * 2.0 + 8.0), Sense::hover());
                let first = Rect::from_min_size(row.min, vec2(400.0, BUTTON));
                let keep = self.button(ui, first, keep, Kind::Main, true);
                if ui
                    .memory(|m| m.focused())
                    .is_none_or(|id| id == heading_id(Page::Install))
                {
                    keep.request_focus();
                }
                let close = self.button(
                    ui,
                    first.translate(vec2(0.0, BUTTON + 8.0)),
                    close,
                    Kind::Quiet,
                    true,
                );
                (keep.clicked(), close.clicked())
            });
        let (keep, close) = shown.inner;
        if close {
            // What is not installed stays in the file: the next login offers it.
            std::process::exit(0);
        }
        if keep || shown.should_close() {
            self.model.asks_stop = false;
        }
    }

    // ---- small parts ----

    fn middle(&self, ui: &mut Ui, area: Rect, height: f32) {
        // A little above the middle, where the eye puts it.
        ui.add_space(((area.height() - height) * 0.42).max(0.0));
    }

    fn heading(&mut self, ui: &mut Ui, key: &str) {
        let page = self.model.page;
        let words = self.words.get(key).to_owned();
        let galley = ui.painter().layout(
            words.clone(),
            title(26.0),
            self.colours.ink,
            ui.available_width(),
        );
        let (rect, _) = ui.allocate_exact_size(galley.size(), Sense::hover());
        ui.painter().galley(rect.min, galley, self.colours.ink);
        let response = ui.interact(rect, heading_id(page), Sense::focusable_noninteractive());
        response.widget_info(|| WidgetInfo::labeled(Role::Heading, true, &words));
        if self.announced != Some(page) {
            self.announced = Some(page);
            response.request_focus();
        }
        ui.add_space(8.0);
    }

    fn lead(&self, ui: &mut Ui, words: &str) {
        ui.label(
            RichText::new(words)
                .font(text(15.0))
                .color(self.colours.ink_on)
                .line_height(Some(22.0)),
        );
    }

    fn hint(&self, ui: &mut Ui, words: &str, colour: Color32) {
        ui.label(
            RichText::new(words)
                .font(text(13.0))
                .color(colour)
                .line_height(Some(19.0)),
        );
    }

    fn link(&mut self, ui: &mut Ui, key: &str, address: &'static str) {
        let c = self.colours;
        let words = self.words.get(key).to_owned();
        let (at, _) = ui.allocate_exact_size(vec2(ui.available_width(), 52.0), Sense::hover());
        let rect = at.expand2(vec2(12.0, 0.0)).intersect(ui.clip_rect());
        let response = ui.interact(rect, Id::unique(("link", key)), Sense::click());
        response
            .widget_info(|| WidgetInfo::labeled(Role::Link, true, format!("{words}, {address}")));
        if response.hovered() {
            ui.painter().rect_filled(rect, 12, c.hover);
        }
        let shown = address.trim_start_matches("https://");
        one_line(
            ui,
            at.left_center() - vec2(0.0, 10.0),
            &words,
            medium(15.0),
            c.ink,
            at.width() - 32.0,
        );
        one_line(
            ui,
            at.left_center() + vec2(0.0, 11.0),
            shown,
            text(13.0),
            c.ink_2,
            at.width() - 32.0,
        );
        icon(
            ui,
            "external-link",
            at.right_center() - vec2(8.0, 0.0),
            16.0,
            c.ink_2,
        );
        ring(ui, &response, rect.shrink(2.0), 12, c);
        if response.clicked() {
            let (send, receive) = channel();
            self.unopened = None;
            self.opening = Some(receive);
            let ctx = ui.ctx().clone();
            std::thread::spawn(move || {
                // There may be no browser on the computer yet.
                if !Command::new("xdg-open")
                    .arg(address)
                    .status()
                    .is_ok_and(|s| s.success())
                {
                    let _ = send.send(address.to_owned());
                    ctx.request_repaint();
                }
            });
        }
    }

    fn button(&self, ui: &Ui, rect: Rect, words: &str, kind: Kind, enabled: bool) -> Response {
        let c = self.colours;
        let sense = if enabled {
            Sense::click()
        } else {
            Sense::hover()
        };
        let response = ui.interact(rect, ui.scope_id().with(("button", words)), sense);
        response.widget_info(|| WidgetInfo::labeled(Role::Button, enabled, words));
        let down = response.is_pointer_button_down_on();
        let (fill, ink) = match kind {
            Kind::Main if !enabled => (c.raised, c.ink_2),
            Kind::Main if down => (c.fill.lerp_to_gamma(c.base, 0.25), c.on_fill),
            Kind::Main if response.hovered() => (c.fill.lerp_to_gamma(c.base, 0.12), c.on_fill),
            Kind::Main => (c.fill, c.on_fill),
            Kind::Quiet if down => (c.selected, c.ink),
            Kind::Quiet if response.hovered() => (c.hover, c.ink),
            Kind::Quiet => (Color32::TRANSPARENT, c.ink_on),
        };
        ui.painter().rect_filled(rect, CornerRadius::same(22), fill);
        ui.painter().text(
            rect.center(),
            Align2::CENTER_CENTER,
            words,
            medium(15.0),
            ink,
        );
        ring(ui, &response, rect, 22, c);
        response
    }
}

impl eframe::App for Window {
    fn ui(&mut self, ui: &mut Ui, _: &mut eframe::Frame) {
        self.show(ui);
    }
}

fn heading_id(page: Page) -> Id {
    Id::unique(("heading", page))
}

/// The focused control comes into view when the list is longer than the window.
fn reveal(ui: &Ui, response: &Response) {
    if response.gained_focus() {
        ui.scroll_to_rect(response.rect.expand(8.0), None);
    }
}

fn ring(ui: &Ui, response: &Response, rect: Rect, radius: u8, c: Palette) {
    if response.has_focus() {
        let (rect, radius) = (rect.expand(2.0), CornerRadius::same(radius + 2));
        ui.painter()
            .rect_stroke(rect, radius, Stroke::new(2.0, c.ink), StrokeKind::Outside);
    }
}

fn icon(ui: &Ui, name: &str, centre: Pos2, size: f32, colour: Color32) {
    if let Some((name, bytes)) = ICONS.iter().find(|(n, _)| *n == name) {
        let image = Image::from_bytes(format!("bytes://{name}.svg"), *bytes).tint(colour);
        image.paint_at(ui, Rect::from_center_size(centre, vec2(size, size)));
    }
}

fn check_box(ui: &Ui, centre: Pos2, on: bool, c: Palette) {
    let rect = Rect::from_center_size(centre, vec2(20.0, 20.0));
    if on {
        ui.painter().rect_filled(rect, 6, c.fill);
        icon(ui, "check", centre, 15.0, c.on_fill);
    } else {
        ui.painter()
            .rect_stroke(rect, 6, Stroke::new(1.5, c.control), StrokeKind::Inside);
    }
}

/// The lamps of the system: the shape says it as well as the colour.
fn lamp(ui: &Ui, at: Pos2, state: JobState, c: Palette) {
    let p = ui.painter();
    let square = Rect::from_center_size(at, vec2(8.0, 8.0));
    let triangle = vec![
        at + vec2(0.0, -4.5),
        at + vec2(4.5, 4.0),
        at + vec2(-4.5, 4.0),
    ];
    let _ = match state {
        JobState::Waiting => p.circle_stroke(at, 4.0, Stroke::new(1.5, c.control)),
        JobState::Going(_) => p.circle_filled(at, 4.0, c.ink),
        JobState::Done => p.circle_filled(at, 4.0, c.ok),
        JobState::Failed(_) => p.rect_filled(square, 1, c.bad),
        JobState::Offline => p.add(Shape::convex_polygon(triangle, c.warn, Stroke::NONE)),
    };
}

fn line(ui: &Ui, rect: Rect, part: f32, c: Palette) {
    ui.painter().rect_filled(rect, 2, c.track);
    let full = rect.width() * part.clamp(0.0, 1.0);
    if full >= 1.0 {
        ui.painter().rect_filled(
            Rect::from_min_size(rect.min, vec2(full, rect.height())),
            2,
            c.ink,
        );
    }
}

fn cut(
    ui: &Ui,
    words: &str,
    font: FontId,
    colour: Color32,
    room: f32,
) -> std::sync::Arc<egui::Galley> {
    let mut job = egui::text::LayoutJob::simple_singleline(words.to_owned(), font, colour);
    job.wrap = egui::text::TextWrapping::truncate_at_width(room.max(0.0));
    ui.painter().layout_job(job)
}

/// One line with its middle at `at`, cut with "…" when there is no room.
fn one_line(ui: &Ui, at: Pos2, words: &str, font: FontId, colour: Color32, room: f32) {
    let galley = cut(ui, words, font, colour, room);
    ui.painter()
        .galley(at - vec2(0.0, galley.size().y / 2.0), galley, colour);
}

/// The same from the right edge; gives the width.
fn right_line(ui: &Ui, at: Pos2, words: &str, font: FontId, colour: Color32, room: f32) -> f32 {
    let galley = cut(ui, words, font, colour, room);
    let size = galley.size();
    ui.painter()
        .galley(at - vec2(size.x, size.y / 2.0), galley, colour);
    size.x
}
