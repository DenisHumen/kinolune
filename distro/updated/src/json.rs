// SPDX-License-Identifier: MPL-2.0

//! JSON as the agent has always read and written it: a `null` is the same as
//! no field at all (bootc writes `"version": null`), and a file is replaced in
//! one step, so a power cut never leaves half of it.

use std::fs::{self, DirBuilder, File};
use std::io::{self, Write};
use std::os::unix::fs::DirBuilderExt;
use std::path::Path;

use serde::Serialize;
use serde::de::DeserializeOwned;
use serde_json::Value;

/// Parses one document; fields with `null` get their defaults.
pub fn parse<T: DeserializeOwned>(data: &[u8]) -> serde_json::Result<T> {
    let mut value: Value = serde_json::from_slice(data)?;
    drop_nulls(&mut value);
    serde_json::from_value(value)
}

pub fn drop_nulls(value: &mut Value) {
    match value {
        Value::Object(map) => {
            map.retain(|_, v| !v.is_null());
            map.values_mut().for_each(drop_nulls);
        }
        Value::Array(list) => list.iter_mut().for_each(drop_nulls),
        _ => {}
    }
}

/// Reads a JSON file. Broken JSON is an error of kind `InvalidData`.
pub fn read<T: DeserializeOwned>(path: &Path) -> io::Result<T> {
    parse(&fs::read(path)?).map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))
}

/// Writes `value` as indented JSON, readable by root only: a temporary file,
/// fsync, rename. The folder is created when it is missing.
pub fn write_atomic<T: Serialize>(path: &Path, value: &T) -> io::Result<()> {
    let mut data = serde_json::to_vec_pretty(value)?;
    data.push(b'\n');
    let dir = path.parent().unwrap_or(Path::new("."));
    create_private_dir(dir)?;
    // tempfile creates it with mode 0600 and removes it on an error.
    let mut file = tempfile::Builder::new().prefix(".tmp-").tempfile_in(dir)?;
    file.write_all(&data)?;
    file.as_file().sync_all()?;
    file.persist(path)?;
    if let Ok(dir) = File::open(dir) {
        let _ = dir.sync_all();
    }
    Ok(())
}

/// Creates `dir` and its parents for root only; an existing one stays as it is.
pub fn create_private_dir(dir: &Path) -> io::Result<()> {
    DirBuilder::new().recursive(true).mode(0o700).create(dir)
}
