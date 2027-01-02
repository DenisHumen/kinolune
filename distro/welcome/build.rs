// SPDX-License-Identifier: MPL-2.0
//! The list of pictures in assets/icons, so that a new one needs no code.

use std::fmt::Write as _;
use std::path::Path;
use std::{env, fs};

fn main() {
    let folder = Path::new(&env::var("CARGO_MANIFEST_DIR").unwrap()).join("assets/icons");
    println!("cargo::rerun-if-changed={}", folder.display());
    let mut files: Vec<_> = fs::read_dir(&folder)
        .unwrap()
        .map(|f| f.unwrap().path())
        .collect();
    files.sort();
    let mut code = String::from("&[\n");
    for file in files
        .iter()
        .filter(|f| f.extension().is_some_and(|e| e == "svg"))
    {
        let name = file.file_stem().unwrap().to_str().unwrap();
        writeln!(
            code,
            "    ({name:?}, include_bytes!({:?}) as &[u8]),",
            file.to_str().unwrap()
        )
        .unwrap();
    }
    code.push_str("]\n");
    fs::write(
        Path::new(&env::var("OUT_DIR").unwrap()).join("icons.rs"),
        code,
    )
    .unwrap();
}
