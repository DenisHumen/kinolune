// SPDX-License-Identifier: MPL-2.0
//! The own music engine (`pa-audio`) for the Flutter app on Apple systems
//! (MUS-011): a small C interface next to the FRB one.
//!
//! The samples are pulled by `AVAudioSourceNode` in Swift, on a real-time
//! thread that must not wait for Dart. So Dart drives the engine through
//! `dart:ffi` ([`kinolune_music_command`], [`kinolune_music_status`]) and
//! hands Swift the addresses of [`kinolune_music_pull`] and of the engine's
//! output. Everything lives in the one `pa_frb` library the app already has:
//! there is no second copy of the core.
//!
//! Commands and the status are JSON objects:
//!
//! ```json
//! {"cmd": "open", "uris": ["/music/a.flac"], "index": 0, "position_ms": 0}
//! {"cmd": "jump", "index": 2}
//! {"cmd": "seek", "position_ms": 61000}
//! {"cmd": "insert", "index": 1, "uri": "file:///music/b.flac"}
//! {"cmd": "remove", "index": 1}
//! {"cmd": "move", "from": 1, "to": 3}
//! {"cmd": "repeat", "mode": "off"}
//! {"cmd": "pause", "paused": true}
//! {"cmd": "volume", "volume": 0.5}
//! {"cmd": "settings", "replay_gain": "album", "preamp_db": 0,
//!  "fallback_db": 0, "clip_protection": true}
//! ```

use std::collections::HashMap;
use std::path::Path;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock, PoisonError};
use std::time::Duration;

use pa_audio::{
    AudioError, AudioSettings, DecoderFactory, Engine, FfmpegDecoders, HostOutput, HostPull,
    OutputFormat, QueueEdit, Repeat, ReplayGainMode, Track, TrackDecoder,
};
use pa_vfs::{ByteSource, LocalFs, Vfs, VfsPath};
use pa_vfs_http::{HttpClient, LinkPolicy};
use serde_json::{Value, json};
use url::Url;

/// The command was carried out (or queued for the decoding thread).
pub const OK: i32 = 0;
/// Not a command of this engine.
pub const BAD_COMMAND: i32 = -1;
/// The engine has stopped.
pub const STOPPED: i32 = -2;

/// Channels the output may have.
const MAX_CHANNELS: usize = 8;

/// The engine behind the handle Dart holds.
pub struct MusicEngine {
    engine: Engine,
    pull: HostPull,
    uris: Arc<Uris>,
}

/// The addresses of the queue by track id. An address may carry a token, so
/// the engine (which logs ids) never sees it.
#[derive(Default)]
struct Uris(Mutex<HashMap<String, String>>);

impl Uris {
    fn track(&self, uri: &str) -> Track {
        static NEXT: AtomicU64 = AtomicU64::new(0);
        let id = format!("track-{}", NEXT.fetch_add(1, Ordering::Relaxed));
        self.lock().insert(id.clone(), uri.to_owned());
        Track::new(id, Arc::new(Unopened))
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, HashMap<String, String>> {
        self.0.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

/// The source of a track in the queue: [`UriDecoders`] opens the real one on
/// the decoding thread when the track is due.
#[derive(Debug)]
struct Unopened;

impl ByteSource for Unopened {
    fn size(&self) -> u64 {
        0
    }

    fn read_at(&self, _: u64, _: &mut [u8]) -> pa_vfs::Result<usize> {
        Ok(0)
    }
}

/// Opens tracks by address with our FFmpeg, both on first use.
struct UriDecoders {
    uris: Arc<Uris>,
    http: OnceLock<Arc<HttpClient>>,
}

impl UriDecoders {
    fn source(&self, uri: &str) -> Result<Arc<dyn ByteSource>, AudioError> {
        let failed = |e: pa_vfs::VfsError| AudioError::Decode(e.to_string());
        // A network source: straight from the proxy of this process.
        if let Some(opened) = pa_proxy::open_local(uri) {
            return opened.map_err(failed);
        }
        if uri.starts_with("http://") || uri.starts_with("https://") {
            let url =
                Url::parse(uri).map_err(|_| AudioError::Decode("a broken link".to_owned()))?;
            let http = self
                .http
                .get_or_init(|| Arc::new(HttpClient::new(LinkPolicy::typed())));
            let size = http.probe(&url).map_err(failed)?.size;
            let size =
                size.ok_or_else(|| AudioError::Decode("a stream without a length".to_owned()))?;
            return Ok(Arc::new(http.open(url, size).map_err(failed)?));
        }
        let path = match uri.strip_prefix("file://") {
            Some(p) => pa_proxy::decode_path(p),
            None if uri.contains("://") => None,
            None => Some(uri.to_owned()),
        };
        let path = path.ok_or_else(|| AudioError::Decode("not a file or a link".to_owned()))?;
        let path = Path::new(&path);
        let (Some(dir), Some(name)) = (path.parent(), path.file_name().and_then(|n| n.to_str()))
        else {
            return Err(AudioError::Decode("not a file".to_owned()));
        };
        let open = || {
            let fs = LocalFs::new(dir)?;
            fs.open(&VfsPath::root().join(name)?)
        };
        open().map(Arc::from).map_err(failed)
    }
}

impl DecoderFactory for UriDecoders {
    fn open(&self, track: &Track) -> Result<Box<dyn TrackDecoder>, AudioError> {
        let uri = self.uris.lock().get(&track.id).cloned();
        let uri = uri.ok_or_else(|| AudioError::Decode("not in the queue".to_owned()))?;
        let source = self.source(&uri)?;
        FfmpegDecoders::shared()?.open(&Track::new(track.id.clone(), source))
    }
}

impl MusicEngine {
    fn new(format: OutputFormat) -> Result<Self, AudioError> {
        let uris = Arc::new(Uris::default());
        let output = HostOutput::new(format);
        let pull = output.pull_handle();
        let factory = UriDecoders {
            uris: Arc::clone(&uris),
            http: OnceLock::new(),
        };
        let engine = Engine::new(Arc::new(factory), settings(&Value::Null), Box::new(output))?;
        Ok(Self { engine, pull, uris })
    }

    /// Carries out one JSON command.
    fn command(&self, json: &[u8]) -> i32 {
        let Ok(command) = serde_json::from_slice::<Value>(json) else {
            return BAD_COMMAND;
        };
        match self.dispatch(&command) {
            None => BAD_COMMAND,
            Some(Ok(())) => OK,
            Some(Err(_)) => STOPPED,
        }
    }

    /// `None` for a command that does not make sense.
    fn dispatch(&self, c: &Value) -> Option<Result<(), AudioError>> {
        let index = |key: &str| c[key].as_u64().and_then(|n| usize::try_from(n).ok());
        let position = || c["position_ms"].as_u64().map(Duration::from_millis);
        Some(match c["cmd"].as_str()? {
            "open" => {
                let uris: Vec<&str> = c["uris"]
                    .as_array()?
                    .iter()
                    .map(Value::as_str)
                    .collect::<Option<_>>()?;
                let (start, position) = (index("index")?, position()?);
                self.uris.lock().clear();
                let tracks = uris.iter().map(|uri| self.uris.track(uri)).collect();
                self.engine.set_queue_at(tracks, start, position)
            }
            "jump" => self.engine.jump(index("index")?),
            "seek" => self.engine.seek(position()?),
            "insert" => self.engine.edit(QueueEdit::Insert {
                index: index("index")?,
                tracks: vec![self.uris.track(c["uri"].as_str()?)],
            }),
            "remove" => self.engine.edit(QueueEdit::Remove {
                index: index("index")?,
            }),
            "move" => self.engine.edit(QueueEdit::Move {
                from: index("from")?,
                to: index("to")?,
            }),
            "repeat" => self.engine.set_repeat(match c["mode"].as_str()? {
                "off" => Repeat::Off,
                "all" => Repeat::All,
                "one" => Repeat::One,
                _ => return None,
            }),
            "pause" => {
                self.engine.set_paused(c["paused"].as_bool()?);
                Ok(())
            }
            "volume" => {
                self.engine.set_volume(c["volume"].as_f64()? as f32);
                Ok(())
            }
            "settings" => self.engine.set_settings(settings(c)),
            _ => return None,
        })
    }

    /// What is heard now, as JSON. `pending`: a command has not been carried
    /// out yet, so the rest describes what was before it. `stopped`: the
    /// decoding thread is gone and nothing of it changes any more.
    fn status(&self) -> String {
        // In this order: a status is never taken for newer than it is.
        let sent = self.engine.commands_sent();
        let s = self.engine.status();
        json!({
            "stopped": !self.engine.is_running(),
            "pending": s.serial < sent,
            "index": s.index,
            "position_ms": millis(s.position),
            "duration_ms": s.duration.map(millis),
            "buffering": s.buffering,
            "ended": s.ended,
            "failed": s.failed.map(|(index, message)| json!({
                "index": index,
                "message": message,
            })),
        })
        .to_string()
    }
}

fn millis(d: Duration) -> u64 {
    u64::try_from(d.as_millis()).unwrap_or(u64::MAX)
}

/// The settings of a `settings` command; what it leaves out is the default.
/// The queue always ends at a broken track: the app goes on in libmpv.
fn settings(c: &Value) -> AudioSettings {
    let db = |key: &str| c[key].as_f64().unwrap_or(0.0) as f32;
    AudioSettings {
        replay_gain: match c["replay_gain"].as_str() {
            Some("track") => ReplayGainMode::Track,
            Some("album") => ReplayGainMode::Album,
            _ => ReplayGainMode::Off,
        },
        preamp_db: db("preamp_db"),
        fallback_db: db("fallback_db"),
        clip_protection: c["clip_protection"].as_bool().unwrap_or(true),
        stop_on_failure: true,
        ..AudioSettings::default()
    }
}

/// A new engine for an output of `sample_rate` and `channels`; null if it
/// cannot start. Free it with [`kinolune_music_free`].
#[unsafe(no_mangle)]
pub extern "C" fn kinolune_music_new(sample_rate: u32, channels: u32) -> *mut MusicEngine {
    let channels = usize::try_from(channels).unwrap_or(0);
    if sample_rate == 0 || channels == 0 || channels > MAX_CHANNELS {
        return std::ptr::null_mut();
    }
    let format = OutputFormat {
        sample_rate,
        channels,
    };
    match MusicEngine::new(format) {
        Ok(engine) => Box::into_raw(Box::new(engine)),
        Err(_) => std::ptr::null_mut(),
    }
}

/// Stops and frees an engine; null is allowed. Returns at once: a read from
/// a slow network ends on a thread of its own.
///
/// # Safety
///
/// `engine` comes from [`kinolune_music_new`] and is not used again.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kinolune_music_free(engine: *mut MusicEngine) {
    if engine.is_null() {
        return;
    }
    // SAFETY: the caller gives the engine back.
    let engine = unsafe { Box::from_raw(engine) };
    let spawned = std::thread::Builder::new()
        .name("pa-audio-free".to_owned())
        .spawn(move || drop(engine));
    // Without a thread the closure, and the engine with it, is dropped here.
    drop(spawned);
}

/// Carries out the JSON command of `len` bytes at `json`: [`OK`],
/// [`BAD_COMMAND`] or [`STOPPED`]. Never waits for the decoding thread.
///
/// # Safety
///
/// `engine` comes from [`kinolune_music_new`]; `json` is readable for `len`
/// bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kinolune_music_command(
    engine: *const MusicEngine,
    json: *const u8,
    len: usize,
) -> i32 {
    if engine.is_null() || json.is_null() {
        return BAD_COMMAND;
    }
    // SAFETY: as the caller promises.
    let (engine, json) = unsafe { (&*engine, std::slice::from_raw_parts(json, len)) };
    engine.command(json)
}

/// Writes the status as JSON to the `capacity` bytes at `buffer` and returns
/// its length. A longer status is not written: call again with that much
/// room.
///
/// # Safety
///
/// `engine` comes from [`kinolune_music_new`]; `buffer` is writable for
/// `capacity` bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kinolune_music_status(
    engine: *const MusicEngine,
    buffer: *mut u8,
    capacity: usize,
) -> usize {
    if engine.is_null() || buffer.is_null() {
        return 0;
    }
    // SAFETY: as the caller promises.
    let status = unsafe { &*engine }.status();
    if status.len() <= capacity {
        // SAFETY: `buffer` has room for `capacity` bytes, checked above.
        unsafe { std::ptr::copy_nonoverlapping(status.as_ptr(), buffer, status.len()) };
    }
    status.len()
}

/// The output of an engine for [`kinolune_music_pull`]. It stays valid after
/// the engine is gone (silence) until [`kinolune_music_output_release`].
///
/// # Safety
///
/// `engine` comes from [`kinolune_music_new`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kinolune_music_output(engine: *const MusicEngine) -> *mut HostPull {
    if engine.is_null() {
        return std::ptr::null_mut();
    }
    // SAFETY: as the caller promises.
    let engine = unsafe { &*engine };
    Box::into_raw(Box::new(engine.pull.clone()))
}

/// Fills `frames` interleaved frames at `out` and returns how many of them
/// are music; the rest is silence. For a real-time thread: it never waits
/// and never allocates.
///
/// # Safety
///
/// `output` comes from [`kinolune_music_output`] and is not released yet;
/// `out` is writable for `frames` frames of the engine's channel count.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kinolune_music_pull(
    output: *const HostPull,
    out: *mut f32,
    frames: u32,
) -> u32 {
    if output.is_null() || out.is_null() {
        return 0;
    }
    // SAFETY: as the caller promises.
    let output = unsafe { &*output };
    let channels = output.format().channels;
    // SAFETY: as the caller promises.
    let buffer = unsafe { std::slice::from_raw_parts_mut(out, frames as usize * channels) };
    u32::try_from(output.pull(buffer) / channels).unwrap_or(frames)
}

/// Gives an output back; null is allowed.
///
/// # Safety
///
/// `output` comes from [`kinolune_music_output`] and nothing pulls it any
/// more.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn kinolune_music_output_release(output: *mut HostPull) {
    if !output.is_null() {
        // SAFETY: the caller gives the output back.
        drop(unsafe { Box::from_raw(output) });
    }
}

#[cfg(test)]
mod tests {
    use std::time::Instant;

    use super::*;

    fn send(engine: *const MusicEngine, command: &Value) -> i32 {
        let json = command.to_string();
        // SAFETY: the tests keep the engine alive.
        unsafe { kinolune_music_command(engine, json.as_ptr(), json.len()) }
    }

    fn status(engine: *const MusicEngine) -> Value {
        let mut buffer = vec![0u8; 4096];
        // SAFETY: the tests keep the engine alive.
        let n = unsafe { kinolune_music_status(engine, buffer.as_mut_ptr(), buffer.len()) };
        serde_json::from_slice(&buffer[..n]).expect("status")
    }

    #[test]
    fn a_broken_track_ends_the_queue_with_its_index() {
        let engine = kinolune_music_new(48_000, 2);
        assert!(!engine.is_null());
        // Not a file, with or without FFmpeg.
        let open = json!({
            "cmd": "open",
            "uris": ["/kinolune-no-such-dir/a.flac", "edl://b"],
            "index": 1,
            "position_ms": 0,
        });
        assert_eq!(send(engine, &open), OK);
        let deadline = Instant::now() + Duration::from_secs(20);
        let s = loop {
            let s = status(engine);
            if s["ended"] == true && s["pending"] == false {
                break s;
            }
            assert!(Instant::now() < deadline, "{s}");
            std::thread::sleep(Duration::from_millis(5));
        };
        assert_eq!(s["failed"]["index"], 1);
        assert_eq!(s["stopped"], false);
        assert_eq!(s["index"], Value::Null);
        // SAFETY: the engine is not used again.
        unsafe { kinolune_music_free(engine) };
    }

    #[test]
    fn commands_are_checked() {
        let engine = kinolune_music_new(44_100, 2);
        for ok in [
            json!({"cmd": "pause", "paused": true}),
            json!({"cmd": "volume", "volume": 0.2}),
            json!({"cmd": "repeat", "mode": "one"}),
            json!({"cmd": "settings", "replay_gain": "track", "preamp_db": 3}),
            json!({"cmd": "insert", "index": 0, "uri": "/a.flac"}),
            json!({"cmd": "move", "from": 0, "to": 0}),
            json!({"cmd": "remove", "index": 0}),
        ] {
            assert_eq!(send(engine, &ok), OK, "{ok}");
        }
        for bad in [
            json!({"cmd": "dance"}),
            json!({"cmd": "jump"}),
            json!({"cmd": "jump", "index": -1}),
            json!({"cmd": "open", "uris": [1], "index": 0, "position_ms": 0}),
            json!({"cmd": "repeat", "mode": "twice"}),
            json!([]),
        ] {
            assert_eq!(send(engine, &bad), BAD_COMMAND, "{bad}");
        }
        // SAFETY: the engine is not used again.
        unsafe { kinolune_music_free(engine) };
    }

    #[test]
    fn a_status_that_does_not_fit_is_not_written() {
        let engine = kinolune_music_new(48_000, 2);
        let mut buffer = [7u8; 4];
        // SAFETY: the buffer has four bytes.
        let n = unsafe { kinolune_music_status(engine, buffer.as_mut_ptr(), 4) };
        assert!(n > 4);
        assert_eq!(buffer, [7; 4]);
        // SAFETY: the engine is not used again.
        unsafe { kinolune_music_free(engine) };
    }

    #[test]
    fn the_output_outlives_the_engine() {
        let engine = kinolune_music_new(48_000, 2);
        // SAFETY: the engine is alive; the output is released once.
        unsafe {
            let output = kinolune_music_output(engine);
            kinolune_music_free(engine);
            let mut buffer = [1.0f32; 32];
            assert_eq!(kinolune_music_pull(output, buffer.as_mut_ptr(), 16), 0);
            assert_eq!(buffer, [0.0; 32]);
            kinolune_music_output_release(output);
        }
    }

    #[test]
    fn nonsense_is_refused() {
        assert!(kinolune_music_new(0, 2).is_null());
        assert!(kinolune_music_new(48_000, 0).is_null());
        assert!(kinolune_music_new(48_000, 99).is_null());
        // SAFETY: null is allowed everywhere.
        unsafe {
            kinolune_music_free(std::ptr::null_mut());
            kinolune_music_output_release(std::ptr::null_mut());
            assert!(kinolune_music_output(std::ptr::null()).is_null());
        }
    }

    #[test]
    fn addresses_stay_out_of_track_ids() {
        let uris = Uris::default();
        let track = uris.track("https://music.example/stream?token=secret");
        assert!(!track.id.contains("secret"));
        assert_eq!(uris.lock().len(), 1);
    }
}
