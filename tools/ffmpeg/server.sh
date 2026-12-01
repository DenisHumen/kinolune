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
# openh264 (BSD-2-Clause), libva and libdrm (MIT), zlib. The server image
# (packaging/server/Dockerfile) builds it on the same Alpine as its runtime
# and copies those shared libraries next to it. The licence gate is the same
# as for the client build: the configured tree and the binary must say
# "LGPL version 2.1 or later" and carry no GPL/nonfree/v3 option.
#
# Writes <out-dir>/ffmpeg, <out-dir>/ffprobe, <out-dir>/BUILDINFO.txt and the
# licence texts in <out-dir>/licenses/.
#
# Environment: PA_FF_JOBS (parallel jobs), PA_FF_CACHE, PA_FF_WORK as in
# build.sh.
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
make -C "$bdir" -j "$(jobs)" ffmpeg ffprobe >&2 || die "ffmpeg build failed"
install -m 0755 "$bdir/ffmpeg" "$bdir/ffprobe" "$out/"
strip "$out/ffmpeg" "$out/ffprobe" 2>/dev/null || true

# The programs link the libraries statically: check the binary itself.
for prog in ffmpeg ffprobe; do
    LC_ALL=C grep -aqF "license: LGPL version 2.1 or later" "$out/$prog" \
        || die "$prog does not embed the LGPL licence string"
    if LC_ALL=C grep -aEq 'license: (GPL|LGPL version 3|nonfree)' "$out/$prog"; then
        die "$prog embeds a non-LGPLv2.1 licence string"
    fi
done
"$out/ffmpeg" -hide_banner -L 2>/dev/null | grep -q 'GNU Lesser General Public' \
    || die "ffmpeg -L does not report the LGPL"

cp "$src/COPYING.LGPLv2.1" "$out/licenses/ffmpeg-COPYING.LGPLv2.1"
cp "$src/LICENSE.md" "$out/licenses/ffmpeg-LICENSE.md"
{
    echo "Kinolune server FFmpeg (tools/ffmpeg/server.sh, SRV-008)"
    echo "ffmpeg $FFMPEG_VERSION ($FFMPEG_LICENSE) sha256=$FFMPEG_SHA256"
    echo "license: $(grep -F '#define FFMPEG_LICENSE' "$bdir/config.h" | cut -d'"' -f2)"
    echo "system libraries (dynamic): dav1d (BSD-2-Clause), openh264 (BSD-2-Clause), libva and libdrm (MIT), zlib (Zlib)"
    echo "configure: $(grep -F '#define FFMPEG_CONFIGURATION' "$bdir/config.h" | cut -d'"' -f2-)"
    echo "source: https://github.com/DenisHumen/kinolune/tree/main/tools/ffmpeg"
} > "$out/BUILDINFO.txt"
log "wrote $out/ffmpeg and $out/ffprobe"
