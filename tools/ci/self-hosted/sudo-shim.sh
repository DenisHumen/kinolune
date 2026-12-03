#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# `sudo` inside the self-hosted runner image (ADR-0197). The runner has no
# privileges at all. Workflows written for GitHub-hosted runners call
# `sudo apt-get update` / `sudo apt-get install …`: here an update is a no-op
# and an install succeeds only when every package is already in the image
# (otherwise: add it to tools/ci/self-hosted/Dockerfile). Anything else runs
# unprivileged, as the runner user.
set -euo pipefail

while [ $# -gt 0 ] && [[ "$1" == -* ]]; do
  case "$1" in
    -u|-g|-C|-D|-h|-p|-r|-t|-T|-U) shift 2 ;;
    *) shift ;;
  esac
done
[ $# -gt 0 ] || exit 0

case "$1" in
  apt-get|apt)
    sub=""; pkgs=()
    for a in "${@:2}"; do
      case "$a" in
        -*) ;;
        *) if [ -z "$sub" ]; then sub="$a"; else pkgs+=("${a%%=*}"); fi ;;
      esac
    done
    case "$sub" in
      update|clean|autoremove) exit 0 ;;
      install)
        missing=()
        for p in "${pkgs[@]}"; do
          dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q 'install ok installed' || missing+=("$p")
        done
        if [ ${#missing[@]} -gt 0 ]; then
          echo "::error::self-hosted runner: packages not in the image: ${missing[*]} (add them to tools/ci/self-hosted/Dockerfile)" >&2
          exit 1
        fi
        exit 0 ;;
      *) echo "self-hosted runner: 'sudo $1 $sub' is not available (no root)" >&2; exit 1 ;;
    esac ;;
  *) exec "$@" ;;
esac
