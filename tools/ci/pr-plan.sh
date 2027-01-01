#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# What pr.yml has to test: the change of HEAD (the merge commit of a pull
# request) against its first parent, as outputs of the step.
#
#   rust, flutter, bindings, contract: true or false
#   crates: arguments of cargo; empty when no crate is touched
#   projects: Flutter projects to format, analyze and test
#   app: full, some or none of the app tests; files: which ones
set -euo pipefail
cd "$(dirname "$0")/../.."

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
GITHUB_OUTPUT="$tmp/rust" python3 tools/ci/rust_impacted.py --base HEAD^1 --head HEAD
GITHUB_OUTPUT="$tmp/flutter" python3 tools/ci/flutter_impacted.py --base HEAD^1 --head HEAD --project clients/flutter/app > "$tmp/files"
value() { sed -n "s/^$2=//p" "$tmp/$1" | head -n 1; }
changed="$(git diff --name-only --no-renames HEAD^1 HEAD)"
touches() { grep -qE "$1" <<<"$changed" && echo true || echo false; }

crates=""
if [ "$(value rust full)" != false ]; then crates="--workspace"
else for p in $(value rust packages); do crates+="-p $p "; done
fi

mode="$(value flutter mode)"
mode="${mode:-full}"
if [ "$mode" = full ]; then
  projects="$(tools/ci/flutter-check.sh --list | xargs)"
else
  projects="$(value flutter projects | jq -r '. // [] | join(" ")')"
  # media_kit_video is upstream code with one fix of ours.
  projects="$(tr ' ' '\n' <<<"$projects" | grep -v '/media_kit_video$' | xargs || true)"
fi

rust=false
if [ -n "$crates" ] || [ "$(touches '\.rs$')" = true ]; then rust=true; fi
flutter=false
if [ "$mode" != none ] || [ -n "$projects" ]; then flutter=true; fi
{
  echo "rust=$rust"
  echo "crates=$crates"
  # The tests of the server read the description of its API.
  if [[ $crates == *pa-server* || $crates == --workspace ]]; then echo "contract=false"
  else echo "contract=$(touches '^docs/api/')"; fi
  echo "flutter=$flutter"
  echo "bindings=$(touches '^(core/crates/pa-frb/|clients/flutter/packages/pa_core/|core/justfile$)')"
  echo "projects=$projects"
  echo "app=$mode"
  echo "files<<END_OF_FILES"
  [ "$mode" = some ] && cat "$tmp/files"
  echo "END_OF_FILES"
} | tee -a "${GITHUB_OUTPUT:-/dev/null}"
{
  echo "- Rust: ${crates:-нет}"
  echo "- Flutter: ${projects:-нет}"
  echo "- Тесты приложения: $mode, файлов: $([ "$mode" = some ] && grep -c . "$tmp/files" || echo "$mode")"
} >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
