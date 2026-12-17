// SPDX-License-Identifier: MPL-2.0
//! Locating and loading the FFmpeg shared libraries.

use std::fmt;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, OnceLock};

use crate::cast::CastApi;
use crate::decode::DecodeApi;
use crate::error::{ProbeError, ProbeErrorKind};
use crate::recode::RecodeApi;
use crate::remux::RemuxApi;
use crate::sys::{self, Functions, Libraries};

/// Environment variable with the directory holding the FFmpeg shared
/// libraries (e.g. `tools/ffmpeg/out/linux-x86_64/lib`); it wins over the
/// platform loader search.
pub const LIB_DIR_ENV: &str = "PA_FFMPEG_LIB_DIR";

/// One FFmpeg release line: majors of libavutil, libswresample, libavcodec,
/// libavformat and libswscale. Tried newest first.
#[derive(Debug, Clone, Copy)]
struct Family {
    avutil: u32,
    swresample: u32,
    avcodec: u32,
    avformat: u32,
    /// Only loaded for frame extraction ([`Ffmpeg::decode_api`]).
    swscale: u32,
}

const FAMILIES: [Family; 3] = [
    // FFmpeg 9.x: our tools/ffmpeg build (PLAY-001).
    Family {
        avutil: 61,
        swresample: 7,
        avcodec: 63,
        avformat: 63,
        swscale: 10,
    },
    // FFmpeg 8.x.
    Family {
        avutil: 60,
        swresample: 6,
        avcodec: 62,
        avformat: 62,
        swscale: 9,
    },
    // FFmpeg 7.x (Debian 13, Ubuntu 24.10+ system libraries).
    Family {
        avutil: 59,
        swresample: 5,
        avcodec: 61,
        avformat: 61,
        swscale: 8,
    },
];

/// File name of FFmpeg library `name` (`avutil`, `avformat`…) with major
/// `major` on this platform, as `tools/ffmpeg` produces it and the clients
/// package it.
#[must_use]
pub fn file_name(name: &str, major: u32) -> String {
    if cfg!(target_os = "android") {
        // jniLibs keep only `lib*.so` (media_kit packages them this way).
        format!("lib{name}.so")
    } else if cfg!(target_vendor = "apple") {
        format!("lib{name}.{major}.dylib")
    } else if cfg!(windows) {
        format!("{name}-{major}.dll")
    } else {
        format!("lib{name}.so.{major}")
    }
}

/// Framework form of FFmpeg library `name` (`Avformat.framework/Avformat`):
/// Apple clients bundle FFmpeg as frameworks in `Contents/Frameworks`, without
/// the major in the name (BUG-088). `None` off Apple platforms.
#[must_use]
pub fn framework_name(name: &str) -> Option<String> {
    if !cfg!(target_vendor = "apple") {
        return None;
    }
    let mut chars = name.chars();
    let first = chars.next()?.to_ascii_uppercase();
    let framework: String = std::iter::once(first).chain(chars).collect();
    Some(format!("{framework}.framework/{framework}"))
}

/// Names to try for library `name` with major `major`: the file name, then
/// the framework form on Apple platforms.
fn candidates(name: &str, major: u32) -> Vec<String> {
    std::iter::once(file_name(name, major))
        .chain(framework_name(name))
        .collect()
}

/// Loaded FFmpeg libraries and the functions the prober uses. Cheap to
/// share: [`Ffmpeg::shared`] hands out one `'static` instance per process;
/// the libraries are never unloaded.
pub struct Ffmpeg {
    // Keep the libraries mapped as long as `functions` may be called.
    libs: Vec<libloading::Library>,
    pub(crate) functions: Functions,
    origin: String,
    versions: [u32; 3],
    /// Where libswscale of the same release line is (a path or a bare file
    /// name for the platform loader).
    swscale_file: PathBuf,
    /// Decoding and scaling functions, resolved on first use.
    decode: OnceLock<Result<DecodeApi, String>>,
    /// Muxing functions (TWI-017), resolved on first use.
    remux: OnceLock<Result<RemuxApi, String>>,
    /// Repacking for a receiver (BUG-081), resolved on first use.
    cast: OnceLock<Result<CastApi, String>>,
    /// The sound encoder of the same.
    recode: OnceLock<Result<RecodeApi, String>>,
}

impl fmt::Debug for Ffmpeg {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Ffmpeg")
            .field("origin", &self.origin)
            .field("versions", &self.versions)
            .finish_non_exhaustive()
    }
}

static SHARED: Mutex<Option<&'static Ffmpeg>> = Mutex::new(None);

impl Ffmpeg {
    /// Loads FFmpeg from directory `dir`, trying each supported release
    /// line (newest first).
    ///
    /// # Errors
    ///
    /// [`ProbeErrorKind::LibraryUnavailable`] if no supported set of
    /// libraries loads from `dir`.
    pub fn load_from_dir(dir: impl AsRef<Path>) -> Result<Self, ProbeError> {
        let dir = dir.as_ref();
        Self::load_with(&dir.display().to_string(), |name| dir.join(name))
    }

    /// Loads FFmpeg from `$PA_FFMPEG_LIB_DIR` or, if unset, by file name
    /// through the platform loader (next to the executable, `LD_LIBRARY_PATH`,
    /// APK `jniLibs`, `@rpath`…).
    ///
    /// # Errors
    ///
    /// [`ProbeErrorKind::LibraryUnavailable`] if FFmpeg is not found or is
    /// not a supported version.
    pub fn load_default() -> Result<Self, ProbeError> {
        match std::env::var_os(LIB_DIR_ENV).filter(|p| !p.is_empty()) {
            Some(dir) => Self::load_from_dir(PathBuf::from(dir)),
            // A framework is found through the app's run path list.
            None => Self::load_with("system loader", |name: &str| {
                if name.contains(".framework/") {
                    PathBuf::from(format!("@rpath/{name}"))
                } else {
                    PathBuf::from(name)
                }
            }),
        }
    }

    /// The process-wide instance, loaded with [`load_default`](Self::load_default)
    /// on first success. A failure is not cached: a later call retries.
    ///
    /// # Errors
    ///
    /// As [`load_default`](Self::load_default).
    pub fn shared() -> Result<&'static Self, ProbeError> {
        let mut slot = SHARED
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if let Some(lib) = *slot {
            return Ok(lib);
        }
        let lib: &'static Self = Box::leak(Box::new(Self::load_default()?));
        *slot = Some(lib);
        Ok(lib)
    }

    /// The process-wide instance, loaded from directory `dir` if there is
    /// none yet: for a program that ships FFmpeg in a directory of its own
    /// (the media server). Everything that asks [`shared`](Self::shared)
    /// later gets it.
    ///
    /// # Errors
    ///
    /// As [`load_from_dir`](Self::load_from_dir).
    pub fn shared_from_dir(dir: impl AsRef<Path>) -> Result<&'static Self, ProbeError> {
        let mut slot = SHARED
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if let Some(lib) = *slot {
            return Ok(lib);
        }
        let lib: &'static Self = Box::leak(Box::new(Self::load_from_dir(dir)?));
        *slot = Some(lib);
        Ok(lib)
    }

    /// Where the libraries were loaded from.
    #[must_use]
    pub fn origin(&self) -> &str {
        &self.origin
    }

    /// Raw `avutil_version()`, `avcodec_version()`, `avformat_version()`
    /// (`major << 16 | minor << 8 | micro`).
    #[must_use]
    pub fn versions(&self) -> [u32; 3] {
        self.versions
    }

    fn load_with(origin: &str, path: impl Fn(&str) -> PathBuf) -> Result<Self, ProbeError> {
        let mut errors = Vec::new();
        for family in FAMILIES {
            match Self::load_family(family, &path) {
                Ok((libs, functions, framework)) => {
                    let swscale = match framework.then(|| framework_name("swscale")).flatten() {
                        Some(name) => path(&name),
                        None => path(&file_name("swscale", family.swscale)),
                    };
                    return Self::checked(libs, functions, origin.to_owned(), swscale);
                }
                Err(e) => errors.push(e),
            }
        }
        Err(ProbeError::new(
            ProbeErrorKind::LibraryUnavailable,
            format!(
                "FFmpeg not found in {origin} (set {LIB_DIR_ENV}): {}",
                errors.join("; ")
            ),
        ))
    }

    fn load_family(
        family: Family,
        path: &impl Fn(&str) -> PathBuf,
    ) -> Result<(Vec<libloading::Library>, Functions, bool), String> {
        // Dependencies first: when a library is opened by full path, its
        // DT_NEEDED entries are satisfied by the already loaded sonames.
        let order = [
            ("avutil", family.avutil),
            ("swresample", family.swresample),
            ("avcodec", family.avcodec),
            ("avformat", family.avformat),
        ];
        let mut libs = Vec::with_capacity(order.len());
        // Whether the libraries came as frameworks (for libswscale later).
        let mut framework = false;
        for (name, major) in order {
            let mut errors = Vec::new();
            let mut loaded = None;
            for (i, candidate) in candidates(name, major).into_iter().enumerate() {
                let file = path(&candidate);
                // SAFETY: loading runs FFmpeg's initialisers, which only set
                // up its own static tables.
                match unsafe { libloading::Library::new(&file) } {
                    Ok(lib) => {
                        framework |= i > 0;
                        loaded = Some(lib);
                        break;
                    }
                    Err(e) => errors.push(format!("{}: {e}", file.display())),
                }
            }
            match loaded {
                Some(lib) => libs.push(lib),
                // libswresample is only a dependency of libavcodec; a build
                // without it is fine.
                None if name == "swresample" => {}
                None => return Err(errors.join("; ")),
            }
        }
        let n = libs.len();
        let functions = {
            let set = Libraries {
                avutil: &libs[0],
                avcodec: &libs[n - 2],
                avformat: &libs[n - 1],
            };
            // SAFETY: the files are FFmpeg's libraries of one release line;
            // a library that lacks a function is rejected here.
            unsafe { Functions::load(&set) }?
        };
        Ok((libs, functions, framework))
    }

    fn checked(
        libs: Vec<libloading::Library>,
        functions: Functions,
        origin: String,
        swscale_file: PathBuf,
    ) -> Result<Self, ProbeError> {
        // SAFETY: plain getters without arguments.
        let versions = unsafe {
            [
                (functions.avutil_version)(),
                (functions.avcodec_version)(),
                (functions.avformat_version)(),
            ]
        };
        let [util, codec, format] = versions.map(|v| v >> 16);
        if !sys::SUPPORTED_AVUTIL.contains(&util)
            || !sys::SUPPORTED_AVCODEC.contains(&codec)
            || !sys::SUPPORTED_AVFORMAT.contains(&format)
            || codec != format
        {
            return Err(ProbeError::new(
                ProbeErrorKind::LibraryUnavailable,
                format!(
                    "unsupported FFmpeg in {origin}: avutil {util}, avcodec {codec}, avformat {format}"
                ),
            ));
        }
        Ok(Self {
            libs,
            functions,
            origin,
            versions,
            swscale_file,
            decode: OnceLock::new(),
            remux: OnceLock::new(),
            cast: OnceLock::new(),
            recode: OnceLock::new(),
        })
    }

    /// The decoding and scaling functions (libavcodec decoders, libswscale)
    /// for [`FrameGrabber`](crate::FrameGrabber), loaded on first use. The
    /// prober itself never needs them, so a build without libswscale still
    /// probes.
    ///
    /// # Errors
    ///
    /// [`ProbeErrorKind::LibraryUnavailable`] if libswscale is missing or a
    /// function is not exported.
    pub(crate) fn decode_api(&self) -> Result<&DecodeApi, ProbeError> {
        self.decode
            .get_or_init(|| {
                let n = self.libs.len();
                // SAFETY: the libraries are the FFmpeg release line this
                // instance was loaded and version-checked with; libswscale
                // comes from the same place and family.
                unsafe {
                    DecodeApi::load(
                        &self.libs[0],
                        &self.libs[n - 2],
                        &self.libs[n - 1],
                        &self.swscale_file,
                    )
                }
            })
            .as_ref()
            .map_err(|e| {
                ProbeError::new(
                    ProbeErrorKind::LibraryUnavailable,
                    format!("FFmpeg decoding unavailable in {}: {e}", self.origin),
                )
            })
    }
}

impl Ffmpeg {
    /// The functions of [`crate::HlsRemux`], loaded on first use.
    pub(crate) fn cast_api(&self) -> Result<&CastApi, ProbeError> {
        self.cast
            .get_or_init(|| {
                let n = self.libs.len();
                // SAFETY: the libraries are the FFmpeg release line this
                // instance was loaded and version-checked with.
                unsafe { CastApi::load(&self.libs[0], &self.libs[n - 2], &self.libs[n - 1]) }
            })
            .as_ref()
            .map_err(|e| {
                ProbeError::new(
                    ProbeErrorKind::LibraryUnavailable,
                    format!("FFmpeg muxing unavailable in {}: {e}", self.origin),
                )
            })
    }

    /// The sound encoder of [`crate::HlsRemux`], loaded on first use.
    pub(crate) fn recode_api(&self) -> Result<&RecodeApi, &String> {
        self.recode
            .get_or_init(|| {
                let n = self.libs.len();
                // SAFETY: the libraries are the FFmpeg release line this
                // instance was loaded and version-checked with.
                unsafe { RecodeApi::load(&self.libs[0], &self.libs[n - 2]) }
            })
            .as_ref()
    }

    /// The muxing functions of [`Ffmpeg::remux`], loaded on first use.
    pub(crate) fn remux_api(&self) -> Result<&RemuxApi, ProbeError> {
        self.remux
            .get_or_init(|| {
                let n = self.libs.len();
                // SAFETY: the libraries are the FFmpeg release line this
                // instance was loaded and version-checked with.
                unsafe { RemuxApi::load(&self.libs[0], &self.libs[n - 2], &self.libs[n - 1]) }
            })
            .as_ref()
            .map_err(|e| {
                ProbeError::new(
                    ProbeErrorKind::LibraryUnavailable,
                    format!("FFmpeg muxing unavailable in {}: {e}", self.origin),
                )
            })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn file_names_per_platform() {
        let name = file_name("avformat", 63);
        if cfg!(target_os = "linux") {
            assert_eq!(name, "libavformat.so.63");
        }
        assert!(name.contains("avformat"));
    }

    /// BUG-088: Apple clients bundle FFmpeg as frameworks
    /// (`Avformat.framework/Avformat`), not as `libavformat.N.dylib`. Point
    /// `PA_TEST_FFMPEG_FRAMEWORKS` at an app's `Contents/Frameworks` to run.
    #[test]
    fn loads_from_an_app_frameworks_directory() {
        let Some(dir) = std::env::var_os("PA_TEST_FFMPEG_FRAMEWORKS") else {
            return;
        };
        let ffmpeg = Ffmpeg::load_from_dir(&dir).expect("FFmpeg from frameworks");
        assert!(ffmpeg.versions()[2] >> 16 >= 61, "{ffmpeg:?}");
        // With a media file, probe it end to end (`PA_TEST_PROBE_FILE`).
        if let Some(file) = std::env::var_os("PA_TEST_PROBE_FILE") {
            use pa_vfs::Vfs as _;
            let file = std::path::PathBuf::from(file);
            let vfs = pa_vfs::LocalFs::new(file.parent().expect("parent")).expect("vfs");
            let name = file.file_name().and_then(|n| n.to_str()).expect("name");
            let source = vfs
                .open(&pa_vfs::VfsPath::parse(name).expect("path"))
                .expect("open");
            let info = ffmpeg
                .probe(
                    std::sync::Arc::from(source),
                    &crate::ProbeOptions::default(),
                )
                .expect("probe");
            assert!(info.duration_ms.is_some_and(|d| d > 0), "{info:?}");
        }
    }

    #[test]
    fn missing_directory_is_library_unavailable() {
        let err = Ffmpeg::load_from_dir("/nonexistent/pa-probe-test").unwrap_err();
        assert_eq!(err.kind(), ProbeErrorKind::LibraryUnavailable);
        assert!(err.to_string().contains("FFmpeg not found"));
    }
}
