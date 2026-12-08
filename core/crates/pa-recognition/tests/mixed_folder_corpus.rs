// SPDX-License-Identifier: MPL-2.0
//! LIB-031: one media folder with everything mixed — movies, shows, anime,
//! music and the user's own clips — is sorted into the sections of the menu
//! with no word from the user about what it holds.
//!
//! The corpus is generated here, deterministically: every title, artist and
//! group is made of invented syllables (no names of real works), laid out
//! in the naming conventions people actually use. The pipeline is the
//! catalog's: content kind per folder ([`classify_videos`],
//! [`classify_audio`]), then [`sections`]. No provider is asked.
//!
//! Movies, shows and anime are also mixed inside subfolders (a downloads
//! folder, a show folder with a bare-numbered episode and extras), so the
//! per-folder vote of [`sections`] is exercised, not only the root.
//!
//! Done when (ROADMAP LIB-031): at least 95 % of the files land in the
//! right section.
//!
//! `cargo test -p pa-recognition --test mixed_folder_corpus -- --nocapture`
//! prints the confusion table and every mistake.

use std::collections::BTreeMap;

use pa_recognition::content::{
    AudioFile, ContentKind, Section, VideoFile, classify_audio, classify_videos, folder_of,
    sections,
};

/// A small deterministic generator (xorshift), so the corpus is the same
/// on every run and every machine.
struct Rng(u64);

impl Rng {
    fn next(&mut self) -> u64 {
        let mut x = self.0;
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        self.0 = x;
        x
    }

    fn below(&mut self, n: usize) -> usize {
        usize::try_from(self.next() % n as u64).unwrap()
    }

    fn range(&mut self, lo: u32, hi: u32) -> u32 {
        lo + u32::try_from(self.next() % u64::from(hi - lo + 1)).unwrap()
    }

    fn pick<'a>(&mut self, v: &[&'a str]) -> &'a str {
        v[self.below(v.len())]
    }
}

const LATIN: &[&str] = &[
    "ka", "ro", "mi", "ve", "lan", "dor", "sel", "tu", "ny", "bra", "qui", "zo", "fen", "lo", "ar",
    "is", "mur", "tal", "ce", "vo", "pel", "gri", "sha", "nu",
];
const CYRILLIC: &[&str] = &[
    "ка", "ро", "ми", "ве", "лан", "дор", "сел", "ту", "ны", "бра", "зо", "фен", "ло", "ар", "мур",
    "тал", "пел", "гри", "ша", "ну",
];

fn word(r: &mut Rng, syll: &[&str]) -> String {
    let n = r.range(2, 3);
    let w: String = (0..n).map(|_| r.pick(syll)).collect();
    let mut c = w.chars();
    c.next()
        .map(|f| f.to_uppercase().chain(c).collect())
        .unwrap_or_default()
}

fn title(r: &mut Rng, syll: &[&str]) -> String {
    let n = r.range(1, 3);
    (0..n).map(|_| word(r, syll)).collect::<Vec<_>>().join(" ")
}

fn group(r: &mut Rng) -> String {
    let w = word(r, LATIN);
    if r.below(2) == 0 {
        w.to_uppercase()
    } else {
        format!("{w}Subs")
    }
}

fn crc(r: &mut Rng) -> String {
    format!("{:08X}", r.next() & 0xFFFF_FFFF)
}

struct File {
    path: String,
    truth: Section,
    duration_ms: Option<u64>,
}

fn corpus() -> Vec<File> {
    let mut r = Rng(0x5EED_0031);
    let mut out = Vec::new();
    let mut add = |path: String, truth: Section, minutes: Option<u32>| {
        out.push(File {
            path,
            truth,
            duration_ms: minutes.map(|m| u64::from(m) * 60_000),
        });
    };

    // Movies: a folder per movie, release names at the root, Russian names.
    for i in 0..60 {
        let t = title(&mut r, if i % 4 == 3 { CYRILLIC } else { LATIN });
        let dotted = t.replace(' ', ".");
        let y = r.range(1950, 2025);
        let g = group(&mut r);
        let m = Some(r.range(85, 160));
        match i % 6 {
            0 => {
                add(format!("{t} ({y})/{t} ({y}).mkv"), Section::Movies, m);
                if r.below(3) == 0 {
                    add(format!("{t} ({y})/Trailer.mkv"), Section::Movies, Some(2));
                }
            }
            1 => add(
                format!("{dotted}.{y}.1080p.BluRay.x264-{g}.mkv"),
                Section::Movies,
                m,
            ),
            2 => add(format!("{t} {y} 2160p WEB-DL HDR.mkv"), Section::Movies, m),
            3 => add(format!("{t} ({y}).avi"), Section::Movies, m),
            4 => add(
                format!("{t} ({y})/{dotted}.{y}.720p.BDRip.mkv"),
                Section::Movies,
                m,
            ),
            _ => add(
                format!(
                    "{t}.{y}.WEB-DLRip.{}.mkv",
                    if i % 2 == 0 { "rus" } else { "eng" }
                ),
                Section::Movies,
                m,
            ),
        }
    }

    // Shows: season folders, packs, `1x04`, Russian season folders.
    for i in 0..14 {
        let t = title(&mut r, if i % 4 == 3 { CYRILLIC } else { LATIN });
        let dotted = t.replace(' ', ".");
        let g = group(&mut r);
        let seasons = r.range(1, 2);
        for s in 1..=seasons {
            for e in 1..=r.range(4, 8) {
                let m = Some(r.range(22, 55));
                let path = match i % 4 {
                    0 => format!("{t}/Season {s}/{dotted}.S{s:02}E{e:02}.1080p.WEB-DL.mkv"),
                    1 => format!("{dotted}.S{s:02}.1080p.{g}/{dotted}.S{s:02}E{e:02}.mkv"),
                    2 => format!("{t}/{t} - {s}x{e:02}.mkv"),
                    _ => format!("{t}/Сезон {s}/{t}.S{s:02}E{e:02}.mkv"),
                };
                add(path, Section::Shows, m);
            }
        }
    }

    // Anime: fansub names at the root, in a release folder, in a title
    // folder; a movie of a fansub group too.
    for i in 0..14 {
        let t = title(&mut r, LATIN);
        let g = group(&mut r);
        let eps = r.range(4, 12);
        for e in 1..=eps {
            let m = Some(r.range(23, 25));
            let path = match i % 4 {
                0 => format!("[{g}] {t} - {e:02} [1080p][{}].mkv", crc(&mut r)),
                1 => format!("[{g}] {t} [BD 1080p]/[{g}] {t} - {e:02} (BD 1080p HEVC).mkv"),
                2 => format!("{t}/[{g}] {t} - {e:02} [720p].mkv"),
                _ => format!("{t} [TV]/{t} - {e:02} [{g}].mkv"),
            };
            add(path, Section::Anime, m);
        }
        if i % 3 == 0 {
            let y = r.range(1990, 2025);
            add(
                format!("[{g}] {t} Movie ({y}) [BD 1080p][{}].mkv", crc(&mut r)),
                Section::Anime,
                Some(r.range(90, 120)),
            );
        }
    }

    // Music: artist/album folders and flat albums.
    for i in 0..10 {
        let artist = title(&mut r, if i % 3 == 2 { CYRILLIC } else { LATIN });
        let album = title(&mut r, LATIN);
        let y = r.range(1965, 2025);
        let ext = ["flac", "mp3", "m4a"][i % 3];
        for n in 1..=r.range(8, 12) {
            let track = title(&mut r, LATIN);
            let path = if i % 2 == 0 {
                format!("{artist}/{album} ({y})/{n:02} - {track}.{ext}")
            } else {
                format!("{artist} - {album}/{n:02}. {track}.{ext}")
            };
            add(path, Section::Music, Some(r.range(2, 6)));
        }
    }

    // The user's own clips: phone and camera names, camera folders, a
    // trip folder.
    let trip = format!("{} {}", word(&mut r, CYRILLIC), r.range(2015, 2025));
    for i in 0..70 {
        let y = r.range(2012, 2025);
        let mo = r.range(1, 12);
        let d = r.range(1, 28);
        let (h, mi, sec) = (r.range(0, 23), r.range(0, 59), r.range(0, 59));
        let n = r.range(1, 9999);
        let path = match i % 7 {
            0 => format!("IMG_{n:04}.MOV"),
            1 => format!("VID_{y}{mo:02}{d:02}_{h:02}{mi:02}{sec:02}.mp4"),
            2 => format!("DCIM/100GOPRO/GOPR{n:04}.MP4"),
            3 => format!(
                "PXL_{y}{mo:02}{d:02}_{h:02}{mi:02}{sec:02}{:03}.mp4",
                n % 1000
            ),
            4 => format!("{trip}/VID_{y}{mo:02}{d:02}_{h:02}{mi:02}{sec:02}.mp4"),
            5 => format!("{y}{mo:02}{d:02}_{h:02}{mi:02}{sec:02}.mp4"),
            _ => format!("DCIM/Camera/MVI_{n:04}.MOV"),
        };
        add(path, Section::OwnVideos, Some(r.range(1, 8)));
    }

    // Mixed subfolders, where the folder vote matters: a download folder
    // with mostly fansub episodes next to western movies and episodes; show
    // folders with a bare-numbered episode and an `Extras/` folder; a movie
    // folder with extras.
    for i in 0..4 {
        let dl = format!("Downloads {}", word(&mut r, LATIN));
        let t = title(&mut r, LATIN);
        let g = group(&mut r);
        for e in 1..=r.range(4, 6) {
            add(
                format!("{dl}/[{g}] {t} - {e:02} [1080p][{}].mkv", crc(&mut r)),
                Section::Anime,
                Some(24),
            );
        }
        let m = title(&mut r, LATIN).replace(' ', ".");
        let y = r.range(1960, 2025);
        add(
            format!("{dl}/{m}.{y}.1080p.BluRay.x264-{g}.mkv"),
            Section::Movies,
            Some(110),
        );
        let m = title(&mut r, if i % 2 == 0 { CYRILLIC } else { LATIN });
        add(format!("{dl}/{m} ({y}).mkv"), Section::Movies, Some(95));
        let sh = title(&mut r, LATIN).replace(' ', ".");
        let e = r.range(1, 9);
        add(
            format!("{dl}/{sh}.S01E{e:02}.1080p.WEB-DL.mkv"),
            Section::Shows,
            Some(45),
        );
        // A fansub show folder with a re-release named by number only.
        let t = title(&mut r, LATIN);
        for e in 1..=6 {
            add(
                format!("{t}/[{g}] {t} - {e:02} [720p].mkv"),
                Section::Anime,
                Some(24),
            );
        }
        add(format!("{t}/{t} - 07v2.mkv"), Section::Anime, Some(24));
        // A western show with a bare-numbered episode and extras.
        let t = title(&mut r, LATIN);
        let dotted = t.replace(' ', ".");
        for e in 1..=6 {
            add(
                format!("{t}/Season 1/{dotted}.S01E{e:02}.mkv"),
                Section::Shows,
                Some(42),
            );
        }
        add(
            format!("{t}/Season 1/{t} - 07v2.mkv"),
            Section::Shows,
            Some(42),
        );
        add(
            format!("{t}/Season 1/Extras/Trailer.mkv"),
            Section::Shows,
            Some(2),
        );
        // A movie folder with extras.
        let t = title(&mut r, LATIN);
        let y = r.range(1960, 2025);
        add(
            format!("{t} ({y})/{t} ({y}).mkv"),
            Section::Movies,
            Some(120),
        );
        add(
            format!("{t} ({y})/Featurettes/Making Of.mkv"),
            Section::Movies,
            Some(15),
        );
    }
    out
}

fn is_audio(path: &str) -> bool {
    let ext = path.rsplit('.').next().unwrap_or("").to_lowercase();
    ["mp3", "m4a", "m4b", "flac", "opus", "ogg", "wav"].contains(&ext.as_str())
}

/// The catalog's pipeline: content kind per folder, then the section.
fn decide(files: &[File]) -> Vec<Section> {
    let mut kinds = vec![ContentKind::Video; files.len()];
    let mut folders: BTreeMap<(&str, bool), Vec<usize>> = BTreeMap::new();
    for (i, f) in files.iter().enumerate() {
        folders
            .entry((folder_of(&f.path), is_audio(&f.path)))
            .or_default()
            .push(i);
    }
    for ((_, audio), idx) in &folders {
        let verdicts = if *audio {
            let input: Vec<AudioFile<'_>> = idx
                .iter()
                .map(|&i| AudioFile {
                    path: &files[i].path,
                    duration_ms: files[i].duration_ms,
                    ..AudioFile::default()
                })
                .collect();
            classify_audio(&input)
        } else {
            let input: Vec<VideoFile<'_>> = idx
                .iter()
                .map(|&i| VideoFile {
                    path: &files[i].path,
                    duration_ms: files[i].duration_ms,
                    ..VideoFile::default()
                })
                .collect();
            classify_videos(&input)
        };
        for (&i, v) in idx.iter().zip(verdicts) {
            kinds[i] = v.kind;
        }
    }
    let input: Vec<(&str, ContentKind)> = files
        .iter()
        .zip(&kinds)
        .map(|(f, k)| (f.path.as_str(), *k))
        .collect();
    sections(&input)
}

#[test]
fn mixed_folder_sorts_itself() {
    let files = corpus();
    let got = decide(&files);
    let mut table: BTreeMap<(Section, Section), usize> = BTreeMap::new();
    let mut right = 0usize;
    for (f, g) in files.iter().zip(&got) {
        *table.entry((f.truth, *g)).or_default() += 1;
        if f.truth == *g {
            right += 1;
        } else {
            println!("MISS {:?} -> {:?}: {}", f.truth, g, f.path);
        }
    }
    for ((t, g), n) in &table {
        println!("{:>11} -> {:<11} {n}", t.as_str(), g.as_str());
    }
    let total = files.len();
    #[allow(clippy::cast_precision_loss)]
    let accuracy = right as f64 / total as f64;
    println!("accuracy {right}/{total} = {:.1} %", accuracy * 100.0);
    // Every section is in the corpus.
    for s in [
        Section::Movies,
        Section::Shows,
        Section::Anime,
        Section::Music,
        Section::OwnVideos,
    ] {
        assert!(
            files.iter().filter(|f| f.truth == s).count() >= 40,
            "too few files of {s:?}"
        );
    }
    assert!(
        accuracy >= 0.95,
        "accuracy {:.1} % < 95 %",
        accuracy * 100.0
    );
}

#[test]
fn section_names_round_trip() {
    for s in [
        Section::Movies,
        Section::Shows,
        Section::Anime,
        Section::Music,
        Section::Audiobooks,
        Section::OwnVideos,
    ] {
        assert_eq!(Section::parse(s.as_str()), Some(s));
    }
    assert_eq!(Section::parse("other"), None);
}
