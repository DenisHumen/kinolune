// SPDX-License-Identifier: MPL-2.0

//! kinolune-server-setup: the window «Server setup» (see lib.rs).

use kinolune_server_setup::look::{self, Wishes};
use kinolune_server_setup::ui::{SIZE, Window};
use kinolune_server_setup::words::Words;
use kinolune_server_setup::work::{self, Wake};
use std::process::ExitCode;
use std::sync::{Arc, mpsc};

const ID: &str = "org.kinolune.server-setup";

struct App(Window);

impl eframe::App for App {
    fn ui(&mut self, ui: &mut egui::Ui, _: &mut eframe::Frame) {
        self.0.show(ui);
    }
}

fn main() -> ExitCode {
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("kinolune-server-setup: {e}");
            ExitCode::FAILURE
        }
    }
}

fn run() -> Result<(), String> {
    let words = Words::of_session();
    let wishes = Wishes::of_desktop();
    let fonts = look::fonts()?;
    let options = eframe::NativeOptions {
        viewport: egui::ViewportBuilder::default()
            .with_app_id(ID)
            .with_title(words.get("app"))
            .with_inner_size(SIZE * wishes.scale)
            .with_min_inner_size(egui::vec2(420.0, 420.0)),
        ..Default::default()
    };
    eframe::run_native(
        ID,
        options,
        Box::new(move |cc| {
            let ctx = cc.egui_ctx.clone();
            let wake: Wake = Arc::new(move || ctx.request_repaint());
            let (to, answers) = mpsc::channel();
            work::watch(to.clone(), wake.clone());
            let ask = Box::new(move |a| work::ask(a, to.clone(), wake.clone()));
            Ok(Box::new(App(Window::new(
                &cc.egui_ctx,
                fonts,
                wishes,
                words,
                work::model(),
                answers,
                ask,
            ))))
        }),
    )
    .map_err(|e| e.to_string())
}
