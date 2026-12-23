#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# DOC-014: takes the Apple TV screenshots of the README on a booted
# simulator and puts them, 1280 px wide, into docs/screenshots/readme.
# The player shows a still of the film (no film is downloaded).
# Usage: scripts/readme-shots.sh <simulator UDID> [xcodebuild options...]
# Needs ffmpeg and a filled MPVLGPL/Frameworks.
set -eu

udid=${1:?usage: readme-shots.sh <simulator UDID> [xcodebuild options...]}
shift
app=$(cd "$(dirname "$0")/.." && pwd)
repo=$(cd "$app/../../.." && pwd)
films=$repo/clients/flutter/app/assets/demo-films
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# As long as the film, so that the time line shows its real length.
ffmpeg -v error -loop 1 -framerate 1 -i "$films/sintel-backdrop.jpg" \
  -f lavfi -i anullsrc=r=48000:cl=stereo -t 888 \
  -vf scale=1920:1080:force_original_aspect_ratio=increase,crop=1920:1080,format=yuv420p \
  -c:v h264_videotoolbox -b:v 2M -c:a aac -b:a 32k -metadata:s:a:0 language=eng "$work/sintel.mkv"

TEST_RUNNER_TV_README_DIR="$work/shots" TEST_RUNNER_TV_DEMO_FILMS="$films" \
TEST_RUNNER_PA_PLAYER_CLIP="$work/sintel.mkv" \
  xcodebuild test -project "$app/TVApp.xcodeproj" -scheme TVApp \
  -destination "id=$udid" -only-testing:TVAppUITests/ReadmeShotsUITests "$@"

for shot in "$work"/shots/*.png; do
  sips --resampleWidth 1280 "$shot" --out "$repo/docs/screenshots/readme/$(basename "$shot")" >/dev/null
done
