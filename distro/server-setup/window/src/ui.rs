// SPDX-License-Identifier: MPL-2.0

//! The window: one column, one main button. The controls are those of egui, so
//! the keyboard and the screen reader (AccessKit) know them.

use crate::look::{Palette, Wishes, medium, text, title};
use crate::model::{ACCOUNT, Answer, Ask, Model, WEB};
use crate::words::Words;
use egui::{
    Button, CornerRadius, FontDefinitions, Frame, Margin, RichText, ScrollArea, Stroke, TextStyle,
    Ui, Vec2, vec2,
};
use kinolune_server::status::State;
use std::sync::mpsc::Receiver;

pub const SIZE: Vec2 = vec2(600.0, 720.0);

type Asker = Box<dyn Fn(Ask)>;

pub struct Window {
    pub model: Model,
    words: Words,
    colours: Palette,
    answers: Receiver<Answer>,
    ask: Asker,
}

impl Window {
    pub fn new(
        ctx: &egui::Context,
        fonts: FontDefinitions,
        wishes: Wishes,
        words: Words,
        model: Model,
        answers: Receiver<Answer>,
        ask: Asker,
    ) -> Self {
        let c = if wishes.light {
            Palette::LIGHT
        } else {
            Palette::DARK
        };
        ctx.set_fonts(fonts);
        ctx.set_zoom_factor(wishes.scale);
        ctx.set_theme(if wishes.light {
            egui::Theme::Light
        } else {
            egui::Theme::Dark
        });
        ctx.all_styles_mut(|s| {
            s.text_styles.insert(TextStyle::Body, text(15.0));
            s.text_styles.insert(TextStyle::Button, medium(15.0));
            s.text_styles.insert(TextStyle::Small, text(13.0));
            s.spacing.item_spacing = vec2(8.0, 8.0);
            s.spacing.button_padding = vec2(16.0, 10.0);
            s.spacing.interact_size = vec2(40.0, 40.0);
            s.spacing.icon_width = 20.0;
            s.spacing.icon_width_inner = 12.0;
            s.spacing.icon_spacing = 10.0;
            s.animation_time = if wishes.still { 0.0 } else { 0.12 };
            let v = &mut s.visuals;
            v.panel_fill = c.base;
            v.override_text_color = None;
            v.extreme_bg_color = c.base;
            v.selection.bg_fill = c.fill;
            v.selection.stroke = Stroke::new(2.0, c.on_fill);
            let w = &mut v.widgets;
            for (state, fill, edge) in [
                (&mut w.noninteractive, c.raised, c.edge),
                (&mut w.inactive, c.raised, c.control),
                (&mut w.hovered, c.hover, c.control),
                (&mut w.active, c.selected, c.ink),
                (&mut w.open, c.hover, c.control),
            ] {
                state.bg_fill = fill;
                state.weak_bg_fill = fill;
                state.bg_stroke = Stroke::new(1.0, edge);
                state.fg_stroke = Stroke::new(1.5, c.ink);
                state.corner_radius = CornerRadius::same(10);
                state.expansion = 0.0;
            }
        });
        Window {
            model,
            words,
            colours: c,
            answers,
            ask,
        }
    }

    fn send(&self, asks: Vec<Ask>) {
        for a in asks {
            (self.ask)(a);
        }
    }

    pub fn show(&mut self, ui: &mut Ui) {
        while let Ok(a) = self.answers.try_recv() {
            let asks = self.model.answer(a);
            self.send(asks);
        }
        ui.painter()
            .rect_filled(ui.max_rect(), 0, self.colours.base);
        ScrollArea::vertical().auto_shrink(false).show(ui, |ui| {
            // A wide window does not stretch the lines.
            let side = ((ui.available_width() - 640.0) / 2.0).max(32.0) as i8;
            Frame::new()
                .inner_margin(Margin::symmetric(side, 28))
                .show(ui, |ui| {
                    ui.set_width(ui.available_width());
                    self.page(ui);
                });
        });
    }

    fn page(&mut self, ui: &mut Ui) {
        match self.model.state() {
            None => self.waiting(ui, "reading", false),
            Some(State::Starting) => self.waiting(ui, "starting", true),
            Some(State::Stopping) => self.waiting(ui, "stopping", true),
            Some(State::Off) => self.off(ui),
            Some(State::Unfinished) => {
                self.head(ui, "unfinished.title", self.words.get("unfinished.text"));
                self.error(ui);
                self.turn(ui, true);
                self.turn(ui, false);
            }
            Some(State::On | State::Trouble) => self.on(ui),
        }
    }

    fn head(&self, ui: &mut Ui, key: &str, under: &str) {
        ui.heading(
            RichText::new(self.words.get(key))
                .font(title(26.0))
                .color(self.colours.ink),
        );
        ui.add_space(2.0);
        ui.label(
            RichText::new(under)
                .color(self.colours.ink_on)
                .line_height(Some(22.0)),
        );
        ui.add_space(14.0);
    }

    fn waiting(&self, ui: &mut Ui, key: &str, more: bool) {
        let under = if more {
            self.words.get(&format!("{key}.text"))
        } else {
            ""
        };
        self.head(ui, &format!("{key}.title"), under);
        ui.add(egui::Spinner::new().size(28.0).color(self.colours.ink));
    }

    fn off(&mut self, ui: &mut Ui) {
        self.head(ui, "off.title", self.words.get("off.text"));
        self.password(ui);
        let had = self.model.status.as_ref().map_or(0, |s| s.folders.len());
        self.card(ui, |w, ui| {
            w.subtitle(ui, "off.folders");
            let folders = w.model.status.iter().flat_map(|s| s.folders.clone());
            for f in folders.collect::<Vec<_>>() {
                w.folder(ui, &f.name);
            }
            for o in &mut w.model.offers {
                let name = o.path.file_name().unwrap_or_default().to_string_lossy();
                ui.checkbox(&mut o.chosen, RichText::new(name).color(w.colours.ink));
            }
            if had == 0 && w.model.offers.is_empty() {
                w.note(ui, "off.none");
            }
            w.add(ui);
        });
        self.error(ui);
        self.turn(ui, true);
        self.note(ui, "off.why");
    }

    fn on(&mut self, ui: &mut Ui) {
        let Some(s) = self.model.status.clone() else {
            return;
        };
        if s.state == State::Trouble {
            let parts: Vec<&str> = s
                .failing
                .iter()
                .map(|p| self.words.get(&format!("part.{p}")))
                .collect();
            let under = self
                .words
                .with("trouble.text", &[("parts", &parts.join(", "))]);
            self.head(ui, "trouble.title", &under);
        } else {
            let under = self.words.with(
                "on.text",
                &[("host", &s.hostname), ("name", &self.model.person)],
            );
            self.head(ui, "on.title", &under);
        }
        self.password(ui);
        self.error(ui);
        if self.main(ui, "on.web").clicked() {
            (self.ask)(Ask::Open(WEB));
        }
        if self.quiet(ui, "on.account").clicked() {
            (self.ask)(Ask::Open(ACCOUNT));
        }
        self.note(ui, "on.account_text");
        ui.add_space(8.0);
        self.card(ui, |w, ui| {
            w.subtitle(ui, "on.folders");
            for f in &s.folders {
                w.folder(ui, &f.name);
            }
            if s.folders.is_empty() {
                w.note(ui, "on.none");
            }
            w.add(ui);
        });
        self.card(ui, |w, ui| {
            let mut awake = s.keep_awake;
            let label = RichText::new(w.words.get("on.awake")).color(w.colours.ink);
            if ui
                .add_enabled(!w.model.busy(), egui::Checkbox::new(&mut awake, label))
                .changed()
            {
                let asks = w.model.awake(awake);
                w.send(asks);
            }
            w.note(ui, "on.awake_text");
        });
        self.note(ui, "on.home");
        ui.add_space(4.0);
        self.turn(ui, false);
    }

    // ---- parts ----

    fn card(&mut self, ui: &mut Ui, inside: impl FnOnce(&mut Self, &mut Ui)) {
        Frame::new()
            .fill(self.colours.raised)
            .stroke(Stroke::new(1.0, self.colours.edge))
            .corner_radius(CornerRadius::same(14))
            .inner_margin(Margin::same(18))
            .show(ui, |ui| {
                ui.set_width(ui.available_width());
                inside(self, ui);
            });
        ui.add_space(8.0);
    }

    fn subtitle(&self, ui: &mut Ui, key: &str) {
        ui.label(
            RichText::new(self.words.get(key))
                .font(medium(15.0))
                .color(self.colours.ink),
        );
    }

    fn note(&self, ui: &mut Ui, key: &str) {
        ui.label(
            RichText::new(self.words.get(key))
                .font(text(13.0))
                .color(self.colours.ink_2),
        );
    }

    fn folder(&mut self, ui: &mut Ui, name: &str) {
        ui.horizontal(|ui| {
            let remove = self.words.get("remove").to_string();
            let hint = self.words.with("remove_named", &[("name", name)]);
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                let b = ui.add_enabled(!self.model.busy(), Button::new(remove).frame(false));
                b.widget_info(|| egui::WidgetInfo::labeled(egui::Role::Button, true, hint.clone()));
                if b.on_hover_text(&hint).clicked() {
                    let asks = self.model.remove(name);
                    self.send(asks);
                }
                ui.with_layout(egui::Layout::left_to_right(egui::Align::Center), |ui| {
                    ui.add(
                        egui::Label::new(RichText::new(name).color(self.colours.ink)).truncate(),
                    );
                });
            });
        });
    }

    fn add(&mut self, ui: &mut Ui) {
        if self.quiet(ui, "add").clicked() {
            let asks = self.model.choose();
            self.send(asks);
        }
    }

    fn password(&mut self, ui: &mut Ui) {
        if !self.model.no_password {
            return;
        }
        self.card(ui, |w, ui| {
            ui.label(RichText::new(w.words.get("no_password")).color(w.colours.warn));
            if w.quiet(ui, "users").clicked() {
                (w.ask)(Ask::Users);
            }
        });
    }

    fn error(&self, ui: &mut Ui) {
        let Some((code, detail)) = &self.model.error else {
            return;
        };
        let key = format!("error.{code}");
        let known = self.words.has(&key);
        let why = self.words.get(if known { &key } else { "error.failed" });
        ui.label(RichText::new(why).color(self.colours.bad));
        if !detail.is_empty() {
            ui.label(
                RichText::new(self.words.with("details", &[("text", detail)]))
                    .font(text(13.0))
                    .color(self.colours.ink_2),
            );
        }
        ui.add_space(6.0);
    }

    fn turn(&mut self, ui: &mut Ui, on: bool) {
        let r = if on {
            self.main(ui, "turn_on")
        } else {
            self.quiet(ui, "turn_off")
        };
        if r.clicked() {
            let asks = if on {
                self.model.turn_on()
            } else {
                self.model.turn_off()
            };
            self.send(asks);
        }
    }

    fn main(&self, ui: &mut Ui, key: &str) -> egui::Response {
        let c = self.colours;
        let words = RichText::new(self.words.get(key))
            .font(medium(16.0))
            .color(c.on_fill);
        let size = vec2(0.0, 48.0);
        ui.add_enabled(
            !self.model.busy(),
            Button::new(words)
                .fill(c.fill)
                .stroke(Stroke::NONE)
                .min_size(size),
        )
    }

    fn quiet(&self, ui: &mut Ui, key: &str) -> egui::Response {
        let words = RichText::new(self.words.get(key)).color(self.colours.ink);
        ui.add_enabled(!self.model.busy(), Button::new(words))
    }
}
