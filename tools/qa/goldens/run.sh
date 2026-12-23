#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Draws golden images of the app where CI compares them: on Linux, with the
# Flutter of CI, from any computer with Docker (docs/dev/testing.md §5).
#
#   tools/qa/goldens/run.sh test/home_golden_test.dart […]          # draw anew
#   tools/qa/goldens/run.sh --check test/home_golden_test.dart […]  # compare
#
# Paths are relative to clients/flutter/app. The working tree goes into the
# container as a copy; only the images come back.
set -euo pipefail
export MSYS_NO_PATHCONV=1

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
update=(--update-goldens)
if [ "${1:-}" = --check ]; then update=(); shift; fi
[ $# -gt 0 ] || { sed -n '4,12p' "$0"; exit 2; }
version="$(sed -n 's/^ *FLUTTER_VERSION: *"\(.*\)"/\1/p' "$root/.github/workflows/flutter.yml" | head -n 1)"

docker build -q -t "kn-goldens:$version" --build-arg "FLUTTER_VERSION=$version" - <"$root/tools/qa/goldens/Dockerfile" >&2

inside='
set -e
tar -x --no-same-owner
{
    node design/scripts/fonts-fetch.mjs
    rustup toolchain install
    cd clients/flutter/app
    flutter pub get
    touch /tmp/start
    flutter test --concurrency=4 "$@"
} >&2
find test -name "*.png" -path "*/goldens/*" -newer /tmp/start | tar -c -T -
'
home=/home/ubuntu
cd "$root"
git ls-files -z -co --exclude-standard -- . ':!docs' ':!design/brand' ':!clients/apple' |
    while IFS= read -r -d '' f; do [ ! -e "$f" ] || printf '%s\0' "$f"; done |
    tar -c --null -T - |
    docker run --rm -i \
        -v "kn-goldens-pub:$home/.pub-cache" -v "kn-goldens-cargo:$home/.cargo/registry" \
        -v "kn-goldens-rustup:$home/.rustup" \
        -v "kn-goldens-core:$home/w/clients/flutter/app/.dart_tool/hooks_runner/shared/pa_core/build" \
        "kn-goldens:$version" bash -c "$inside" goldens "${update[@]}" "$@" |
    tar -x -C clients/flutter/app
