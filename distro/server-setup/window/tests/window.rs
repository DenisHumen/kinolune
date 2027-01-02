// SPDX-License-Identifier: MPL-2.0

//! The window through the accessibility tree: what a person presses.

use egui_kittest::{Harness, kittest::Queryable};
use kinolune_server::status::{State, Status};
use kinolune_server_setup::look::{self, Wishes};
use kinolune_server_setup::model::{ACCOUNT, Answer, Ask, Model, WEB};
use kinolune_server_setup::ui::{SIZE, Window};
use kinolune_server_setup::words::Words;
use std::sync::mpsc::{Receiver, Sender, channel};

fn status(state: State) -> Answer {
    Answer::Status(Box::new(Status {
        state,
        failing: vec![],
        folders: vec![],
        keep_awake: true,
        admins: vec!["anna".into()],
        hostname: "kinolune-tv".into(),
    }))
}

fn window() -> (Harness<'static>, Sender<Answer>, Receiver<Ask>) {
    let (to, answers) = channel();
    let (asker, asked) = channel();
    let mut rest = Some(answers);
    let mut made: Option<Window> = None;
    let harness = Harness::builder().with_size(SIZE).build_ui(move |ui| {
        let w = made.get_or_insert_with(|| {
            let asker = asker.clone();
            Window::new(
                ui.ctx(),
                look::fonts().expect("fonts (fc-match)"),
                Wishes::default(),
                Words::new("en"),
                Model {
                    person: "anna".into(),
                    ..Default::default()
                },
                rest.take().unwrap(),
                Box::new(move |a| asker.send(a).unwrap()),
            )
        });
        if ui.ctx().cumulative_pass_nr() > 0 {
            w.show(ui);
        }
    });
    (harness, to, asked)
}

#[test]
fn on_and_off_by_hand() {
    let (mut h, to, asked) = window();
    let press = |h: &mut Harness, label: &str| {
        h.get_by_label(label).click();
        h.run_steps(3);
    };
    let switch = |args: &[&str]| Ask::Switch(args.iter().map(|a| a.to_string()).collect());
    h.run_steps(3);
    to.send(status(State::Off)).unwrap();
    h.run_steps(3);
    press(&mut h, "Turn the server on");
    assert_eq!(asked.try_recv().unwrap(), switch(&["on"]));
    h.get_by_label("Turning the server on");
    to.send(Answer::Switched(None)).unwrap();
    to.send(status(State::On)).unwrap();
    h.run_steps(3);
    assert_eq!(asked.try_recv().unwrap(), Ask::Open(WEB));
    press(&mut h, "Sign in with Google or Apple");
    assert_eq!(asked.try_recv().unwrap(), Ask::Open(ACCOUNT));
    press(&mut h, "Stay awake while the server is on");
    assert_eq!(asked.try_recv().unwrap(), switch(&["awake", "no"]));
    to.send(Answer::Switched(None)).unwrap();
    h.run_steps(3);
    press(&mut h, "Turn the server off");
    assert_eq!(asked.try_recv().unwrap(), switch(&["off"]));
    assert!(asked.try_recv().is_err());
}
