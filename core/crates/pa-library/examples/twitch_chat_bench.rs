// SPDX-License-Identifier: MPL-2.0
//! TWI-053: how much the chat history costs.
//!
//! ```text
//! cargo run --release -p pa-library --example twitch_chat_bench [lines]
//! ```
//!
//! Writes a million invented lines into the conversations of a library and
//! into a recent-chat file, in batches as the recorder does, then searches
//! them. The words follow Zipf's law over 40 000 invented words, half of
//! them Cyrillic, so the index is about as large as a real chat's.

use std::time::{Duration, Instant};

use pa_library::twitch_chat::{self as chat, Line, WordFilter, recent};

const NOW: i64 = 1_790_000_000_000;

/// xorshift64*: the same lines every run.
struct Rng(u64);

impl Rng {
    fn next(&mut self) -> u64 {
        self.0 ^= self.0 >> 12;
        self.0 ^= self.0 << 25;
        self.0 ^= self.0 >> 27;
        self.0.wrapping_mul(0x2545_F491_4F6C_DD1D)
    }

    fn below(&mut self, n: u64) -> u64 {
        self.next() % n
    }

    /// 0..n, small numbers much more often (about 1/rank).
    #[allow(
        clippy::cast_precision_loss,
        clippy::cast_possible_truncation,
        clippy::cast_sign_loss
    )]
    fn zipf(&mut self, n: u64) -> u64 {
        let u = (self.next() >> 11) as f64 / (1u64 << 53) as f64;
        ((n as f64).powf(u) - 1.0) as u64
    }
}

fn word(mut n: u64) -> String {
    let latin = ["ka", "lo", "mi", "ne", "ru", "sta", "vo", "zi", "per", "tu"];
    let cyrillic = ["ка", "ло", "ми", "не", "ру", "ста", "во", "зи", "пер", "ту"];
    let from = if n.is_multiple_of(2) { latin } else { cyrillic };
    let mut out = String::new();
    loop {
        out.push_str(from[usize::try_from(n % 10).unwrap_or(0)]);
        n /= 10;
        if n == 0 {
            return out;
        }
    }
}

fn line(rng: &mut Rng, i: i64, step_ms: i64) -> Line {
    let mut text = String::from("@test_me");
    for _ in 0..=rng.below(11) {
        text.push(' ');
        text.push_str(&word(rng.zipf(40_000)));
    }
    let who = rng.zipf(4000);
    Line {
        message_id: format!(
            "{:08x}-{:04x}-4000-8000-{i:012x}",
            rng.below(1 << 32),
            i % 65536
        ),
        account: "1001".into(),
        channel_id: "2001".into(),
        channel: "test_channel".into(),
        author_id: format!("{}", 100_000 + who),
        author: format!("viewer_{who}"),
        author_name: format!("Viewer_{who}"),
        ts_ms: NOW + i * step_ms,
        text,
        ..Line::default()
    }
}

struct Stats {
    total: Duration,
    worst: Duration,
}

fn feed(n: i64, step_ms: i64, batch: i64, mut write: impl FnMut(&[Line])) -> Stats {
    let mut rng = Rng(0x5EED);
    let mut s = Stats {
        total: Duration::ZERO,
        worst: Duration::ZERO,
    };
    let mut i = 0;
    while i < n {
        let lines: Vec<Line> = (i..(i + batch).min(n))
            .map(|i| line(&mut rng, i, step_ms))
            .collect();
        i += batch;
        let t = Instant::now();
        write(&lines);
        let t = t.elapsed();
        s.total += t;
        s.worst = s.worst.max(t);
    }
    s
}

fn report(name: &str, n: i64, s: &Stats, bytes: u64) {
    let n = u32::try_from(n).unwrap_or(u32::MAX);
    println!(
        "{name}: {n} lines, {:.3} ms a line, 50 lines a second take {:.2} % of a core, \
         worst batch {:.0} ms, {} bytes a line",
        s.total.as_secs_f64() * 1000.0 / f64::from(n),
        s.total.as_secs_f64() * 50.0 * 100.0 / f64::from(n),
        s.worst.as_secs_f64() * 1000.0,
        bytes / u64::from(n)
    );
}

/// Median and worst of 15 runs.
fn time(name: &str, mut f: impl FnMut() -> usize) {
    let first = Instant::now();
    let found = f();
    let first = first.elapsed();
    let mut all: Vec<Duration> = (0..15)
        .map(|_| {
            let t = Instant::now();
            f();
            t.elapsed()
        })
        .collect();
    all.sort_unstable();
    println!(
        "  {name}: {found} found, first {:.1} ms, median {:.1} ms, worst {:.1} ms",
        first.as_secs_f64() * 1000.0,
        all[7].as_secs_f64() * 1000.0,
        all[14].as_secs_f64() * 1000.0
    );
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let n: i64 = std::env::args()
        .nth(1)
        .map_or(Ok(1_000_000), |a| a.parse())?;
    let dir = tempfile::tempdir()?;
    let db = dir.path().join("library.db");
    let queries = [
        ("the most common word", word(0)),
        ("a common word", word(20)),
        ("a rare word", word(33_333)),
        ("two words", format!("{} {}", word(3), word(21))),
        ("a nick", "@viewer_123".to_owned()),
        ("two letters", "vi".to_owned()),
        ("nothing", "qqqqqq".to_owned()),
    ];
    let all = WordFilter::default();

    let conn = pa_library::open(&db)?;
    let empty = std::fs::metadata(&db)?.len();
    // A conversation line now and then: a second of the recorder is a few.
    let s = feed(n, 60_000, 10, |lines| {
        chat::add(&conn, 1, lines).expect("written");
    });
    conn.query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |_| Ok(()))?;
    report(
        "conversations, batches of 10",
        n,
        &s,
        std::fs::metadata(&db)?.len() - empty,
    );
    for (name, q) in &queries {
        time(name, || {
            chat::search(&conn, 1, q, &all, 50).expect("found").len()
        });
    }
    let person = chat::person(&conn, 1, "", "viewer_123")?.expect("a person");
    time("a page of a conversation", || {
        chat::talk(&conn, 1, person.id, None, 50)
            .expect("read")
            .len()
    });
    time("a word in one conversation", || {
        let f = WordFilter {
            person: Some(person.id),
            ..WordFilter::default()
        };
        chat::search(&conn, 1, &word(20), &f, 50)
            .expect("found")
            .len()
    });
    time("people by the beginning", || {
        chat::people(&conn, 1, "viewer_12", 20)
            .expect("found")
            .len()
    });
    time("digest of all days", || {
        chat::digest(&conn, 1).expect("read").len()
    });
    time("size", || {
        usize::try_from(chat::size(&conn, 1).expect("read").lines).unwrap_or(0)
    });

    // The crowd: a million lines within one file's time.
    let recent_dir = dir.path().join("recent");
    let mut w = recent::Writer::new(recent_dir.clone(), 64 << 30);
    let s = feed(n, 14, 250, |lines| {
        w.add(lines, lines[0].ts_ms).expect("written");
    });
    let now = NOW + n * 14;
    report(
        "recent chat, batches of 250",
        n,
        &s,
        recent::size(&recent_dir),
    );
    for (name, q) in &queries {
        time(name, || {
            recent::search(&recent_dir, q, &all, now, 50)
                .expect("found")
                .len()
        });
    }
    time("around a moment", || {
        recent::around(&recent_dir, "test_channel", NOW + n * 7, now, 20)
            .expect("read")
            .len()
    });
    Ok(())
}
