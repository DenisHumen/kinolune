#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# CI-006: the instrumented tests of clients/android (the Media3 player and the
# Keystore secrets) on the connected emulator, then a check that nothing was
# skipped without a reason (android_results.py).
#
#   tools/ci/android-instrumented.sh <inputs> <jni libs> <media3-ffmpeg>
#
# <inputs>: `gen` from tools/bindings/build-aar.sh (PA_TESTING=1) and `fixtures`
# from clients/android/player/tools/make-fixtures.sh. With several devices
# attached ANDROID_SERIAL names the one to test on. `softwareGpu`: the emulator
# draws on the CPU and shows the window late, so SubtitleSyncTest compares the
# subtitles with a frame number in the same window, not with the video (BUG-359).
# On a GitHub runner the emulator is stopped at the end (stop-emulator.sh).
set -euo pipefail

[ $# -eq 3 ] || { sed -n '4,15p' "$0"; exit 2; }
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
inputs="$(cd "$1" && pwd)"
jni="$(cd "$2" && pwd)"
ext="$(cd "$3" && pwd)"

if [ -z "${ANDROID_SERIAL:-}" ]; then
  # Gradle would install the tests on every attached device.
  count=$(adb devices | awk 'NR > 1 && $2 == "device"' | wc -l)
  [ "$count" -eq 1 ] || { echo "$count devices attached: set ANDROID_SERIAL" >&2; exit 1; }
fi

trap '"$ROOT/tools/ci/stop-emulator.sh"' EXIT
failed=0
gradle -p "$ROOT/clients/android/player" connectedDebugAndroidTest --console=plain \
  -PpaGenDir="$inputs/gen" -PpaFixturesDir="$inputs/fixtures" \
  -PpaTestJniDir="$jni" -PpaFfmpegExtDir="$ext" \
  -Pandroid.testInstrumentationRunnerArguments.softwareGpu=1 || failed=1
gradle -p "$ROOT/clients/android/secrets" connectedDebugAndroidTest --console=plain \
  -PpaGenDir="$inputs/gen" || failed=1
for module in player secrets; do
  python3 "$ROOT/tools/ci/android_results.py" \
    "$ROOT/clients/android/$module/build/outputs/androidTest-results" || failed=1
done
exit "$failed"
