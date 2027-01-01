#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Keeps the builds of pr.yml on the cache volume of the runner slot: a new
# container would compile every dependency again. Our own crates are compiled
# anew each time, the files of a fresh checkout are newer.
#   warm-target.sh          before the builds
#   warm-target.sh trim     after them: programs and tests go, libraries stay
set -euo pipefail
: "${KR_CACHE:?only on our runner}"
max_gb="${WARM_MAX_GB:-30}"

# Every test is a program of its own with the whole engine inside: 50 GiB after
# one check, and not one of them is used again.
trim() {
  find "$KR_CACHE/pr-target" "$KR_CACHE/pr-hook" -type f -size +4M -perm -u+x \
    ! -name '*.rlib' ! -name '*.rmeta' ! -name '*.so' ! -path '*/build/*' -delete 2>/dev/null || true
  du -sh "$KR_CACHE/pr-target" "$KR_CACHE/pr-hook" 2>/dev/null || true
}
trim # also after a check that was killed
if [ "${1:-}" = trim ]; then exit 0; fi

for d in target hook; do
  dir="$KR_CACHE/pr-$d"
  mkdir -p "$dir"
  used=$(($(du -sk "$dir" | cut -f1) / 1048576))
  if [ "$used" -gt "$max_gb" ]; then
    echo "$dir: $used GiB, dropped"
    rm -rf "${dir:?}"
    mkdir -p "$dir"
  fi
done
echo "CARGO_TARGET_DIR=$KR_CACHE/pr-target" >> "$GITHUB_ENV"

# The build hook of pa_core compiles the core for the tests of these.
for p in app packages/pa_core packages/pa_library packages/pa_player; do
  shared="clients/flutter/$p/.dart_tool/hooks_runner/shared/pa_core"
  mkdir -p "$shared"
  ln -sfn "$KR_CACHE/pr-hook" "$shared/build"
done
