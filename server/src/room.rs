// SPDX-License-Identifier: MPL-2.0
//! Room for what the server makes for itself: optimized copies and previews
//! (BUG-872). Their limits in the settings are for a big disk; on a system
//! disk of 24 GB they alone would fill it, and nothing else could be written.

use std::path::Path;

use pa_storage::FsStats;

const GIB: u64 = 1024 * 1024 * 1024;

/// What stays free for everything else on a volume of `total` bytes: 15 %
/// (Kinolune OS warns at 85 % used), at most 10 GiB.
fn reserve(total: u64) -> u64 {
    (total / 100 * 15).min(10 * GIB)
}

/// How much files that take `used` bytes in `dir` now may take there:
/// `limit`, or less when the volume has no room for that much. Below `used`
/// when the reserve itself is used up. A volume that does not answer leaves
/// `limit`.
pub(crate) fn limit(fs: &dyn FsStats, dir: &Path, limit: u64, used: u64) -> u64 {
    match fs.space(dir) {
        Ok(s) => limit.min(
            used.saturating_add(s.available)
                .saturating_sub(reserve(s.total)),
        ),
        Err(e) => {
            tracing::warn!(dir = %dir.display(), error = %e, "free space unknown");
            limit
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use pa_storage::FakeFs;

    #[test]
    fn the_limit_gives_way_to_free_space() {
        let dir = tempfile::tempdir().unwrap();
        let fs = FakeFs::new();
        let of = |used| limit(&fs, dir.path(), 50 * GIB, used);
        // No such volume: the setting.
        assert_eq!(of(0), 50 * GIB);
        // A big disk: the setting too.
        fs.add_volume(dir.path(), 1000 * GIB);
        assert_eq!(of(GIB), 50 * GIB);
        // A system disk of 20 GiB keeps 3 of them free.
        let total = 20 * GIB;
        fs.add_volume(dir.path(), total);
        let free = total - reserve(total);
        assert_eq!(of(0), free);
        assert_eq!(of(GIB), free + GIB);
        // Films took the reserve: less than there is now.
        fs.set_external(dir.path(), 19 * GIB);
        assert_eq!(of(0), 0);
        assert!(of(4 * GIB) < 4 * GIB);
    }
}
