// SPDX-License-Identifier: MPL-2.0
//! kinolune-welcome [--autostart] [--demo]
//!   --autostart  do nothing when the person is done with the program (start of the desktop)
//!   --demo       show everything, install nothing, remember nothing

use std::fs::{File, TryLockError};
use std::path::PathBuf;
use std::process::ExitCode;
use std::time::Duration;

use kinolune_welcome::backend::Worker;
use kinolune_welcome::catalogue::Catalogue;
use kinolune_welcome::demo::Demo;
use kinolune_welcome::look::{self, Wishes};
use kinolune_welcome::model::Model;
use kinolune_welcome::moon::Moon;
use kinolune_welcome::saved::Store;
use kinolune_welcome::text::{Lang, Text};
use kinolune_welcome::ui::Window;

const ID: &str = "org.kinolune.welcome";

fn main() -> ExitCode {
    let (mut autostart, mut demo) = (false, false);
    for arg in std::env::args().skip(1) {
        match arg.as_str() {
            "--autostart" => autostart = true,
            "--demo" => demo = true,
            "--version" => {
                println!("kinolune-welcome {}", env!("CARGO_PKG_VERSION"));
                return ExitCode::SUCCESS;
            }
            _ => {
                eprintln!("usage: kinolune-welcome [--autostart] [--demo]");
                return ExitCode::from(2);
            }
        }
    }
    let store = if demo {
        Store::default()
    } else {
        Store::of_user()
    };
    if autostart
        && Model::new(Catalogue::built_in(), store.clone())
            .saved
            .over()
    {
        return ExitCode::SUCCESS;
    }
    // One window for one person: a second start would install into the same folder.
    let lock = std::env::var_os("XDG_RUNTIME_DIR")
        .filter(|_| !demo)
        .and_then(|d| File::create(PathBuf::from(d).join("kinolune-welcome.lock")).ok());
    if let Some(lock) = &lock
        && matches!(lock.try_lock(), Err(TryLockError::WouldBlock))
    {
        eprintln!("kinolune-welcome: already open");
        return ExitCode::SUCCESS;
    }
    match run(store, demo) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("kinolune-welcome: {e}");
            ExitCode::FAILURE
        }
    }
}

fn run(store: Store, demo: bool) -> Result<(), String> {
    let text = Text::new(Lang::from_env());
    let wishes = Wishes::of_desktop();
    let fonts = look::fonts()?;
    let catalogue = Catalogue::built_in();
    let size = egui::vec2(1040.0, 700.0);
    let options = eframe::NativeOptions {
        viewport: egui::ViewportBuilder::default()
            .with_app_id(ID)
            .with_title(text.get("app"))
            .with_inner_size(size * wishes.scale)
            .with_min_inner_size(egui::vec2(560.0, 480.0)),
        ..Default::default()
    };
    eframe::run_native(
        ID,
        options,
        Box::new(move |cc| {
            let ctx = cc.egui_ctx.clone();
            let wake = move || ctx.request_repaint();
            let worker = worker(&catalogue, demo, wake)?;
            let model = Model::new(catalogue, store);
            Ok(Box::new(Window::new(
                &cc.egui_ctx,
                fonts,
                model,
                text,
                wishes,
                Moon::system(),
                Some(worker),
            )))
        }),
    )
    .map_err(|e| e.to_string())
}

fn worker(
    catalogue: &Catalogue,
    demo: bool,
    wake: impl Fn() + Send + 'static,
) -> Result<Worker, String> {
    if demo {
        let backend = Demo {
            step: Duration::from_millis(150),
            ..Default::default()
        };
        return Ok(Worker::start(move || backend, None, wake));
    }
    #[cfg(feature = "flatpak")]
    {
        let remote = catalogue.source.remote.clone();
        Ok(Worker::start(
            move || kinolune_welcome::flatpak::Flatpak::new(&remote),
            None,
            wake,
        ))
    }
    #[cfg(not(feature = "flatpak"))]
    {
        let _ = (catalogue, wake);
        Err("built without Flatpak, only --demo works".into())
    }
}
