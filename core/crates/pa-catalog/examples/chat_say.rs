// SPDX-License-Identifier: MPL-2.0
//! Records made-up chat into the library of a test device, as a running
//! chat does (TWI-053): the cloud run `tools/qa/cloud/e2e.py --say` has no
//! Twitch.
//!
//! ```text
//! chat_say <library.db> <my id> <my login> < lines.jsonl
//! ```
//!
//! One [`Line`] per line of the input, in the short form it is synced in.

use std::error::Error;
use std::io::BufRead;

use pa_catalog::Catalog;
use pa_library::twitch_chat::{Line, Me};

fn main() -> Result<(), Box<dyn Error>> {
    let mut args = std::env::args().skip(1);
    let mut next = || {
        args.next()
            .ok_or("chat_say <library.db> <my id> <my login>")
    };
    let (db, id, login) = (next()?, next()?, next()?);
    let catalog = Catalog::open(db)?;
    let recorder = catalog.record_chat(Me { id, login }, true)?;
    for line in std::io::stdin().lock().lines() {
        recorder.line(serde_json::from_str::<Line>(&line?)?);
    }
    recorder.flush();
    match recorder.status().error {
        Some(e) => Err(e.into()),
        None => Ok(()),
    }
}
