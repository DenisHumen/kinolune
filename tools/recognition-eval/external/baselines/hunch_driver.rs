// SPDX-License-Identifier: MPL-2.0
//! META-004: runs hunch (MIT, https://github.com/lijunzh/hunch) over corpus
//! paths. Not part of the workspace: `hunch.sh` builds it in `.cache/` with
//! a pinned hunch, so the crate never enters Cargo.lock or the product.
//!
//! Input (stdin): corpus JSONL. Output (stdout): one
//! `{"case": id, "files": [{"path": ..., "props": {hunch flat map}}]}` per
//! case, in corpus order. Siblings are the other files of the same case in the same
//! directory — hunch's cross-file context, its best mode.

use std::io::{BufRead, Write};

fn main() {
    let pipeline = hunch::Pipeline::new();
    let stdin = std::io::stdin();
    let mut out = std::io::BufWriter::new(std::io::stdout().lock());
    for line in stdin.lock().lines() {
        let line = line.expect("read stdin");
        if line.trim().is_empty() {
            continue;
        }
        let case: serde_json::Value = serde_json::from_str(&line).expect("corpus line");
        let paths: Vec<String> = case["input"]["files"]
            .as_array()
            .expect("input.files")
            .iter()
            .map(|f| f["path"].as_str().expect("path").to_owned())
            .collect();
        let dir = |p: &str| p.rsplit_once('/').map_or("", |(d, _)| d).to_owned();
        let mut files = Vec::new();
        for path in &paths {
            let siblings: Vec<&str> = paths
                .iter()
                .filter(|s| *s != path && dir(s) == dir(path))
                .map(String::as_str)
                .collect();
            let result = pipeline.run_with_context(path, &siblings);
            files.push(serde_json::json!({ "path": path, "props": result.to_flat_map() }));
        }
        let row = serde_json::json!({ "case": case["id"], "files": files });
        writeln!(out, "{row}").expect("write stdout");
    }
}
