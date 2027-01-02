#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Run the tests a change can break (tools/dev/affected.py), not the whole
# suite. Meant for the edit-test loop on the build machine; see
# docs/dev/agent-test-loop.md.
#
#   tools/dev/test-affected.sh            # affected Rust crates + Flutter test files, store flavor
#   tools/dev/test-affected.sh --list     # only print what would run
#   tools/dev/test-affected.sh --full     # once before "ready": whole Flutter app suite in
#                                         #   both flavors at the same time, plus format,
#                                         #   analyze and clippy for what changed
#   tools/dev/test-affected.sh -- test/foo_test.dart   # these Flutter app files only
#
# The matrix files test/text_scale_*_test.dart and test/l10n_layout_*_test.dart
# (every locale x every screen, split per locale and surface group; ~4 and ~3 min
# in total, the long pole of any selection) are deferred to --full unless --with-slow is given, they are
# named explicitly, or the change touches .arb strings.
#
# Options: --base REF (default origin/main), --flavors store|full|both, --with-slow,
# --no-rust, --no-flutter, -j N (default KINOLUNE_JOBS or 16). Exit code is
# non-zero if any step failed; every step still runs (no fail-fast between
# steps, nextest keeps --no-fail-fast) so one run shows all failures.
set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(git rev-parse --show-toplevel) || exit 2
cd "$ROOT" || exit 2
# shellcheck source=tools/dev/build-env.sh
. "$HERE/build-env.sh"

BASE=origin/main FLAVORS=store FULL=0 LIST=0 RUST=1 FLUTTER=1 SLOW=0 J=$KINOLUNE_JOBS
EXPLICIT=()
while [ $# -gt 0 ]; do
  case $1 in
    --base) BASE=$2; shift ;;
    --flavors) FLAVORS=$2; shift ;;
    --full) FULL=1; FLAVORS=both ;;
    --list) LIST=1 ;;
    --with-slow) SLOW=1 ;;
    --no-rust) RUST=0 ;;
    --no-flutter) FLUTTER=0 ;;
    -j) J=$2; shift ;;
    --) shift; EXPLICIT=("$@"); break ;;
    *) echo "unknown option $1" >&2; exit 2 ;;
  esac
  shift
done

LOGS=${KINOLUNE_TEST_LOGS:-$ROOT/.dart_tool/test-affected}
mkdir -p "$LOGS"
PLAN=$(python3 "$HERE/affected.py" --base "$BASE" --json) || exit 2
plan() { python3 -c "import json,sys; p=json.loads(sys.argv[1]); $1" "$PLAN"; }

RUST_CRATES=$(plan 'r=p["rust"]; print("ALL" if r=="ALL" else " ".join(r))')
mapfile -t FL_PROJECTS < <(plan 'print("\n".join(p["flutter"]))')
if [ ${#EXPLICIT[@]} -gt 0 ]; then FL_PROJECTS=(clients/flutter/app); RUST=0; fi

python3 "$HERE/affected.py" --base "$BASE"
[ "$LIST" = 1 ] && { plan 'import json; print(json.dumps(p["flutter"], indent=1))'; exit 0; }

FAILED=()
step() { # step <name> <log> <cmd...>
  local name=$1 log=$2; shift 2
  local t0=$SECONDS
  if "$@" >"$log" 2>&1; then
    echo "ok    $name ($((SECONDS - t0))s)"
  else
    echo "FAIL  $name ($((SECONDS - t0))s) — $log"
    grep -E '^(error|warning)(\[|:)|FAIL |panicked|Some tests failed|\[E\]|^  /.*_test\.dart' "$log" | head -30
    FAILED+=("$name")
  fi
}

# ---------------------------------------------------------------- Rust
if [ "$RUST" = 1 ] && [ -n "$RUST_CRATES" ]; then
  if [ "$RUST_CRATES" = ALL ]; then P=(--workspace); else P=(); for c in $RUST_CRATES; do P+=(-p "$c"); done; fi
  if [ "$FULL" = 1 ]; then
    step "cargo fmt" "$LOGS/fmt.log" cargo fmt --all --check
    step "clippy" "$LOGS/clippy.log" nice cargo clippy "${P[@]}" --all-targets --locked -j "$J" -- -D warnings
  fi
  if cargo nextest --version >/dev/null 2>&1; then
    step "nextest ${RUST_CRATES}" "$LOGS/nextest.log" nice cargo nextest run "${P[@]}" --locked --no-fail-fast -j "$J" --build-jobs "$J"
    [ "$FULL" = 1 ] && step "doctests" "$LOGS/doctest.log" nice cargo test "${P[@]}" --locked --doc -j "$J"
  else
    step "cargo test ${RUST_CRATES}" "$LOGS/cargo-test.log" nice cargo test "${P[@]}" --locked --no-fail-fast -j "$J"
  fi
fi

# ---------------------------------------------------------------- Flutter
flutter_project() { # flutter_project <dir>
  local dir=$1 tag files=()
  tag=$(echo "$dir" | tr '/' '_')
  if [ ${#EXPLICIT[@]} -gt 0 ]; then
    files=("${EXPLICIT[@]}")
  elif [ "$FULL" = 1 ]; then
    files=()
  else
    mapfile -t files < <(plan "t=p['flutter']['$dir']; print('' if t=='ALL' else '\n'.join(t))")
    [ "${files[0]:-}" = "" ] && files=()
    if [ "$dir" = clients/flutter/app ] && [ "$SLOW" = 0 ] && ! git diff --name-only "$(git merge-base "$BASE" HEAD)" | grep -q '\.arb$'; then
      local kept=() f deferred=()
      [ ${#files[@]} -eq 0 ] && mapfile -t files < <(cd "$dir" && find test -name '*_test.dart' | sort)
      for f in "${files[@]}"; do
        case $f in
          test/text_scale*_test.dart | test/l10n_layout*_test.dart) deferred+=("$f") ;;
          *) kept+=("$f") ;;
        esac
      done
      [ ${#deferred[@]} -gt 0 ] && echo "deferred to --full: ${deferred[*]}"
      files=("${kept[@]}")
      [ ${#files[@]} -eq 0 ] && { echo "nothing left to run in $dir"; return; }
    fi
  fi
  local what="all files"; [ ${#files[@]} -gt 0 ] && what="${#files[@]} files"
  (cd "$dir" && flutter pub get >/dev/null 2>&1) || true
  if [ "$FULL" = 1 ]; then
    step "dart format $dir" "$LOGS/$tag-format.log" bash -c "cd '$dir' && git ls-files -z -- lib/'*.dart' test/'*.dart' | grep -zv '\.g\.dart\$' | xargs -0 -r dart format --output=none --set-exit-if-changed"
    step "flutter analyze $dir" "$LOGS/$tag-analyze.log" bash -c "cd '$dir' && flutter analyze"
  fi
  if [ "$dir" != clients/flutter/app ] || [ "$FLAVORS" = store ] || [ "$FLAVORS" = full ]; then
    local fl=$FLAVORS; [ "$dir" != clients/flutter/app ] && fl=store
    step "flutter test $dir ($fl, $what)" "$LOGS/$tag-$fl.log" \
      bash -c 'cd "$1" && shift && nice flutter test --concurrency="$1" --dart-define=KINOLUNE_FLAVOR="$2" "${@:3}"' _ "$dir" "$J" "$fl" "${files[@]}"
    return
  fi
  # Both flavors of the app at the same time, half of the budget each. The
  # native-assets hook is built first by one small run so the two parallel
  # runs do not race on .dart_tool/hooks_runner.
  (cd "$dir" && nice flutter test --concurrency=1 test/flavor_test.dart >"$LOGS/$tag-warm.log" 2>&1) || true
  local half=$(( J / 2 > 0 ? J / 2 : 1 )) t0=$SECONDS
  (cd "$dir" && nice flutter test --concurrency=$half --dart-define=KINOLUNE_FLAVOR=store "${files[@]}" >"$LOGS/$tag-store.log" 2>&1; echo $? >"$LOGS/$tag-store.rc") &
  (cd "$dir" && nice flutter test --concurrency=$half --dart-define=KINOLUNE_FLAVOR=full "${files[@]}" >"$LOGS/$tag-full.log" 2>&1; echo $? >"$LOGS/$tag-full.rc") &
  wait
  for fl in store full; do
    if [ "$(cat "$LOGS/$tag-$fl.rc")" = 0 ]; then
      echo "ok    flutter test $dir ($fl, $what; both flavors in parallel $((SECONDS - t0))s)"
    else
      echo "FAIL  flutter test $dir ($fl) — $LOGS/$tag-$fl.log"
      grep -E '^  /.*_test\.dart|\[E\]|Some tests failed' "$LOGS/$tag-$fl.log" | head -30
      FAILED+=("flutter test $dir $fl")
    fi
  done
}

if [ "$FLUTTER" = 1 ] && [ ${#FL_PROJECTS[@]} -gt 0 ]; then
  [ -f design/scripts/fonts-fetch.mjs ] && node design/scripts/fonts-fetch.mjs >/dev/null 2>&1
  for d in "${FL_PROJECTS[@]}"; do [ -n "$d" ] && flutter_project "$d"; done
fi
if [ "$FULL" = 1 ] && [ "$FLUTTER" = 1 ] && [[ ! " ${FL_PROJECTS[*]} " =~ " clients/flutter/app " ]]; then
  FL_PROJECTS+=(clients/flutter/app); flutter_project clients/flutter/app
fi

command -v sccache >/dev/null 2>&1 && [ -n "${RUSTC_WRAPPER:-}" ] && sccache --show-stats 2>/dev/null | grep -E '^(Cache hits|Cache misses) ' | tr -s ' ' | paste -sd ';'
if [ ${#FAILED[@]} -gt 0 ]; then echo "FAILED: ${FAILED[*]}"; exit 1; fi
echo "ALL OK"
