// SPDX-License-Identifier: MPL-2.0
//! A backend that installs nothing: for the tests, the pictures and `--demo`.

use std::collections::{BTreeMap, BTreeSet};
use std::rc::Rc;
use std::time::Duration;

use crate::backend::{Backend, Failure};

#[derive(Clone, Debug)]
pub struct Demo {
    pub source: bool,
    pub installed: BTreeSet<String>,
    /// Answers of `online`, one per question; the last one stays.
    pub online: Vec<bool>,
    /// Failures of a program, one per try; then it is installed.
    pub failures: BTreeMap<String, Vec<Failure>>,
    pub step: Duration,
}

impl Default for Demo {
    fn default() -> Self {
        Self {
            source: true,
            installed: BTreeSet::new(),
            online: vec![true],
            failures: BTreeMap::new(),
            step: Duration::ZERO,
        }
    }
}

impl Backend for Demo {
    fn has_source(&mut self) -> bool {
        self.source
    }

    fn installed(&mut self) -> BTreeSet<String> {
        self.installed.clone()
    }

    fn online(&mut self) -> bool {
        if self.online.len() > 1 {
            self.online.remove(0)
        } else {
            self.online[0]
        }
    }

    fn install(&mut self, id: &str, report: Rc<dyn Fn(f32)>) -> Result<(), Failure> {
        let fails = self
            .failures
            .get_mut(id)
            .filter(|f| !f.is_empty())
            .map(|f| f.remove(0));
        for i in 0..20_u8 {
            report(f32::from(i) / 20.0);
            std::thread::sleep(self.step);
            if i == 8
                && let Some(failure) = fails
            {
                return Err(failure);
            }
        }
        self.installed.insert(id.to_owned());
        Ok(())
    }
}
