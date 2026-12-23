// SPDX-License-Identifier: MPL-2.0
//! The models on the device: which files a language pair needs, where they
//! come from and how they are checked.
//!
//! A pair is downloaded when a title first needs it, never with the app.
//! The files are the ones Mozilla publishes for Firefox; their addresses,
//! sizes and SHA-256 are fixed here, so another file at the same address is
//! refused. They live in `<dir>/<pair>/<version>/` and appear
//! there by a rename, so a half-finished download is never taken for a
//! model.

use std::fmt::Write as _;
use std::io::Read;
use std::path::{Path, PathBuf};

use sha2::{Digest, Sha256};

use crate::Translator;

/// A language the titles are translated from, always to English.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Pair {
    RuEn,
    UkEn,
}

/// One file of a pair.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Asset {
    pub url: &'static str,
    /// Bytes to download (zstd).
    pub packed: u64,
    /// Bytes on disk.
    pub size: u64,
    /// SHA-256 of the unpacked file, lower-case hex.
    pub sha256: &'static str,
}

/// The files of a pair.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Files {
    pub version: &'static str,
    pub model: Asset,
    pub vocab: Asset,
}

const RU_EN: Files = Files {
    version: "3.0",
    model: Asset {
        url: "https://firefox-settings-attachments.cdn.mozilla.net/main-workspace/translations-models-v2/0926f015-f94c-47c7-a49c-988e3607396e.zst",
        packed: 12_392_942,
        size: 17_141_051,
        sha256: "b1d85c13cfbb05e1d326dd6f0fb5ef270a2011b547450260f96567a93f446c94",
    },
    vocab: Asset {
        url: "https://firefox-settings-attachments.cdn.mozilla.net/main-workspace/translations-models-v2/b2e74dc9-493d-45c2-9b1b-0c197eb7f745.zst",
        packed: 346_044,
        size: 905_257,
        sha256: "93bdc941b16e523695c319f74778bca9fd8b75a25ad75020cdc98aef74cdc0fc",
    },
};

const UK_EN: Files = Files {
    version: "3.0",
    model: Asset {
        url: "https://firefox-settings-attachments.cdn.mozilla.net/main-workspace/translations-models-v2/9d2ac72f-05c7-4054-b960-ee1835831e6c.zst",
        packed: 12_465_964,
        size: 17_141_051,
        sha256: "2e7b8bc9d2569d8b4ae244e964cdc343a0aa3735cc83ecb664be84a37cb45f48",
    },
    vocab: Asset {
        url: "https://firefox-settings-attachments.cdn.mozilla.net/main-workspace/translations-models-v2/38730585-56ad-4a6a-a1a0-f3bc638ab0a6.zst",
        packed: 344_405,
        size: 886_410,
        sha256: "8b51480dfc4ca2d7a08d2bfdaa9e57353ca97e6cf3d5f9aba4c0179d3665bfc0",
    },
};

impl Pair {
    pub const ALL: [Pair; 2] = [Pair::RuEn, Pair::UkEn];

    /// The folder of the pair.
    #[must_use]
    pub fn key(self) -> &'static str {
        match self {
            Pair::RuEn => "ru-en",
            Pair::UkEn => "uk-en",
        }
    }

    /// The files this build uses.
    #[must_use]
    pub fn files(self) -> Files {
        match self {
            Pair::RuEn => RU_EN,
            Pair::UkEn => UK_EN,
        }
    }

    /// Bytes a download of the pair takes.
    #[must_use]
    pub fn download_size(self) -> u64 {
        let f = self.files();
        f.model.packed + f.vocab.packed
    }
}

/// Why a pair could not be installed or read.
#[derive(Debug, thiserror::Error)]
pub enum StoreError {
    /// No answer, or not the file.
    #[error("translation model download: {0}")]
    Download(String),
    /// The file is not the one this build knows.
    #[error("translation model: the downloaded file is damaged or another one")]
    Checksum,
    #[error("translation model: {0}")]
    Io(#[from] std::io::Error),
    #[error(transparent)]
    Model(#[from] crate::Error),
}

/// Fetches an address; the body of a successful answer.
pub type Fetch<'a> = dyn Fn(&str) -> Result<Vec<u8>, String> + 'a;

/// The models in a directory of the app's data (not of its cache: the
/// system must not clear it on its own).
#[derive(Debug, Clone)]
pub struct Store {
    dir: PathBuf,
}

const MODEL: &str = "model.bin";
const VOCAB: &str = "vocab.spm";

impl Store {
    /// The models live in `dir`, created with the first download.
    pub fn new(dir: impl Into<PathBuf>) -> Self {
        Self { dir: dir.into() }
    }

    fn folder(&self, pair: Pair, files: &Files) -> PathBuf {
        self.dir.join(pair.key()).join(files.version)
    }

    /// The pair is downloaded. Sizes only: the content was checked when it
    /// was installed.
    #[must_use]
    pub fn installed(&self, pair: Pair) -> bool {
        self.has(pair, &pair.files())
    }

    fn has(&self, pair: Pair, files: &Files) -> bool {
        let at = self.folder(pair, files);
        let whole = |name: &str, a: &Asset| {
            std::fs::metadata(at.join(name)).is_ok_and(|m| m.is_file() && m.len() == a.size)
        };
        whole(MODEL, &files.model) && whole(VOCAB, &files.vocab)
    }

    /// The translator of an installed pair; `None` when it is not
    /// downloaded.
    pub fn load(&self, pair: Pair) -> Result<Option<Translator>, StoreError> {
        let files = pair.files();
        if !self.has(pair, &files) {
            return Ok(None);
        }
        let at = self.folder(pair, &files);
        let vocab = std::fs::read(at.join(VOCAB))?;
        Ok(Some(Translator::new(
            std::fs::read(at.join(MODEL))?,
            &vocab,
        )?))
    }

    /// Downloads the pair unless it is here. Older versions of it are
    /// deleted afterwards.
    pub fn install(&self, pair: Pair, fetch: &Fetch<'_>) -> Result<(), StoreError> {
        self.install_files(pair, &pair.files(), fetch)
    }

    fn install_files(
        &self,
        pair: Pair,
        files: &Files,
        fetch: &Fetch<'_>,
    ) -> Result<(), StoreError> {
        if self.has(pair, files) {
            return Ok(());
        }
        let at = self.folder(pair, files);
        // The small file first: an unreachable or changed address is known
        // before the large one is asked for.
        let vocab = get(&files.vocab, fetch)?;
        let model = get(&files.model, fetch)?;
        std::fs::create_dir_all(&at)?;
        put(&at, MODEL, &model)?;
        put(&at, VOCAB, &vocab)?;
        for old in std::fs::read_dir(self.dir.join(pair.key()))?.flatten() {
            if old.file_name() != files.version {
                let _ = std::fs::remove_dir_all(old.path());
            }
        }
        Ok(())
    }

    /// Bytes the downloaded models take.
    #[must_use]
    pub fn size(&self) -> u64 {
        fn of(dir: &Path) -> u64 {
            let Ok(entries) = std::fs::read_dir(dir) else {
                return 0;
            };
            entries
                .flatten()
                .map(|e| match e.metadata() {
                    Ok(m) if m.is_dir() => of(&e.path()),
                    Ok(m) => m.len(),
                    Err(_) => 0,
                })
                .sum()
        }
        Pair::ALL.iter().map(|p| of(&self.dir.join(p.key()))).sum()
    }

    /// Deletes every downloaded pair, nothing else in the directory.
    pub fn remove(&self) -> std::io::Result<()> {
        for pair in Pair::ALL {
            match std::fs::remove_dir_all(self.dir.join(pair.key())) {
                Err(e) if e.kind() != std::io::ErrorKind::NotFound => return Err(e),
                _ => {}
            }
        }
        Ok(())
    }
}

/// Downloads, unpacks and checks one file.
fn get(asset: &Asset, fetch: &Fetch<'_>) -> Result<Vec<u8>, StoreError> {
    let packed = fetch(asset.url).map_err(StoreError::Download)?;
    let decoder = ruzstd::decoding::StreamingDecoder::new(packed.as_slice())
        .map_err(|_| StoreError::Checksum)?;
    let mut out = Vec::new();
    decoder
        .take(asset.size + 1)
        .read_to_end(&mut out)
        .map_err(|_| StoreError::Checksum)?;
    let digest = Sha256::digest(&out)
        .iter()
        .fold(String::with_capacity(64), |mut s, b| {
            let _ = write!(s, "{b:02x}");
            s
        });
    if out.len() as u64 != asset.size || digest != asset.sha256 {
        return Err(StoreError::Checksum);
    }
    Ok(out)
}

/// Writes `bytes` to `dir/name` whole or not at all.
fn put(dir: &Path, name: &str, bytes: &[u8]) -> std::io::Result<()> {
    let part = dir.join(format!("{name}.part"));
    std::fs::write(&part, bytes)?;
    std::fs::rename(&part, dir.join(name))
}

#[cfg(test)]
mod tests {
    use std::cell::RefCell;

    use super::*;

    const FILES: Files = Files {
        version: "9.1",
        model: Asset {
            url: "https://models.test/model.zst",
            packed: 0,
            size: 5,
            sha256: "",
        },
        vocab: Asset {
            url: "https://models.test/vocab.zst",
            packed: 0,
            size: 5,
            sha256: "",
        },
    };

    fn pack(bytes: &[u8]) -> Vec<u8> {
        ruzstd::encoding::compress_to_vec(bytes, ruzstd::encoding::CompressionLevel::Fastest)
    }

    fn hex(bytes: &[u8]) -> &'static str {
        let s = Sha256::digest(bytes)
            .iter()
            .fold(String::new(), |mut s, b| {
                let _ = write!(s, "{b:02x}");
                s
            });
        Box::leak(s.into_boxed_str())
    }

    fn files() -> Files {
        let mut f = FILES;
        f.model.sha256 = hex(b"model");
        f.vocab.sha256 = hex(b"vocab");
        f
    }

    fn answer(url: &str) -> Result<Vec<u8>, String> {
        Ok(pack(if url.contains("model.zst") {
            b"model"
        } else {
            b"vocab"
        }))
    }

    #[test]
    fn installs_once_and_replaces_an_older_version() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::new(dir.path().join("translate"));
        assert_eq!(store.size(), 0);
        let old = dir.path().join("translate/ru-en/1.0");
        std::fs::create_dir_all(&old).unwrap();
        std::fs::write(old.join(MODEL), b"old").unwrap();
        let asked = RefCell::new(0);
        let fetch = |url: &str| {
            *asked.borrow_mut() += 1;
            answer(url)
        };
        for _ in 0..2 {
            store
                .install_files(Pair::RuEn, &files(), &fetch)
                .unwrap();
        }
        assert_eq!(*asked.borrow(), 2, "the second time nothing is asked");
        assert!(store.has(Pair::RuEn, &files()));
        assert!(!store.has(Pair::UkEn, &files()));
        assert!(!old.exists());
        assert_eq!(store.size(), 10);

        let other = dir.path().join("translate/mine.txt");
        std::fs::write(&other, b"x").unwrap();
        store.remove().unwrap();
        store.remove().unwrap();
        assert_eq!(store.size(), 0);
        assert!(other.exists(), "only the pairs are deleted");
    }

    #[test]
    fn another_file_or_no_answer_installs_nothing() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::new(dir.path());
        let cases: [&Fetch<'_>; 4] = [
            // Another content, a longer one, not zstd, no network.
            &|_| Ok(pack(b"vocaX")),
            &|_| Ok(pack(&[b'v'; 4096])),
            &|_| Ok(b"<html>sign in</html>".to_vec()),
            &|_| Err("host not found".to_owned()),
        ];
        for fetch in cases {
            assert!(store.install_files(Pair::UkEn, &files(), fetch).is_err());
            assert!(!store.has(Pair::UkEn, &files()));
            assert_eq!(store.size(), 0);
        }
    }

    #[test]
    fn nothing_is_loaded_before_a_download() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::new(dir.path());
        for pair in Pair::ALL {
            assert!(!store.installed(pair));
            assert!(store.load(pair).unwrap().is_none());
            assert!(pair.download_size() > 12_000_000);
        }
    }
}
