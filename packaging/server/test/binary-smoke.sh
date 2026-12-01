#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Smoke test of a server binary or image (SRV-018): starts it with a fresh
# data directory and waits for /health to answer over HTTPS.
#
#   packaging/server/test/binary-smoke.sh bin <alpha-media binary>
#   packaging/server/test/binary-smoke.sh image <image ref> [container name]
set -euo pipefail

mode=${1:?usage: binary-smoke.sh bin <binary> | image <ref> [name]}
target=${2:?missing binary or image}
port=${SMOKE_PORT:-18487}
data=$(mktemp -d)
pid=
ctr=${3:-kinolune-smoke-$$}

cleanup() {
    [[ -n $pid ]] && kill "$pid" 2>/dev/null && wait "$pid" 2>/dev/null || true
    [[ $mode == image ]] && docker rm -f "$ctr" >/dev/null 2>&1 || true
    rm -rf "$data" "$data.log"
}
trap cleanup EXIT

case $mode in
bin)
    "$target" --version
    ALPHA_MEDIA_DATA_DIR="$data" ALPHA_MEDIA_LISTEN="127.0.0.1:$port" ALPHA_MEDIA_MDNS=off \
        "$target" > "$data.log" 2>&1 &
    pid=$!
    logs() { cat "$data.log"; }
    ;;
image)
    docker run -d --name "$ctr" -p "127.0.0.1:$port:8487" -e ALPHA_MEDIA_MDNS=off "$target" >/dev/null
    logs() { docker logs "$ctr" 2>&1; }
    ;;
*) echo "unknown mode $mode" >&2; exit 2 ;;
esac

for _ in $(seq 1 30); do
    if body=$(curl -fsk "https://127.0.0.1:$port/health"); then
        echo "$body"
        grep -q '"status":"ok"' <<< "$body"
        echo "OK: /health answers"
        exit 0
    fi
    sleep 1
done
echo "FAIL: /health did not answer" >&2
logs >&2 || true
exit 1
