#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# SRV-021 live check: a real Kinolune server without an owner
# (`alpha-media`, release build) in one container and the real Linux app
# under headless sway (Wayland) in another, on one Docker network, so the
# app finds the server over mDNS by itself. The app runs
# integration_test/server_setup_live_test.dart: setup, two folders, scan,
# library, Settings → Server; screenshots go to $out.
#
#   tools/qa/srv021_live.sh <alpha-media binary> <out dir>
#
# Needs the image pa-test-srv021-wl:1 (pa-test-e2e-runner:2 + sway, grim)
# and the Inter fonts (node design/scripts/fonts-fetch.mjs). Only the
# throwaway containers and network of this run are created and removed.
set -euo pipefail

bin="$(realpath "${1:?alpha-media binary}")"
out="$(realpath -m "${2:?out dir}")"
repo="$(cd "$(dirname "$0")/../.." && pwd)"
app="$repo/clients/flutter/app"
work="$(mktemp -d)"
net=pa-test-srv021-net
srv=pa-test-srv021-server
image=pa-test-srv021-wl:1

cleanup() {
    docker rm -f "$srv" pa-test-srv021-app >/dev/null 2>&1 || true
    docker network rm "$net" >/dev/null 2>&1 || true
    rm -rf "$work"
}
trap cleanup EXIT
mkdir -p "$out"

# A small library: two films and a show (names as people have them).
mk() { mkdir -p "$(dirname "$work/media/$1")"; head -c "$2" /dev/urandom >"$work/media/$1"; }
mk "Movies/Arrival (2016)/Arrival.2016.1080p.mkv" 300000
mk "Movies/The Matrix 1999.mkv" 200000
mk "Shows/Dark/Season 1/Dark.S01E01.Secrets.1080p.mkv" 200000
mk "Shows/Dark/Season 1/Dark.S01E02.Lies.1080p.mkv" 200000
mk "Music/.keep" 1
mkdir -p "$work/data" "$work/app"
chmod -R a+rwX "$work"

docker network create "$net" >/dev/null
# The server: no config, its own certificate, LAN clients, mDNS on.
docker run -d --name "$srv" --network "$net" --hostname kinolune-test \
    -u "$(id -u):$(id -g)" \
    -v "$bin:/usr/local/bin/alpha-media:ro" -v "$work/media:/media:ro" \
    -v "$work/data:/data" -e ALPHA_MEDIA_DATA_DIR=/data \
    -e ALPHA_MEDIA_METADATA=off -e HOME=/data \
    "$image" /usr/local/bin/alpha-media >/dev/null
for _ in $(seq 60); do [ -s "$work/data/setup-code.txt" ] && break; sleep 0.5; done
code="$(tr -d '[:space:]' <"$work/data/setup-code.txt")"
echo "srv021: server up, setup code read from its data folder" >&2

set +e
docker run --rm --name pa-test-srv021-app --network "$net" \
    -u "$(id -u):$(id -g)" -e HOME="$HOME" -v "$HOME:$HOME" -w "$app" --cpus 16 \
    -e LANG=ru_RU.UTF-8 -e LC_ALL=ru_RU.UTF-8 \
    -e PA_SRV021_CODE="$code" -e PA_SRV021_OUT="$out" \
    -e XDG_DATA_HOME="$work/app/data" -e XDG_CONFIG_HOME="$work/app/config" \
    -e XDG_CACHE_HOME="$work/app/cache" \
    -e CARGO_BUILD_JOBS=16 -e CARGO_TARGET_DIR="${PA_SRV021_TARGET:-$HOME/pa-build/SRV-021-app-target}" \
    "$image" bash -c '
        export PATH=$HOME/opt/flutter/bin:$HOME/.cargo/bin:$PATH
        export XDG_RUNTIME_DIR=/tmp/pa-srv021 && mkdir -p -m 700 "$XDG_RUNTIME_DIR"
        printf "output HEADLESS-1 resolution 1600x1000 position 0 0\ndefault_border none\nfor_window [app_id=\".*\"] fullscreen enable\n" >/tmp/sway.conf
        WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 sway --unsupported-gpu -c /tmp/sway.conf >/tmp/sway.log 2>&1 &
        for _ in $(seq 50); do [ -S "$XDG_RUNTIME_DIR/wayland-1" ] && break; sleep 0.2; done
        export WAYLAND_DISPLAY=wayland-1 GDK_BACKEND=wayland
        flutter pub get >/dev/null
        nice flutter test integration_test/server_setup_live_test.dart -d linux --reporter expanded
    ' 2>&1 | tee "$out/app.log"
rc=${PIPESTATUS[0]}
docker logs "$srv" >"$out/server.log" 2>&1
exit "$rc"
