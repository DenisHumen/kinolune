#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# SRV-012 live check: a real Kinolune server without an owner
# (`alpha-media` built for musl, with our FFmpeg from tools/ffmpeg/server.sh
# where the Docker image puts it) in an Alpine container, and the real
# Linux app under headless sway (Wayland) in another, on one Docker
# network. The app runs integration_test/optimize_live_test.dart: setup,
# the film, «Скачать» → «Оптимизировать · 4 Мбит/с», the server's job,
# the download; screenshots go to $out.
#
#   tools/qa/srv012_live.sh <alpha-media (musl)> <ffmpeg dir> <out dir>
#
# Needs the images rust:1.99.0-alpine3.22 (musl runtime) and
# pa-test-srv021-wl:1 (pa-test-e2e-runner:2 + sway, grim), and the Inter
# fonts (node design/scripts/fonts-fetch.mjs). Only the throwaway
# containers and network of this run are created and removed.
set -euo pipefail

bin="$(realpath "${1:?alpha-media binary (musl)}")"
ff="$(realpath "${2:?ffmpeg dir}")"
out="$(realpath -m "${3:?out dir}")"
repo="$(cd "$(dirname "$0")/../.." && pwd)"
app="$repo/clients/flutter/app"
work="$(mktemp -d)"
net=pa-test-srv012-net
srv=pa-test-srv012-server
alpine=rust:1.99.0-alpine3.22
image=pa-test-srv021-wl:1

cleanup() {
    docker rm -f "$srv" pa-test-srv012-app pa-test-srv012-film >/dev/null 2>&1 || true
    docker network rm "$net" >/dev/null 2>&1 || true
    rm -rf "$work"
}
trap cleanup EXIT
mkdir -p "$out" "$work/media/Movies/Arrival (2016)" "$work/data" "$work/app" "$work/src"

# A 40-second film (H.264 640×360 + AC-3 5.1) from raw frames: our FFmpeg
# has no lavfi.
python3 - "$work/src" <<'EOF'
import struct, sys
d = sys.argv[1]
w, h, fps, secs = 640, 360, 24, 40
with open(f"{d}/v.y4m", "wb") as f:
    f.write(f"YUV4MPEG2 W{w} H{h} F{fps}:1 Ip A1:1 C420jpeg\n".encode())
    base = bytes((x ^ y) & 255 for y in range(h) for x in range(w))
    for n in range(secs * fps):
        f.write(b"FRAME\n")
        f.write(base.translate(bytes((v + n * 3) & 255 for v in range(256))))
        f.write(bytes([(n * 5) & 255]) * (w * h // 2))
rate, samples = 48000, secs * 48000
data = samples * 12
with open(f"{d}/a.wav", "wb") as f:
    f.write(b"RIFF" + struct.pack("<I", 36 + data) + b"WAVEfmt ")
    f.write(struct.pack("<IHHIIHH", 16, 1, 6, rate, rate * 12, 12, 16))
    f.write(b"data" + struct.pack("<I", data))
    frame = b"".join(struct.pack("<h", 3000) for _ in range(6))
    other = b"".join(struct.pack("<h", -3000) for _ in range(6))
    for i in range(samples):
        f.write(frame if (i * 880 // rate) % 2 else other)
EOF
chmod -R a+rwX "$work"
docker run --rm --name pa-test-srv012-film -u "$(id -u):$(id -g)" \
    -v "$ff:/ff:ro" -v "$ff:/usr/local/lib/kinolune-server:ro" -v "$work:/w" -e LD_LIBRARY_PATH=/ff/lib "$alpine" \
    /ff/ffmpeg -hide_banner -loglevel error -y -i /w/src/v.y4m -i /w/src/a.wav \
    -c:v libopenh264 -b:v 3000k -c:a ac3 "/w/media/Movies/Arrival (2016)/Arrival.2016.1080p.mkv"
rm -rf "$work/src"

docker network create "$net" >/dev/null
# The server: no config, its own certificate, LAN clients, mDNS on, our
# FFmpeg where the image has it.
docker run -d --name "$srv" --network "$net" --hostname kinolune-test \
    -u "$(id -u):$(id -g)" \
    -v "$bin:/usr/local/bin/alpha-media:ro" -v "$ff:/usr/lib/kinolune-server:ro" -v "$ff:/usr/local/lib/kinolune-server:ro" \
    -v "$work/media:/media:ro" -v "$work/data:/data" \
    -e ALPHA_MEDIA_DATA_DIR=/data -e ALPHA_MEDIA_METADATA=off -e HOME=/data \
    "$alpine" /usr/local/bin/alpha-media >/dev/null
for _ in $(seq 60); do [ -s "$work/data/setup-code.txt" ] && break; sleep 0.5; done
code="$(tr -d '[:space:]' <"$work/data/setup-code.txt")"
echo "srv012: server up, setup code read from its data folder" >&2

set +e
docker run --rm --name pa-test-srv012-app --network "$net" \
    -u "$(id -u):$(id -g)" -e HOME="$HOME" -v "$HOME:$HOME" -w "$app" --cpus 16 \
    -e LANG=ru_RU.UTF-8 -e LC_ALL=ru_RU.UTF-8 \
    -e PA_SRV012_CODE="$code" -e PA_SRV012_OUT="$out" \
    -e XDG_DATA_HOME="$work/app/data" -e XDG_CONFIG_HOME="$work/app/config" \
    -e XDG_CACHE_HOME="$work/app/cache" \
    -e CARGO_BUILD_JOBS=16 -e CARGO_TARGET_DIR="${PA_SRV012_TARGET:-$HOME/pa-build/SRV-012-app-target}" \
    "$image" bash -c '
        export PATH=$HOME/opt/flutter/bin:$HOME/.cargo/bin:$PATH
        export XDG_RUNTIME_DIR=/tmp/pa-srv012 && mkdir -p -m 700 "$XDG_RUNTIME_DIR"
        printf "output HEADLESS-1 resolution 1600x1000 position 0 0\ndefault_border none\nfor_window [app_id=\".*\"] fullscreen enable\n" >/tmp/sway.conf
        WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 sway --unsupported-gpu -c /tmp/sway.conf >/tmp/sway.log 2>&1 &
        for _ in $(seq 50); do [ -S "$XDG_RUNTIME_DIR/wayland-1" ] && break; sleep 0.2; done
        export WAYLAND_DISPLAY=wayland-1 GDK_BACKEND=wayland
        flutter pub get >/dev/null
        nice flutter test integration_test/optimize_live_test.dart -d linux --reporter expanded
    ' 2>&1 | tee "$out/app.log"
rc=${PIPESTATUS[0]}
docker logs "$srv" >"$out/server.log" 2>&1
ls -la "$work/data/optimized" >"$out/server-optimized.txt" 2>&1
exit "$rc"
