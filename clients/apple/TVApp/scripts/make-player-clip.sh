#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# TV-009: the synthetic clip of the player UI tests: 20 s of the FFmpeg
# test pattern (1280x720, MPEG-4 Part 2 — no GPL encoder needed), two audio
# tracks (eng, rus) and two subtitle tracks (eng, rus) in Matroska. Made at
# test time, never committed.
#
#   scripts/make-player-clip.sh [out.mkv]     (default: $TMPDIR/pa-player-clip.mkv)
#   TEST_RUNNER_PA_PLAYER_CLIP=<out.mkv> xcodebuild test … -only-testing:TVAppUITests/PlayerUITests
set -euo pipefail
out="${1:-${TMPDIR:-/tmp}/pa-player-clip.mkv}"
command -v ffmpeg >/dev/null || { echo "make-player-clip.sh: ffmpeg is needed" >&2; exit 1; }
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
srt() {
  local file="$1" a="$2" b="$3" c="$4"
  printf '1\n00:00:01,000 --> 00:00:06,000\n%s\n\n2\n00:00:07,000 --> 00:00:12,000\n%s\n\n3\n00:00:13,000 --> 00:00:19,000\n%s\n' \
    "$a" "$b" "$c" >"$file"
}
srt "$work/en.srt" "First line" "Second line" "Third line"
srt "$work/ru.srt" "Первая строка" "Вторая строка" "Третья строка"
ffmpeg -hide_banner -loglevel error -y \
  -f lavfi -i "testsrc2=size=1280x720:rate=24:duration=20" \
  -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=20" \
  -f lavfi -i "sine=frequency=660:sample_rate=48000:duration=20" \
  -i "$work/en.srt" -i "$work/ru.srt" \
  -map 0:v -map 1:a -map 2:a -map 3:s -map 4:s \
  -c:v mpeg4 -q:v 6 -c:a aac -b:a 64k -c:s srt \
  -metadata:s:a:0 language=eng -metadata:s:a:0 title="Stereo" \
  -metadata:s:a:1 language=rus -metadata:s:a:1 title="Commentary" \
  -metadata:s:s:0 language=eng -metadata:s:s:0 title="English" \
  -metadata:s:s:1 language=rus -metadata:s:s:1 title="Русские" \
  -disposition:a:0 default -disposition:s:0 0 \
  "$out"
echo "$out"
