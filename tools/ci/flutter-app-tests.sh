#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Tests of the app in one flavor (pr.yml). APP_MODE: full, or some with the
# test files in APP_FILES. TEST_CONCURRENCY: test files at the same time.
set -euo pipefail
flavor="$1"
root="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$root/clients/flutter/app"
export CARGO_KINOLUNE_FLAVOR="$flavor"

mkdir -p build
only=()
if [ "$APP_MODE" = some ]; then
  printf '%s\n' "$APP_FILES" > build/impacted-tests.txt
  only=(--files build/impacted-tests.txt)
fi
mapfile -t files < <(python3 "$root/tools/ci/flutter_shard.py" list --dir . --shards 1 --index 1 "${only[@]}")
echo "${#files[@]} test files ($APP_MODE, $flavor)"
# Without file arguments flutter test would run the whole suite.
[ "${#files[@]}" -gt 0 ] || exit 0
flutter pub get
# Known flaky test files (tools/ci/quarantine.txt) get one retry.
python3 "$root/tools/ci/quarantine.py" flutter \
  --suite flutter:clients/flutter/app --report build/test-report.json -- \
  flutter test --concurrency="${TEST_CONCURRENCY:-4}" \
  --dart-define=KINOLUNE_FLAVOR="$flavor" \
  --file-reporter "json:build/test-report.json" \
  "${files[@]}"
