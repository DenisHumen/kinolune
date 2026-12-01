#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# PLAY-APL-004: the sample video of the runner and its integration test:
# 12 s, 640x360, 25 fps, MPEG-4 Part 2 and AAC in Matroska (encoders of a
# stock FFmpeg). Test data only, never shipped; not in git.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
out="$here/../assets/media/sample.mkv"
ffmpeg -hide_banner -loglevel error -y \
  -f lavfi -i "testsrc2=size=640x360:rate=25" -f lavfi -i "sine=frequency=440:sample_rate=48000" \
  -t 12 -c:v mpeg4 -q:v 5 -c:a aac -b:a 96k "$out"
echo "$out"
