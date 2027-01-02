// SPDX-License-Identifier: MPL-2.0
//! The window as a screen reader and a keyboard see it: everything here goes through the
//! accessibility tree, nothing through coordinates.

use std::time::{Duration, Instant};

use egui::{FontData, FontDefinitions, FontFamily, Key, Role, vec2};
use egui_kittest::Harness;
use egui_kittest::kittest::{NodeT, Queryable};
use kinolune_welcome::backend::{Failure, Worker};
use kinolune_welcome::catalogue::Catalogue;
use kinolune_welcome::demo::Demo;
use kinolune_welcome::look::{self, Wishes};
use kinolune_welcome::model::{Model, Page};
use kinolune_welcome::moon::Moon;
use kinolune_welcome::saved::Store;
use kinolune_welcome::text::{Lang, Text};
use kinolune_welcome::ui::Window;

/// The fonts of the system, or any font at all where there is none (CI).
fn fonts() -> FontDefinitions {
    look::fonts().unwrap_or_else(|_| {
        let mut fonts = FontDefinitions::default();
        let (name, data) = fonts.font_data.iter().next().expect("egui brings fonts");
        let (name, _): (String, std::sync::Arc<FontData>) = (name.clone(), data.clone());
        for family in ["text", "medium", "title"] {
            fonts
                .families
                .insert(FontFamily::Name(family.into()), vec![name.clone()]);
        }
        fonts
    })
}

fn open(demo: Demo, store: Store, lang: Lang) -> Harness<'static, Option<Window>> {
    let mut harness = Harness::builder()
        .with_size(vec2(1040.0, 700.0))
        .with_max_steps(60)
        .build_ui_state(
            move |ui, window: &mut Option<Window>| {
                let window = window.get_or_insert_with(|| {
                    let (demo, look) = (demo.clone(), Some(Duration::from_millis(2)));
                    let worker = Worker::start(move || demo, look, || {});
                    let wishes = Wishes {
                        still: true,
                        ..Default::default()
                    };
                    let model = Model::new(Catalogue::built_in(), store.clone());
                    let moon = Moon::new("/nonexistent".into());
                    Window::new(
                        ui.ctx(),
                        fonts(),
                        model,
                        Text::new(lang),
                        wishes,
                        moon,
                        Some(worker),
                    )
                });
                if ui.ctx().cumulative_pass_nr() > 0 {
                    window.show(ui);
                }
            },
            None,
        );
    harness.step();
    harness.step();
    until(&mut harness, |m| m.source.is_some());
    harness
}

fn until(harness: &mut Harness<'static, Option<Window>>, is: impl Fn(&Model) -> bool) {
    let start = Instant::now();
    while !is(&harness.state().as_ref().unwrap().model) {
        assert!(start.elapsed() < Duration::from_secs(20), "it never came");
        std::thread::sleep(Duration::from_millis(2));
        harness.step();
    }
    harness.step();
    harness.step();
}

fn page(harness: &Harness<'static, Option<Window>>) -> Page {
    harness.state().as_ref().unwrap().model.page
}

fn press(harness: &mut Harness<'static, Option<Window>>, key: Key) {
    harness.key_press(key);
    harness.step();
    harness.step();
}

#[test]
fn from_start_to_end_with_enter_alone_after_a_choice() {
    let mut h = open(Demo::default(), Store::default(), Lang::En);
    assert!(
        h.get_by_role(Role::Heading).is_focused(),
        "the heading is read first"
    );
    press(&mut h, Key::Enter);
    assert_eq!(page(&h), Page::Purpose);
    assert!(h.get_by_role(Role::Heading).is_focused());

    // Tab to the first tile, space ticks it.
    press(&mut h, Key::Tab);
    press(&mut h, Key::Space);
    let ticked = h.get_by_label_contains("Home computer");
    assert!(ticked.is_focused());
    assert_eq!(
        ticked.accesskit_node().toggled(),
        Some(egui::accesskit::Toggled::True)
    );
    h.get_by_label("Continue").click();
    h.step();
    h.step();
    assert_eq!(page(&h), Page::Programs);
    press(&mut h, Key::Enter);
    until(&mut h, |m| m.page == Page::Done);
    assert!(h.query_by_label("All ready").is_some());
}

#[test]
fn escape_goes_back() {
    let mut h = open(Demo::default(), Store::default(), Lang::Ru);
    press(&mut h, Key::Enter);
    press(&mut h, Key::Enter);
    assert_eq!(page(&h), Page::Programs);
    press(&mut h, Key::Escape);
    assert_eq!(page(&h), Page::Purpose);
    press(&mut h, Key::Escape);
    assert_eq!(page(&h), Page::Welcome);
}

#[test]
fn every_control_has_a_name_in_every_language() {
    for lang in Lang::ALL {
        let mut h = open(Demo::default(), Store::default(), lang);
        for _ in 0..3 {
            let mut controls = 0;
            for role in [Role::Button, Role::CheckBox, Role::Link, Role::Heading] {
                for node in h.query_all_by_role(role) {
                    controls += 1;
                    let name = node.accesskit_node().label().unwrap_or_default();
                    assert!(
                        !name.trim().is_empty(),
                        "{role:?} without a name in {}",
                        lang.code()
                    );
                }
            }
            assert!(controls >= 3);
            press(&mut h, Key::Enter);
        }
    }
}

#[test]
fn closed_programs_are_named_so_aloud() {
    let mut h = open(Demo::default(), Store::default(), Lang::En);
    press(&mut h, Key::Enter);
    press(&mut h, Key::Enter);
    let steam = h.get_by_label_contains("Steam.");
    assert!(
        steam
            .accesskit_node()
            .label()
            .unwrap()
            .contains("closed source")
    );
}

#[test]
fn stopping_asks_and_the_safe_answer_has_the_focus() {
    let demo = Demo {
        step: Duration::from_millis(100),
        ..Default::default()
    };
    let mut h = open(demo, Store::default(), Lang::En);
    press(&mut h, Key::Enter);
    h.get_by_label_contains("Games").click();
    h.step();
    h.get_by_label("Continue").click();
    h.step();
    h.step();
    press(&mut h, Key::Enter);
    assert_eq!(page(&h), Page::Install);
    h.get_by_label("Stop").click();
    h.step();
    h.step();
    h.step();
    assert!(h.get_by_label("Go on installing").is_focused());
    let asked = h.get_by_label("Stop installing?");
    assert_eq!(
        asked.accesskit_node().live(),
        egui::accesskit::Live::Assertive,
        "it is read out"
    );
    press(&mut h, Key::Enter);
    assert!(!h.state().as_ref().unwrap().model.asks_stop);
    assert_eq!(page(&h), Page::Install);
}

#[test]
fn many_failures_leave_room_for_what_to_do() {
    let ids: Vec<_> = Catalogue::built_in()
        .programs
        .into_iter()
        .map(|p| p.id)
        .collect();
    let demo = Demo {
        failures: ids
            .iter()
            .map(|id| (id.clone(), vec![Failure::Space]))
            .collect(),
        ..Default::default()
    };
    let mut h = open(demo, Store::default(), Lang::En);
    let window = h.state_mut().as_mut().unwrap();
    for id in &ids {
        window.model.toggle_program(id);
    }
    for _ in 0..3 {
        press(&mut h, Key::Enter);
    }
    until(&mut h, |m| m.page == Page::Done);
    let (words, finish) = (
        h.get_by_label_contains("You can try again"),
        h.get_by_label("Finish"),
    );
    assert!(words.rect().bottom() < finish.rect().top());
}

#[test]
fn without_a_source_two_presses_end_it() {
    let demo = Demo {
        source: false,
        ..Default::default()
    };
    let mut h = open(demo, Store::default(), Lang::Uk);
    press(&mut h, Key::Enter);
    assert!(
        h.query_by_label("Каталог програм ще не підключено")
            .is_some()
    );
    press(&mut h, Key::Enter);
    assert!(h.state().as_ref().unwrap().model.saved.finished);
}
