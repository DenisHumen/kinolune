#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# UI-059: what Orca sees on Linux under Wayland. Starts a throwaway
# container with headless sway and the AT-SPI bus, runs a Linux build and
# dumps its AT-SPI tree with atspi_dump.py (exit 1 when siblings are out
# of screen order), plus a screenshot.
#
#   tools/qa/atspi/run.sh repro <out dir>          # the minimal example
#   tools/qa/atspi/run.sh app <bundle dir> <out>   # the app's first run
#
# `repro` builds repro_main.dart in a fresh `flutter create` project.
# `app` runs <bundle dir>/kinolune (a release `flutter build linux`) with
# empty settings, so it opens on the first onboarding step, in English.
# Flutter comes from $HOME/opt/flutter (mounted). Builds the image
# pa-test-ui059-atspi:1 from atspi.Dockerfile when it is missing; only the
# container of this run is created and removed.
set -euo pipefail

mode="${1:?repro|app}"
here="$(cd "$(dirname "$0")" && pwd)"
image=pa-test-ui059-atspi:1
name=pa-test-ui059-atspi-run
work="$(mktemp -d)"
cleanup() { docker rm -f "$name" >/dev/null 2>&1 || true; rm -rf "$work"; }
trap cleanup EXIT

case "$mode" in
repro)
    out="$(realpath -m "${2:?out dir}")"
    bin=repro
    wait_for="2 Appears"
    checks=(--before "3 Last" "4 Button")
    ;;
app)
    bundle="$(realpath "${2:?bundle dir}")"
    out="$(realpath -m "${3:?out dir}")"
    bin=kinolune
    wait_for="Transfer settings"
    checks=(--before "Transfer settings" "Language")
    ;;
*) echo "usage: $0 repro <out> | app <bundle> <out>" >&2; exit 64 ;;
esac
mkdir -p "$out"
chmod a+rwx "$work"

if ! docker image inspect "$image" >/dev/null 2>&1; then
    docker build -q -t "$image" -f "$here/atspi.Dockerfile" "$here" >/dev/null
fi

if [ "$mode" = repro ]; then
    cp "$here/repro_main.dart" "$work/main.dart"
    docker run --rm --name "$name" -u "$(id -u):$(id -g)" -e HOME="$HOME" \
        -v "$HOME:$HOME" -v "$work:$work" -w "$work" --cpus 16 "$image" bash -c '
        export PATH=$HOME/opt/flutter/bin:$PATH
        flutter create --platforms=linux --project-name repro repro >/dev/null
        cp main.dart repro/lib/main.dart && rm -rf repro/test
        cd repro && nice flutter build linux --release >build.log 2>&1 || { tail -40 build.log; exit 1; }
    '
    bundle="$work/repro/build/linux/x64/release/bundle"
fi

set +e
docker run --rm --name "$name" -u "$(id -u):$(id -g)" -e HOME="$HOME" \
    -v "$HOME:$HOME" -v "$work:$work" -v "$bundle:/bundle:ro" -v "$here:/atspi:ro" \
    -v "$out:/out" -e LANG=en_US.UTF-8 -e LC_ALL=en_US.UTF-8 \
    -e XDG_DATA_HOME="$work/data" -e XDG_CONFIG_HOME="$work/config" \
    -e XDG_CACHE_HOME="$work/cache" -e PA_BIN="$bin" -e PA_WAIT="$wait_for" \
    "$image" dbus-run-session -- bash -c '
        export XDG_RUNTIME_DIR=/tmp/pa-ui059 && mkdir -p -m 700 "$XDG_RUNTIME_DIR"
        /usr/libexec/at-spi-bus-launcher --launch-immediately >/tmp/atspi.log 2>&1 &
        printf "output HEADLESS-1 resolution 1280x800 position 0 0\ndefault_border none\nfor_window [app_id=\".*\"] fullscreen enable\n" >/tmp/sway.conf
        WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 sway --unsupported-gpu -c /tmp/sway.conf >/tmp/sway.log 2>&1 &
        for _ in $(seq 50); do [ -S "$XDG_RUNTIME_DIR/wayland-1" ] && break; sleep 0.2; done
        export WAYLAND_DISPLAY=wayland-1 GDK_BACKEND=wayland
        "/bundle/$PA_BIN" >/out/app.log 2>&1 &
        sleep 8  # the bridge does not answer while the app starts
        python3 /atspi/atspi_dump.py --app "$PA_BIN" --wait-for "$PA_WAIT" "$@" >/out/tree.txt 2>&1
        rc=$?
        sleep 1; grim /out/screen.png || true
        exit $rc
    ' _ "${checks[@]}"
rc=$?
cat "$out/tree.txt"
exit "$rc"
