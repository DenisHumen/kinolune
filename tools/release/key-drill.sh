#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Dry run of the key runbooks (DOC-009, docs/dev/runbooks/keys.md): replaces
# every signing key of the project with throwaway ones in containers and
# checks what an old and a new client accept at each step; `twitch` signs the
# config of a Twitch incident (twitch-broken.md) the same way. Touches no real
# key, no secret and nothing outside the containers.
#
#   key-drill.sh [release] [repo] [android] [mok] [twitch] [cosign]
#                                                     (default: all)
#
# Needs Docker. Env: PA_DRILL_PREFIX  container name prefix (default pa-test-doc009).
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="${PA_DRILL_ROOT:-$(cd "$here/../.." && pwd)}"
prefix="${PA_DRILL_PREFIX:-pa-test-doc009}"
[ $# -gt 0 ] || set -- release repo android mok twitch cosign

debian=()
for part in "$@"; do
    case "$part" in
        release | repo | android | mok | twitch) debian+=("$part") ;;
        cosign) ;;
        *) sed -n '4,14p' "$0" >&2; exit 2 ;;
    esac
done

if [ ${#debian[@]} -gt 0 ]; then
    docker run --rm --name "$prefix-keys" -v "$root:/src:ro" debian:trixie-slim \
        bash /src/tools/release/drill/keys.sh "${debian[@]}"
fi

for part in "$@"; do
    [ "$part" = cosign ] || continue
    net="$prefix-net"
    trap 'docker rm -f "$prefix-registry" >/dev/null 2>&1 || true; docker network rm "$net" >/dev/null 2>&1 || true' EXIT
    docker network create "$net" >/dev/null
    docker run -d --name "$prefix-registry" --network "$net" --network-alias registry registry:2 >/dev/null
    docker run --rm --name "$prefix-cosign" --network "$net" -v "$root:/src:ro" \
        "${PA_DRILL_FEDORA:-fedora:latest}" bash /src/tools/release/drill/cosign.sh registry:5000
done
echo "key drill passed: $*"
