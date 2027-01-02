// SPDX-License-Identifier: MPL-2.0

//! kinolune-server-switch: the server of Kinolune OS Desktop, on and off.
//! The window «Server setup» runs it through pkexec; `status` needs no rights.

use kinolune_server::run::System;
use kinolune_server::turn::Switch;
use kinolune_server::{Failure, Paths, awake, status};
use std::net::{Ipv4Addr, TcpStream};
use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::time::Duration;

const USAGE: &str = "usage: kinolune-server-switch status
       kinolune-server-switch on [--video FOLDER | --music FOLDER]...
       kinolune-server-switch off
       kinolune-server-switch folder-add video|music FOLDER
       kinolune-server-switch folder-remove NAME
       kinolune-server-switch awake yes|no";

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match act(&args.iter().map(String::as_str).collect::<Vec<_>>()) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) if e.code == "usage" => {
            eprintln!("{USAGE}");
            ExitCode::from(2)
        }
        Err(e) => {
            // The window reads this, a person reads the other.
            println!(
                "{}",
                serde_json::json!({"error": e.code, "detail": e.detail})
            );
            eprintln!("{e}");
            ExitCode::FAILURE
        }
    }
}

fn act(args: &[&str]) -> Result<(), Failure> {
    let paths = Paths::default();
    if args == ["status"] {
        let s = status::read(&paths, &System)?;
        println!(
            "{}",
            serde_json::to_string(&s).map_err(|e| Failure::new("failed", e))?
        );
        return Ok(());
    }
    let usage = || Failure::new("usage", "");
    if !rustix::process::geteuid().is_root() {
        return Err(Failure::new(
            "not_allowed",
            "only an administrator does this",
        ));
    }
    let switch = Switch {
        paths: &paths,
        run: &System,
        answers: &|port| {
            TcpStream::connect_timeout(&(Ipv4Addr::LOCALHOST, port).into(), Duration::from_secs(1))
                .is_ok()
        },
        patience: Duration::from_secs(90),
        caller: caller()?,
    };
    match args {
        ["on", rest @ ..] => {
            let more = rest
                .chunks(2)
                .map(|c| match c {
                    ["--video", p] => Ok((PathBuf::from(p), "video".to_string())),
                    ["--music", p] => Ok((PathBuf::from(p), "music".to_string())),
                    _ => Err(usage()),
                })
                .collect::<Result<Vec<_>, _>>()?;
            switch.on(&more)
        }
        ["off"] => switch.off(),
        ["folder-add", content @ ("video" | "music"), p] => switch.add(Path::new(p), content),
        ["folder-remove", name] => switch.remove(name),
        ["awake", v @ ("yes" | "no")] => switch.awake(*v == "yes"),
        // Of the units.
        ["mount"] => switch.mount(),
        ["unmount"] => switch.unmount(),
        ["finish"] => switch.finish(),
        ["keep-awake"] => awake::keep(&paths),
        _ => Err(usage()),
    }
}

/// pkexec says who asked. An administrator turns the server on for everybody,
/// and gives it folders of their own only.
fn caller() -> Result<Option<u32>, Failure> {
    match std::env::var("PKEXEC_UID") {
        Err(_) => Ok(None),
        Ok(v) => match v.parse() {
            Ok(0) => Ok(None),
            Ok(uid) => Ok(Some(uid)),
            Err(_) => Err(Failure::new("not_allowed", "who asked is not known")),
        },
    }
}
