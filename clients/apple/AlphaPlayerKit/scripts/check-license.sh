#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# PLAY-APL-001, PLAY-APL-013: licence gate for the Apple player (CLAUDE.md,
# ADR-0003, ADR-0005). libmpv and FFmpeg come from our LGPL-2.1-or-later
# builds (tools/mpv) through the local package MPVLGPL; MPVKit (FFmpeg
# LGPL-3.0) is not allowed any more. Two profiles:
#
#   dev (default) — development and CI builds.
#   --store — App Store / release builds: LGPL-2.1 only.
#
#   check-license.sh manifest [--store] [Package.swift]
#       Both profiles: the package depends on the product `MPVLGPL` of the
#       local package ../MPVLGPL, nothing (outside comments) names MPVKit or
#       an `-GPL` product.
#   check-license.sh binary [--store] <dir>
#       Scans every Mach-O file under <dir> (built products).
#       dev:   libmpv must say `-Dgpl=false`; `-Dgpl=true`, FFmpeg
#              `--enable-gpl` / `--enable-nonfree` or a "GPL version" licence
#              string (not LGPL) fail.
#       store: additionally `--enable-version3` or "LGPL version 3" fail, and
#              FFmpeg must say "LGPL version 2.1 or later".

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

fail() { echo "::error::licence check: $*" >&2; exit 1; }

store=0

manifest() {
  local file="${1:-$here/../Package.swift}"
  [ -f "$file" ] || fail "$file not found"
  # Drop // comments (at line start or after whitespace, so URLs survive),
  # then inspect the code only.
  local code
  code="$(sed -E 's#(^|[[:space:]])//.*$##' "$file")"
  if grep -n -- '-GPL' <<<"$code"; then
    fail "$file names a GPL product"
  fi
  if grep -nqi 'mpvkit' <<<"$code"; then
    fail "$file uses MPVKit, whose FFmpeg is LGPL-3.0 (--enable-version3); use MPVLGPL, our LGPL-2.1 FFmpeg + libmpv (PLAY-APL-013)"
  fi
  grep -Eq '\.package\(path: *"\.\./MPVLGPL"\)' <<<"$code" \
    || fail "$file must depend on the local package ../MPVLGPL"
  grep -Eq '\.product\(name: *"MPVLGPL", *package: *"MPVLGPL"\)' <<<"$code" \
    || fail "$file must depend on the product MPVLGPL"
  echo "manifest ($([ "$store" = 1 ] && echo store || echo dev)): MPVLGPL (LGPL-2.1 libmpv + FFmpeg), no MPVKit ($file)"
}

binary() {
  local dir="${1:?usage: $0 binary [--store] <dir>}" found_lgpl=0 found_lgpl21=0 scanned=0 file strs hits
  local forbidden='-Dgpl=true|--enable-gpl|--enable-nonfree|(^|[^L])GPL version [23]'
  [ "$store" = 1 ] && forbidden="$forbidden|--enable-version3|LGPL version 3"
  [ -d "$dir" ] || fail "$dir not found"
  # A file, not a variable: the core's debug archive has over 700 MB of strings.
  strs="$(mktemp)"
  # shellcheck disable=SC2064 # the name is known now, the local is gone at exit
  trap "rm -f '$strs'" EXIT
  while IFS= read -r -d '' file; do
    file -b "$file" | grep -q 'Mach-O' || continue
    scanned=$((scanned + 1))
    strings -a "$file" >"$strs"
    if LC_ALL=C grep -q -- '-Dgpl=false' "$strs"; then found_lgpl=1; fi
    if LC_ALL=C grep -q -- 'LGPL version 2.1 or later' "$strs"; then found_lgpl21=1; fi
    # The markers alone first: with the context around them in the same pattern
    # BSD grep needs many minutes. No `| head` either: grep dies of SIGPIPE on
    # many hits, and pipefail would read that as "nothing found".
    if hits="$(LC_ALL=C grep -n -E -- "$forbidden" "$strs")"; then
      LC_ALL=C grep -o -E -- ".{0,60}($forbidden).{0,40}" <<<"${hits:0:20000}" | sed -n 1,5p || true
      fail "$([ "$store" = 1 ] && echo "store profile: ")forbidden licence markers in $file"
    fi
  done < <(find "$dir" -type f -print0)
  [ "$scanned" -gt 0 ] || fail "no Mach-O files under $dir"
  [ "$found_lgpl" = 1 ] || fail "no libmpv with -Dgpl=false linked under $dir"
  if [ "$store" = 1 ] && [ "$found_lgpl21" = 0 ]; then
    fail "store profile: no FFmpeg saying 'LGPL version 2.1 or later' under $dir"
  fi
  echo "binary ($([ "$store" = 1 ] && echo store || echo dev)): $scanned Mach-O files, libmpv -Dgpl=false, no forbidden markers ($dir)"
}

cmd="${1:-}"
shift || true
if [ "${1:-}" = --store ]; then
  store=1
  shift
fi
case "$cmd" in
  manifest) manifest "$@" ;;
  binary) binary "$@" ;;
  *) echo "usage: $0 manifest [--store] [Package.swift] | binary [--store] <dir>" >&2; exit 2 ;;
esac
