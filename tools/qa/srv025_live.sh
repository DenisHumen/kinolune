#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# SRV-025 live check: two real Kinolune servers («NAS» and «PC»,
# `alpha-media` release builds) in two containers and the real Linux app
# under headless sway (Wayland) in a third, on one Docker network. Each
# server gets its owner over its API (with its setup code); the app runs
# integration_test/server_family_live_test.dart: both servers as sources,
# one library, «Объединить серверы», the PC stopped and started again
# (on the test's request files). Screenshots go to $out.
#
#   tools/qa/srv025_live.sh <alpha-media binary> <out dir>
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
net=pa-test-srv025-net
image=pa-test-srv021-wl:1
password="a long home password for the test"

cleanup() {
    docker rm -f pa-test-srv025-nas pa-test-srv025-pc pa-test-srv025-app >/dev/null 2>&1 || true
    docker network rm "$net" >/dev/null 2>&1 || true
    [ -n "${watcher:-}" ] && kill "$watcher" 2>/dev/null || true
    rm -rf "$work"
}
trap cleanup EXIT
mkdir -p "$out"
rm -f "$out"/stop-pc "$out"/start-pc "$out"/pc-stopped "$out"/pc-started

# A film with an NFO naming its TMDB id (servers run without providers).
film() { # <server> <folder> <file> <title> [tmdb]
    local dir="$work/$1/media/Movies/$2"
    mkdir -p "$dir"
    head -c 300000 /dev/urandom >"$dir/$3"
    if [ -n "${5:-}" ]; then
        printf '<?xml version="1.0" encoding="UTF-8"?>\n<movie>\n  <title>%s</title>\n  <uniqueid type="tmdb" default="true">%s</uniqueid>\n</movie>\n' \
            "$4" "$5" >"$dir/${3%.*}.nfo"
    fi
}
film nas "Dune (2021)" "Dune.2021.1080p.mkv" Dune 438631
film nas "Arrival (2016)" "Arrival.2016.mkv" Arrival 329865
film pc "Dune 4K" "Dune.2021.2160p.mkv" Dune 438631
film pc "Home" "Birthday.mkv" Birthday
mkdir -p "$work/nas/data" "$work/pc/data" "$work/app"
chmod -R a+rwX "$work"

docker network create "$net" >/dev/null
start_server() { # <name>
    docker run -d --name "pa-test-srv025-$1" --network "$net" --hostname "kinolune-$1" \
        -u "$(id -u):$(id -g)" \
        -v "$bin:/usr/local/bin/alpha-media:ro" -v "$work/$1/media:/media:ro" \
        -v "$work/$1/data:/data" -e ALPHA_MEDIA_DATA_DIR=/data \
        -e ALPHA_MEDIA_METADATA=off -e HOME=/data \
        -e ALPHA_MEDIA_CONFIG=/data/config.toml \
        "$image" /usr/local/bin/alpha-media >/dev/null
}
for s in nas pc; do
    # The movies folder is a library from the start.
    printf '[[libraries]]\nname = "Movies"\npath = "/media/Movies"\n' >"$work/$s/data/config.toml"
    start_server "$s"
done
ip_of() { docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "pa-test-srv025-$1"; }
for s in nas pc; do
    for _ in $(seq 60); do [ -s "$work/$s/data/setup-code.txt" ] && break; sleep 0.5; done
    code="$(tr -d '[:space:]' <"$work/$s/data/setup-code.txt")"
    curl -sk --fail -o /dev/null -H 'Content-Type: application/json' \
        --data "{\"name\":\"Owner\",\"password\":\"$password\",\"setup_code\":\"$code\"}" \
        "https://$(ip_of "$s"):8487/api/v1/auth/setup"
    echo "srv025: $s up with its owner" >&2
done
nas="https://$(ip_of nas):8487"
pc="https://$(ip_of pc):8487"

# Stops and starts the PC when the test asks (same address: the network
# keeps the container's IP when it starts again).
(
    while :; do
        if [ -f "$out/stop-pc" ]; then
            rm -f "$out/stop-pc"
            docker stop -t 10 pa-test-srv025-pc >/dev/null
            touch "$out/pc-stopped"
        fi
        if [ -f "$out/start-pc" ]; then
            rm -f "$out/start-pc"
            docker start pa-test-srv025-pc >/dev/null
            touch "$out/pc-started"
        fi
        sleep 0.5
    done
) &
watcher=$!

set +e
docker run --rm --name pa-test-srv025-app --network "$net" \
    -u "$(id -u):$(id -g)" -e HOME="$HOME" -v "$HOME:$HOME" -w "$app" --cpus 16 \
    -e LANG=ru_RU.UTF-8 -e LC_ALL=ru_RU.UTF-8 \
    -e PA_SRV025_NAS="$nas" -e PA_SRV025_PC="$pc" \
    -e PA_SRV025_PASSWORD="$password" -e PA_SRV025_OUT="$out" \
    -e XDG_DATA_HOME="$work/app/data" -e XDG_CONFIG_HOME="$work/app/config" \
    -e XDG_CACHE_HOME="$work/app/cache" \
    -e CARGO_BUILD_JOBS=16 -e CARGO_TARGET_DIR="${PA_SRV025_TARGET:-$HOME/pa-build/SRV-025-app-target}" \
    "$image" bash -c '
        export PATH=$HOME/opt/flutter/bin:$HOME/.cargo/bin:$PATH
        export XDG_RUNTIME_DIR=/tmp/pa-srv025 && mkdir -p -m 700 "$XDG_RUNTIME_DIR"
        printf "output HEADLESS-1 resolution 1600x1000 position 0 0\ndefault_border none\nfor_window [app_id=\".*\"] fullscreen enable\n" >/tmp/sway.conf
        WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 sway --unsupported-gpu -c /tmp/sway.conf >/tmp/sway.log 2>&1 &
        for _ in $(seq 50); do [ -S "$XDG_RUNTIME_DIR/wayland-1" ] && break; sleep 0.2; done
        export WAYLAND_DISPLAY=wayland-1 GDK_BACKEND=wayland
        flutter pub get >/dev/null
        nice flutter test integration_test/server_family_live_test.dart -d linux --reporter expanded
    ' 2>&1 | tee "$out/app.log"
rc=${PIPESTATUS[0]}
docker logs pa-test-srv025-nas >"$out/server-nas.log" 2>&1
docker logs pa-test-srv025-pc >"$out/server-pc.log" 2>&1
exit "$rc"
