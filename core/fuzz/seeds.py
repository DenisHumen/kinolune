#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Seed corpora of the fuzz targets (QA-005), taken from the tests.

Writes `corpus/<target>/` next to this script (git-ignored): the inputs the
unit and integration tests already feed the parsers (fixture files and the
string literals of the test code), plus the committed crash inputs of
`regressions/<target>/`. cargo-fuzz then grows the corpus from there.

    python3 core/fuzz/seeds.py            # all targets
    python3 core/fuzz/seeds.py sync_frame # one target
"""

from __future__ import annotations

import hashlib
import json
import re
import sys
from pathlib import Path

FUZZ = Path(__file__).resolve().parent
CRATES = FUZZ.parent / "crates"


def rust_literals(path: Path) -> list[bytes]:
    """String and byte-string literals of a Rust file, escapes resolved."""
    src = path.read_text(encoding="utf-8")
    out: list[bytes] = []
    i, n = 0, len(src)
    while i < n:
        c = src[i]
        if src.startswith("//", i):
            j = src.find("\n", i)
            i = n if j < 0 else j + 1
            continue
        if src.startswith("/*", i):
            j = src.find("*/", i + 2)
            i = n if j < 0 else j + 2
            continue
        if c == "'":
            # Char literal or lifetime.
            if i + 1 < n and src[i + 1] == "\\":
                j = src.find("'", i + 2)
                i = n if j < 0 else j + 1
            elif i + 2 < n and src[i + 2] == "'":
                i += 3
            else:
                i += 1
            continue
        if c.isalnum() or c == "_":
            m = re.match(r"(b?r)(#*)\"", src[i:])
            if m and (i == 0 or not (src[i - 1].isalnum() or src[i - 1] == "_")):
                hashes = m.group(2)
                start = i + m.end()
                end = src.find('"' + hashes, start)
                if end < 0:
                    break
                out.append(src[start:end].encode("utf-8"))
                i = end + 1 + len(hashes)
                continue
            if src.startswith('b"', i) and (i == 0 or not src[i - 1].isalnum()):
                i += 1
                c = '"'
            else:
                j = i
                while j < n and (src[j].isalnum() or src[j] == "_"):
                    j += 1
                i = j
                continue
        if c == '"':
            j = i + 1
            buf = bytearray()
            while j < n and src[j] != '"':
                if src[j] == "\\" and j + 1 < n:
                    e = src[j + 1]
                    simple = {"n": b"\n", "t": b"\t", "r": b"\r", "0": b"\0",
                              "\\": b"\\", '"': b'"', "'": b"'"}
                    if e in simple:
                        buf += simple[e]
                        j += 2
                    elif e == "x":
                        buf.append(int(src[j + 2:j + 4], 16))
                        j += 4
                    elif e == "u":
                        k = src.find("}", j)
                        buf += chr(int(src[j + 3:k], 16)).encode("utf-8")
                        j = k + 1
                    elif e == "\n":
                        j += 2
                        while j < n and src[j] in " \t\r\n":
                            j += 1
                    else:
                        buf += src[j:j + 2].encode("utf-8")
                        j += 2
                else:
                    buf += src[j].encode("utf-8")
                    j += 1
            out.append(bytes(buf))
            i = j + 1
            continue
        i += 1
    return out


def literals(globs: list[str], keep) -> list[bytes]:
    found: list[bytes] = []
    for pattern in globs:
        for path in sorted(CRATES.glob(pattern)):
            found += [lit for lit in rust_literals(path) if keep(lit)]
    return found


def files(globs: list[str]) -> list[bytes]:
    return [p.read_bytes() for g in globs for p in sorted(CRATES.glob(g)) if p.is_file()]


def recognition() -> list[bytes]:
    seeds = []
    corpus = CRATES / "pa-recognition/tests/data/content_corpus.jsonl"
    for line in corpus.read_text(encoding="utf-8").splitlines():
        if line.strip():
            seeds.append(json.loads(line)["path"].encode("utf-8"))
    seeds += literals(
        ["pa-recognition/tests/*.rs", "pa-recognition/src/parse/*.rs"],
        lambda s: 3 < len(s) < 400 and (b"." in s or b"/" in s),
    )
    return seeds


def m3u() -> list[bytes]:
    return files(["pa-twitch/tests/fixtures/playback/*.m3u8"]) + literals(
        ["pa-vfs-http/src/*.rs", "pa-vfs-http/tests/*.rs"],
        lambda s: b"#EXT" in s or b"://" in s or b"strm" in s.lower(),
    )


def hls() -> list[bytes]:
    return files(["pa-twitch/tests/fixtures/playback/*.m3u8"]) + literals(
        ["pa-twitch/src/playback/**/*.rs", "pa-twitch/tests/*.rs",
         "pa-twitch-archive/src/**/*.rs"],
        lambda s: b"#EXT" in s,
    )


def sync() -> list[bytes]:
    return literals(
        ["pa-sync/src/*.rs", "pa-sync/src/**/*.rs", "pa-sync/tests/*.rs"],
        lambda s: s.lstrip().startswith(b"{") and b'"t"' in s,
    )


def webdav() -> list[bytes]:
    return literals(
        ["pa-vfs-webdav/src/*.rs", "pa-vfs-webdav/tests/*.rs",
         "pa-vfs-webdav/tests/**/*.rs"],
        lambda s: b"multistatus" in s or b"<D:response" in s or b"<d:response" in s,
    )


def skip() -> list[bytes]:
    return files(["pa-skip/tests/fixtures/import/*"]) + literals(
        ["pa-skip/src/import.rs", "pa-skip/tests/*.rs"],
        lambda s: b"<" in s or b"{" in s or re.search(rb"\d\s+\d", s) is not None,
    )


def lyrics() -> list[bytes]:
    return literals(["pa-lyrics/src/*.rs", "pa-lyrics/tests/*.rs"], lambda s: len(s) > 0) + [
        b"\xef\xbb\xbf[00:01.00]\xd0\x9f\xd1\x80\xd0\xb8\xd0\xb2\xd0\xb5\xd1\x82",
        b"\xff\xfe[\x000\x000\x00:\x000\x001\x00]\x00",
        b"\xfe\xff\x00[\x000\x000\x00:",
        "[00:12.30]Привет".encode("cp1251"),
    ]


SERVER = FUZZ.parent.parent / "server"


def server_literals(globs: list[str], keep) -> list[bytes]:
    found: list[bytes] = []
    for pattern in globs:
        for path in sorted(SERVER.glob(pattern)):
            found += [lit for lit in rust_literals(path) if keep(lit)]
    return found


def server_range() -> list[bytes]:
    sizes = [0, 1, 100, 1 << 40]
    headers = server_literals(["src/media.rs", "tests/media.rs", "tests/stream.rs"],
                              lambda s: b"bytes" in s or re.fullmatch(rb"\s*\d*-\d*\s*", s) is not None)
    headers += [b"bytes=0-", b"bytes=-0", b"bytes=0-0,1-1", b"bytes=18446744073709551615-"]
    return [n.to_bytes(8, "little") + h for n in sizes for h in headers]


def server_hls_link() -> list[bytes]:
    parts = server_literals(["src/transcode/*.rs", "tests/transcode.rs"],
                            lambda s: s.endswith((b".m4s", b".m3u8", b".mp4")) and len(s) < 64)
    parts += [b"index.m3u8", b"init.mp4", b"0.m4s", b"007.m4s", b"4294967296.m4s"]
    tokens = [b"AQAAAAAAAAAABwAAAAAAAABkc2Vzc2lvbg", b"", b"%2e%2e"]
    return [t + b"/" + p for t in tokens for p in parts]


def server_path() -> list[bytes]:
    return [b"a.mkv", b"/a.mkv", b"Films/b.mkv", b"Films/Sub/c d.srt", b"../secret",
            b"Films/../../secret", b"out.mkv", b"outdir/s.mkv", b"Films/up/a.mkv",
            b"in.mkv", b"./a.mkv", b"Films//b.mkv", b"C:\\a.mkv", b"%2e%2e/secret"]


def server_matroska() -> list[bytes]:
    return files(["../../server/tests/fixtures/**/*.mkv"]) + [
        bytes.fromhex("1a45dfa3") + b"\x80",
        bytes.fromhex("18538067") + b"\x01\x00\x00\x00\x00\x00\x00\x10" + bytes(16),
    ]


def server_probe() -> list[bytes]:
    return server_literals(["src/transcode/probe.rs", "src/transcode/decide.rs"],
                           lambda s: s.lstrip().startswith(b"{")) + [
        b'{"format":{"format_name":"matroska,webm","duration":"1.5"},"streams":[]}',
    ]


TARGETS = {
    "recognition_path": recognition,
    "m3u_playlist": m3u,
    "hls_playlist": hls,
    "sync_frame": sync,
    "webdav_propfind": webdav,
    "skip_markers": skip,
    "lyrics_text": lyrics,
    "server_range": server_range,
    "server_hls_link": server_hls_link,
    "server_path": server_path,
    "server_matroska_cues": server_matroska,
    "server_probe_json": server_probe,
}


def main() -> int:
    names = sys.argv[1:] or list(TARGETS)
    for name in names:
        if name not in TARGETS:
            print(f"unknown target {name}; known: {', '.join(TARGETS)}", file=sys.stderr)
            return 2
        seeds = TARGETS[name]()
        regressions = FUZZ / "regressions" / name
        if regressions.is_dir():
            seeds += [p.read_bytes() for p in sorted(regressions.iterdir()) if p.is_file()]
        out = FUZZ / "corpus" / name
        out.mkdir(parents=True, exist_ok=True)
        written = 0
        for seed in seeds:
            digest = hashlib.sha1(seed).hexdigest()
            path = out / digest
            if not path.exists():
                path.write_bytes(seed)
                written += 1
        print(f"{name}: {len(seeds)} seeds, {written} new")
        if not seeds:
            print(f"{name}: no seeds found in the tests", file=sys.stderr)
            return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
