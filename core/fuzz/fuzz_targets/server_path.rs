// SPDX-License-Identifier: MPL-2.0
//! Paths asked of a library root (SRV-017): whatever the path says (`..`,
//! absolute parts, links pointing out), a served file is inside the root.
#![no_main]

use std::path::PathBuf;
use std::sync::OnceLock;

use libfuzzer_sys::fuzz_target;

/// `<tmp>/root` with files, a subfolder and links out of it; `secret` and
/// `secret-dir/` lie next to the root.
fn fixture() -> &'static PathBuf {
    static ROOT: OnceLock<PathBuf> = OnceLock::new();
    ROOT.get_or_init(|| {
        let base = std::env::temp_dir().join(format!("pa-fuzz-server-path-{}", std::process::id()));
        let root = base.join("root");
        std::fs::create_dir_all(root.join("Films/Sub")).unwrap();
        std::fs::create_dir_all(base.join("secret-dir")).unwrap();
        for f in ["a.mkv", "Films/b.mkv", "Films/Sub/c d.srt"] {
            std::fs::write(root.join(f), b"x").unwrap();
        }
        std::fs::write(base.join("secret"), b"s").unwrap();
        std::fs::write(base.join("secret-dir/s.mkv"), b"s").unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::symlink;
            let _ = symlink(base.join("secret"), root.join("out.mkv"));
            let _ = symlink(base.join("secret-dir"), root.join("outdir"));
            let _ = symlink("..", root.join("Films/up"));
            let _ = symlink("a.mkv", root.join("in.mkv"));
        }
        root
    })
}

fuzz_target!(|data: &[u8]| {
    let Ok(rel) = std::str::from_utf8(data) else {
        return;
    };
    if rel.len() > 4096 || rel.contains('\0') {
        return;
    }
    let root = fixture();
    pa_server::fuzzing::path_inside(root, rel);
});
