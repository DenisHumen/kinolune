#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# The video drivers of a server image load where our FFmpeg loads them
# (SRV-009): with its own C library and its lib/ first, as the service user.
# Needs no video card, so it says nothing about the speed or the picture.
#
#   packaging/server/test/video-drivers-check.sh <image ref> [driver …]
#
# Drivers: names in /usr/lib/dri without _drv_video.so; by default iHD (Intel)
# on x86_64, none elsewhere.
set -euo pipefail
export MSYS_NO_PATHCONV=1 # Git Bash on Windows

image=${1:?usage: video-drivers-check.sh <image> [driver …]}
shift
docker run --rm --network none --entrypoint /bin/sh "$image" -c '
set -eu
home=/usr/lib/kinolune-server
export LD_LIBRARY_PATH=$home/lib
fail() { echo "video-drivers-check: $*" >&2; exit 1; }
[ $# -gt 0 ] || [ "$(uname -m)" != x86_64 ] || set -- iHD
"$home/ffmpeg" -hide_banner -encoders 2>/dev/null | grep -q h264_vaapi || fail "this FFmpeg has no VA-API"
for d in "$@"; do
    so=/usr/lib/dri/${d}_drv_video.so
    [ -r "$so" ] || fail "no $so"
    grep -q __vaDriverInit "$so" || fail "$so is no VA driver"
    # Prints every library it takes; a missing one or a missing symbol fails.
    out=$("$home/lib/ld-musl.so.1" --list "$so" 2>&1) || fail "$d does not load: $out"
    case $out in *"rror relocating"*) fail "$d does not load: $out" ;; esac
    echo "ok: $d loads into our FFmpeg"
done
[ -s /usr/share/licenses/kinolune-video-drivers/video-drivers.txt ] || fail "no licence texts"
' check "$@"
