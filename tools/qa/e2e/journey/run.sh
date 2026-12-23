#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# The main journey of the app, end to end (QA-004): onboarding, a WebDAV
# server, scan, a film's page, the player with a fake engine, «Продолжить».
#
#   tools/qa/e2e/journey/run.sh linux|emulator-5554 [flutter test arguments…]
#
# Needs Docker with compose, ffmpeg and Flutter; on Linux without a screen
# start it under `xvfb-run -a`. The profile is a new empty one.
set -euo pipefail

device="${1:?usage: run.sh linux|<android emulator id> [flutter test arguments]}"
shift
here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
# Throwaway credentials of the throwaway container.
export PA_E2E_WEBDAV_USER=kinolune PA_E2E_WEBDAV_PASS=journey-test PA_E2E_WEBDAV_DATA="$work/media"
compose=(docker compose -p pa-e2e-journey -f "$here/docker-compose.yml")
cleanup() {
    status=$?
    if [ "$status" != 0 ]; then
        echo "The server's files and log:"
        find "$work/media" -ls || true
        curl -sS -u "$PA_E2E_WEBDAV_USER:$PA_E2E_WEBDAV_PASS" -X PROPFIND -H "Depth: 1" \
            "http://127.0.0.1:18090/Films/Big%20Buck%20Bunny%20(2008)/" || true
        echo
        "${compose[@]}" logs --no-color --tail 80 || true
    fi
    "${compose[@]}" down -v --remove-orphans >/dev/null 2>&1 || true
    rm -rf "$work"
}
trap cleanup EXIT

film="$work/media/Films/Big Buck Bunny (2008)/Big Buck Bunny (2008) 1080p.mp4"
mkdir -p "$(dirname "$film")"
ffmpeg -v error -f lavfi -i testsrc2=s=320x180:r=24 -f lavfi -i sine=440 -t 5 \
    -c:v mpeg4 -c:a aac -movflags +faststart "$film"
chmod -R a+rX "$work"

"${compose[@]}" up -d --quiet-pull
for _ in $(seq 60); do
    curl -s -o /dev/null http://127.0.0.1:18090/ && break
    sleep 1
done
curl -fsS -o /dev/null -u "$PA_E2E_WEBDAV_USER:$PA_E2E_WEBDAV_PASS" http://127.0.0.1:18090/Films/

host=127.0.0.1
if [ "$device" = linux ]; then
    # The app's folders; HOME stays: cargo and pub live there.
    export XDG_DATA_HOME="$work/data" XDG_CONFIG_HOME="$work/config" XDG_CACHE_HOME="$work/cache" \
        XDG_STATE_HOME="$work/state"
else
    host=10.0.2.2
fi
cd "$here/../../../../clients/flutter/app"
flutter test integration_test/journey_test.dart -d "$device" \
    --dart-define=PA_E2E_WEBDAV_URL="http://$host:18090/Films" \
    --dart-define=PA_E2E_WEBDAV_USER="$PA_E2E_WEBDAV_USER" \
    --dart-define=PA_E2E_WEBDAV_PASS="$PA_E2E_WEBDAV_PASS" "$@"
