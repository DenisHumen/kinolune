# SPDX-License-Identifier: MPL-2.0
"""The server in a running container analyses a media file with its own FFmpeg.

    python3 -I probe-check.py <container> [port]

Makes a 4 s clip (H.264, English AAC) with the FFmpeg the server was shipped
with, adds its folder as a library of the fresh server (created with its
setup code) and waits for the scan. Fails when the scanner could not load the
FFmpeg libraries: the file then has no duration, video or audio tracks in the
library database. Used for the image and for installs without Docker.
"""

import json
import sqlite3
import ssl
import subprocess
import sys
import tempfile
import time
import urllib.request
from pathlib import Path

CLIP = r"""
set -eu
for d in /usr/lib/kinolune-server /usr/local/lib/kinolune-server; do [ -x $d/ffmpeg ] && break; done
[ -x $d/ffmpeg ] || { echo "no FFmpeg was shipped with the server" >&2; exit 1; }
mkdir -p /media/probe-check
LD_LIBRARY_PATH=$d/lib $d/ffmpeg -hide_banner -loglevel error -y \
    -f rawvideo -pix_fmt yuv420p -video_size 320x180 -framerate 25 -i /dev/zero \
    -f s16le -ar 48000 -ac 2 -i /dev/zero -t 4 -c:v libopenh264 -c:a aac \
    -metadata:s:a:0 language=eng "/media/probe-check/Paper Lanterns Over Vetrova (2019).mkv"
chmod -R a+rX /media/probe-check
"""
DATA = "/var/lib/kinolune-server"


def run(*args: str) -> str:
    return subprocess.run(args, check=True, stdout=subprocess.PIPE, text=True).stdout.strip()


def main() -> None:
    container, port = sys.argv[1], sys.argv[2] if len(sys.argv) > 2 else "8487"
    run("docker", "exec", "-u", "0", container, "sh", "-c", CLIP)
    ip = run("docker", "inspect", "-f", "{{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}", container).split()[0]
    tls = ssl._create_unverified_context()

    def call(path: str, body: dict | None = None, token: str | None = None) -> dict:
        request = urllib.request.Request(f"https://{ip}:{port}{path}", method="POST" if body else "GET",
                                         data=json.dumps(body).encode() if body else None)
        if token:
            request.add_header("Authorization", f"Bearer {token}")
        with urllib.request.urlopen(request, context=tls, timeout=20) as answer:
            return json.load(answer)

    code = run("docker", "exec", "-u", "0", container, "cat", f"{DATA}/setup-code.txt")
    owner = {"name": "Probe", "password": "a long home password", "setup_code": code}
    token = call("/api/v1/auth/setup", owner)["tokens"]["access_token"]
    call("/api/v1/libraries", {"name": "Probe", "path": "/media/probe-check"}, token)

    row = None
    deadline = time.monotonic() + 60
    while time.monotonic() < deadline:
        time.sleep(1)
        with tempfile.TemporaryDirectory() as tmp:
            # The database with its WAL, as it is now.
            for name in ("library.sqlite3", "library.sqlite3-wal"):
                subprocess.run(["docker", "cp", "-q", f"{container}:{DATA}/{name}", tmp], check=False, stderr=subprocess.DEVNULL)
            try:
                db = sqlite3.connect(Path(tmp) / "library.sqlite3")
                row = db.execute("SELECT duration_ms, video_json, audio_langs FROM files WHERE path LIKE '%Lanterns%'").fetchone()
                db.close()
            except sqlite3.Error:
                continue
        if row and row[0]:
            break
    print(f"duration_ms, video, audio languages: {row}")
    assert row, "the scan did not find the clip"
    assert row[0] and 3500 <= row[0] <= 4500, f"duration {row[0]}: the probe did not run"
    video = json.loads(row[1] or "{}")
    assert video.get("codec") == "h264" and video.get("width") == 320, f"video track: {video}"
    assert "en" in (row[2] or ""), f"audio track: {row[2]}"
    print("OK: the server read the duration, the video and the audio track with its own FFmpeg")


if __name__ == "__main__":
    main()
