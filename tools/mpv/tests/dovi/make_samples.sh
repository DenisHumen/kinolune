#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Regenerates the Dolby Vision test samples in testdata/ (PLAY-014): a
# synthetic 10-bit HEVC picture (FFmpeg's testsrc2, PQ/BT.2020 flags) with
# RPUs generated from testdata/p5.json and testdata/p81.json. Two shots per
# file with different L1 brightness (max/avg PQ), which libdovi must report
# frame by frame. Only our own synthetic content and metadata: no Dolby
# material, logos or sample files.
#
#   make_samples.sh [outdir]      (default: testdata/)
#
# Needs ffmpeg with libx265 and dovi_tool (MIT, github.com/quietvoid/dovi_tool)
# on PATH. Both are tools for making test data only: nothing of them ships.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
out="${1:-$here/testdata}"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

ffmpeg -hide_banner -loglevel error -y -f lavfi -i testsrc2=size=256x144:rate=24 -frames:v 24 \
    -pix_fmt yuv420p10le -c:v libx265 -preset ultrafast \
    -x265-params "log-level=error:keyint=12:min-keyint=12:repeat-headers=1:aud=1:hrd=0:colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc:range=limited:master-display=G(13250,34500)B(7500,3000)R(34000,16000)WP(15635,16450)L(10000000,1):max-cll=1000,400" \
    -f hevc "$tmp/bl.hevc"
for p in p5 p81; do
    dovi_tool generate -j "$here/testdata/$p.json" -o "$tmp/$p.rpu.bin"
    dovi_tool inject-rpu -i "$tmp/bl.hevc" --rpu-in "$tmp/$p.rpu.bin" -o "$out/$p.hevc"
done
ls -l "$out"/*.hevc
