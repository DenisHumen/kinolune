#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Tests of the app in one flavor (pr.yml). APP_MODE: full, or some with the
# test files in APP_FILES. TEST_CONCURRENCY: test files at the same time,
# PART_FILES: files in one run of `flutter test`, PART_LIMIT: its time.
set -euo pipefail
flavor="$1"
PART_FILES="${PART_FILES:-90}" PART_LIMIT="${PART_LIMIT:-20m}"
root="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$root/clients/flutter/app"
export CARGO_KINOLUNE_FLAVOR="$flavor"

mkdir -p build
only=()
if [ "$APP_MODE" = some ]; then
  printf '%s\n' "$APP_FILES" > build/impacted-tests.txt
  only=(--files build/impacted-tests.txt)
fi
list() { python3 "$root/tools/ci/flutter_shard.py" list --dir . --shards "$1" --index "$2" "${only[@]}"; }
count="$(list 1 1 | wc -l)"
echo "$count test files ($APP_MODE, $flavor)"
[ "$count" -gt 0 ] || exit 0
flutter pub get

# In parts: the compiler of `flutter test` only grows, and with the whole suite
# in one go a test was killed for memory on our runner. Then `flutter test`
# waits for it forever, hence the time limit and the second try.
parts=$(((count + PART_FILES - 1) / PART_FILES))
part() { # part INDEX CONCURRENCY
  local files
  mapfile -t files < <(list "$parts" "$1")
  # Without file arguments flutter test would run the whole suite.
  [ "${#files[@]}" -gt 0 ] || return 0
  # Known flaky test files (tools/ci/quarantine.txt) get one retry.
  timeout -k 30 "$PART_LIMIT" python3 "$root/tools/ci/quarantine.py" flutter \
    --suite flutter:clients/flutter/app --report build/test-report.json -- \
    flutter test --concurrency="$2" \
    --dart-define=KINOLUNE_FLAVOR="$flavor" \
    --file-reporter "json:build/test-report.json" \
    "${files[@]}"
}
failed=0
for i in $(seq 1 "$parts"); do
  echo "== part $i of $parts"
  rc=0
  part "$i" "${TEST_CONCURRENCY:-4}" || rc=$?
  if [ "$rc" = 124 ] || [ "$rc" = 137 ]; then
    echo "::warning::part $i of $parts hung, once more with two files at a time"
    pkill -f flutter_tester || true
    rc=0
    part "$i" 2 || rc=$?
  fi
  [ "$rc" = 0 ] || failed=1
done
exit "$failed"
