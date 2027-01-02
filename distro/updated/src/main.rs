// SPDX-License-Identifier: MPL-2.0

//! alpha-updated, the update agent of Kinolune OS: it checks, downloads and
//! applies OS images with bootc, rolls back, and restarts the machine by
//! itself only in the maintenance window when nobody uses it. The API is JSON
//! over the unix socket /run/alpha-updated/api.sock; the person at the screen
//! of the device gets a narrower one, /run/alpha-updated/session.sock, where
//! polkit decides (DIST-036). See distro/updated/README.md.

mod agent;
mod api;
mod bootc;
mod flags;
mod http;
mod json;
mod log;
mod polkit;
mod process;
mod rollout;
mod settings;
mod sockets;
#[cfg(test)]
mod testing;
mod time;
mod varsnap;
mod veto;

use std::collections::HashMap;
use std::error::Error;
use std::fs;
use std::path::Path;
use std::process::ExitCode;
use std::sync::Arc;
use std::time::Duration;

use async_trait::async_trait;
use jiff::Timestamp;
use tokio::process::Command;
use tokio::signal::unix::{SignalKind, signal};
use tokio::time::timeout;
use tokio_util::sync::CancellationToken;
use tokio_util::task::TaskTracker;

use crate::agent::{Agent, Config, Machine};
use crate::api::{Door, Server};
use crate::flags::{Flags, Stop};
use crate::log::{Format, Level, Log};
use crate::polkit::Pkcheck;
use crate::rollout::{Rollout, Source};
use crate::settings::AutoMode;
use crate::sockets::Sockets;
use crate::varsnap::{BootAction, VarSnap};
use crate::veto::Veto;

type Result<T> = std::result::Result<T, Box<dyn Error>>;

fn main() -> ExitCode {
    let mut args = std::env::args().skip(1).peekable();
    let done = if args.next_if(|a| a == "var-restore").is_some() {
        runtime().and_then(|rt| rt.block_on(var_restore()))
    } else {
        match Flags::from_env().parse(args) {
            Ok(flags) => run(&flags),
            Err(Stop::Help(text)) => {
                eprint!("{text}");
                return ExitCode::SUCCESS;
            }
            Err(Stop::Wrong(why)) => {
                eprintln!("{why}\nalpha-updated -h shows the flags");
                return ExitCode::from(2);
            }
        }
    };
    if let Err(e) = done {
        eprintln!("alpha-updated: {e}");
        return ExitCode::FAILURE;
    }
    ExitCode::SUCCESS
}

/// One thread is enough: the agent mostly waits.
fn runtime() -> Result<tokio::runtime::Runtime> {
    Ok(tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()?)
}

fn run(flags: &Flags) -> Result<()> {
    let log = Log::stderr(flags.log_level.parse::<Level>()?, Format::Json);
    let version = read_version(Path::new(&flags.version_file));
    let about = |key: &str| version.get(key).cloned().unwrap_or_default();

    let default_auto =
        AutoMode::parse(&flags.default_auto).map_err(|e| format!("-default-auto: {e}"))?;
    let reboot: Vec<String> = flags
        .reboot_command
        .split_whitespace()
        .map(str::to_owned)
        .collect();
    if reboot.is_empty() {
        return Err("-reboot-command is empty".into());
    }

    let cancel = CancellationToken::new();
    let config = Config {
        state_dir: (&flags.state_dir).into(),
        default_auto,
        check_interval: Some(flags.check_interval)
            .filter(|d| !d.is_zero())
            .unwrap_or(Flags::default().check_interval),
        default_repo: about("ALPHA_IMAGE_REPO"),
        os_version: about("ALPHA_OS_VERSION"),
        var_snap: flags.var_snapshots.then(|| {
            let keep = usize::try_from(flags.var_keep)
                .ok()
                .filter(|n| *n > 0)
                .unwrap_or(3);
            Box::new(varsnap::Manager::new(keep, log.clone())) as Box<dyn VarSnap>
        }),
        rollout: rollout(flags, &log),
        veto: veto(flags, &log),
        machine: Box::new(Systemd { reboot }),
        now: Timestamp::now,
        cancel: cancel.clone(),
        log: log.clone(),
    };
    let bootc = bootc::Client {
        runner: Arc::new(bootc::Exec((&flags.bootc).into())),
        enforce_signature_policy: about("ALPHA_SIGNATURE_POLICY") == "enforce",
    };
    let sockets = match sockets::from_systemd()? {
        Some(sockets) => sockets,
        None => sockets::create(
            &flags.socket,
            &flags.socket_group,
            &flags.session_socket,
            &flags.session_group,
        )?,
    };
    let agent = Agent::new(config, bootc);
    let mut attrs = vec![
        ("socket", sockets.api.path().into()),
        ("socket_activated", sockets.activated.into()),
        ("state_dir", flags.state_dir.as_str().into()),
        ("os_version", about("ALPHA_OS_VERSION").into()),
        ("media_veto", (!flags.media_activity_url.is_empty()).into()),
        ("local_session_veto", flags.local_session_veto.into()),
    ];
    attrs.extend(
        sockets
            .session
            .iter()
            .map(|s| ("session_socket", s.path().into())),
    );
    log.write(Level::Info, "alpha-updated started", &attrs);

    run_to_end(runtime()?, serve(flags, &agent, &sockets, log, cancel))
}

/// Runs `work` and leaves. Dropping the runtime would wait for its threads,
/// and one may look up a name for half a minute when the DNS does not answer:
/// the machine would wait as long to restart.
fn run_to_end<T>(runtime: tokio::runtime::Runtime, work: impl Future<Output = T>) -> T {
    let done = runtime.block_on(work);
    runtime.shutdown_background();
    done
}

async fn serve(
    flags: &Flags,
    agent: &Arc<Agent>,
    sockets: &Sockets,
    log: Log,
    cancel: CancellationToken,
) -> Result<()> {
    let (mut term, mut int) = (
        signal(SignalKind::terminate())?,
        signal(SignalKind::interrupt())?,
    );
    let stop = cancel.clone();
    tokio::spawn(async move {
        tokio::select! {
            _ = term.recv() => {}
            _ = int.recv() => {}
        }
        stop.cancel();
    });

    agent.start().await;
    let connections = TaskTracker::new();
    let server = Arc::new(Server {
        agent: agent.clone(),
        log: log.clone(),
        stop: cancel.clone(),
        connections: connections.clone(),
    });
    connections.spawn(server.clone().serve(sockets.api.accept()?, Door::Admin));
    if let Some(session) = &sockets.session {
        let polkit = Pkcheck {
            path: (&flags.pkcheck).into(),
            proc: "/proc".into(),
        };
        connections.spawn(server.serve(session.accept()?, Door::Session(Arc::new(polkit))));
    }
    let (scheduler, delay, every) = (agent.clone(), flags.start_delay, flags.tick);
    tokio::spawn(async move { scheduler.run(delay, every).await });

    cancel.cancelled().await;
    log!(log, Info, "shutting down");
    connections.close();
    let _ = timeout(Duration::from_secs(10), connections.wait()).await;
    agent.wait().await;
    Ok(())
}

fn rollout(flags: &Flags, log: &Log) -> Option<Box<dyn Rollout>> {
    let (key, id) = (Path::new(&flags.channels_key), Path::new(&flags.machine_id));
    match Source::open(&flags.channels_url, key, id) {
        Ok(source) => {
            log!(
                log,
                Info,
                "staged rollout on",
                "manifests" = flags.channels_url
            );
            Some(Box::new(source))
        }
        Err(e) => {
            log!(log, Warn, "staged rollout off", "reason" = e);
            None
        }
    }
}

fn veto(flags: &Flags, log: &Log) -> Box<dyn Veto> {
    let command = vec!["/usr/libexec/alpha/alpha-notify".into(), "busy".into()];
    let mut all: Vec<Box<dyn Veto>> = vec![Box::new(veto::Pools { command })];
    if !flags.media_activity_url.is_empty() {
        all.push(Box::new(veto::MediaServer {
            url: flags.media_activity_url.clone(),
            cert_file: (&flags.media_cert).into(),
            timeout: Duration::from_secs(5),
            log: log.clone(),
        }));
    }
    if flags.local_session_veto {
        all.push(Box::new(veto::LocalSession {
            proc: "/proc".into(),
        }));
    }
    Box::new(veto::All(all))
}

/// The machine under systemd.
struct Systemd {
    /// The command and its arguments; not empty.
    reboot: Vec<String>,
}

#[async_trait]
impl Machine for Systemd {
    async fn reboot(&self, cancel: &CancellationToken) -> std::result::Result<(), String> {
        let (program, args) = self.reboot.split_first().ok_or("no reboot command")?;
        let args: Vec<&str> = args.iter().map(String::as_str).collect();
        process::run(program, &args, cancel).await
    }

    async fn healthy(&self, cancel: &CancellationToken) -> bool {
        let mut cmd = Command::new("systemctl");
        cmd.args(["is-active", "--quiet", "boot-complete.target"]);
        process::output(cmd, cancel, process::Stop::Kill)
            .await
            .is_ok_and(|out| out.status.success())
    }
}

/// The KEY=VALUE lines of /usr/share/alpha/version.
fn read_version(path: &Path) -> HashMap<String, String> {
    let text = fs::read(path).unwrap_or_default();
    String::from_utf8_lossy(&text)
        .lines()
        .filter_map(|l| l.trim().split_once('='))
        .map(|(k, v)| (k.to_owned(), v.to_owned()))
        .collect()
}

/// Runs early in boot (alpha-var-restore.service, before var.mount): puts /var
/// back to the snapshot from before the update when the old deployment came
/// back after the new one had booted (DIST-010).
async fn var_restore() -> Result<()> {
    let log = Log::stderr(Level::Info, Format::Text);
    if !Path::new("/run/ostree-booted").exists() {
        log!(log, Info, "not an ostree system, nothing to do");
        return Ok(());
    }
    let booted = varsnap::booted_checksum(Path::new("/proc/cmdline"), Path::new("/sysroot"))
        .unwrap_or_else(|e| {
            log!(
                log,
                Warn,
                "cannot tell the booted deployment, the /var marker is kept",
                "err" = e.to_string()
            );
            String::new()
        });
    let cancel = CancellationToken::new();
    let late = cancel.clone();
    tokio::spawn(async move {
        tokio::time::sleep(Duration::from_secs(5 * 60)).await;
        late.cancel();
    });
    let action = match varsnap::Manager::new(3, log.clone())
        .boot(&cancel, &booted)
        .await
    {
        Ok(action) => action,
        Err(e @ varsnap::Error::NoLayout(_)) => {
            log!(
                log,
                Info,
                "no @var subvolume, nothing to do",
                "reason" = e.to_string()
            );
            return Ok(());
        }
        Err(e) => return Err(e.into()),
    };
    if action == BootAction::Restored {
        // For alpha-notify: this /var is from a running system (BUG-852).
        if let Err(e) = fs::write("/run/kinolune-var-restored", "") {
            log!(log, Warn, "say that /var came back", "err" = e.to_string());
        }
    }
    log!(
        log,
        Info,
        "var-restore done",
        "booted" = booted,
        "action" = action
    );
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_slow_lookup_does_not_hold_the_stop() {
        let begin = std::time::Instant::now();
        run_to_end(runtime().unwrap(), async {
            let (started, running) = tokio::sync::oneshot::channel();
            tokio::task::spawn_blocking(move || {
                let _ = started.send(());
                std::thread::sleep(Duration::from_secs(20));
            });
            running.await.unwrap();
        });
        assert!(begin.elapsed() < Duration::from_secs(10));
    }

    #[test]
    fn version_file() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("version");
        let text = "ALPHA_OS_VERSION=45.20261120.1\nALPHA_IMAGE_REPO=ghcr.io/denishumen/alpha-os\n\nbroken\n";
        fs::write(&path, text).unwrap();
        let v = read_version(&path);
        assert_eq!(v["ALPHA_OS_VERSION"], "45.20261120.1");
        assert_eq!(v["ALPHA_IMAGE_REPO"], "ghcr.io/denishumen/alpha-os");
        assert_eq!(v.len(), 2);
        assert!(read_version(&dir.path().join("missing")).is_empty());
    }
}
