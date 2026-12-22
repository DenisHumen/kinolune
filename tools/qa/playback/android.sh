#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# The Media3 column of the playback matrix (QA-003) on an emulator or a device:
# pushes the samples, runs PlaybackMatrixTest of clients/android/player, takes the
# results.
#
#   tools/qa/playback/android.sh <media dir> <out.json> [gradle properties…]
#
# Needs the core AAR (tools/bindings/build-aar.sh --debug x86_64), the JNI libraries
# of the app in -PpaTestJniDir (libass inside libmpv.so) and, for DTS and TrueHD,
# -PpaFfmpegExtDir (tools/media3-ffmpeg); see `just android test-device`.
set -euo pipefail

[ $# -ge 2 ] || { sed -n '4,14p' "$0"; exit 2; }
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
media="$(cd "$1" && pwd)"
out="$2"
shift 2
DEVICE_DIR=/data/local/tmp/pa-matrix
APP=dev.projectalpha.player.test
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"; adb shell rm -rf "$DEVICE_DIR"' EXIT

python3 "$ROOT/tools/qa/playback/matrix.py" cases --media "$media" --out "$tmp/cases.json"
adb shell rm -rf "$DEVICE_DIR"
adb shell mkdir -p "$DEVICE_DIR"
adb push "$tmp/cases.json" "$DEVICE_DIR/" >/dev/null
for d in synthetic external; do
    [ ! -d "$media/$d" ] || adb push "$media/$d" "$DEVICE_DIR/" >/dev/null
done
adb shell chmod -R a+rX "$DEVICE_DIR"

# Not connectedDebugAndroidTest: it uninstalls the test and its results with it.
gradle -p "$ROOT/clients/android/player" installDebugAndroidTest "$@" --console=plain
adb logcat -c || true
adb shell "run-as $APP sh -c 'rm -f files/matrix.*'"
# A file that crashes the process is a red cell; the next run goes on after it.
for _ in $(seq 12); do
    adb shell am instrument -w -e class dev.projectalpha.player.PlaybackMatrixTest \
        "$APP/androidx.test.runner.AndroidJUnitRunner" | tee "$tmp/run.txt"
    grep -q 'Process crashed' "$tmp/run.txt" || break
    adb logcat -d -b crash | tail -n 60
    adb logcat -b crash -c || true
done
adb logcat -d -s MATRIX:I || true
# `am instrument` answers 0 for failed tests too.
grep -q '^OK (1 test)' "$tmp/run.txt" || { echo "the player test itself failed" >&2; exit 1; }
adb exec-out run-as "$APP" cat files/matrix.json > "$out"
[ -s "$out" ] || { echo "no results (samples not readable on the device?)" >&2; exit 1; }
