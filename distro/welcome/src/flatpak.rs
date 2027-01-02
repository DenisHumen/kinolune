// SPDX-License-Identifier: MPL-2.0
//! Installing through libflatpak into the installation of the user: no password, no root.
//!
//! The source has one switch for the whole computer, the one of Flatpak itself: a file
//! `<remote>.flatpakrepo` in `/etc/flatpak/remotes.d` or `/usr/share/flatpak/remotes.d`
//! (Discover reads the same), or a remote added with `flatpak remote-add`. Without it nothing is
//! connected and nothing is downloaded.

use std::cell::{Cell, RefCell};
use std::collections::BTreeSet;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::rc::Rc;

use libflatpak::gio::{self, Cancellable};
use libflatpak::glib;
use libflatpak::prelude::*;
use libflatpak::{Installation, RefKind, Remote, Transaction, TransactionErrorDetails};

use crate::backend::{Backend, Failure};

const NO: Option<&Cancellable> = None;

pub struct Flatpak {
    remote: String,
    folders: Vec<PathBuf>,
}

impl Flatpak {
    pub fn new(remote: &str) -> Self {
        Self {
            remote: remote.to_owned(),
            folders: vec![
                "/etc/flatpak/remotes.d".into(),
                "/usr/share/flatpak/remotes.d".into(),
            ],
        }
    }

    /// For the tests: looks for the file of the source here and not in the system.
    pub fn with_folder(mut self, folder: PathBuf) -> Self {
        self.folders = vec![folder];
        self
    }

    fn file(&self) -> Option<Vec<u8>> {
        let name = format!("{}.flatpakrepo", self.remote);
        self.folders
            .iter()
            .find_map(|d| std::fs::read(d.join(&name)).ok())
    }

    /// The source as the system knows it. The installation of the user needs its own record.
    fn source(&self) -> Option<Remote> {
        if let Some(data) = self.file() {
            return Remote::from_file(&self.remote, &glib::Bytes::from_owned(data))
                .inspect_err(|e| eprintln!("kinolune-welcome: {}.flatpakrepo: {e}", self.remote))
                .ok();
        }
        let system = Installation::new_system(NO).ok()?;
        let known = system
            .remote_by_name(&self.remote, NO)
            .ok()
            .filter(|r| !r.is_disabled())?;
        let keys = system
            .path()?
            .path()?
            .join(format!("repo/{}.trustedkeys.gpg", self.remote));
        let remote = Remote::new(&self.remote);
        remote.set_url(&known.url()?);
        remote.set_gpg_verify(true);
        remote.set_gpg_key(&glib::Bytes::from_owned(std::fs::read(keys).ok()?));
        Some(remote)
    }

    fn connect(&self, user: &Installation) -> Result<(), glib::Error> {
        if user
            .remote_by_name(&self.remote, NO)
            .is_ok_and(|r| !r.is_disabled())
        {
            return Ok(());
        }
        let source = self.source().ok_or_else(|| {
            glib::Error::new(libflatpak::Error::RemoteNotFound, "no source of programs")
        })?;
        user.add_remote(&source, true, NO)
    }

    fn run(&self, id: &str, report: Rc<dyn Fn(f32)>) -> Result<(), glib::Error> {
        let user = Installation::new_user(NO)?;
        self.connect(&user)?;
        let arch =
            libflatpak::functions::default_arch().unwrap_or_else(|| std::env::consts::ARCH.into());
        // Asked first: for the transaction a server that does not answer has "no such program".
        let (kind, branch) = (RefKind::App, Some("stable"));
        user.fetch_remote_ref_sync(&self.remote, kind, id, Some(&arch), branch, NO)?;
        let tx = Transaction::for_installation(&user, NO)?;
        // What the system already has is not downloaded again.
        tx.add_default_dependency_sources();
        tx.set_no_interaction(true);
        tx.add_install(&self.remote, &format!("app/{id}/{arch}/stable"), &[])?;

        // A program brings its runtime: one bar for all of it, by the bytes to download.
        let total = Rc::new(Cell::new(0_u64));
        tx.connect_ready({
            let total = total.clone();
            move |tx| {
                total.set(
                    tx.operations()
                        .iter()
                        .map(|op| op.download_size().max(1))
                        .sum(),
                );
                true
            }
        });
        let finished = Rc::new(Cell::new(0_u64));
        let current = Rc::new(Cell::new(0_u64));
        tx.connect_new_operation({
            let (finished, current) = (finished.clone(), current.clone());
            move |_, op, progress| {
                let size = op.download_size().max(1);
                finished.set(finished.get() + current.replace(size));
                progress.set_update_frequency(250);
                let (total, finished, report) = (total.clone(), finished.clone(), report.clone());
                progress.connect_changed(move |p| {
                    let part = f64::from(p.progress().clamp(0, 100)) / 100.0;
                    let all = total.get().max(1) as f64;
                    report(
                        ((finished.get() as f64 + part * size as f64) / all).clamp(0.0, 1.0) as f32,
                    );
                });
            }
        });
        // `run` only says that it was aborted; the reason comes here.
        let reason: Rc<RefCell<Option<glib::Error>>> = Rc::default();
        tx.connect_operation_error({
            let reason = reason.clone();
            move |_, op, error, details| {
                eprintln!(
                    "kinolune-welcome: {}: {error}",
                    op.get_ref().unwrap_or_default()
                );
                // The crate calls NON_FATAL "FATAL": the bit says that the rest can go on.
                if details.contains(TransactionErrorDetails::FATAL) {
                    return true;
                }
                reason.replace(Some(error.clone()));
                false
            }
        });
        tx.run(NO).map_err(|e| reason.take().unwrap_or(e))
    }
}

impl Backend for Flatpak {
    fn has_source(&mut self) -> bool {
        let of_user = || {
            let user = Installation::new_user(NO).ok()?;
            user.remote_by_name(&self.remote, NO)
                .ok()
                .filter(|r| !r.is_disabled())
        };
        // The record of the user's own installation first: `source` opens the one of the system.
        of_user().or_else(|| self.source()).is_some()
    }

    fn installed(&mut self) -> BTreeSet<String> {
        [Installation::new_user(NO), Installation::new_system(NO)]
            .into_iter()
            .flatten()
            .filter_map(|i| i.list_installed_refs_by_kind(RefKind::App, NO).ok())
            .flatten()
            .filter_map(|r| r.name().map(Into::into))
            .collect()
    }

    /// NetworkManager knows. No answer from it is no reason to stop.
    fn online(&mut self) -> bool {
        let answer = Command::new("nmcli")
            .args(["-t", "networking", "connectivity"])
            .env("LC_ALL", "C")
            .output();
        answer.map_or(true, |o| {
            !matches!(
                String::from_utf8_lossy(&o.stdout).trim(),
                "none" | "limited" | "portal"
            )
        })
    }

    fn install(&mut self, id: &str, report: Rc<dyn Fn(f32)>) -> Result<(), Failure> {
        match self.run(id, report) {
            Ok(()) => Ok(()),
            Err(e) if e.matches(libflatpak::Error::AlreadyInstalled) => Ok(()),
            Err(e) => {
                eprintln!("kinolune-welcome: {id}: {e}");
                Err(kind(&e))
            }
        }
    }
}

fn kind(e: &glib::Error) -> Failure {
    use gio::IOErrorEnum as Io;
    use libflatpak::Error as F;
    if e.matches(F::OutOfSpace) || e.matches(Io::NoSpace) {
        return Failure::Space;
    }
    if e.matches(F::RefNotFound) || e.matches(F::RuntimeNotFound) || e.matches(F::RemoteNotFound) {
        return Failure::Missing;
    }
    let network = [
        Io::HostNotFound,
        Io::HostUnreachable,
        Io::NetworkUnreachable,
        Io::NotConnected,
        Io::ConnectionRefused,
        Io::BrokenPipe,
        Io::TimedOut,
        Io::ProxyFailed,
        Io::PartialInput,
    ];
    // TLS, HTTP/2 and a busy server have no code of their own, only these words (not translated).
    let broke_off = e.matches(Io::Failed) && e.message().contains("While fetching ");
    if e.domain() == gio::ResolverError::domain()
        || network.into_iter().any(|n| e.matches(n))
        || broke_off
    {
        return Failure::Network;
    }
    Failure::Other
}

/// The folder with programs of the user, to tell a test where it may look.
pub fn user_folder() -> Option<PathBuf> {
    Installation::new_user(NO)
        .ok()?
        .path()?
        .path()
        .filter(|p| p.as_path() != Path::new("/"))
}
