#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# SRV-026 live: the whole way of a beginner. A clean Ubuntu with Docker runs
# the documented line (packaging/server/test/docker-install-smoke.sh), a
# browser on another device goes through the wizard, then the real Linux app
# on an empty profile finds the server by itself over mDNS, signs in with
# the account made in the browser and shows the library
# (integration_test/server_web_link_live_test.dart under headless sway).
# Nothing leaves the Docker networks of this run; the titles are made up.
#
#   tools/qa/srv026_live.sh <server image> <out dir>
#
# Needs the image of tools/qa/srv021_live.sh (PA_APP_IMAGE, default
# pa-test-e2e-runner-wl:1) and Flutter in $HOME/opt/flutter.
set -euo pipefail

image=${1:?server image}
out=$(realpath -m "${2:?out dir}")
repo=$(realpath "$(dirname "$0")/../..")
app_image=${PA_APP_IMAGE:-pa-test-e2e-runner-wl:1}
name=kn-srv026
work=$(mktemp -d)
cleanup() {
    docker rm -fv "$name-home" "$name-browser" "$name-app" >/dev/null 2>&1 || true
    docker network rm "$name" >/dev/null 2>&1 || true
    rm -rf "$work"
}
trap cleanup EXIT
mkdir -p "$out" "$work/app"

KEEP=1 "$repo/packaging/server/test/docker-install-smoke.sh" "$image" "" "$name" | tee "$out/install.log"
url=$(sed -n 's/^KEEP: .*\(http:[^,]*\),.*/\1/p' "$out/install.log")
code=$(sed -n 's/^KEEP: .*setup code //p' "$out/install.log")

docker build -q -t kn-web-setup-browser "$repo/tools/qa/web-setup" >/dev/null
docker run --rm --name "$name-browser" --network "$name" --ipc=host -u "$(id -u):$(id -g)" -e HOME=/tmp \
    -v "$repo/tools/qa/web-setup:/t:ro" -v "$out:/out" kn-web-setup-browser \
    python3 -I /t/wizard.py --url "$url" --code "$code" --media /home/anna/Videos --out /out

docker create --name "$name-app" --network "$name" -u "$(id -u):$(id -g)" \
    -e HOME="$HOME" -v "$HOME:$HOME" -v "$work:$work" -w "$repo/clients/flutter/app" --cpus 16 \
    -e LANG=ru_RU.UTF-8 -e LC_ALL=ru_RU.UTF-8 -e PA_SRV026_OUT="$out" \
    -e XDG_DATA_HOME="$work/app/data" -e XDG_CONFIG_HOME="$work/app/config" -e XDG_CACHE_HOME="$work/app/cache" \
    -e CARGO_BUILD_JOBS=16 -e CARGO_TARGET_DIR="${PA_SRV026_TARGET:-$HOME/pa-build/SERVER-app-target}" \
    "$app_image" bash -c '
        export PATH=$HOME/opt/flutter/bin:$HOME/.cargo/bin:$PATH
        export XDG_RUNTIME_DIR=/tmp/pa-srv026 && mkdir -p -m 700 "$XDG_RUNTIME_DIR"
        printf "output HEADLESS-1 resolution 1600x1000 position 0 0\ndefault_border none\nfor_window [app_id=\".*\"] fullscreen enable\n" >/tmp/sway.conf
        WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 sway --unsupported-gpu -c /tmp/sway.conf >/tmp/sway.log 2>&1 &
        for _ in $(seq 50); do [ -S "$XDG_RUNTIME_DIR/wayland-1" ] && break; sleep 0.2; done
        export WAYLAND_DISPLAY=wayland-1 GDK_BACKEND=wayland
        flutter pub get >/dev/null
        nice flutter test integration_test/server_web_link_live_test.dart -d linux --reporter expanded
    ' >/dev/null
# The build needs the internet; the server stays on the closed network.
docker network connect bridge "$name-app"
docker start -a "$name-app" 2>&1 | tee "$out/app.log"
exit "${PIPESTATUS[0]}"
