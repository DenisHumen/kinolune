#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# The release AppImage on Arch Linux (PKG-002), in a clean container: Arch has
# the newest libraries of all systems we support, so it is the first to break.
#
#   arch-appimage.sh <kinolune-<version>-x86_64.AppImage>
#
# Installs what the install guide asks for (GTK 3, PulseAudio client, Mesa),
# checks that every library of the bundle resolves and that the app still runs
# and has its window 20 s after the start under Xvfb. A container has no FUSE, so the AppImage
# unpacks itself (--appimage-extract-and-run).
#
# Env: PA_ARCH_IMAGE  image (default archlinux:base-devel; Arch has no arm64
#                     image, so x86_64 only);
#      PA_ARCH_CONTAINER  container name (default pa-test-pkg002-arch).
set -euo pipefail

[ $# -eq 1 ] && [ -f "$1" ] || { sed -n '4,17p' "$0" >&2; exit 2; }
file="$(realpath "$1")"
image="${PA_ARCH_IMAGE:-archlinux:base-devel}"
name="${PA_ARCH_CONTAINER:-pa-test-pkg002-arch}"

exec docker run --rm -i --name "$name" -v "$file:/in/kinolune.AppImage:ro" "$image" bash -euo pipefail -s <<'INNER'
fail() { echo "FAIL: $*" >&2; exit 1; }
# Arch is rolling: refresh and upgrade together, partial upgrades break it.
pacman -Syu --noconfirm --noprogressbar --needed \
    gtk3 libsecret libpulse alsa-lib libva libdrm libepoxy wayland mesa libglvnd xorg-server-xvfb xorg-xwininfo >/tmp/pacman.log 2>&1 \
    || { tail -n 30 /tmp/pacman.log >&2; fail "pacman"; }
echo "ok: Arch packages, $(pacman -Q glibc)"

cd /tmp
cp /in/kinolune.AppImage . && chmod +x kinolune.AppImage
./kinolune.AppImage --appimage-extract >/dev/null
app=/tmp/squashfs-root/usr/lib/kinolune
[ -x "$app/kinolune" ] || fail "no kinolune in the AppImage"
missing=$(for f in "$app/kinolune" "$app"/lib/*.so*; do
    case "$f" in */libdartjni.so) continue ;; esac # libjvm, Android only
    LD_LIBRARY_PATH="$app/lib" ldd "$f" 2>/dev/null | grep 'not found' || true
done | sort -u)
[ -z "$missing" ] || fail "unresolved libraries: $missing"
echo "ok: all libraries resolve"

useradd -m viewer
export DISPLAY=:99
Xvfb :99 -screen 0 1280x800x24 >/tmp/xvfb.log 2>&1 &
runuser -u viewer -- env HOME=/home/viewer ./kinolune.AppImage --appimage-extract-and-run >/tmp/kinolune.log 2>&1 &
app_pid=$!
sleep 20
kill -0 "$app_pid" 2>/dev/null || { tail -n 40 /tmp/kinolune.log >&2; fail "kinolune exited within 20 s"; }
# Not only unpacking: the window is there.
xwininfo -root -tree | grep -i '"kinolune"' \
    || { tail -n 40 /tmp/kinolune.log >&2; fail "no Kinolune window after 20 s"; }
echo "ok: kinolune runs on Arch"
INNER
