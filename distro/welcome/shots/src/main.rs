// SPDX-License-Identifier: MPL-2.0
//! Draws every page of the program in every language without a window:
//!   cargo run -p shots -- FOLDER [MOON_PICTURES]

use std::path::{Path, PathBuf};

use egui::vec2;
use egui_kittest::Harness;
use kinolune_welcome::backend::{Event, Failure};
use kinolune_welcome::catalogue::{Catalogue, Purpose};
use kinolune_welcome::look::{self, Wishes};
use kinolune_welcome::model::Model;
use kinolune_welcome::moon::Moon;
use kinolune_welcome::saved::Store;
use kinolune_welcome::text::{Lang, Text};
use kinolune_welcome::ui::Window;

const PAGES: [&str; 11] = [
    "1-welcome",
    "2-purpose",
    "3-programs",
    "3-programs-offline",
    "4-install",
    "4-install-stop",
    "5-done",
    "5-done-partly",
    "no-source",
    "resume",
    "3-programs-all",
];

fn model(page: &str) -> Model {
    let state = |source, online, installed: &[&str]| Event::State {
        source,
        online,
        installed: installed.iter().map(|&s| s.to_owned()).collect(),
    };
    let mut m = Model::new(Catalogue::built_in(), Store::default());
    m.event(state(
        page != "no-source",
        page != "3-programs-offline",
        &[],
    ));
    if page == "resume" {
        m.saved.pending = vec![
            "org.libreoffice.LibreOffice".into(),
            "net.ankiweb.Anki".into(),
        ];
        m.page = kinolune_welcome::model::Page::Resume;
        return m;
    }
    if page == "1-welcome" {
        return m;
    }
    m.go_on();
    if page == "no-source" {
        return m;
    }
    if page != "3-programs-all" {
        m.toggle_purpose(if page.starts_with("3-") {
            Purpose::Study
        } else {
            Purpose::Home
        });
        m.toggle_purpose(Purpose::Games);
    }
    if page == "2-purpose" {
        return m;
    }
    m.go_on();
    if page == "3-programs" {
        m.event(state(true, true, &["org.libreoffice.LibreOffice"]));
    }
    if page.starts_with("3-") {
        return m;
    }
    m.go_on();
    let ids: Vec<_> = m.jobs.iter().map(|j| j.id.clone()).collect();
    let part = page.starts_with("4-");
    for (i, id) in ids.iter().enumerate() {
        match (part, i) {
            (true, 0 | 1) | (false, _) if !(page == "5-done-partly" && i == 1) => {
                m.event(Event::Done(id.clone()))
            }
            (true, 2) => m.event(Event::Progress(id.clone(), 0.42)),
            (true, _) => {}
            (false, _) => m.event(Event::Failed(id.clone(), Failure::Space)),
        }
    }
    m.asks_stop = page == "4-install-stop";
    m
}

fn draw(page: &str, lang: Lang, wishes: Wishes, size: egui::Vec2, moon: &Path, to: &Path) {
    let fonts = look::fonts().expect("fonts");
    let (moon, mut made) = (Moon::new(moon.into()), None);
    let mut start = Some((fonts, model(page), moon));
    let mut harness = Harness::builder()
        .with_size(size)
        .with_max_steps(40)
        .wgpu()
        .build_ui(move |ui| {
            let window = made.get_or_insert_with(|| {
                let (fonts, model, moon) = start.take().unwrap();
                Window::new(ui.ctx(), fonts, model, Text::new(lang), wishes, moon, None)
            });
            // The fonts given in the first frame are there from the second one on.
            if ui.ctx().cumulative_pass_nr() > 0 {
                window.show(ui);
            }
        });
    harness.run();
    harness
        .render()
        .expect("no picture")
        .save(to)
        .expect("cannot write");
    println!("{}", to.display());
}

fn main() {
    let mut args = std::env::args().skip(1).map(PathBuf::from);
    let folder = args.next().expect("usage: shots FOLDER [MOON_PICTURES]");
    let moon = args.next().unwrap_or_else(|| {
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../../branding/plymouth/kinolune/2x")
    });
    std::fs::create_dir_all(&folder).unwrap();
    let still = Wishes {
        still: true,
        ..Default::default()
    };
    let usual = vec2(1040.0, 700.0);
    for lang in Lang::ALL {
        for page in PAGES {
            let to = folder.join(format!("{page}-{}.png", lang.code()));
            draw(page, lang, still, usual, &moon, &to);
        }
    }
    // The light desktop, large text, a small window: where things break first.
    let light = Wishes {
        light: true,
        ..still
    };
    let large = Wishes {
        scale: 1.5,
        ..still
    };
    for page in ["1-welcome", "2-purpose", "3-programs", "4-install"] {
        draw(
            page,
            Lang::Ru,
            light,
            usual,
            &moon,
            &folder.join(format!("light-{page}-ru.png")),
        );
        draw(
            page,
            Lang::Ru,
            large,
            vec2(1366.0, 740.0),
            &moon,
            &folder.join(format!("large-{page}-ru.png")),
        );
        draw(
            page,
            Lang::Uk,
            still,
            vec2(560.0, 520.0),
            &moon,
            &folder.join(format!("small-{page}-uk.png")),
        );
    }
}
