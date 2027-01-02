// SPDX-License-Identifier: MPL-2.0

//! What the window shows and what a press does, without drawing.

use kinolune_server::status::{State, Status};
use std::path::PathBuf;

/// The same pages as from another device. On this computer without a
/// certificate warning (distro/admin, Server.Local).
pub const WEB: &str = "http://localhost/";
/// Google and Apple (SUB-044): the page of the web control does all of it.
pub const ACCOUNT: &str = "http://localhost/#/library/devices";

/// A folder that may be shown, before the server is turned on.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Offer {
    pub path: PathBuf,
    pub content: String,
    pub chosen: bool,
}

/// What the window asks of the outside.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Ask {
    /// kinolune-server-switch with these arguments, as an administrator.
    Switch(Vec<String>),
    ChooseFolder,
    Open(&'static str),
    /// System Settings, «Users».
    Users,
}

/// What comes back.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Answer {
    Status(Box<Status>),
    Folder(Option<PathBuf>),
    /// None: done. Otherwise a code of kinolune-server-switch and details.
    Switched(Option<(String, String)>),
}

#[derive(Debug, Default)]
pub struct Model {
    pub status: Option<Status>,
    pub offers: Vec<Offer>,
    /// Who sits at the computer.
    pub person: String,
    pub no_password: bool,
    /// The change that is being made: its first argument.
    pub working: Option<String>,
    pub choosing: bool,
    pub error: Option<(String, String)>,
}

impl Model {
    /// What to show: a change this window began is there before the status says so.
    pub fn state(&self) -> Option<State> {
        match self.working.as_deref() {
            Some("on") => Some(State::Starting),
            Some("off") => Some(State::Stopping),
            _ => self.status.as_ref().map(|s| s.state),
        }
    }

    pub fn busy(&self) -> bool {
        self.working.is_some() || self.choosing
    }

    fn switch(&mut self, args: Vec<String>) -> Vec<Ask> {
        if self.busy() {
            return vec![];
        }
        self.error = None;
        self.working = Some(args[0].clone());
        vec![Ask::Switch(args)]
    }

    pub fn turn_on(&mut self) -> Vec<Ask> {
        let mut args = vec!["on".to_string()];
        for o in self.offers.iter().filter(|o| o.chosen) {
            args.push(format!("--{}", o.content));
            args.push(o.path.to_string_lossy().into_owned());
        }
        self.switch(args)
    }

    pub fn turn_off(&mut self) -> Vec<Ask> {
        self.switch(vec!["off".into()])
    }

    pub fn awake(&mut self, yes: bool) -> Vec<Ask> {
        self.switch(vec!["awake".into(), if yes { "yes" } else { "no" }.into()])
    }

    pub fn remove(&mut self, name: &str) -> Vec<Ask> {
        self.switch(vec!["folder-remove".into(), name.into()])
    }

    pub fn choose(&mut self) -> Vec<Ask> {
        if self.busy() {
            return vec![];
        }
        self.error = None;
        self.choosing = true;
        vec![Ask::ChooseFolder]
    }

    pub fn answer(&mut self, a: Answer) -> Vec<Ask> {
        match a {
            Answer::Status(s) => {
                // What is on the server already is not offered again.
                self.offers
                    .retain(|o| s.folders.iter().all(|f| f.path != o.path));
                self.status = Some(*s);
                vec![]
            }
            Answer::Folder(path) => {
                self.choosing = false;
                let Some(path) = path else { return vec![] };
                if self.state() == Some(State::Off) {
                    match self.offers.iter_mut().find(|o| o.path == path) {
                        Some(o) => o.chosen = true,
                        None => self.offers.push(Offer {
                            content: "video".into(),
                            path,
                            chosen: true,
                        }),
                    }
                    return vec![];
                }
                self.switch(vec![
                    "folder-add".into(),
                    "video".into(),
                    path.to_string_lossy().into_owned(),
                ])
            }
            Answer::Switched(error) => {
                let what = self.working.take();
                self.error = error;
                // Turned on: the rest is done in the web control.
                if self.error.is_none() && what.as_deref() == Some("on") {
                    return vec![Ask::Open(WEB)];
                }
                vec![]
            }
        }
    }
}

#[cfg(test)]
pub mod tests {
    use super::*;
    use kinolune_server::settings::Folder;

    pub fn status(state: State) -> Status {
        Status {
            state,
            failing: vec![],
            folders: vec![Folder {
                path: "/var/home/anna/Видео".into(),
                name: "Видео".into(),
                owner: 1000,
                content: "video".into(),
            }],
            keep_awake: true,
            admins: vec!["anna".into()],
            hostname: "kinolune-tv".into(),
        }
    }

    fn offer(path: &str, content: &str, chosen: bool) -> Offer {
        Offer {
            path: path.into(),
            content: content.into(),
            chosen,
        }
    }

    #[test]
    fn one_press_turns_it_on_and_opens_the_web_control() {
        let mut m = Model {
            offers: vec![
                offer("/home/anna/Фильмы", "video", true),
                offer("/home/anna/Music", "music", false),
            ],
            ..Default::default()
        };
        assert_eq!(m.state(), None);
        m.answer(Answer::Status(Box::new(status(State::Off))));
        // A folder that is not among those offered.
        assert_eq!(m.choose(), [Ask::ChooseFolder]);
        assert!(m.turn_on().is_empty(), "while a folder is being chosen");
        assert!(
            m.answer(Answer::Folder(Some("/home/anna/A".into())))
                .is_empty()
        );
        let args = [
            "on",
            "--video",
            "/home/anna/Фильмы",
            "--video",
            "/home/anna/A",
        ];
        assert_eq!(m.turn_on(), [Ask::Switch(args.map(String::from).to_vec())]);
        assert_eq!(m.state(), Some(State::Starting));
        assert!(m.turn_off().is_empty(), "one change at a time");
        assert_eq!(m.answer(Answer::Switched(None)), [Ask::Open(WEB)]);
        m.answer(Answer::Status(Box::new(status(State::On))));
        assert_eq!(m.turn_off(), [Ask::Switch(vec!["off".into()])]);
        assert!(m.answer(Answer::Switched(None)).is_empty());
    }

    #[test]
    fn refused_and_changed_while_on() {
        let mut m = Model::default();
        m.answer(Answer::Status(Box::new(status(State::Off))));
        m.turn_on();
        let why = Some(("port_busy".to_string(), "80".to_string()));
        assert!(m.answer(Answer::Switched(why.clone())).is_empty());
        assert_eq!((m.state(), m.error.clone()), (Some(State::Off), why));
        m.answer(Answer::Status(Box::new(status(State::On))));
        m.choose();
        assert!(m.error.is_none());
        let asked = m.answer(Answer::Folder(Some("/home/anna/B".into())));
        assert_eq!(
            asked,
            [Ask::Switch(
                ["folder-add", "video", "/home/anna/B"]
                    .map(String::from)
                    .to_vec()
            )]
        );
        assert_eq!(m.state(), Some(State::On), "a folder is no new start");
    }

    #[test]
    fn what_the_server_has_is_not_offered() {
        let mut m = Model {
            offers: vec![offer("/var/home/anna/Видео", "video", true)],
            ..Default::default()
        };
        m.answer(Answer::Status(Box::new(status(State::Off))));
        assert!(m.offers.is_empty());
    }
}
