#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Pictures of the desktop of Kinolune OS in the real Plasma, without a virtual machine (DSN-078).
# An ordinary container with the packages of Desktop: KWin draws into memory, plasmashell runs as a
# person, the look, the applets and the layout come from this tree, so a change is on a picture in
# about twenty seconds and no image is built.
#
#   panel-shots.sh --image [DESKTOP_IMAGE]     once: the image of this test from a built Desktop
#   panel-shots.sh --build                     after a change in distro/desktop/panel (C++), ~1 min
#   panel-shots.sh [options] [STEP...]         pictures into --out; without steps one picture "desktop"
#
#   --size 1920x1080   real pixels of the screen      --scale 1       100 %, 1.5, 3 ...
#   --theme dark       dark, light, breeze            --lang ru       ru, uk, en
#   --blur on          on, off (off is a computer without 3D)
#   --services on      on: sound, network, battery, Bluetooth are pretended; off: none of them;
#                      home: a computer at home, with a server two people watch from, brightness,
#                      programs in the tray, two keyboard layouts and no battery
#   --without ID,...   without these applets of ours, to see what the layout puts there; also
#                      "module" (our C++ part), "glass" (our effect of KWin), "qml" (our QML module),
#                      "qml:org/kde/plasma/private/volume" (a module of Plasma), "kicker" (short for its module with the programs)
#   --glass auto       auto, clear, matte, solid      --view panel    the view to begin with
#   --pace 1           0.1: the motion ten times slower, for "film"
#   --layout FILE      another layout script           --out DIR       default: shots
#   --env NAME=VALUE   for KWin and Plasma, e.g. QT_LOGGING_RULES
#   --as-built         the look of the image itself and not of this tree (image-test.sh)
#   --steps FILE       steps from a file, one per line --keep          leave it running (docker exec)
#   --time "2027-01-02 20:47"                          what the clock shows
#   --home DIR         a home that stays, for what survives a restart
#
# Steps (tests/panel/steps.py has them all):
#   "window org.mozilla.firefox max"  "window app.kinolune 96,72,1120x736 /tree/x.png"
#   "badge org.mozilla.firefox count=3"  "player NAME title=Sintel length=888 at=400"  "drag 900,-36 1000,-36"
#   "state title=Sintel part=0.4 minutes=8 picture=/tree/x.jpg"  "state ready"  "state empty"  "state child"
#   "click 30,-30"  "move -60,-30"  "wheel 900,-30 1"  "key Meta+a"  "type text"  "fill любой текст"  "press Kickoff"  "press @kwrite Discard"
#   "max systemsettings"  "place systemsettings 200,80,1000x900"  a window that is open
#   "view islands"  "glass matte"  "wall KinoluneCrescent"  "film NAME SECONDS"  "cost NAME SECONDS [go]"  "pixel X,Y"
#   "quick Meta 400,-300 5"  time from a key to the first change at that place, five times
#   "names"  "script FILE.js"  "sleep 2"  "shot NAME [panel|X,Y,WxH]"  "run COMMAND"
# A coordinate is logical; a negative one counts from the right or the lower side.
# KWin draws without a graphics card through /dev/udmabuf (the module udmabuf of the kernel).
# Env: ENGINE, PANEL_IMAGE (pa-test-panel:base), NAME (of the container).
set -euo pipefail
source "$(dirname "$0")/../../scripts/lib.sh"
PANEL_IMAGE="${PANEL_IMAGE:-pa-test-panel:base}"
CPUS="${CPUS:-$(($(nproc) < 6 ? $(nproc) : 6))}" # docker refuses more than there are
NAME="${NAME:-pa-test-dsn-panel-$$}"
HERE="${DISTRO_DIR}/desktop/tests/panel"

if [[ "${1:-}" == --image ]]; then
    log "Building ${PANEL_IMAGE} from ${2:-localhost/alpha-os-desktop:dev}"
    "${ENGINE}" build -t "${PANEL_IMAGE}" --target shots --build-arg "DESKTOP=${2:-localhost/alpha-os-desktop:dev}" - < "${HERE}/Containerfile"
    "${ENGINE}" build -t "${PANEL_IMAGE%:*}:build" --target compiler --build-arg "DESKTOP=${2:-localhost/alpha-os-desktop:dev}" - < "${HERE}/Containerfile"
    exit
fi
BUILT="${DISTRO_DIR}/.work/panel"
if [[ "${1:-}" == --build ]]; then
    mkdir -p "${BUILT}/build" "${BUILT}/out"
    "${ENGINE}" run --rm --name "${NAME}-build" --network none --memory 8g --cpus "${CPUS}" -u "$(id -u):$(id -g)" \
        -v "${DISTRO_DIR}/desktop/panel:/src:ro" -v "${BUILT}:/b" "${PANEL_IMAGE%:*}:build" bash -euc '
            cmake -S /src -B /b/build -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/usr > /b/cmake.log || { cat /b/cmake.log; exit 1; }
            cmake --build /b/build
            ctest --test-dir /b/build --output-on-failure
            rm -rf /b/out/* && DESTDIR=/b/out cmake --install /b/build --strip > /dev/null'
    exit
fi
[[ -d "${BUILT}/out/usr" || " $* " == *" --as-built "* ]] || echo "no C++ part: the panel is drawn without glass ($0 --build)" >&2

size=1920x1080 scale=1 theme=dark lang=ru blur=on services=on without="" layout="" out=shots keep=0 time="" home="" glass=auto view=panel pace=1 tree=1 more=() steps=()
while (($#)); do
    case "$1" in
        --size) size="$2"; shift ;;
        --scale) scale="$2"; shift ;;
        --theme) theme="$2"; shift ;;
        --lang) lang="$2"; shift ;;
        --blur) blur="$2"; shift ;;
        --services) services="$2"; shift ;;
        --without) without="$2"; shift ;;
        --layout) layout="$(realpath "$2")"; shift ;;
        --out) out="$2"; shift ;;
        --time) time="$2"; shift ;;
        --home) home="$2"; shift ;;
        --glass) glass="$2"; shift ;;
        --view) view="$2"; shift ;;
        --env) more+=(-e "$2"); shift ;;
        --pace) pace="$2"; shift ;;
        --steps) while IFS= read -r line; do case "${line}" in ''|'#'*) ;; *) steps+=("${line}") ;; esac; done < "$2"; shift ;;
        --keep) keep=1 ;;
        --as-built) tree=0 ;;
        -*) die "unknown option $1" ;;
        *) steps+=("$1") ;;
    esac
    shift
done
[[ "${theme}" =~ ^(dark|light|breeze)$ ]] || die "--theme dark, light or breeze"
((${#steps[@]})) || steps=("shot desktop")
mkdir -p "${out}"
"${ENGINE}" image inspect "${PANEL_IMAGE}" >/dev/null 2>&1 || die "no ${PANEL_IMAGE}: run $0 --image DESKTOP_IMAGE first"

args=(--rm --name "${NAME}" --network none --memory 4g --cpus "${CPUS}" --shm-size 512m --device /dev/udmabuf
    -v "$(cd "${DISTRO_DIR}/.." && pwd):/tree:ro" -v "$(realpath "${out}"):/out"
    -e "SIZE=${size}" -e "SCALE=${scale}" -e "LOOK=${theme}" -e "LANGUAGE_OF=${lang}" -e "BLUR=${blur}"
    -e "SERVICES=${services}" -e "WITHOUT=${without}" -e "CLOCK=${time}" -e "KEEP=${keep}" -e "GLASS=${glass}" -e "VIEW=${view}" -e "TREE=${tree}" -e "KINOLUNE_PANEL_PACE=${pace}" -e "OWNER=$(id -u):$(id -g)")
args+=("${more[@]}")
[[ -z "${layout}" ]] || args+=(-v "${layout}:/layout.js:ro")
[[ -z "${home}" ]] || { mkdir -p "${home}"; args+=(-v "$(realpath "${home}"):/home/viewer"); }
"${ENGINE}" run "${args[@]}" "${PANEL_IMAGE}" bash /tree/distro/desktop/tests/panel/session.sh "${steps[@]}"
