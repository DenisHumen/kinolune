// SPDX-License-Identifier: MPL-2.0
//! TWI-053: a sealed page file of a device, next to its journal.
//!
//! `/.kinolune/state/<device>.pages` holds data that would be too much for
//! the journal of ops (the history of a chat, [`CHAT`]); what is known about
//! the library (SYNC-027) is in `<device>.library` ([`LIBRARY`]):
//!
//! ```text
//! {"kinolune_pages":1,"device":"tv","gen":1790000000000}
//! {"sealed":"sb1.…"}
//! {"sealed":"sb1.…"}
//! ```
//!
//! What a page means is the caller's business. It is packed (deflate),
//! padded to [`PAD`] bytes, so its size does not tell the length of a
//! message, and sealed with the family key for the context
//! `<kind>:<device>:<gen>:<number of the page>`: whoever holds the storage can
//! neither read a page nor move it to another place or file. Only a member
//! of the family can seal, so pages carry no signature.
//!
//! A file only grows until it is written anew with another `gen`. Older
//! builds read `*.jsonl` and do not see it.

use std::io::{Read as _, Write as _};

use flate2::Compression;
use flate2::read::DeflateDecoder;
use flate2::write::DeflateEncoder;
use pa_vfs::{ErrorKind, Vfs, VfsError, VfsPath};
use serde::{Deserialize, Serialize};
use zeroize::Zeroizing;

use crate::folder::{DIR, FolderError};
use crate::hlc::is_valid_device_id;
use crate::seal::{self, SealError, SealKey};

/// One kind of page files: the ending of their names and the word their
/// seals are bound to.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Pages {
    ext: &'static str,
    label: &'static str,
}

/// The history of a chat (TWI-053).
pub const CHAT: Pages = Pages {
    ext: ".pages",
    label: "chat",
};
/// What a device knows about the files and works of the library (SYNC-027).
pub const LIBRARY: Pages = Pages {
    ext: ".library",
    label: "library",
};

/// Sealed pages are a multiple of this long.
pub const PAD: usize = 256;
/// Largest page, packed.
pub const MAX_PAGE: usize = 128 * 1024;
/// Largest page, unpacked: a packed one cannot blow up beyond it.
pub const MAX_PAGE_PLAIN: usize = 1 << 20;
/// Largest file read.
const MAX_FILE: u64 = 32 << 20;
const HEADER_MAX: usize = 1024;

#[derive(Debug, Serialize, Deserialize)]
struct Header {
    kinolune_pages: u32,
    device: String,
    #[serde(rename = "gen")]
    generation: u64,
}

#[derive(Serialize, Deserialize)]
struct Page {
    sealed: String,
}

/// A page file as the listing shows it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PageFile {
    pub device: String,
    pub size: u64,
    pub modified_ms: Option<i64>,
}

/// A place in a page file: after its first `pages` pages.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct PageCursor {
    #[serde(rename = "gen")]
    pub generation: u64,
    pub offset: u64,
    pub pages: u64,
}

/// What [`read`] found.
#[derive(Debug, Default)]
pub struct PagesRead {
    /// The file is another one than the cursor's: read from its start.
    pub anew: bool,
    pub pages: Vec<Zeroizing<Vec<u8>>>,
    /// Where the next read goes on.
    pub cursor: PageCursor,
    /// Lines that are not pages or do not open.
    pub broken: u64,
    /// The epoch of another family key, at the first page sealed with it:
    /// the read stopped there.
    pub other_epoch: Option<u32>,
}

fn dir() -> Result<VfsPath, VfsError> {
    VfsPath::parse(DIR)
}

/// Packs `plain` and pads it with zeros to a multiple of [`PAD`]: the packed
/// stream knows its own end.
pub fn pack(plain: &[u8]) -> std::io::Result<Vec<u8>> {
    let mut enc = DeflateEncoder::new(Vec::new(), Compression::default());
    enc.write_all(plain)?;
    let mut out = enc.finish()?;
    out.resize(out.len().next_multiple_of(PAD), 0);
    Ok(out)
}

/// Undoes [`pack`]; `None`: damaged, or longer than `max`.
pub fn unpack(packed: &[u8], max: usize) -> Option<Zeroizing<Vec<u8>>> {
    let mut out = Zeroizing::new(Vec::new());
    DeflateDecoder::new(packed)
        .take(max as u64 + 1)
        .read_to_end(&mut out)
        .ok()?;
    (out.len() <= max).then_some(out)
}

fn header_of(first: &[u8], device: &str) -> Option<u64> {
    let h: Header = serde_json::from_slice(first).ok()?;
    (h.kinolune_pages == 1 && h.device == device).then_some(h.generation)
}

fn read_only() -> FolderError {
    VfsError::new(ErrorKind::PermissionDenied, "the storage is only read").into()
}

impl Pages {
    /// The page file of `device`.
    pub fn path(self, device: &str) -> Result<VfsPath, FolderError> {
        if !is_valid_device_id(device) {
            return Err(crate::Error::Invalid("device id").into());
        }
        Ok(dir()?.join(&format!("{device}{}", self.ext))?)
    }

    /// The page files on `vfs`; no folder, no files.
    pub fn list(self, vfs: &dyn Vfs) -> Result<Vec<PageFile>, FolderError> {
        let entries = match vfs.list(&dir()?) {
            Ok(e) => e,
            Err(e) if e.kind() == ErrorKind::NotFound => return Ok(Vec::new()),
            Err(e) => return Err(e.into()),
        };
        let mut out: Vec<PageFile> = entries
            .into_iter()
            .filter(|e| e.metadata.is_file())
            .filter_map(|e| {
                let device = e.name.strip_suffix(self.ext)?;
                is_valid_device_id(device).then(|| PageFile {
                    device: device.to_owned(),
                    size: e.metadata.size,
                    modified_ms: e.metadata.modified_ms,
                })
            })
            .collect();
        out.sort_by(|a, b| a.device.cmp(&b.device));
        Ok(out)
    }

    fn context(self, device: &str, generation: u64, page: u64) -> String {
        format!("{}:{device}:{generation}:{page}", self.label)
    }

    fn page_line(
        self,
        key: &SealKey,
        device: &str,
        generation: u64,
        n: u64,
        plain: &[u8],
    ) -> Result<String, FolderError> {
        let too_long = || FolderError::Sync(crate::Error::Invalid("page size"));
        if plain.len() > MAX_PAGE_PLAIN {
            return Err(too_long());
        }
        let packed = pack(plain).map_err(|_| too_long())?;
        if packed.len() > MAX_PAGE {
            return Err(too_long());
        }
        let sealed = seal::seal_up_to(key, &self.context(device, generation, n), &packed, MAX_PAGE)
            .map_err(|_| FolderError::Sealing)?;
        let mut line = serde_json::to_string(&Page { sealed }).map_err(crate::Error::from)?;
        line.push('\n');
        Ok(line)
    }

    /// The generation of the page file of `device`; `None`: not a page file.
    pub fn generation(self, vfs: &dyn Vfs, device: &str) -> Result<Option<u64>, FolderError> {
        let file = vfs.open(&self.path(device)?)?;
        let len = file.size().min(HEADER_MAX as u64);
        let mut buf = vec![0; usize::try_from(len).unwrap_or(HEADER_MAX)];
        file.read_exact_at(0, &mut buf)?;
        let end = buf.iter().position(|b| *b == b'\n').unwrap_or(0);
        Ok(header_of(&buf[..end], device))
    }

    /// Reads the pages of `device` after `from`; from the start when the file is
    /// another one by now. A line still being written is left for the next time.
    pub fn read(
        self,
        vfs: &dyn Vfs,
        key: &SealKey,
        device: &str,
        from: Option<&PageCursor>,
    ) -> Result<PagesRead, FolderError> {
        self.read_some(vfs, key, device, from, u64::MAX)
    }

    /// [`read`](Self::read) of at most `most` bytes, for a file too big to be
    /// held at once; less than a page finds nothing. The cursor is before the
    /// end of the file when there is more.
    pub fn read_some(
        self,
        vfs: &dyn Vfs,
        key: &SealKey,
        device: &str,
        from: Option<&PageCursor>,
        most: u64,
    ) -> Result<PagesRead, FolderError> {
        let file = vfs.open(&self.path(device)?)?;
        let size = file.size();
        if size > MAX_FILE {
            return Err(crate::Error::Invalid("page file size").into());
        }
        let current = match from {
            Some(c) if c.offset <= size => self.generation(vfs, device)? == Some(c.generation),
            _ => false,
        };
        let start = from.filter(|_| current).cloned();
        let offset = start.as_ref().map_or(0, |c| c.offset);
        let mut buf = vec![0; usize::try_from((size - offset).min(most)).unwrap_or(0)];
        file.read_exact_at(offset, &mut buf)?;
        let mut out = PagesRead {
            anew: start.is_none(),
            cursor: start.clone().unwrap_or_default(),
            ..PagesRead::default()
        };
        let mut known = start.is_some();
        let mut rest = buf.as_slice();
        while let Some(end) = rest.iter().position(|b| *b == b'\n') {
            let line = &rest[..end];
            if !known {
                let Some(generation) = header_of(line, device) else {
                    out.broken = 1;
                    return Ok(out);
                };
                out.cursor.generation = generation;
                known = true;
            } else {
                let opened = serde_json::from_slice::<Page>(line)
                    .map_err(|_| SealError::Malformed)
                    .and_then(|p| {
                        let ctx = self.context(device, out.cursor.generation, out.cursor.pages);
                        seal::open_up_to(key, &ctx, &p.sealed, MAX_PAGE)
                    });
                match opened {
                    Ok(packed) => match unpack(&packed, MAX_PAGE_PLAIN) {
                        Some(plain) => out.pages.push(plain),
                        None => out.broken += 1,
                    },
                    Err(SealError::Epoch { found, .. }) => {
                        out.other_epoch = Some(found);
                        return Ok(out);
                    }
                    Err(_) => out.broken += 1,
                }
                out.cursor.pages += 1;
            }
            out.cursor.offset += end as u64 + 1;
            rest = &rest[end + 1..];
        }
        Ok(out)
    }

    /// Bytes a page of `plain` takes in a file.
    pub fn page_size(self, key: &SealKey, plain: &[u8]) -> Result<u64, FolderError> {
        Ok(self.page_line(key, "size", 0, 0, plain)?.len() as u64)
    }

    /// Writes the page file of `device` anew with `pages`. `generation` must be
    /// another one than the file had.
    pub fn rewrite(
        self,
        vfs: &dyn Vfs,
        key: &SealKey,
        device: &str,
        generation: u64,
        pages: &[Vec<u8>],
    ) -> Result<PageCursor, FolderError> {
        let path = self.path(device)?;
        let w = vfs.as_write().ok_or_else(read_only)?;
        for d in ["/.kinolune", DIR] {
            let d = VfsPath::parse(d)?;
            if vfs.stat(&d).is_err() {
                w.create_dir(&d)?;
            }
        }
        let mut text = serde_json::to_string(&Header {
            kinolune_pages: 1,
            device: device.to_owned(),
            generation,
        })
        .map_err(crate::Error::from)?;
        text.push('\n');
        for (n, page) in pages.iter().enumerate() {
            text.push_str(&self.page_line(key, device, generation, n as u64, page)?);
        }
        w.write_file(&path, 0, &mut text.as_bytes(), text.len() as u64)?;
        Ok(PageCursor {
            generation,
            offset: text.len() as u64,
            pages: pages.len() as u64,
        })
    }

    /// Adds `pages` to the page file of `device`, which ends at `at`.
    pub fn append(
        self,
        vfs: &dyn Vfs,
        key: &SealKey,
        device: &str,
        at: &PageCursor,
        pages: &[Vec<u8>],
    ) -> Result<PageCursor, FolderError> {
        let w = vfs.as_write().ok_or_else(read_only)?;
        let mut text = String::new();
        for (n, page) in pages.iter().enumerate() {
            text.push_str(&self.page_line(
                key,
                device,
                at.generation,
                at.pages + n as u64,
                page,
            )?);
        }
        w.write_file(
            &self.path(device)?,
            at.offset,
            &mut text.as_bytes(),
            text.len() as u64,
        )?;
        Ok(PageCursor {
            generation: at.generation,
            offset: at.offset + text.len() as u64,
            pages: at.pages + pages.len() as u64,
        })
    }

    /// Deletes the page file of `device`; a missing one is fine.
    pub fn remove(self, vfs: &dyn Vfs, device: &str) -> Result<(), FolderError> {
        let w = vfs.as_write().ok_or_else(read_only)?;
        match w.remove_file(&self.path(device)?) {
            Err(e) if e.kind() != ErrorKind::NotFound => Err(e.into()),
            _ => Ok(()),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use pa_vfs::LocalFs;

    fn key(epoch: u32) -> SealKey {
        SealKey::new("fam", epoch, &[u8::try_from(epoch).unwrap(); 32])
    }

    fn texts(r: &PagesRead) -> Vec<String> {
        r.pages
            .iter()
            .map(|p| String::from_utf8(p.to_vec()).unwrap())
            .collect()
    }

    fn page(s: &str) -> Vec<u8> {
        s.as_bytes().to_vec()
    }

    #[test]
    fn pages_are_read_once_and_from_the_start_of_a_new_file() {
        let dir = tempfile::tempdir().unwrap();
        let fs = LocalFs::new(dir.path()).unwrap();
        assert_eq!(CHAT.list(&fs).unwrap(), []);
        let end = CHAT
            .rewrite(&fs, &key(1), "tv", 5, &[page("one"), page("two")])
            .unwrap();
        let files = CHAT.list(&fs).unwrap();
        assert_eq!((files.len(), files[0].size), (1, end.offset));
        let r = CHAT.read(&fs, &key(1), "tv", None).unwrap();
        assert!(r.anew);
        assert_eq!(
            (texts(&r), &r.cursor),
            (vec!["one".into(), "two".into()], &end)
        );

        let end = CHAT
            .append(&fs, &key(1), "tv", &r.cursor, &[page("three")])
            .unwrap();
        let r = CHAT.read(&fs, &key(1), "tv", Some(&r.cursor)).unwrap();
        assert!(!r.anew);
        assert_eq!((texts(&r), &r.cursor), (vec!["three".into()], &end));

        CHAT.rewrite(&fs, &key(1), "tv", 6, &[page("four")])
            .unwrap();
        let r = CHAT.read(&fs, &key(1), "tv", Some(&r.cursor)).unwrap();
        assert!(r.anew);
        assert_eq!(texts(&r), ["four"]);
        CHAT.remove(&fs, "tv").unwrap();
        CHAT.remove(&fs, "tv").unwrap();
        assert_eq!(CHAT.list(&fs).unwrap(), []);
    }

    #[test]
    fn a_page_opens_only_in_its_place_with_the_family_key() {
        let dir = tempfile::tempdir().unwrap();
        let fs = LocalFs::new(dir.path()).unwrap();
        CHAT.rewrite(
            &fs,
            &key(1),
            "tv",
            5,
            &[page("secret one"), page("secret two")],
        )
        .unwrap();
        let state = dir.path().join(".kinolune/state");
        let text = std::fs::read_to_string(state.join("tv.pages")).unwrap();
        assert!(!text.contains("secret"));

        // Another key of the same epoch opens nothing; another epoch is told.
        let r = CHAT
            .read(&fs, &SealKey::new("fam", 1, &[9; 32]), "tv", None)
            .unwrap();
        assert_eq!((r.pages.len(), r.broken), (0, 2));
        let r = CHAT.read(&fs, &key(2), "tv", None).unwrap();
        assert_eq!((r.pages.len(), r.other_epoch), (0, Some(1)));

        // Swapped lines, and the same lines under another device's name.
        let lines: Vec<&str> = text.lines().collect();
        let swapped = format!("{}\n{}\n{}\n", lines[0], lines[2], lines[1]);
        std::fs::write(state.join("tv.pages"), swapped).unwrap();
        assert_eq!(CHAT.read(&fs, &key(1), "tv", None).unwrap().broken, 2);
        std::fs::write(state.join("pc.pages"), text.replace("\"tv\"", "\"pc\"")).unwrap();
        assert_eq!(CHAT.read(&fs, &key(1), "pc", None).unwrap().broken, 2);
    }

    #[test]
    fn a_line_cut_short_waits_and_garbage_is_skipped() {
        let dir = tempfile::tempdir().unwrap();
        let fs = LocalFs::new(dir.path()).unwrap();
        let end = CHAT
            .rewrite(&fs, &key(1), "tv", 5, &[page("one"), page("two")])
            .unwrap();
        let file = dir.path().join(".kinolune/state/tv.pages");
        let whole = std::fs::read(&file).unwrap();
        std::fs::write(&file, &whole[..whole.len() - 10]).unwrap();
        let r = CHAT.read(&fs, &key(1), "tv", None).unwrap();
        assert_eq!(texts(&r), ["one"]);
        std::fs::write(&file, &whole).unwrap();
        let r = CHAT.read(&fs, &key(1), "tv", Some(&r.cursor)).unwrap();
        assert_eq!((texts(&r), &r.cursor), (vec!["two".into()], &end));
        std::fs::write(&file, b"not a page file\n").unwrap();
        let r = CHAT.read(&fs, &key(1), "tv", Some(&end)).unwrap();
        assert_eq!((r.anew, r.pages.len(), r.broken), (true, 0, 1));
    }

    #[test]
    fn the_size_hides_the_length_and_a_bomb_does_not_open() {
        let sizes: Vec<u64> = ["hi", "a message that is somewhat longer than that"]
            .iter()
            .map(|t| CHAT.page_size(&key(1), t.as_bytes()).unwrap())
            .collect();
        assert_eq!(sizes[0], sizes[1]);
        assert!(unpack(&pack(&vec![0; 5000]).unwrap(), 4999).is_none());
        assert_eq!(
            unpack(&pack(&vec![0; 5000]).unwrap(), 5000).unwrap().len(),
            5000
        );
    }

    #[test]
    fn two_kinds_side_by_side_and_a_big_file_in_parts() {
        let dir = tempfile::tempdir().unwrap();
        let fs = LocalFs::new(dir.path()).unwrap();
        let pages: Vec<Vec<u8>> = (0..5).map(|n| page(&format!("film {n}"))).collect();
        LIBRARY.rewrite(&fs, &key(1), "tv", 5, &pages).unwrap();
        CHAT.rewrite(&fs, &key(1), "tv", 5, &[page("line")])
            .unwrap();
        assert_eq!(LIBRARY.list(&fs).unwrap().len(), 1);
        assert_eq!(
            texts(&CHAT.read(&fs, &key(1), "tv", None).unwrap()),
            ["line"]
        );
        // One kind is not taken for the other.
        let state = dir.path().join(".kinolune/state");
        std::fs::copy(state.join("tv.pages"), state.join("pc.library")).unwrap();
        assert_eq!(LIBRARY.read(&fs, &key(1), "pc", None).unwrap().broken, 1);

        let size = LIBRARY.list(&fs).unwrap()[1].size;
        let (mut at, mut found) = (None, Vec::new());
        while at.as_ref().is_none_or(|c: &PageCursor| c.offset < size) {
            let r = LIBRARY
                .read_some(&fs, &key(1), "tv", at.as_ref(), 1000)
                .unwrap();
            assert!(r.pages.len() < 5);
            found.extend(texts(&r));
            at = Some(r.cursor);
        }
        assert_eq!(found, ["film 0", "film 1", "film 2", "film 3", "film 4"]);
    }
}
