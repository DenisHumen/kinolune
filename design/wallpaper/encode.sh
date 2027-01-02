#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Turns rendered frames into a film: finish.py | ffmpeg.
# encode.sh PYTHON FRAMES RAYS LOOK SIZE KIND OUT [FIRST:END]     KIND: preview, av1, hevc, vp9
# FFMPEG may name another command, for example one that runs in a container.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
py=$1 frames=$2 rays=$3 look=$4 size=$5 kind=$6 out=$7 range=${8:-0:720}
bits=10; [ "$kind" = preview ] && bits=8
# Everything is BT.709 in limited range and says so: a wrong guess lifts the black.
colour=(-color_primaries bt709 -color_trc bt709 -colorspace bt709 -color_range tv)
to="scale=out_color_matrix=bt709:out_range=tv:flags=accurate_rnd+full_chroma_int"
case $kind in
  preview) codec=(-vf "$to,format=yuv420p" -c:v libx264 -preset slow -crf "${CRF:-14}" -tune grain -x264-params aq-mode=3 -movflags +faststart) ;;
  av1) codec=(-vf "$to,format=yuv420p10le" -c:v libsvtav1 -preset 4 -crf "${CRF:-24}" -g 240 -svtav1-params "tune=0:lp=${FIT_CORES:-6}") ;;
  hevc) codec=(-vf "$to,format=yuv420p10le" -c:v libx265 -preset slow -crf "${CRF:-18}" -tag:v hvc1 -x265-params "aq-mode=3:pools=${FIT_CORES:-6}:log-level=error" -movflags +faststart) ;;
  vp9) codec=(-vf "$to,format=yuv420p10le" -c:v libvpx-vp9 -profile:v 2 -b:v 0 -crf "${CRF:-24}" -row-mt 1 -cpu-used 2 -threads "${FIT_CORES:-6}") ;;
  *) echo "unknown kind $kind" >&2; exit 2 ;;
esac
"$py" "$here/finish.py" "$frames" --look "$look" --rays "$rays" --rays-step "${RAYS_STEP:-6}" --frames "$range" --bits $bits |
  ${FFMPEG:-ffmpeg} -hide_banner -loglevel error -y -f rawvideo -pix_fmt rgb48le -s "$size" -r 30 -i - \
    -an "${codec[@]}" "${colour[@]}" -f "$([ "$kind" = vp9 ] && echo webm || echo mp4)" "$out"
