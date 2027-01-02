// SPDX-License-Identifier: MPL-2.0
//! `alpha-media`: the Kinolune media server binary.

use std::path::{Path, PathBuf};
use std::process::ExitCode;

use pa_runtime::{Runtime, RuntimeConfig};
use pa_server::{Config, Server, config, logging, shutdown_signal};

const USAGE: &str = "\
Kinolune media server

Usage: alpha-media [--config <file.toml>]
       alpha-media [--config <file.toml>] rotate-token-key
       alpha-media qr <text>

Commands:
  rotate-token-key     New key for access tokens; every session ends and
                       everyone signs in again. Stop the server first.
  can-lock             Whether ALPHA_MEDIA_READ_ONLY works on this computer:
                       exit code 0, or 1 and the reason
  qr <text>            Print <text> as a QR code (the installer shows the
                       address of the web page with it)

Options:
  -c, --config <file>  TOML configuration (default: none, built-in defaults)
      --openapi        Print the OpenAPI document of the HTTP API (JSON)
  -h, --help           Print this help
  -V, --version        Print the version

Environment (overrides the file):
  ALPHA_MEDIA_CONFIG      configuration file, same as --config
  ALPHA_MEDIA_LISTEN      listen address, default 0.0.0.0:8487
  ALPHA_MEDIA_CLIENTS     lan (default: home network only), local or any
  ALPHA_MEDIA_DATA_DIR    state directory (library database, settings, cache)
  ALPHA_MEDIA_LOG         log filter, default info
  ALPHA_MEDIA_LOG_FORMAT  text or json
  ALPHA_MEDIA_TLS         on (default: HTTPS, self-signed) or off (plain HTTP)
  ALPHA_MEDIA_MDNS        on (default: announce _projectalpha._tcp) or off
  ALPHA_MEDIA_NAME        name of the server in the apps, default the host name
  ALPHA_MEDIA_ADDRESS     how the network reaches a server that cannot see its
                          own address (Docker Desktop), host or host:port
  ALPHA_MEDIA_ROOTS       folders the web page and the apps may pick libraries
                          from, separated by ':' (default: the whole disk)
  ALPHA_MEDIA_WHOLE_COMPUTER  on: these folders are the whole computer, mounted
                          into a container one by one; shown as /
  ALPHA_MEDIA_HOME        home folder of the person: picking folders starts there
  ALPHA_MEDIA_KEEP_FILES  on: films cannot be deleted from the app
  ALPHA_MEDIA_READ_ONLY   on: change files only in the server's own folders and
                          those its configuration names (Linux 6.2 or newer)
  ALPHA_MEDIA_FFMPEG      ffmpeg program for transcoding (ffprobe next to it)
  ALPHA_MEDIA_TRANSCODE   on (default) or off: transcode for limited players
  ALPHA_MEDIA_SECRETS_KEY_FILE  key of the secrets file, kept outside the data
                          directory (a Docker secret, `openssl rand -hex 32`)
  ALPHA_MEDIA_SECRETS_KEY_CREATE  on: make that key file when it is missing
                          (a volume of its own in Docker Compose)
  ALPHA_MEDIA_TWITCH      on (default) or off: Twitch monitor and recordings
                          (builds with the twitch feature)
  ALPHA_MEDIA_TWITCH_CLIENT_ID  public Twitch application id for the sign-in
";

/// Held by a running server; `rotate-token-key` refuses to run beside it.
const LOCK_FILE: &str = "server.lock";

enum Command {
    Run(Option<PathBuf>),
    RotateTokenKey(Option<PathBuf>),
    Exit(&'static str),
    OpenApi,
    Qr(String),
    CanLock,
    Closed(PathBuf),
    KeepFiles(String, Option<PathBuf>),
}

fn parse_args(mut args: impl Iterator<Item = String>) -> Result<Command, String> {
    let mut config = std::env::var_os("ALPHA_MEDIA_CONFIG").map(PathBuf::from);
    let mut rotate = false;
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "-h" | "--help" => return Ok(Command::Exit(USAGE)),
            "-V" | "--version" => return Ok(Command::Exit(pa_server::VERSION)),
            "--openapi" => return Ok(Command::OpenApi),
            "-c" | "--config" => {
                let path = args.next().ok_or("--config needs a file")?;
                config = Some(PathBuf::from(path));
            }
            "rotate-token-key" => rotate = true,
            "can-lock" => return Ok(Command::CanLock),
            "keep-files" => {
                let user = args.next().ok_or("keep-files needs an account")?;
                return Ok(Command::KeepFiles(user, args.next().map(PathBuf::from)));
            }
            "closed" => {
                return Ok(Command::Closed(
                    args.next().ok_or("closed needs a path")?.into(),
                ));
            }
            "qr" => return Ok(Command::Qr(args.next().ok_or("qr needs a text")?)),
            other => return Err(format!("unknown argument {other:?}")),
        }
    }
    Ok(if rotate {
        Command::RotateTokenKey(config)
    } else {
        Command::Run(config)
    })
}

fn main() -> ExitCode {
    let mut rotate = false;
    let config_path = match parse_args(std::env::args().skip(1)) {
        Ok(Command::Run(path)) => path,
        Ok(Command::RotateTokenKey(path)) => {
            rotate = true;
            path
        }
        Ok(Command::Exit(text)) => {
            println!("{}", text.trim_end());
            return ExitCode::SUCCESS;
        }
        Ok(Command::OpenApi) => {
            print!("{}", pa_server::api::openapi_json());
            return ExitCode::SUCCESS;
        }
        Ok(Command::Qr(text)) => {
            return match pa_server::web::qr_terminal(&text) {
                Some(code) => {
                    print!("{code}");
                    ExitCode::SUCCESS
                }
                None => ExitCode::FAILURE,
            };
        }
        // For the installer: what opens this folder, as the app shows it.
        Ok(Command::Closed(dir)) => {
            let dir = pa_server::places::closed_on_the_way(&dir).unwrap_or(dir);
            let how = pa_server::places::opening(&dir);
            if how.disk {
                println!("disk");
            } else if let Some(command) = how.command {
                println!("{command}");
            }
            return ExitCode::SUCCESS;
        }
        #[cfg(target_os = "linux")]
        Ok(Command::KeepFiles(user, socket)) => {
            let _ = logging::init(&pa_server::config::LogConfig::default());
            match (socket, user.parse()) {
                (None, Ok(uid)) => pa_server::keeper::run(uid),
                (None, Err(_)) => eprintln!("alpha-media: keep-files needs a number"),
                (Some(socket), _) => {
                    let Err(e) = pa_server::keeper::run_at(&user, &socket);
                    eprintln!("alpha-media: {e}");
                }
            }
            return ExitCode::FAILURE;
        }
        #[cfg(not(target_os = "linux"))]
        Ok(Command::KeepFiles(..)) => return ExitCode::FAILURE,
        Ok(Command::CanLock) => {
            return match pa_server::landlock::works() {
                Ok(()) => ExitCode::SUCCESS,
                Err(e) => {
                    println!("{e}");
                    ExitCode::FAILURE
                }
            };
        }
        Err(e) => {
            eprintln!("alpha-media: {e}\n\n{USAGE}");
            return ExitCode::from(2);
        }
    };
    // SRV-030: the image starts as root only for this.
    #[cfg(target_os = "linux")]
    if let Some(uid) = std::env::var("ALPHA_MEDIA_RUN_AS")
        .ok()
        .and_then(|n| n.parse().ok())
    {
        let dir = std::env::var_os("ALPHA_MEDIA_DATA_DIR").map_or_else(PathBuf::new, PathBuf::from);
        if let Err(e) = pa_server::keeper::split(uid, &dir) {
            eprintln!("alpha-media: cannot give up the rights of root: {e}");
            // BUG-752: a compose file from before SRV-030.
            if e.raw_os_error() == Some(libc::EPERM) {
                eprintln!(
                    "alpha-media: this container may not change its user. In compose.yaml add \
                     the line  user: \"{uid}:{uid}\"  to the service, or take the new \
                     compose.yaml of this version. Your data are not touched"
                );
            }
            return ExitCode::FAILURE;
        }
    }
    let config = match Config::load(config_path.as_deref()) {
        Ok(config) => config,
        Err(e) => {
            eprintln!("alpha-media: {e}");
            return ExitCode::from(2);
        }
    };
    if let Err(e) = logging::init(&config.log) {
        eprintln!("alpha-media: {e}");
        return ExitCode::from(2);
    }
    let result = if rotate {
        rotate_token_key(&config)
    } else {
        run(&config)
    };
    match result {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            tracing::error!(error = %e, "server failed");
            ExitCode::FAILURE
        }
    }
}

/// Takes the lock of the data directory: one server per directory, and no
/// `rotate-token-key` beside a running server (it would write the old key
/// back). The lock lasts as long as the returned file is open. A file system
/// without locks (some network shares) only gets a warning.
fn lock_data_dir(data: &Path) -> Result<Option<std::fs::File>, pa_server::Error> {
    let path = data.join(LOCK_FILE);
    let io = |source| pa_server::Error::Io {
        context: format!("lock {}", path.display()),
        source,
    };
    std::fs::create_dir_all(data).map_err(io)?;
    let file = std::fs::OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .open(&path)
        .map_err(io)?;
    match file.try_lock() {
        Ok(()) => Ok(Some(file)),
        Err(std::fs::TryLockError::WouldBlock) => Err(pa_server::Error::Config(format!(
            "a server is running with the data directory {}; stop it first \
             (systemctl stop kinolune-server, docker compose stop)",
            data.display()
        ))),
        Err(std::fs::TryLockError::Error(e)) => {
            tracing::warn!(error = %e, file = %path.display(), "data directory not locked");
            Ok(None)
        }
    }
}

fn rotate_token_key(config: &Config) -> Result<(), pa_server::Error> {
    let data = config.dirs()?.data;
    let _lock = lock_data_dir(&data)?;
    let ended = pa_server::auth::Auth::rotate_signing_key(&data, &config.secrets)?;
    println!(
        "The token signing key is new; {ended} session(s) ended. Start the server: \
         everyone signs in again."
    );
    Ok(())
}

fn run(config: &Config) -> Result<(), pa_server::Error> {
    let dirs = config.dirs()?;
    let _lock = lock_data_dir(&dirs.data)?;
    if config.folders.read_only {
        // Before the runtime: threads that run already would not be held.
        let own = config.writes_to()?;
        let own: Vec<&Path> = own.iter().map(PathBuf::as_path).collect();
        match pa_server::landlock::only_write_to(&own) {
            Ok(()) => tracing::info!("the server changes files only in its own folders"),
            Err(e) => {
                pa_server::landlock::refused();
                tracing::warn!(reason = %e, "cannot give up the right to change files");
            }
        }
    }
    let runtime = Runtime::start(RuntimeConfig {
        app_dir_name: config::APP_DIR_NAME.to_owned(),
        ..RuntimeConfig::default().with_dirs(dirs)
    })?;
    tracing::info!(data = %runtime.dirs().data.display(), "core runtime started");
    let result = runtime.block_on(async {
        let server = Server::bind(config, &runtime.dirs().data).await?;
        // PKG-001: the app channel's releases.json, every few hours.
        let compat = server.compat().start();
        // SUB-030: one anonymous mark a day, once the administrator was told.
        let count = server.install_count().start();
        // SUB-044: the family of the account the server is signed in to.
        let account = server.account().start();
        let result = server.run(shutdown_signal()).await;
        for task in [compat, count, account].into_iter().flatten() {
            task.abort();
        }
        result
    });
    // Stops background tasks and checkpoints the settings database.
    let stopped = runtime.shutdown();
    result??;
    stopped?;
    tracing::info!("stopped");
    Ok(())
}
