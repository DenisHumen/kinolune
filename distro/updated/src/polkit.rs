// SPDX-License-Identifier: MPL-2.0

//! Who is on the other end of a socket, and whether polkit lets them change
//! the system.

use std::fs;
use std::path::{Path, PathBuf};

use async_trait::async_trait;
use tokio::process::Command;
use tokio_util::sync::CancellationToken;

use crate::process::{self, Stop};

/// The polkit action of the session socket (DIST-036):
/// org.kinolune.os-update.policy. The rule 50-kinolune-os-update.rules grants
/// it to an active local session of a member of the "kinolune" group, and
/// nobody else (the defaults of the action are "no", so nothing asks for a
/// password).
pub const SESSION_ACTION: &str = "org.kinolune.os-update.manage";

/// The peer of a connection over a unix socket (SO_PEERCRED).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Peer {
    pub uid: u32,
    pub gid: u32,
    pub pid: i32,
}

/// Decides whether a peer of the session socket may change the system.
#[async_trait]
pub trait Authorizer: Send + Sync {
    /// `gone`: the peer went away, nobody waits for the answer any more.
    async fn allowed(&self, gone: &CancellationToken, peer: Peer) -> Result<bool, String>;
}

/// Asks polkit with pkcheck(1). The process is named by pid, start time and
/// uid, so a pid used again by another program does not inherit the answer. No
/// questions to the person: a rule that would ask for a password means "no".
pub struct Pkcheck {
    /// Normally /usr/bin/pkcheck.
    pub path: PathBuf,
    /// /proc; tests use a folder.
    pub proc: PathBuf,
}

#[async_trait]
impl Authorizer for Pkcheck {
    async fn allowed(&self, gone: &CancellationToken, peer: Peer) -> Result<bool, String> {
        if peer.pid <= 0 {
            return Err("peer pid unknown".into());
        }
        let start = start_time(&self.proc, peer.pid)?;
        let mut cmd = Command::new(&self.path);
        cmd.args([
            "--action-id",
            SESSION_ACTION,
            "--process",
            &format!("{},{start},{}", peer.pid, peer.uid),
        ]);
        let out = process::output(cmd, gone, Stop::Kill)
            .await
            .map_err(|e| format!("pkcheck: {e}"))?;
        match out.status.code() {
            Some(0) => Ok(true),
            // Not authorized, a password would be needed, dismissed.
            Some(1..=3) => Ok(false),
            _ => Err(format!(
                "pkcheck: {}: {}",
                process::describe(out.status),
                out.text()
            )),
        }
    }
}

/// Field 22 of /proc/<pid>/stat: clock ticks since boot.
fn start_time(proc: &Path, pid: i32) -> Result<u64, String> {
    let path = proc.join(pid.to_string()).join("stat");
    let stat = fs::read(&path).map_err(|e| format!("{}: {e}", path.display()))?;
    let stat = String::from_utf8_lossy(&stat);
    // The name of the command (field 2) is in parentheses and may hold spaces
    // and parentheses itself.
    let (_, rest) = stat.rsplit_once(')').ok_or("stat: no command name")?;
    let field = rest
        .split_whitespace()
        .nth(22 - 3)
        .ok_or("stat: too few fields")?;
    field.parse().map_err(|e| format!("stat: start time: {e}"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::script;

    fn fake_proc(comm: &str, start: &str) -> tempfile::TempDir {
        let dir = tempfile::tempdir().unwrap();
        fs::create_dir(dir.path().join("1234")).unwrap();
        // Fields 3–21, then 22 (the start time), then more.
        let stat = format!("1234 ({comm}) S {}{start} 0 0\n", "0 ".repeat(18));
        fs::write(dir.path().join("1234/stat"), stat).unwrap();
        dir
    }

    #[test]
    fn start_time_skips_the_command_name() {
        let proc = fake_proc("kinolune (main) 7", "987654");
        assert_eq!(start_time(proc.path(), 1234), Ok(987654));
        assert!(start_time(proc.path(), 999).is_err());
    }

    #[tokio::test]
    async fn pkcheck_answers() {
        let proc = fake_proc("kinolune", "4242");
        let peer = Peer {
            uid: 1000,
            gid: 1000,
            pid: 1234,
        };
        for (code, want) in [
            (0, Some(true)),
            (1, Some(false)),
            (2, Some(false)),
            (3, Some(false)),
            (127, None),
        ] {
            let dir = tempfile::tempdir().unwrap();
            let args = dir.path().join("args");
            let path = script(
                dir.path(),
                "pkcheck",
                &format!("echo \"$@\" > {}\nexit {code}\n", args.display()),
            );
            let p = Pkcheck {
                path,
                proc: proc.path().into(),
            };
            let gone = CancellationToken::new();
            assert_eq!(p.allowed(&gone, peer).await.ok(), want, "exit {code}");
            assert_eq!(
                fs::read_to_string(args).unwrap(),
                "--action-id org.kinolune.os-update.manage --process 1234,4242,1000\n"
            );
            assert!(
                p.allowed(&gone, Peer { pid: 0, ..peer }).await.is_err(),
                "an unknown peer is allowed"
            );
        }
    }
}
