#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Format, analyze and test Flutter projects one after another (flutter.yml,
# job check; CI-023). A failure does not stop the next project.
#
#   tools/ci/flutter-check.sh clients/flutter/packages/pa_haptics design/flutter/pa_design …
#
#   tools/ci/flutter-check.sh --list     every project there is
#
# APP_DIR: the app; its tests run in the app-tests shards of both flavors.
# TEST_CONCURRENCY: test files at the same time.
set -uo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
APP_DIR="${APP_DIR:-clients/flutter/app}"

# media_kit_video is upstream code kept as is (a local override with one Linux
# fix, BUG-001): not ours to reformat or lint.
if [ "${1:-}" = --list ]; then
    cd "$root" && find clients/flutter design/flutter -name pubspec.yaml \
        -not -path '*/.*' -not -path '*/build/*' -not -path '*/example/*' \
        -not -path '*/packages/media_kit_video/*' -printf '%h\n' | sort
    exit
fi

tests() {
    local project="$1" rc=0
    if [ "$project" = "$APP_DIR" ]; then
        echo "app tests: see the app-tests jobs"
    elif [ ! -d test ]; then
        echo "::warning::$project has no test/ directory"
    elif grep -Eq '^\s*flutter_test:' pubspec.yaml; then
        # Known flaky test files (tools/ci/quarantine.txt) get one retry.
        mkdir -p build
        python3 "$root/tools/ci/quarantine.py" flutter \
            --suite "flutter:$project" --report build/test-report.json -- \
            flutter test --concurrency="${TEST_CONCURRENCY:-4}" --file-reporter "json:build/test-report.json"
    elif grep -rq 'RustLib.init' test; then
        # `dart test` runs all files in one process. With the core in two
        # isolates at a time Dart now and then stops handing native
        # messages to one of them, and the test waits forever (BUG-433).
        # The tests open the core where the build hook leaves it by default. Since
        # native_toolchain_rust 1.1 CARGO_TARGET_DIR (warm-target.sh) sends it
        # elsewhere, and they took the core of an earlier check (BUG-910).
        for f in test/*_test.dart; do env -u CARGO_TARGET_DIR dart test "$f" || rc=1; done
        return "$rc"
    else
        dart test
    fi
}

# Generated files (*.g.dart, *.freezed.dart) are checked by their own
# generators' freshness checks, not by the formatter.
format() {
    find . -name '*.dart' -not -path './.dart_tool/*' -not -path './build/*' \
        -not -name '*.g.dart' -not -name '*.freezed.dart' -print0 |
        xargs -0 -r dart format --output=none --set-exit-if-changed
}

failed=()
step() { # step PROJECT NAME COMMAND…
    local project="$1" name="$2"
    shift 2
    echo "::group::$project: $name"
    "$@"
    local rc=$?
    echo "::endgroup::"
    if [ "$rc" -ne 0 ]; then
        echo "::error title=$project::$name failed"
        failed+=("$project: $name")
    fi
    return "$rc"
}

for project in "$@"; do
    cd "$root/$project" || { failed+=("$project: no such folder"); continue; }
    step "$project" "flutter pub get" flutter pub get || continue
    step "$project" "dart format" format
    step "$project" "flutter analyze" flutter analyze
    step "$project" "tests" tests "$project"
done

if [ ${#failed[@]} -gt 0 ]; then
    printf 'FAILED %s\n' "${failed[@]}"
    exit 1
fi
