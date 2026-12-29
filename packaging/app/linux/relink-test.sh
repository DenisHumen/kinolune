#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Follows THIRD-PARTY-README.md of a release (PKG-016, LGPL-2.1 section 6):
# rebuilds FFmpeg from the published sources without network, puts it into the
# published AppImage and plays a file with it.
#
#   relink-test.sh <kinolune-<v>-third-party.tar> <kinolune-<v>-x86_64.AppImage>
#
# Takes 10-30 minutes. Needs Docker, x86_64.
# Env: PA_RELINK_PREFIX  prefix of the containers, the image and the volume
#                        (default pa-test-pkg016); PA_RELINK_JOBS (default 4).
set -euo pipefail

{ [ $# -eq 2 ] && [ -f "$1" ] && [ -f "$2" ]; } || { sed -n '4,13p' "$0" >&2; exit 2; }
third="$(realpath "$1")"
app="$(realpath "$2")"
prefix="${PA_RELINK_PREFIX:-pa-test-pkg016}"
jobs="${PA_RELINK_JOBS:-4}"
base=ubuntu:24.04
vol="$prefix-work"
cleanup() {
    docker rm -f "$prefix-run" >/dev/null 2>&1 || true
    docker volume rm "$vol" >/dev/null 2>&1 || true
}
trap cleanup EXIT
docker volume create "$vol" >/dev/null

echo "== step 1: sources from the release"
docker run --rm -i -v "$vol:/w" -v "$third:/third.tar:ro" "$base" bash -euo pipefail -s <<'INNER'
apt-get -qq update && apt-get -qq install -y xz-utils >/dev/null
cd /w && tar -xf /third.tar --strip-components=1
tar -xJf kinolune-*-libmpv-sources.tar.xz
mv project_alpha-libmpv-sources-* src
# The list names itself, with the hash it had while still empty (pack_sources).
(cd src/upstream && grep -v ' SHA256SUMS$' SHA256SUMS | sha256sum -c --quiet -) && echo "ok: the sources match SHA256SUMS"
INNER

echo "== step 2: compiler"
docker run --rm -v "$vol:/w:ro" "$base" tar -c -C /w/src/tools/mpv/docker . | docker build -q -t "$prefix-builder" -

echo "== step 3: build without network"
# A mark in the build shows later whose library the app plays with.
docker run --rm --network none --cpus "$jobs" -v "$vol:/w" -w /w/src -e HOME=/tmp -e PA_FF_CACHE=/w/src/upstream \
    -e PA_FF_JOBS="$jobs" -e PA_FF_EXTRA_FLAGS=--extra-version=relinked \
    "$prefix-builder" nice -n 10 tools/ffmpeg/build.sh linux-x86_64

echo "== steps 4-6: into the AppImage, play a file"
docker run --rm -i --name "$prefix-run" -v "$vol:/w" -v "$app:/in.AppImage:ro" "$base" bash -euo pipefail -s <<'INNER'
fail() { echo "FAIL: $*" >&2; [ ! -f /tmp/app.log ] || tail -n 40 /tmp/app.log >&2; exit 1; }
export DEBIAN_FRONTEND=noninteractive
apt-get -qq update
# What a desktop has, and the ffmpeg of Ubuntu to make a sample (its libraries
# have other names, libavcodec.so.60).
apt-get -qq install -y --no-install-recommends libgtk-3-0t64 libasound2t64 libsecret-1-0 libva2 libva-drm2 libdrm2 libegl1 \
    libgles2 libepoxy0 libpulse0 libwayland-egl1 libfontconfig1 libegl-mesa0 libgl1-mesa-dri xvfb procps ffmpeg >/dev/null
# H.264 and AAC: libavcodec has to decode, not only to pass frames on.
ffmpeg -nostdin -v error -f lavfi -i testsrc2=size=320x180:rate=25 -f lavfi -i sine=440 -t 60 -pix_fmt yuv420p -c:v libx264 -c:a aac /tmp/sample.mkv
cd /tmp && cp /in.AppImage k.AppImage && chmod +x k.AppImage && ./k.AppImage --appimage-extract >/dev/null </dev/null
app=/tmp/squashfs-root/usr/lib/kinolune
! grep -qa extra-version=relinked "$app"/lib/libavcodec.so.* || fail "the published library already has the mark"
n=0
for lib in "$app"/lib/libav*.so.* "$app"/lib/libsw*.so.*; do
    new="/w/src/tools/ffmpeg/out/linux-x86_64/lib/$(basename "$lib")"
    if [ -e "$new" ]; then cp -L "$new" "$lib"; n=$((n + 1)); fi
done
codec="$(echo "$app"/lib/libavcodec.so.*)"
grep -qa extra-version=relinked "$codec" || fail "$codec was not replaced"
echo "ok: $n libraries replaced"

export DISPLAY=:99
Xvfb :99 -screen 0 1280x800x24 >/dev/null 2>&1 &
sleep 2
KINOLUNE_SMOKE_PLAY=/tmp/sample.mkv ./squashfs-root/AppRun >/tmp/app.log 2>&1 </dev/null &
sleep 30
pid="$(pgrep -x kinolune)" || fail "kinolune exited"
grep -q 'KINOLUNE_SMOKE_PLAY open' /tmp/app.log || fail "the player did not open"
grep -q 'width: 320, height: 180' /tmp/app.log || fail "no 320x180 video: nothing decoded"
grep "$codec" "/proc/$pid/maps" >/tmp/maps || fail "the app has not loaded $codec"
[ -z "$(grep libavcodec "/proc/$pid/maps" | grep -v "$app/lib/")" ] || fail "another libavcodec is loaded"
echo "ok: the app plays H.264 with the rebuilt $(basename "$codec")"
INNER
echo "== relink test passed"
