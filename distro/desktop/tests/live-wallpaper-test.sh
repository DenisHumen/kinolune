#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# DIST-059: the live wallpaper in the real Plasma, without a virtual machine: it loops without a
# seam, rests when nobody sees it, gives the decoder back, goes on from the same picture, and two
# screens have one decoder. An ordinary container, KWin draws into memory. About four minutes.
#
#   live-wallpaper-test.sh --image [DESKTOP_IMAGE]   once: the image of this test from a built Desktop
#   live-wallpaper-test.sh FILMS [OUT]               FILMS: a folder like /usr/share/kinolune-os/live-wallpaper
#                                                    (ID/2160.mp4, 1080.mp4, still.webp); pictures go to OUT
#
# A test film: tests/wallpaper/clip.py. KWin draws without a graphics card through /dev/udmabuf.
# RUN_ARGS="-e SCENE=faults" is the scene of broken films, screens that come and go, a crash of Plasma
# and hundreds of turns; its film of one second is the folder 40-second in FILMS. Others: large, nofilm,
# perf, settings (see the head of each file).
# Env: ENGINE, WALLPAPER_IMAGE (pa-test-wallpaper:base), NAME, RUN_ARGS (more for docker run).
set -euo pipefail
source "$(dirname "$0")/../../scripts/lib.sh"
IMAGE="${WALLPAPER_IMAGE:-pa-test-wallpaper:base}"
if [[ "${1:-}" == --image ]]; then
    log "Building ${IMAGE} from ${2:-localhost/alpha-os-desktop:dev}"
    "${ENGINE}" build -t "${IMAGE}" --build-arg "DESKTOP=${2:-localhost/alpha-os-desktop:dev}" - < "${DISTRO_DIR}/desktop/tests/wallpaper/Containerfile"
    exit
fi
films="$(realpath "${1:?a folder with films required}")"
out="${2:-shots}"
mkdir -p "${out}"
"${ENGINE}" image inspect "${IMAGE}" >/dev/null 2>&1 || die "no ${IMAGE}: run $0 --image DESKTOP_IMAGE first"
# shellcheck disable=SC2086 # RUN_ARGS is a list
"${ENGINE}" run --rm --name "${NAME:-pa-test-wallpaper-$$}" --network none --memory 5g --cpus 6 --shm-size 512m --device /dev/udmabuf \
    -v "${DISTRO_DIR}/desktop:/desktop:ro" -v "${films}:/films:ro" -v "$(realpath "${out}"):/out" \
    -e "OWNER=$(id -u):$(id -g)" ${RUN_ARGS:-} "${IMAGE}" bash /desktop/tests/wallpaper/session.sh || die "the live wallpaper fails"
log "live wallpaper OK"
