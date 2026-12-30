#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# `makepkg -si` of a Kinolune AUR package in a clean Arch Linux container
# (PKG-004): builds, installs, starts the app under Xvfb, removes it.
#
#   test.sh <dir with PKGBUILD>          e.g. packaging/aur/kinolune-git
#
# Writes .SRCINFO into the folder: the AUR wants it next to the PKGBUILD.
#
# Env: PA_AUR_GIT_DIR   build the -git package from this clone (its HEAD)
#                       instead of GitHub, to test a commit before it is on main;
#      PA_AUR_SRC       a folder or volume for sources and the build (SRCDEST,
#                       BUILDDIR), kept after the run;
#      PA_AUR_CPUS      CPU limit of the container (default: none);
#      PA_ARCH_IMAGE    image (default archlinux:base-devel; x86_64 only);
#      PA_ARCH_CONTAINER container name (default pa-test-pkg004-aur).
set -euo pipefail

[ $# -eq 1 ] && [ -f "$1/PKGBUILD" ] || { sed -n '4,19p' "$0" >&2; exit 2; }
dir="$(cd "$1" && pwd)"
args=(--rm -i --name "${PA_ARCH_CONTAINER:-pa-test-pkg004-aur}" -v "$dir:/pkg")
[ -z "${PA_AUR_GIT_DIR:-}" ] || args+=(-v "$PA_AUR_GIT_DIR:/git:ro")
[ -z "${PA_AUR_SRC:-}" ] || args+=(-v "$PA_AUR_SRC:/build")
[ -z "${PA_AUR_CPUS:-}" ] || args+=(--cpus "$PA_AUR_CPUS" -e "PA_AUR_CPUS=$PA_AUR_CPUS")

exec docker run "${args[@]}" "${PA_ARCH_IMAGE:-archlinux:base-devel}" bash -euo pipefail -s <<'INNER'
fail() { echo "FAIL: $*" >&2; exit 1; }
# Order of versions: pre-releases before the release, .30 after .9.
order() { [ "$(vercmp "$1" "$2")" = -1 ] || fail "pacman does not sort $1 before $2"; }
order 0.1.0alpha.9 0.1.0alpha.30
order 0.1.0alpha.30 0.1.0alpha.30.r5.gabcdef0
order 0.1.0alpha.30.r5.gabcdef0 0.1.0alpha.31
order 0.1.0rc.1 0.1.0
echo "ok: versions sort"

pacman -Syu --noconfirm --noprogressbar --needed git namcap mesa xorg-server-xvfb xorg-xwininfo >/tmp/pacman.log 2>&1 \
    || { tail -n 30 /tmp/pacman.log >&2; fail "pacman"; }
# makepkg refuses root; it calls sudo for pacman.
useradd -m builder
echo 'builder ALL=(ALL) NOPASSWD: ALL' >/etc/sudoers.d/builder
mkdir -p /build && cp /pkg/PKGBUILD /home/builder/ && chown builder /build /home/builder/PKGBUILD
[ -z "${PA_AUR_CPUS:-}" ] || echo "MAKEFLAGS=-j${PA_AUR_CPUS%%.*}" >>/etc/makepkg.conf
if [ -d /git ]; then
    sed -i 's|git+$url.git|git+file:///git|' /home/builder/PKGBUILD
    # The clone belongs to somebody else and may lack the tags of releases.
    git config --system --add safe.directory '*'
fi
env=(SRCDEST=/build BUILDDIR=/build PKGDEST=/build)
[ -z "${PA_AUR_CPUS:-}" ] || env+=("CARGO_BUILD_JOBS=${PA_AUR_CPUS%%.*}")
as_builder() { (cd /home/builder && sudo -u builder env "${env[@]}" "$@"); }
# Errors only: its warnings list every indirect dependency of GTK.
lint() { as_builder namcap "$@" | grep ' E: ' || true; }

lint PKGBUILD
as_builder makepkg -si --noconfirm --noprogressbar || fail "makepkg -si"
name="$(sed -n 's/^pkgname=//p' /pkg/PKGBUILD)"
pacman -Q "$name" || fail "$name is not installed"
lint /build/"$name"-*.pkg.tar.zst

[ "$(cat /opt/kinolune/package-type)" = pacman ] || fail "package-type"
[ "$(readlink -f /usr/bin/kinolune)" = /opt/kinolune/kinolune ] || fail "/usr/bin/kinolune"
for f in /usr/share/applications/app.kinolune.desktop /usr/share/icons/hicolor/scalable/apps/app.kinolune.svg \
    /usr/share/licenses/"$name"/LICENSE /opt/kinolune/lib/libsmb2.so.7; do
    [ -f "$f" ] || fail "no $f"
done
[ ! -e /etc/apt ] && [ ! -e /usr/share/kinolune ] || fail "files of the .deb repository"
missing=$(for f in /opt/kinolune/kinolune /opt/kinolune/lib/*.so*; do
    case "$f" in */libdartjni.so) continue ;; esac # libjvm, Android only
    LD_LIBRARY_PATH=/opt/kinolune/lib ldd "$f" 2>/dev/null | grep 'not found' || true
done | sort -u)
[ -z "$missing" ] || fail "unresolved libraries: $missing"
outside=$(find /opt/kinolune -type f \( -name '*.so*' -o -name kinolune \) -exec sh -c 'readelf -d "$1" | sed -n "s|.*R.*PATH.*\[\(.*\)\]|$1 \1|p"' _ {} \; \
    | grep -vE ' \$ORIGIN(/lib)?$' || true)
[ -z "$outside" ] || fail "libraries looked for outside the package: $outside"
echo "ok: files and libraries"

export DISPLAY=:99
Xvfb :99 -screen 0 1280x800x24 >/tmp/xvfb.log 2>&1 &
sudo -u builder env HOME=/home/builder DISPLAY=:99 kinolune >/tmp/kinolune.log 2>&1 &
app_pid=$!
sleep 20
kill -0 "$app_pid" 2>/dev/null || { tail -n 40 /tmp/kinolune.log >&2; fail "kinolune exited within 20 s"; }
xwininfo -root -tree | grep -i '"kinolune"' || { tail -n 40 /tmp/kinolune.log >&2; fail "no Kinolune window after 20 s"; }
echo "ok: kinolune runs"

pkill -x kinolune || true
pacman -R --noconfirm "$name" >/dev/null
[ ! -e /opt/kinolune ] || fail "files left after removal: $(find /opt/kinolune | head)"
echo "ok: removed cleanly"
[ -d /git ] || as_builder makepkg --printsrcinfo >/pkg/.SRCINFO
INNER
