#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# UI-076: the cold start alone, several runs, with an empty library or with
# made-up films and music (Windows: tool/start_bench.ps1; scenarios of a running app:
# tool/perf_bench.sh). From clients/flutter/app:
#
#   tool/start_bench.sh linux [--films N] [--tracks N] [--runs N] [--bin PATH]
#   ANDROID_SERIAL=emulator-5600 tool/start_bench.sh android [--runs N] [--no-build]
#
# Prints for every run the first frame and Home in ms from the process
# start and the load of the computer before it, then the median and the
# best, then the steps of the median run (docs/dev/app-start.md).
#
# linux:   a release bundle (built when --bin is not given) with a profile
#          of its own in build/start; without a display on Xvfb, where the
#          drawing is done by the processor.
# android: EMULATOR ONLY; a profile APK with the probe. The library is the
#          one the app on the emulator has.
set -euo pipefail

cd "$(dirname "$0")/.."
target="${1:?usage: start_bench.sh linux|android [options]}"
shift
films=0 tracks=0 runs=7 bin="" build=true
while [ $# -gt 0 ]; do
  case "$1" in
    --films) films="$2"; shift ;;
    --tracks) tracks="$2"; shift ;;
    --runs) runs="$2"; shift ;;
    --bin) bin="$2"; shift ;;
    --no-build) build=false ;;
    *) echo "unknown option $1" >&2; exit 64 ;;
  esac
  shift
done
out="$PWD/build/start"
mkdir -p "$out"
rm -f "$out"/run-*.txt
flavor="${CARGO_KINOLUNE_FLAVOR:-store}"

# run <n> <load>: the lines of the probe in run-<n>.txt, one line about it
report() {
  local f="$out/run-$1.txt" first home
  first="$(sed -n 's/^first_frame_ms=//p' "$f")"
  home="$(sed -n 's/^home_ms=//p' "$f")"
  if [ -z "$home" ]; then echo "run $1: no answer"; rm -f "$f"; return; fi
  echo "run $1: first frame $first ms, home $home ms, load $2"
}

case "$target" in
  linux)
    if [ -z "${DISPLAY:-}" ] && [ -z "${WAYLAND_DISPLAY:-}" ]; then
      for n in $(seq 90 140); do [ -e "/tmp/.X11-unix/X$n" ] || break; done
      Xvfb ":$n" -screen 0 1920x1080x24 -nolisten tcp >/dev/null 2>&1 &
      xvfb=$!
      trap 'kill "$xvfb" 2>/dev/null || true' EXIT
      for _ in $(seq 1 50); do [ -e "/tmp/.X11-unix/X$n" ] && break; sleep 0.2; done
      export DISPLAY=":$n"
    fi
    profile="$out/films-$films"
    [ "$tracks" -eq 0 ] || profile="$profile-tracks-$tracks"
    data="$profile/data"
    appdir="$data/app.kinolune"
    mkdir -p "$appdir"
    if [ "$((films + tracks))" -gt 0 ] && [ ! -f "$appdir/.scanned" ]; then
      echo "== scanning $films made-up films, $tracks tracks"
      flutter drive --profile -d linux --driver test_driver/perf_driver.dart \
        --target integration_test/perf_test.dart \
        --dart-define=KINOLUNE_PERF_CORE=true --dart-define=KINOLUNE_PERF_ONLY=seed_only \
        --dart-define=KINOLUNE_PERF_FILMS="$films" --dart-define=KINOLUNE_PERF_TRACKS="$tracks" \
        --dart-define=KINOLUNE_PERF_CORE_DIR="$appdir" >"$out/seed.log" 2>&1 || {
        tail -40 "$out/seed.log"; exit 1; }
    fi
    # Home, not the first-run steps.
    [ -f "$appdir/preferences.json" ] || echo '{"onboarding_done":"true"}' >"$appdir/preferences.json"
    if [ -z "$bin" ]; then
      flutter build linux --release --dart-define=KINOLUNE_FLAVOR="$flavor" >"$out/build.log" 2>&1 || {
        tail -40 "$out/build.log"; exit 1; }
      bin=build/linux/x64/release/bundle/kinolune
    fi
    for i in $(seq 1 "$runs"); do
      load="$(cut -d' ' -f1 /proc/loadavg)"
      XDG_DATA_HOME="$data" XDG_CACHE_HOME="$profile/cache" \
        XDG_CONFIG_HOME="$profile/config" KINOLUNE_STARTUP_PROBE=exit \
        timeout 60 "$bin" 2>"$out/stderr-$i.txt" \
        | sed -n 's/^.*KINOLUNE_START //p' >"$out/run-$i.txt" || true
      report "$i" "$load"
    done
    ;;
  android)
    serial="${ANDROID_SERIAL:?set ANDROID_SERIAL to an emulator}"
    A() { adb -s "$serial" "$@"; }
    case "$serial" in emulator-*) ;; *) echo "refusing: $serial is not an emulator" >&2; exit 1 ;; esac
    [ "$(A shell getprop ro.kernel.qemu | tr -d '\r')" = 1 ] || {
      echo "refusing: $serial does not report ro.kernel.qemu=1" >&2; exit 1; }
    if $build; then
      flutter build apk --profile --target-platform android-x64 \
        --dart-define=KINOLUNE_FLAVOR="$flavor" \
        --dart-define=KINOLUNE_STARTUP_PROBE=1 >"$out/build.log" 2>&1 || {
        tail -40 "$out/build.log"; exit 1; }
      A install -r build/app/outputs/flutter-apk/app-profile.apk >/dev/null
    fi
    pkg=app.kinolune
    activity="$(A shell cmd package resolve-activity --brief "$pkg" | tr -d '\r' | tail -1)"
    for i in $(seq 1 "$runs"); do
      A shell am force-stop "$pkg"
      A logcat -c
      load="$(A shell cut -d' ' -f1 /proc/loadavg | tr -d '\r')"
      A shell am start -W -n "$activity" >/dev/null
      for _ in $(seq 1 60); do
        A logcat -d -s flutter:I | tr -d '\r' | sed -n 's/^.*KINOLUNE_START //p' >"$out/run-$i.txt"
        grep -q 'step services.rest' "$out/run-$i.txt" && break
        sleep 0.5
      done
      report "$i" "$load"
    done
    A shell am force-stop "$pkg"
    ;;
  *) echo "unknown target $target" >&2; exit 64 ;;
esac

ordered="$(grep -H '^home_ms=' "$out"/run-*.txt | sed 's/^\(.*\):home_ms=/\1 /' | sort -k2 -n)"
[ -n "$ordered" ] || { echo "no run answered" >&2; exit 1; }
count="$(wc -l <<<"$ordered")"
median="$(sed -n "$(((count + 1) / 2))p" <<<"$ordered")"
echo "median home ${median##* } ms, best $(head -1 <<<"$ordered" | sed 's/.* //') ms ($count runs)"
cat "${median% *}"
