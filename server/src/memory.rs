// SPDX-License-Identifier: MPL-2.0
//! Memory after heavy work (BUG-862).

/// Gives freed memory back to the system. glibc keeps what a thread freed for
/// that thread: after a scan or a metadata run the server held hundreds of
/// megabytes it did not use, on a machine with four gigabytes. Takes
/// milliseconds; for the end of work that is done rarely.
pub(crate) fn give_back() {
    #[cfg(all(target_os = "linux", target_env = "gnu"))]
    // SAFETY: no arguments to get wrong; glibc locks every arena itself.
    unsafe {
        libc::malloc_trim(0);
    }
}

#[cfg(all(test, target_os = "linux", target_env = "gnu"))]
mod tests {
    /// Megabytes of this process that are in memory.
    fn resident() -> usize {
        let statm = std::fs::read_to_string("/proc/self/statm").expect("statm");
        let pages: usize = statm
            .split(' ')
            .nth(1)
            .and_then(|n| n.parse().ok())
            .expect("pages");
        pages * 4096 / 1_000_000
    }

    #[test]
    fn freed_memory_goes_back() {
        // Small pieces on another thread, as a parsed list is; every
        // hundredth stays, so nothing is returned by itself.
        let kept = std::thread::spawn(|| {
            let mut all: Vec<Vec<u8>> = (0..400_000).map(|_| vec![1_u8; 500]).collect();
            let mut i = 0;
            all.retain(|_| {
                i += 1;
                i % 100 == 0
            });
            all
        })
        .join()
        .expect("thread");
        let before = resident();
        super::give_back();
        let after = resident();
        assert!(
            kept.len() == 4_000 && after + 100 < before,
            "{before} MB, then {after} MB"
        );
    }
}
