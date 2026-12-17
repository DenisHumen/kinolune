#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# QA-016 live runs on Linux under Wayland (the owner's desktop is GNOME on
# Wayland): one throwaway container (pa-test-live-wl, see Dockerfile here)
# with headless sway, the AT-SPI bus and a release `flutter build linux`
# bundle. The app keeps its own data dir, so a run never touches a real
# library. Commands run inside the live container:
#
#   [LQ_LIBS=<dir>] lq.sh start <bundle> <data dir> [media dir] [WxH]  # sway + the app;
#                                           # media is mounted read-only at /srv/media
#   lq.sh app [args...]                     # (re)start only the app
#   lq.sh stop
#   lq.sh shot <file.png>                   # grim screenshot
#   lq.sh tree [TEXT] | act TEXT [N] | wait TEXT [S] | focus TEXT [N]
#   lq.sh set FIELD VALUE [N]               # fill a text field
#   lq.sh key <key>...                      # wtype keys: F11, ctrl+q, Escape…
#   lq.sh type <text>                       # type into the focused field
#   lq.sh click X Y [button]                # pointer click: left, right, middle, extra, side
#   lq.sh move X Y | scroll DY [DX]         # hover; wheel notches at the pointer
#   lq.sh sh <command>                      # any command in the desktop env
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
image=pa-test-live-wl:1
name=pa-test-live-lq
envs='export XDG_RUNTIME_DIR=/tmp/lq WAYLAND_DISPLAY=wayland-1 GDK_BACKEND=wayland DBUS_SESSION_BUS_ADDRESS=unix:path=/tmp/lq/bus SWAYSOCK=/tmp/lq/sway.sock LANG=ru_RU.UTF-8 LC_ALL=ru_RU.UTF-8 XDG_DATA_HOME=$LQ_DATA/data XDG_CONFIG_HOME=$LQ_DATA/config XDG_CACHE_HOME=$LQ_DATA/cache HOME=$LQ_DATA/home'
inside() { docker exec -i "$name" bash -c "$envs; $1"; }

cmd="${1:-}"; shift || true
case "$cmd" in
start)
    bundle="$(realpath "${1:?bundle}")"; data="$(realpath -m "${2:?data dir}")"; size="${4:-1280x800}"
    media=(); [ -n "${3:-}" ] && media=(-v "$(realpath "$3"):/srv/media:ro")
    mkdir -p "$data"/{data,config,cache,home}
    if ! docker image inspect "$image" >/dev/null 2>&1; then
        docker build -q -t "$image" -f "$here/Dockerfile" "$here" >/dev/null
    fi
    docker rm -f "$name" >/dev/null 2>&1 || true
    docker run -d --name "$name" -u "$(id -u):$(id -g)" -e LQ_DATA="$data" -e LQ_BUNDLE="$bundle" -e LQ_LIBS="${LQ_LIBS:-}" -e LQ_SYSTEM_MPV="${LQ_SYSTEM_MPV:-}" -e LQ_ENV="${LQ_ENV:-}" \
        -v "$HOME:$HOME" "${media[@]}" ${LQ_DOCKER_ARGS:-} -v "$here:/lq:ro" --cpus 8 --shm-size 1g "$image" sleep infinity >/dev/null
    inside "mkdir -p -m 700 /tmp/lq
        dbus-daemon --session --address=\$DBUS_SESSION_BUS_ADDRESS --fork --nopidfile
        /usr/libexec/at-spi-bus-launcher --launch-immediately >/tmp/lq/atspi.log 2>&1 &
        pulseaudio --start --exit-idle-time=-1 >/dev/null 2>&1 || true
        printf 'output HEADLESS-1 resolution $size position 0 0\ndefault_border none\nfor_window [app_id=\".*\"] fullscreen enable\nseat seat0 fallback true\n' >/tmp/lq/sway.conf
        WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 setsid sway --unsupported-gpu -c /tmp/lq/sway.conf >/tmp/lq/sway.log 2>&1 &
        for _ in \$(seq 50); do [ -S /tmp/lq/wayland-1 ] && break; sleep 0.2; done
        # The headless seat has no input devices. A virtual keyboard that
        # lives as long as the desktop gives the seat a keyboard, so GTK
        # listens to it; a one-shot device of wtype alone comes and goes
        # before the app binds it.
        setsid wtype -k F24 -s 86400000 -k F24 >/dev/null 2>&1 &
        setsid python3 /lq/lq_pointer.py /tmp/lq/pointer ${size%x*} ${size#*x} >/tmp/lq/pointer.log 2>&1 &"
    "$0" app
    ;;
app)
    # LQ_LIBS: our libmpv + FFmpeg (native_libs.sh cache, lib/), as the
    # release ships them; without it the app takes the system libmpv and
    # cannot probe files (FFmpeg 7-9 only). LQ_SYSTEM_MPV=1 keeps the
    # system libmpv and gives our FFmpeg to the file analysis only.
    # LQ_DOCKER_ARGS (start): more docker run arguments, e.g. hide the
    # unversioned libmpv.so of libmpv-dev, which media_kit's Dart side
    # opens first (a second libmpv in the process, BUG-172).
    # LQ_ENV: more VAR=value for the app, e.g. LD_PRELOAD of the system
    # libmpv for a release bundle (BUG-172).
    inside "pkill -f \"\$LQ_BUNDLE/kinolune\" || true; sleep 0.5
        if [ -n \"\$LQ_LIBS\" ]; then export PA_FFMPEG_LIB_DIR=\$LQ_LIBS; fi
        if [ -n \"\$LQ_LIBS\" ] && [ -z \"\$LQ_SYSTEM_MPV\" ]; then export LD_LIBRARY_PATH=\$LQ_LIBS; fi
        if [ -n \"\$LQ_ENV\" ]; then export \$LQ_ENV; fi
        cd \$HOME && setsid \"\$LQ_BUNDLE/kinolune\" $* >>\$LQ_DATA/app.log 2>&1 &"
    sleep 6
    ;;
stop) docker rm -f "$name" >/dev/null ;;
shot) inside "grim /tmp/lq/shot.png" && docker cp "$name:/tmp/lq/shot.png" "${1:?file}" >/dev/null ;;
tree|act|wait|focus|set) inside "python3 /lq/lq_atspi.py $cmd $(printf '%q ' "$@")" ;;
key)
    for k in "$@"; do
        mods=(); key="$k"
        while [[ "$key" == *+* ]]; do mods+=(-M "${key%%+*}"); key="${key#*+}"; done
        rel=(); for ((i=${#mods[@]}-1; i>=0; i-=2)); do rel+=(-m "${mods[i]}"); done
        inside "wtype ${mods[*]:-} -k $key ${rel[*]:-}"
    done ;;
type) inside "wtype -- $(printf '%q' "$1")" ;;
click)
    x="${1:?x}"; y="${2:?y}"; b="${3:-left}"
    # lq_pointer.py holds the virtual pointer of the desktop.
    inside "printf 'move %d %d\nclick %s\n' $x $y $b >/tmp/lq/pointer" ;;
move) inside "printf 'move %d %d\n' ${1:?x} ${2:?y} >/tmp/lq/pointer" ;;
scroll) inside "printf 'scroll %d %d\n' ${1:?dy} ${2:-0} >/tmp/lq/pointer" ;;
sh) inside "$*" ;;
*) sed -n '2,20p' "$0"; exit 64 ;;
esac
