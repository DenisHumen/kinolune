// SPDX-License-Identifier: MPL-2.0

//! Draws the window in its states without a screen: cargo run -p shots -- FOLDER

use egui_kittest::Harness;
use kinolune_server::settings::Folder;
use kinolune_server::status::{State, Status};
use kinolune_server_setup::look::{self, Wishes};
use kinolune_server_setup::model::{Answer, Model, Offer};
use kinolune_server_setup::ui::{SIZE, Window};
use kinolune_server_setup::words::Words;
use std::path::{Path, PathBuf};
use std::sync::mpsc;

fn model(page: &str) -> Model {
    let folder = |name: &str, content: &str| Folder {
        path: Path::new("/var/home/anna").join(name),
        name: name.into(),
        owner: 1000,
        content: content.into(),
    };
    let on = page.starts_with("on") || page == "trouble";
    let mut m = Model {
        person: "anna".into(),
        no_password: page == "off-no-password",
        offers: [("Видео", "video"), ("Музыка", "music")]
            .map(|(n, c)| Offer {
                path: Path::new("/var/home/anna").join(n),
                content: c.into(),
                chosen: true,
            })
            .to_vec(),
        ..Default::default()
    };
    m.answer(Answer::Status(Box::new(Status {
        state: match page {
            "trouble" => State::Trouble,
            _ if on => State::On,
            _ => State::Off,
        },
        failing: if page == "trouble" {
            vec!["smb.service".into()]
        } else {
            vec![]
        },
        folders: if on {
            vec![folder("Видео", "video"), folder("Музыка", "music")]
        } else {
            vec![]
        },
        keep_awake: true,
        admins: vec!["anna".into()],
        hostname: "kinolune-tv".into(),
    })));
    if page == "off-error" {
        m.error = Some(("port_busy".into(), "80, 443".into()));
    }
    if page == "starting" {
        m.turn_on();
    }
    m
}

fn draw(page: &str, lang: &str, light: bool, to: &Path) {
    let wishes = Wishes {
        light,
        still: true,
        ..Default::default()
    };
    let mut start = Some((look::fonts().expect("fonts"), model(page), Words::new(lang)));
    let mut made = None;
    let mut harness = Harness::builder()
        .with_size(SIZE)
        .with_max_steps(40)
        .wgpu()
        .build_ui(move |ui| {
            let window = made.get_or_insert_with(|| {
                let (fonts, model, words) = start.take().unwrap();
                let (_, answers) = mpsc::channel();
                let ask = Box::new(|_| {});
                Window::new(ui.ctx(), fonts, wishes, words, model, answers, ask)
            });
            // The fonts given in the first frame are there from the second one on.
            if ui.ctx().cumulative_pass_nr() > 0 {
                window.show(ui);
            }
        });
    harness.run_steps(4);
    let picture = harness.render().expect("no picture");
    picture.save(to).expect("cannot write");
    println!("{}", to.display());
}

fn main() {
    let folder = PathBuf::from(std::env::args().nth(1).expect("usage: shots FOLDER"));
    std::fs::create_dir_all(&folder).unwrap();
    for lang in ["ru", "en", "uk"] {
        for page in [
            "off",
            "off-error",
            "off-no-password",
            "starting",
            "on",
            "trouble",
        ] {
            draw(
                page,
                lang,
                false,
                &folder.join(format!("{page}-{lang}.png")),
            );
        }
        draw(
            "on",
            lang,
            true,
            &folder.join(format!("on-light-{lang}.png")),
        );
    }
}
