// SPDX-License-Identifier: MPL-2.0
//! The steps of the program without any drawing: what is shown, what a button does, what is
//! remembered. The window asks it and tells it; the tests do the same.

use std::collections::BTreeSet;

use crate::backend::{Event, Failure};
use crate::catalogue::{Catalogue, Program, Purpose};
use crate::saved::{Saved, Store};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Page {
    Welcome,
    /// An installation was cut short last time.
    Resume,
    Purpose,
    Programs,
    /// The source of programs is not connected on this computer.
    NoSource,
    Install,
    Done,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum JobState {
    Waiting,
    Offline,
    /// Part that is done, 0 to 1.
    Going(f32),
    Done,
    Failed(Failure),
}

#[derive(Clone, Debug)]
pub struct Job {
    pub id: String,
    pub state: JobState,
}

/// What the window has to do after a button.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Act {
    Nothing,
    Install(Vec<String>),
    Close,
}

pub struct Model {
    pub page: Page,
    pub catalogue: Catalogue,
    pub saved: Saved,
    /// Not known in the first moments.
    pub source: Option<bool>,
    pub online: bool,
    pub installed: BTreeSet<String>,
    pub jobs: Vec<Job>,
    /// The question before an installation is stopped.
    pub asks_stop: bool,
    store: Store,
}

impl Model {
    pub fn new(catalogue: Catalogue, store: Store) -> Self {
        let mut saved = store.load();
        saved.pending.retain(|id| catalogue.find(id).is_some());
        let page = if saved.pending.is_empty() {
            Page::Welcome
        } else {
            Page::Resume
        };
        Self {
            page,
            catalogue,
            saved,
            source: None,
            online: true,
            installed: BTreeSet::new(),
            jobs: Vec::new(),
            asks_stop: false,
            store,
        }
    }

    // ---- what is shown ----

    /// Number of the step and of all steps; the last two pages have none.
    pub fn step(&self) -> Option<(usize, usize)> {
        match self.page {
            _ if self.source == Some(false) => None,
            Page::Welcome => Some((1, 4)),
            Page::Purpose => Some((2, 4)),
            Page::Programs => Some((3, 4)),
            Page::Install => Some((4, 4)),
            Page::Resume | Page::NoSource | Page::Done => None,
        }
    }

    pub fn programs(&self) -> Vec<Program> {
        self.catalogue.list(&self.saved.purposes).cloned().collect()
    }

    pub fn ticked(&self, p: &Program) -> bool {
        self.saved
            .ticks
            .get(&p.id)
            .copied()
            .unwrap_or_else(|| self.saved.purposes.iter().any(|&u| p.suggested_for(u)))
    }

    /// Ticked programs that are not on the computer yet.
    pub fn chosen(&self) -> Vec<String> {
        self.catalogue
            .list(&self.saved.purposes)
            .filter(|p| self.ticked(p) && !self.installed.contains(&p.id))
            .map(|p| p.id.clone())
            .collect()
    }

    pub fn name<'a>(&'a self, id: &'a str) -> &'a str {
        self.catalogue.find(id).map_or(id, |p| &p.name)
    }

    pub fn pending_names(&self) -> String {
        self.saved
            .pending
            .iter()
            .map(|id| self.name(id))
            .collect::<Vec<_>>()
            .join(", ")
    }

    pub fn done_count(&self) -> usize {
        self.jobs
            .iter()
            .filter(|j| j.state == JobState::Done)
            .count()
    }

    pub fn failed(&self) -> impl Iterator<Item = (&str, Failure)> {
        self.jobs.iter().filter_map(|j| match j.state {
            JobState::Failed(f) => Some((self.name(&j.id), f)),
            _ => None,
        })
    }

    /// Part of the whole installation, 0 to 1.
    pub fn progress(&self) -> f32 {
        if self.jobs.is_empty() {
            return 0.0;
        }
        let parts = self.jobs.iter().map(|j| match j.state {
            JobState::Going(part) => part,
            JobState::Done | JobState::Failed(_) => 1.0,
            JobState::Waiting | JobState::Offline => 0.0,
        });
        parts.sum::<f32>() / self.jobs.len() as f32
    }

    // ---- what the person does ----

    pub fn toggle_purpose(&mut self, purpose: Purpose) {
        let all = &mut self.saved.purposes;
        match all.iter().position(|&p| p == purpose) {
            Some(i) => drop(all.remove(i)),
            None => all.push(purpose),
        }
        self.store.save(&self.saved);
    }

    pub fn toggle_program(&mut self, id: &str) {
        let Some(program) = self.catalogue.find(id) else {
            return;
        };
        let now = !self.ticked(program);
        self.saved.ticks.insert(id.to_owned(), now);
        self.store.save(&self.saved);
    }

    pub fn can_go_on(&self) -> bool {
        self.page != Page::Programs || (self.online && !self.chosen().is_empty())
    }

    /// The main button of the page.
    pub fn go_on(&mut self) -> Act {
        if !self.can_go_on() {
            return Act::Nothing;
        }
        match self.page {
            Page::Welcome => {
                self.page = if self.source == Some(false) {
                    Page::NoSource
                } else {
                    Page::Purpose
                }
            }
            Page::Purpose => self.page = Page::Programs,
            Page::Programs => return self.install(self.chosen()),
            Page::Resume if self.source == Some(false) => self.page = Page::NoSource,
            Page::Resume => return self.install(self.saved.pending.clone()),
            Page::Install => {}
            Page::NoSource | Page::Done => return self.finish(),
        }
        Act::Nothing
    }

    pub fn back(&mut self) {
        self.page = match self.page {
            Page::Purpose | Page::NoSource => Page::Welcome,
            Page::Programs => Page::Purpose,
            other => other,
        };
    }

    fn install(&mut self, ids: Vec<String>) -> Act {
        self.saved.pending.clone_from(&ids);
        self.store.save(&self.saved);
        self.jobs = ids
            .iter()
            .map(|id| Job {
                id: id.clone(),
                state: JobState::Waiting,
            })
            .collect();
        self.page = Page::Install;
        Act::Install(ids)
    }

    pub fn retry(&mut self) -> Act {
        let mut ids = Vec::new();
        for job in &mut self.jobs {
            if matches!(job.state, JobState::Failed(_)) {
                job.state = JobState::Waiting;
                ids.push(job.id.clone());
            }
        }
        self.page = Page::Install;
        Act::Install(ids)
    }

    /// "Finish", "Not now", "Finish without programs": the program does not come back by itself.
    pub fn finish(&mut self) -> Act {
        self.saved.finished = true;
        self.saved.pending.clear();
        self.store.save(&self.saved);
        Act::Close
    }

    /// The window is being closed. Not a "no": the program asks again at the next login.
    pub fn may_close(&mut self) -> bool {
        self.asks_stop = self.page == Page::Install;
        !self.asks_stop
    }

    // ---- what happens by itself ----

    pub fn event(&mut self, event: Event) {
        match event {
            Event::State {
                source,
                online,
                installed,
            } => {
                self.source = Some(source);
                self.online = online;
                self.installed = installed;
                match self.page {
                    Page::Purpose | Page::Programs if !source => self.page = Page::NoSource,
                    // Connected while the page was open.
                    Page::NoSource if source => self.page = Page::Purpose,
                    _ => {}
                }
            }
            Event::Started(id) => self.set(&id, JobState::Going(0.0)),
            Event::Progress(id, part) => self.set(&id, JobState::Going(part)),
            Event::Offline(id) => self.set(&id, JobState::Offline),
            Event::Done(id) => {
                self.set(&id, JobState::Done);
                self.saved.pending.retain(|p| *p != id);
                self.store.save(&self.saved);
                self.installed.insert(id);
            }
            Event::Failed(id, failure) => self.set(&id, JobState::Failed(failure)),
        }
        let over = |j: &Job| matches!(j.state, JobState::Done | JobState::Failed(_));
        if self.page == Page::Install && self.jobs.iter().all(over) {
            self.page = Page::Done;
            self.asks_stop = false;
        }
    }

    fn set(&mut self, id: &str, state: JobState) {
        if let Some(job) = self.jobs.iter_mut().find(|j| j.id == id) {
            job.state = state;
        }
    }
}

#[cfg(test)]
mod tests {
    use std::time::{Duration, Instant};

    use super::*;
    use crate::backend::Worker;
    use crate::demo::Demo;

    const LIBRE: &str = "org.libreoffice.LibreOffice";
    const STEAM: &str = "com.valvesoftware.Steam";
    const HEROIC: &str = "com.heroicgameslauncher.hgl";

    fn store(name: &str) -> Store {
        let dir =
            std::env::temp_dir().join(format!("kinolune-model-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        Store(Some(dir.join("state.json")))
    }

    fn model(store: &Store) -> Model {
        Model::new(Catalogue::built_in(), store.clone())
    }

    fn state(source: bool, online: bool, installed: &[&str]) -> Event {
        Event::State {
            source,
            online,
            installed: installed.iter().map(|&s| s.to_owned()).collect(),
        }
    }

    fn at_programs(m: &mut Model, purpose: Purpose) {
        m.event(state(true, true, &[]));
        m.go_on();
        m.toggle_purpose(purpose);
        m.go_on();
        assert_eq!(m.page, Page::Programs);
    }

    /// Runs the thread with the demo backend until the page is `until`.
    fn play(m: &mut Model, demo: Demo, act: Act, until: Page) {
        let worker = Worker::start(move || demo, Some(Duration::from_millis(2)), || {});
        let Act::Install(ids) = act else {
            panic!("{act:?}")
        };
        worker.install(ids);
        let start = Instant::now();
        while m.page != until {
            assert!(
                start.elapsed() < Duration::from_secs(20),
                "stuck on {:?} {:?}",
                m.page,
                m.jobs
            );
            match worker.event() {
                Some(event) => m.event(event),
                None => std::thread::sleep(Duration::from_millis(1)),
            }
        }
    }

    #[test]
    fn from_the_first_page_to_the_end() {
        let store = store("whole");
        let mut m = model(&store);
        at_programs(&mut m, Purpose::Games);
        assert_eq!(m.chosen(), [STEAM, HEROIC]);
        let act = m.go_on();
        assert_eq!(store.load().pending, [STEAM, HEROIC]);
        play(&mut m, Demo::default(), act, Page::Done);
        assert_eq!((m.done_count(), m.failed().count()), (2, 0));
        assert!(!store.load().finished, "only the button ends it");
        assert_eq!(m.go_on(), Act::Close);
        assert_eq!(
            store.load(),
            Saved {
                finished: true,
                pending: vec![],
                ..store.load()
            }
        );
    }

    #[test]
    fn closed_halfway_it_asks_again_and_goes_on() {
        let store = store("halfway");
        let mut m = model(&store);
        at_programs(&mut m, Purpose::Games);
        assert!(m.may_close(), "nothing runs yet");
        assert_eq!(
            model(&store).saved.purposes,
            [Purpose::Games],
            "the answers stay"
        );

        m.go_on();
        m.event(Event::Started(STEAM.into()));
        m.event(Event::Done(STEAM.into()));
        m.event(Event::Started(HEROIC.into()));
        assert!(!m.may_close(), "asks before stopping");
        assert!(m.asks_stop);
        drop(m); // The power went out.

        let mut m = model(&store);
        assert!(!m.saved.finished);
        assert_eq!(
            (m.page, m.pending_names()),
            (Page::Resume, "Heroic".to_owned())
        );
        let act = m.go_on();
        assert_eq!(act, Act::Install(vec![HEROIC.into()]));
        play(&mut m, Demo::default(), act, Page::Done);
        assert!(store.load().pending.is_empty());
    }

    #[test]
    fn once_finished_only_a_cut_installation_brings_it_back() {
        let store = store("menu");
        let mut m = model(&store);
        m.finish();
        assert!(model(&store).saved.over());

        // Later from the menu: one more purpose, and the window is closed with the cross.
        at_programs(&mut m, Purpose::Games);
        let act = m.go_on();
        let again = model(&store);
        assert!(!again.saved.over(), "cut short");
        assert_eq!(again.page, Page::Resume);
        play(&mut m, Demo::default(), act, Page::Done);
        assert!(m.may_close());
        assert!(
            model(&store).saved.over(),
            "all is installed, it was finished before"
        );
    }

    #[test]
    fn skipped_it_does_not_come_back() {
        let store = store("skipped");
        assert_eq!(model(&store).finish(), Act::Close);
        let m = model(&store);
        assert!(m.saved.finished);
        assert_eq!(m.page, Page::Welcome, "but it opens from the menu");
    }

    #[test]
    fn without_a_source_it_says_so_and_ends() {
        let mut m = model(&Store::default());
        m.event(state(false, true, &[]));
        m.go_on();
        assert_eq!(m.page, Page::NoSource);
        m.event(state(true, true, &[]));
        assert_eq!(m.page, Page::Purpose, "connected meanwhile");
        m.event(state(false, true, &[]));
        assert_eq!(m.go_on(), Act::Close);
    }

    #[test]
    fn without_the_internet_it_waits_for_it() {
        let mut m = model(&Store::default());
        at_programs(&mut m, Purpose::Office);
        m.event(state(true, false, &[]));
        assert!(!m.can_go_on());
        assert_eq!(m.go_on(), Act::Nothing);
        m.event(state(true, true, &[]));
        assert!(m.can_go_on());
    }

    #[test]
    fn a_cut_of_the_internet_does_not_fail_a_program() {
        let mut m = model(&Store::default());
        at_programs(&mut m, Purpose::Games);
        let act = m.go_on();
        let demo = Demo {
            // Before the thread starts, before the first try, after it broke; then three times nothing.
            online: vec![true, true, false, false, false, true],
            failures: [(STEAM.to_owned(), vec![Failure::Network])].into(),
            ..Default::default()
        };
        play(&mut m, demo, act, Page::Done);
        assert_eq!(m.done_count(), 2);
    }

    #[test]
    fn a_source_that_never_answers_is_a_failure_in_the_end() {
        let mut m = model(&Store::default());
        at_programs(&mut m, Purpose::Games);
        let act = m.go_on();
        let demo = Demo {
            failures: [(STEAM.to_owned(), vec![Failure::Network; 9])].into(),
            ..Default::default()
        };
        play(&mut m, demo, act, Page::Done);
        assert_eq!(
            m.failed().collect::<Vec<_>>(),
            [("Steam", Failure::Network)]
        );
    }

    #[test]
    fn a_dead_source_is_waited_for_once_and_not_for_every_program() {
        let mut m = model(&Store::default());
        at_programs(&mut m, Purpose::Games);
        let act = m.go_on();
        let demo = Demo {
            failures: [STEAM, HEROIC]
                .map(|id| (id.to_owned(), vec![Failure::Network; 99]))
                .into(),
            ..Default::default()
        };
        let worker = Worker::start(move || demo, Some(Duration::from_millis(2)), || {});
        let Act::Install(ids) = act else { panic!() };
        worker.install(ids);
        let (mut started, mut waited) = (vec![], 0);
        while m.page != Page::Done {
            let Some(event) = worker.event() else {
                std::thread::sleep(Duration::from_millis(1));
                continue;
            };
            match &event {
                Event::Started(id) => started.push(id.clone()),
                Event::Offline(_) => waited += 1,
                _ => {}
            }
            m.event(event);
        }
        let tries = |id| started.iter().filter(|s| *s == id).count();
        assert_eq!((tries(STEAM), tries(HEROIC)), (6, 1));
        assert_eq!(waited, 5, "the person sees that it waits");
    }

    #[test]
    fn a_failed_program_can_be_tried_again() {
        let store = store("again");
        let mut m = model(&store);
        at_programs(&mut m, Purpose::Games);
        let act = m.go_on();
        let demo = Demo {
            failures: [(STEAM.to_owned(), vec![Failure::Space])].into(),
            ..Default::default()
        };
        play(&mut m, demo, act, Page::Done);
        assert_eq!((m.done_count(), m.failed().count()), (1, 1));
        assert_eq!(
            store.load().pending,
            [STEAM],
            "a start after a cut offers it too"
        );
        let act = m.retry();
        assert_eq!(act, Act::Install(vec![STEAM.into()]));
        play(&mut m, Demo::default(), act, Page::Done);
        assert_eq!((m.done_count(), m.failed().count()), (2, 0));
    }

    #[test]
    fn ticks_follow_the_purpose_until_changed_by_hand() {
        let mut m = model(&Store::default());
        at_programs(&mut m, Purpose::Study);
        assert!(m.chosen().contains(&LIBRE.to_owned()));
        m.toggle_program(LIBRE);
        m.back();
        m.toggle_purpose(Purpose::Office);
        m.go_on();
        assert!(
            !m.chosen().contains(&LIBRE.to_owned()),
            "taken off by hand, stays off"
        );
        assert!(m.chosen().contains(&"org.mozilla.Thunderbird".to_owned()));
    }

    #[test]
    fn what_is_there_is_not_installed_again() {
        let mut m = model(&Store::default());
        at_programs(&mut m, Purpose::Games);
        m.event(state(true, true, &[STEAM]));
        assert_eq!(m.chosen(), [HEROIC]);
    }

    #[test]
    fn no_purpose_shows_all_and_ticks_none() {
        let mut m = model(&Store::default());
        m.event(state(true, true, &[]));
        m.go_on();
        m.go_on();
        assert_eq!(m.programs().len(), m.catalogue.programs.len());
        assert!(m.chosen().is_empty() && !m.can_go_on());
    }
}
