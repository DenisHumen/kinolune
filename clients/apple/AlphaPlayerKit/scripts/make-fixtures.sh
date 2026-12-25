#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# PLAY-APL-001: media for the PlayerEngine contract suite (CASES needs two
# items of at least 10 s, two audio tracks, one subtitle track that is off,
# an external SRT). Generated, never committed.
#
# Usage: scripts/make-fixtures.sh <out-dir>     (needs ffmpeg)
#   contract-1.mkv  12 s, contract-2.mkv  10 s: H.264 320x240,
#   AAC stereo (eng, default) + AC-3 stereo (rus), SRT (eng, not default)
#   contract-1.mp4, contract-2.mp4 (PLAY-APL-002, AVPlayer): the same
#   picture, AAC (eng, default) + AAC (rus), mov_text (eng, not default),
#   +faststart; the tracks of one type share an alternate group, so
#   AVFoundation lists them as media selection options
#   chapters.mkv    contract-1.mkv with the chapters Opening and Rest (4 s)
#   hevc-hvc1.mp4, hevc-hev1.mp4  the same HEVC under both marks
#   rotated.mp4  contract-1.mp4 marked to be shown turned by 90 degrees;
#   interlaced.mkv, progressive.mkv  6 s of MPEG-2 (BUG-265)
#   external.srt
#   subtitles/      ass.mkv, pgs.mkv, … (needs python3 and DejaVu Sans)

set -euo pipefail

out="${1:?usage: $0 <out-dir>}"
mkdir -p "$out"
command -v ffmpeg >/dev/null || { echo "ffmpeg not found" >&2; exit 1; }

# libx264 if this FFmpeg has it (test media only, never shipped); else the
# built-in MPEG-4 Part 2 encoder.
if ffmpeg -hide_banner -encoders 2>/dev/null | grep -q ' libx264 '; then
  vcodec=(-c:v libx264 -preset veryfast -crf 32 -g 24 -pix_fmt yuv420p)
else
  vcodec=(-c:v mpeg4 -q:v 8 -g 24)
fi

cat >"$out/embedded.srt" <<'EOF'
1
00:00:01,000 --> 00:00:03,000
Embedded subtitle

2
00:00:05,000 --> 00:00:07,000
Second line
EOF

cat >"$out/external.srt" <<'EOF'
1
00:00:00,500 --> 00:00:04,000
External subtitle
EOF

make() {
  local name="$1" seconds="$2"
  ffmpeg -hide_banner -nostdin -loglevel error -y \
    -f lavfi -i "testsrc2=size=320x240:rate=24:duration=$seconds" \
    -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=$seconds" \
    -f lavfi -i "sine=frequency=660:sample_rate=48000:duration=$seconds" \
    -i "$out/embedded.srt" \
    -map 0:v -map 1:a -map 2:a -map 3:s \
    "${vcodec[@]}" \
    -c:a:0 aac -b:a:0 96k -ac:a:0 2 -c:a:1 ac3 -b:a:1 128k -ac:a:1 2 -c:s srt \
    -metadata:s:a:0 language=eng -metadata:s:a:0 title=English \
    -metadata:s:a:1 language=rus -metadata:s:a:1 title=Russian \
    -metadata:s:s:0 language=eng \
    -disposition:a:0 default -disposition:a:1 0 -disposition:s:0 0 \
    -t "$seconds" "$out/$name"
}

make_mp4() {
  local name="$1" seconds="$2"
  ffmpeg -hide_banner -nostdin -loglevel error -y \
    -f lavfi -i "testsrc2=size=320x240:rate=24:duration=$seconds" \
    -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=$seconds" \
    -f lavfi -i "sine=frequency=660:sample_rate=48000:duration=$seconds" \
    -i "$out/embedded.srt" \
    -map 0:v -map 1:a -map 2:a -map 3:s \
    "${vcodec[@]}" \
    -c:a aac -b:a 96k -ac 2 -c:s mov_text \
    -metadata:s:a:0 language=eng -metadata:s:a:0 title=English \
    -metadata:s:a:1 language=rus -metadata:s:a:1 title=Russian \
    -metadata:s:s:0 language=eng \
    -disposition:a:0 default -disposition:a:1 0 -disposition:s:0 0 \
    -movflags +faststart -t "$seconds" "$out/$name"
}

make contract-1.mkv 12
make contract-2.mkv 10
make_mp4 contract-1.mp4 12
make_mp4 contract-2.mp4 10
# PLAY-APL-002: the same HEVC under both marks; AVPlayer shows only hvc1.
hevc=(-c:v libx265 -x265-params log-level=error)
ffmpeg -hide_banner -encoders 2>/dev/null | grep -q libx265 || hevc=(-c:v hevc_videotoolbox -b:v 1M)
for tag in hvc1 hev1; do
  ffmpeg -hide_banner -nostdin -loglevel error -y \
    -f lavfi -i "testsrc2=size=320x240:rate=24:duration=6" \
    -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=6" \
    "${hevc[@]}" -pix_fmt yuv420p -tag:v "$tag" -c:a aac -b:a 96k \
    -movflags +faststart -shortest "$out/hevc-$tag.mp4"
done
# PLAY-APL-014: the same film with two chapters.
printf '%s\n' ';FFMETADATA1' '[CHAPTER]' 'TIMEBASE=1/1000' 'START=0' 'END=4000' 'title=Opening' \
  '[CHAPTER]' 'TIMEBASE=1/1000' 'START=4000' 'END=12000' 'title=Rest' >"$out/chapters.txt"
ffmpeg -hide_banner -nostdin -loglevel error -y -i "$out/contract-1.mkv" -i "$out/chapters.txt" \
  -map 0 -map_chapters 1 -c copy "$out/chapters.mkv"
# BUG-265: a phone film shot upright, and a DVD picture in half-frames.
ffmpeg -hide_banner -nostdin -loglevel error -y -display_rotation 90 \
  -i "$out/contract-1.mp4" -map 0:v -map 0:a:0 -c copy -movflags +faststart "$out/rotated.mp4"
fields=(-vf "tinterlace=interleave_top,fieldorder=tff" -flags +ilme+ildct)
for name in interlaced progressive; do
  [[ $name == interlaced ]] || fields=(-r 25)
  ffmpeg -hide_banner -nostdin -loglevel error -y \
    -f lavfi -i "testsrc2=size=720x576:rate=50:duration=6" \
    "${fields[@]}" -c:v mpeg2video -b:v 4M "$out/$name.mkv"
done
rm -f "$out/embedded.srt" "$out/chapters.txt"

# ASS, PGS and VobSub of the golden frames of PLAY-006 (PLAY-APL-010).
python3 "$(dirname "${BASH_SOURCE[0]}")/../../../../tools/mpv/tests/subtitles/media.py" "$out/subtitles"
ls -l "$out"
