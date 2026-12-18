#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# LGPL-2.1+ `ffmpeg` and `ffprobe` programs for the media server (SRV-008).
#
# Usage:
#   server.sh <out-dir>
#
# Builds the pinned FFmpeg (versions.sh) with FF_SERVER_FLAGS (lib/ffmpeg.sh)
# against the system libraries of the build host: dav1d (BSD-2-Clause),
# openh264 (BSD-2-Clause), zimg (WTFPL), libva and libdrm (MIT), zlib. The
# server image (packaging/server/Dockerfile) builds it on the same Alpine as
# its runtime and copies those shared libraries next to it. The licence gate is the same
# as for the client build: the configured tree and the binary must say
# "LGPL version 2.1 or later" and carry no GPL/nonfree/v3 option.
#
# Writes <out-dir>/ffmpeg, <out-dir>/ffprobe, the FFmpeg libraries and the
# system libraries they need (except the C library) in <out-dir>/lib,
# BUILDINFO.txt and the licence texts in <out-dir>/licenses/. The server
# runs the programs with LD_LIBRARY_PATH=<out-dir>/lib.
#
# Environment: PA_FF_JOBS (parallel jobs), PA_FF_CACHE, PA_FF_WORK as in
# build.sh. PA_FF_EXTRA_FLAGS adds configure options (Kinolune OS passes
# --disable-libopenh264). PA_FF_SYSTEM_LIBS=1 leaves the system libraries out
# of <out-dir>/lib: Kinolune OS installs them as packages of the image (DIST-019),
# so the VA-API drivers of the image load into the same libva.
set -euo pipefail

PA_FF_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
: "${PA_FF_CACHE:=$PA_FF_ROOT/.cache}"
: "${PA_FF_WORK:=$PA_FF_ROOT/build}"
export PA_FF_ROOT PA_FF_CACHE

# shellcheck source=versions.sh
. "$PA_FF_ROOT/versions.sh"
# shellcheck source=lib/common.sh
. "$PA_FF_ROOT/lib/common.sh"
# shellcheck source=lib/ffmpeg.sh
. "$PA_FF_ROOT/lib/ffmpeg.sh"

[ $# -eq 1 ] || { sed -n '4,20p' "$0"; exit 2; }
out="$1"
src_parent="$PA_FF_WORK/server-src"
bdir="$PA_FF_WORK/server"

src="$(unpack ffmpeg "$src_parent")"
rm -rf "$bdir"; mkdir -p "$bdir" "$out/licenses"

# shellcheck disable=SC2206 # intentional word splitting of flag lists
flags=($FF_LICENSE_FLAGS $FF_SERVER_FLAGS ${PA_FF_EXTRA_FLAGS:-})
assert_lgpl_flags "${flags[@]}"

log "configure: ffmpeg $FFMPEG_VERSION programs for the server"
(
    cd "$bdir"
    "$src/configure" --prefix="$bdir/install" --pkg-config=pkg-config "${flags[@]}"
) >&2 || { tail -n 60 "$bdir/ffbuild/config.log" >&2 || true; die "ffmpeg configure failed"; }

"$PA_FF_ROOT/check-license.sh" --config "$bdir" || die "licence check failed on configured tree"

log "make: ffmpeg, ffprobe"
make -C "$bdir" -j "$(jobs)" >&2 || die "ffmpeg build failed"
make -C "$bdir" install >&2 || die "ffmpeg install failed"
"$PA_FF_ROOT/check-license.sh" --artifact "$bdir/install/lib" || die "licence check failed on the libraries"
mkdir -p "$out/lib"
install -m 0755 "$bdir/install/bin/ffmpeg" "$bdir/install/bin/ffprobe" "$out/"
# Libraries under their soname (what the dynamic loader looks for).
for f in "$bdir"/install/lib/lib*.so.*; do
    [ -L "$f" ] && continue
    soname="$(basename "$f" | sed -E 's/(\.so\.[0-9]+).*/\1/')"
    install -m 0755 "$f" "$out/lib/$soname"
done
strip "$out/ffmpeg" "$out/ffprobe" "$out"/lib/*.so.* 2>/dev/null || true
# System libraries the build links (dav1d, openh264, zimg, libva, libdrm, zlib and
# the C++ runtime of openh264); not the C library itself.
[ "${PA_FF_SYSTEM_LIBS:-0}" = 1 ] || for lib in $(LD_LIBRARY_PATH="$out/lib" ldd "$out/ffmpeg" "$out/ffprobe" "$out"/lib/*.so.* 2>/dev/null \
             | awk '/=>/ && $3 ~ /^\// {print $3}' | sort -u); do
    case "$(basename "$lib")" in
        ld-*|libc.so*|libc.musl*|libm.so*|libpthread*|libdl*|librt*) continue ;;
    esac
    [ -e "$out/lib/$(basename "$lib")" ] || cp -L "$lib" "$out/lib/"
done
"$out/ffmpeg" -hide_banner -version >/dev/null 2>&1 \
    || LD_LIBRARY_PATH="$out/lib" "$out/ffmpeg" -hide_banner -version >/dev/null \
    || die "ffmpeg does not start"
# Read the whole output first: `grep -q` stops reading at the first match,
# ffmpeg then dies of SIGPIPE and `pipefail` fails the check.
license=$(LD_LIBRARY_PATH="$out/lib" "$out/ffmpeg" -hide_banner -L 2>/dev/null || true)
case $license in
    *'GNU Lesser General Public'*) ;;
    *) die "ffmpeg -L does not report the LGPL" ;;
esac

cp "$src/COPYING.LGPLv2.1" "$out/licenses/ffmpeg-COPYING.LGPLv2.1"
cp "$src/LICENSE.md" "$out/licenses/ffmpeg-LICENSE.md"
cp "$PA_FF_ROOT/server-notices.txt" "$out/licenses/NOTICES.txt"
{
    echo "Kinolune server FFmpeg (tools/ffmpeg/server.sh, SRV-008)"
    echo "ffmpeg $FFMPEG_VERSION ($FFMPEG_LICENSE) sha256=$FFMPEG_SHA256"
    echo "license: $(grep -F '#define FFMPEG_LICENSE' "$bdir/config.h" | cut -d'"' -f2)"
    if [ "${PA_FF_SYSTEM_LIBS:-0}" = 1 ]; then
        echo "system libraries: from the packages of the system (not in lib/)"
    else
        echo "system libraries (in lib/): dav1d (BSD-2-Clause), openh264 (BSD-2-Clause), zimg (WTFPL), libva and libdrm (MIT), zlib (Zlib), libstdc++/libgcc_s (GPL-3.0 with the GCC Runtime Library Exception)"
    fi
    echo "configure: $(grep -F '#define FFMPEG_CONFIGURATION' "$bdir/config.h" | cut -d'"' -f2-)"
    echo "source: https://github.com/DenisHumen/kinolune/tree/main/tools/ffmpeg"
} > "$out/BUILDINFO.txt"
log "wrote $out/ffmpeg and $out/ffprobe"
