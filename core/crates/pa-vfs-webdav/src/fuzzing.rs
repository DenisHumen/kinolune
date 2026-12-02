// SPDX-License-Identifier: MPL-2.0
//! Entry points for the fuzz targets (`core/fuzz`, QA-005). Only with the
//! `fuzzing` feature; not an API.

use crate::href::Base;

/// Parses a `207 Multi-Status` body as a listing does: the PROPFIND parser,
/// then each href resolved against a collection root. Returns how many
/// entries were found.
///
/// # Errors
///
/// The body is not a multistatus reply.
pub fn parse_propfind(xml: &[u8]) -> pa_vfs::Result<usize> {
    let entries = crate::propfind::parse(xml)?;
    let base = Base::parse("https://cloud.example/remote.php/dav/files/anna/")?;
    for entry in &entries {
        let _ = base.relative(&entry.href);
    }
    Ok(entries.len())
}
