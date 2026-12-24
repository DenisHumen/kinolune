#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# SYNC-023 live check: a real Kinolune server and two real Linux apps under
# headless sway, each app in a Docker network of its own. Only the server is
# in both networks, so the apps never see each other: marks and the live
# position travel through the server. The apps run
# integration_test/server_sync_live_test.dart as `player` and `viewer`.
#
#   tools/qa/sync023_live.sh <alpha-media binary> <new or empty out dir>
#
# Needs an image with sway, grim and the GTK build packages
# (PA_SYNC023_IMAGE, pa-test-live-wl:1). Only the throwaway containers and
# networks of this run are created and removed.
set -euo pipefail

bin="$(realpath "${1:?alpha-media binary}")"
out="$(realpath -m "${2:?out dir}")"
repo="$(cd "$(dirname "$0")/../.." && pwd)"
app="$repo/clients/flutter/app"
work="$(mktemp -d)"
image="${PA_SYNC023_IMAGE:-pa-test-live-wl:1}"
password="a long home password for the test"
name=pa-test-sync023

cleanup() {
    docker rm -f "$name-server" "$name-player" "$name-viewer" >/dev/null 2>&1 || true
    docker network rm "$name-player" "$name-viewer" >/dev/null 2>&1 || true
    rm -rf "${work:?}"
}
trap cleanup EXIT
mkdir -p "$out"
[ -z "$(ls -A "$out")" ] || { echo "sync023: $out is not empty" >&2; exit 2; }

dir="$work/media/Movies/Dune (2021)"
mkdir -p "$dir" "$work/data"
head -c 300000 /dev/urandom >"$dir/Dune.2021.1080p.mkv"
printf '<?xml version="1.0" encoding="UTF-8"?>\n<movie>\n  <title>Dune</title>\n  <uniqueid type="tmdb" default="true">438631</uniqueid>\n</movie>\n' >"$dir/Dune.2021.1080p.nfo"
printf '[[libraries]]\nname = "Movies"\npath = "/media/Movies"\n' >"$work/data/config.toml"

run=(-u "$(id -u):$(id -g)" -e HOME="$HOME" -v "$HOME:$HOME" -w "$app" --entrypoint bash)
docker run --rm --name "$name-player" "${run[@]}" \
    -e CARGO_BUILD_JOBS="${JOBS:-6}" -e CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$repo/target}" "$image" -c '
        export PATH=$HOME/opt/flutter/bin:$HOME/.cargo/bin:$PATH
        nice flutter build linux --debug -t integration_test/server_sync_live_test.dart
    '
bundle="$app/build/linux/x64/debug/bundle"

docker network create "$name-player" >/dev/null
docker network create "$name-viewer" >/dev/null
docker run -d --name "$name-server" --network "$name-player" --hostname kinolune-nas \
    -u "$(id -u):$(id -g)" -v "$bin:/usr/local/bin/alpha-media:ro" \
    -v "$work/media:/media:ro" -v "$work/data:/data" -e HOME=/data \
    -e ALPHA_MEDIA_DATA_DIR=/data -e ALPHA_MEDIA_METADATA=off \
    -e ALPHA_MEDIA_CONFIG=/data/config.toml \
    --entrypoint /usr/local/bin/alpha-media "$image" >/dev/null
docker network connect "$name-viewer" "$name-server"
ip_in() { docker inspect -f "{{(index .NetworkSettings.Networks \"$1\").IPAddress}}" "$name-server"; }
for _ in $(seq 60); do [ -s "$work/data/setup-code.txt" ] && break; sleep 0.5; done
code="$(tr -d '[:space:]' <"$work/data/setup-code.txt")"
curl -sk --fail -o /dev/null -H 'Content-Type: application/json' \
    --data "{\"name\":\"Owner\",\"password\":\"$password\",\"setup_code\":\"$code\"}" \
    "https://$(ip_in "$name-player"):8487/api/v1/auth/setup"

for role in player viewer; do
    mkdir -p "$work/$role"
    docker run -d --name "$name-$role" --network "$name-$role" "${run[@]}" -v "$work:$work" \
        -e LANG=ru_RU.UTF-8 -e LC_ALL=ru_RU.UTF-8 \
        -e PA_SYNC023_ROLE="$role" -e PA_SYNC023_PASSWORD="$password" \
        -e PA_SYNC023_SERVER="https://$(ip_in "$name-$role"):8487" -e PA_SYNC023_OUT="$out" \
        -e XDG_DATA_HOME="$work/$role/data" -e XDG_CONFIG_HOME="$work/$role/config" \
        -e XDG_CACHE_HOME="$work/$role/cache" -e BUNDLE="$bundle" "$image" -c '
            export XDG_RUNTIME_DIR=/tmp/run && mkdir -p -m 700 "$XDG_RUNTIME_DIR"
            printf "output HEADLESS-1 resolution 1280x800 position 0 0\ndefault_border none\nfor_window [app_id=\".*\"] fullscreen enable\n" >/tmp/sway.conf
            WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 sway --unsupported-gpu -c /tmp/sway.conf >/tmp/sway.log 2>&1 &
            for _ in $(seq 50); do [ -S "$XDG_RUNTIME_DIR/wayland-1" ] && break; sleep 0.2; done
            export WAYLAND_DISPLAY=wayland-1 GDK_BACKEND=wayland
            for exe in "$BUNDLE"/*; do [ -f "$exe" ] && [ -x "$exe" ] && exec "$exe"; done
        ' >/dev/null
done

for _ in $(seq 480); do
    [ -f "$out/player.result" ] && [ -f "$out/viewer.result" ] && break
    [ "$(docker ps -q --filter "name=$name-player" --filter "name=$name-viewer" | wc -l)" = 2 ] || break
    sleep 1
done
for c in server player viewer; do docker logs "$name-$c" >"$out/$c.log" 2>&1; done
grep -hE '^.*SYNC023 ' "$out/player.log" "$out/viewer.log" || true
for role in player viewer; do
    echo "$role: $(cat "$out/$role.result" 2>/dev/null || echo 'no result')"
done
[ "$(cat "$out/player.result" "$out/viewer.result" 2>/dev/null)" = passedpassed ]
