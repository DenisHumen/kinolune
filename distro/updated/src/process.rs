// SPDX-License-Identifier: MPL-2.0

//! Runs other programs: their output is collected, and a stop of the agent
//! reaches them.

use std::io;
use std::os::unix::process::ExitStatusExt;
use std::process::{ExitStatus, Stdio};
use std::time::Duration;

use rustix::process::{Pid, Signal, kill_process};
use tokio::io::{AsyncRead, AsyncReadExt};
use tokio::process::{Child, Command};
use tokio::time::timeout;
use tokio_util::sync::CancellationToken;

/// How a program is stopped when the agent stops.
#[derive(Clone, Copy, Debug)]
pub enum Stop {
    Kill,
    /// SIGTERM first; killed when it has not ended after this long.
    Gently(Duration),
}

/// How long the pipes of a program that ended may stay open: a child of its
/// own may have kept them.
const PIPES: Duration = Duration::from_secs(60);

#[derive(Debug)]
pub struct Output {
    pub status: ExitStatus,
    pub stdout: Vec<u8>,
    pub stderr: Vec<u8>,
}

impl Output {
    /// Both outputs in one text, for messages.
    pub fn text(&self) -> String {
        let all = [self.stdout.as_slice(), self.stderr.as_slice()].concat();
        String::from_utf8_lossy(&all).trim().to_owned()
    }
}

/// Runs `cmd` to its end. An error means that it did not start, or that it
/// was stopped and still said that all went well.
pub async fn output(
    mut cmd: Command,
    cancel: &CancellationToken,
    stop: Stop,
) -> io::Result<Output> {
    if cancel.is_cancelled() {
        return Err(cancelled());
    }
    let mut child = cmd
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()?;
    let (out, err) = (child.stdout.take(), child.stderr.take());
    let (ended, wait_over) = tokio::sync::oneshot::channel::<()>();
    let run = async {
        let status = wait(&mut child, cancel, stop).await;
        drop(ended);
        status
    };
    let read = async {
        let both = async { tokio::try_join!(read_all(out), read_all(err)) };
        tokio::pin!(both);
        tokio::select! {
            r = &mut both => r,
            _ = wait_over => timeout(PIPES, both).await.unwrap_or_else(|_| {
                Err(io::Error::other("the program ended, but its output is still open"))
            }),
        }
    };
    let (status, read) = tokio::join!(run, read);
    let ((status, stopped), (stdout, stderr)) = (status?, read?);
    // A stop that came after the end, while the output was read, changes
    // nothing: the restart has been asked for, for example.
    if stopped && status.success() {
        return Err(cancelled());
    }
    Ok(Output {
        status,
        stdout,
        stderr,
    })
}

fn cancelled() -> io::Error {
    io::Error::new(io::ErrorKind::Interrupted, "it was stopped")
}

/// How the program ended, and whether it was stopped.
async fn wait(
    child: &mut Child,
    cancel: &CancellationToken,
    stop: Stop,
) -> io::Result<(ExitStatus, bool)> {
    tokio::select! {
        biased;
        status = child.wait() => return Ok((status?, false)),
        () = cancel.cancelled() => {}
    }
    if let Stop::Gently(grace) = stop {
        // id() is None once the program is reaped, so the number is still its own.
        if let Some(pid) = child
            .id()
            .and_then(|id| i32::try_from(id).ok())
            .and_then(Pid::from_raw)
        {
            let _ = kill_process(pid, Signal::TERM);
        }
        if let Ok(status) = timeout(grace, child.wait()).await {
            return Ok((status?, true));
        }
    }
    child.start_kill()?;
    Ok((child.wait().await?, true))
}

async fn read_all(pipe: Option<impl AsyncRead + Unpin>) -> io::Result<Vec<u8>> {
    let mut data = Vec::new();
    if let Some(mut pipe) = pipe {
        pipe.read_to_end(&mut data).await?;
    }
    Ok(data)
}

/// "exit status 3" or "signal: terminated", for messages.
pub fn describe(status: ExitStatus) -> String {
    match (status.code(), status.signal()) {
        (Some(code), _) => format!("exit status {code}"),
        (None, Some(15)) => "signal: terminated".to_owned(),
        (None, Some(9)) => "signal: killed".to_owned(),
        (None, Some(6)) => "signal: aborted".to_owned(),
        (None, Some(11)) => "signal: segmentation fault".to_owned(),
        (None, signal) => format!("signal: {}", signal.unwrap_or_default()),
    }
}

/// Runs a program that only has to succeed; the error carries what it said.
pub async fn run(name: &str, args: &[&str], cancel: &CancellationToken) -> Result<(), String> {
    let mut cmd = Command::new(name);
    cmd.args(args);
    let line = || [&[name], args].concat().join(" ");
    let out = output(cmd, cancel, Stop::Kill)
        .await
        .map_err(|e| format!("{}: {e}", line()))?;
    if out.status.success() {
        return Ok(());
    }
    Err(format!(
        "{}: {}: {}",
        line(),
        describe(out.status),
        out.text()
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    async fn stopped_after(ms: u64, script: &str) -> io::Result<Output> {
        let cancel = CancellationToken::new();
        let mut cmd = Command::new("sh");
        cmd.args(["-c", script]);
        let stop = async {
            tokio::time::sleep(Duration::from_millis(ms)).await;
            cancel.cancel();
        };
        let gently = Stop::Gently(Duration::from_secs(20));
        tokio::join!(output(cmd, &cancel, gently), stop).0
    }

    #[tokio::test]
    async fn a_stop_after_the_end_changes_nothing() {
        // What it started holds the output open until after the stop.
        let out = stopped_after(500, "sleep 1 & echo done").await.unwrap();
        assert!(out.status.success());
        assert_eq!(out.text(), "done");
    }

    #[tokio::test]
    async fn a_stopped_program_has_not_succeeded() {
        let script = "trap 'exit 0' TERM; while :; do sleep 0.1; done";
        let e = stopped_after(500, script).await.unwrap_err();
        assert_eq!(e.kind(), io::ErrorKind::Interrupted);
    }
}
