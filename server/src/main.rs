// SPDX-License-Identifier: MPL-2.0
//! `alpha-media`: the Kinolune media server binary.

use std::path::PathBuf;
use std::process::ExitCode;

use pa_runtime::{Runtime, RuntimeConfig};
use pa_server::{Config, Server, config, logging, shutdown_signal};

const USAGE: &str = "\
Kinolune media server

Usage: alpha-media [--config <file.toml>]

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
  ALPHA_MEDIA_FFMPEG      ffmpeg program for transcoding (ffprobe next to it)
  ALPHA_MEDIA_TRANSCODE   on (default) or off: transcode for limited players
";

enum Command {
    Run(Option<PathBuf>),
    Exit(&'static str),
    OpenApi,
}

fn parse_args(mut args: impl Iterator<Item = String>) -> Result<Command, String> {
    let mut config = std::env::var_os("ALPHA_MEDIA_CONFIG").map(PathBuf::from);
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "-h" | "--help" => return Ok(Command::Exit(USAGE)),
            "-V" | "--version" => return Ok(Command::Exit(pa_server::VERSION)),
            "--openapi" => return Ok(Command::OpenApi),
            "-c" | "--config" => {
                let path = args.next().ok_or("--config needs a file")?;
                config = Some(PathBuf::from(path));
            }
            other => return Err(format!("unknown argument {other:?}")),
        }
    }
    Ok(Command::Run(config))
}

fn main() -> ExitCode {
    let config_path = match parse_args(std::env::args().skip(1)) {
        Ok(Command::Run(path)) => path,
        Ok(Command::Exit(text)) => {
            println!("{}", text.trim_end());
            return ExitCode::SUCCESS;
        }
        Ok(Command::OpenApi) => {
            print!("{}", pa_server::api::openapi_json());
            return ExitCode::SUCCESS;
        }
        Err(e) => {
            eprintln!("alpha-media: {e}\n\n{USAGE}");
            return ExitCode::from(2);
        }
    };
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
    match run(&config) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            tracing::error!(error = %e, "server failed");
            ExitCode::FAILURE
        }
    }
}

fn run(config: &Config) -> Result<(), pa_server::Error> {
    let dirs = config.dirs()?;
    let runtime = Runtime::start(RuntimeConfig {
        app_dir_name: config::APP_DIR_NAME.to_owned(),
        ..RuntimeConfig::default().with_dirs(dirs)
    })?;
    tracing::info!(data = %runtime.dirs().data.display(), "core runtime started");
    let result = runtime.block_on(async {
        let server = Server::bind(config, &runtime.dirs().data).await?;
        server.run(shutdown_signal()).await
    });
    // Stops background tasks and checkpoints the settings database.
    let stopped = runtime.shutdown();
    result??;
    stopped?;
    tracing::info!("stopped");
    Ok(())
}
