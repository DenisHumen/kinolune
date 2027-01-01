#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Pictures of the server's page for the step-by-step guides (DOC-011): a fresh
# server with made-up films and a browser on one private Docker network, as in
# run.sh. The pictures land in <out dir>/<en|ru|uk>/web-*.webp.
#
#   tools/qa/web-setup/steps.sh <server image> [out dir, default docs/screenshots/steps]
#
# Everything created is named kn-web-steps-* and removed at the end.
set -euo pipefail

image=${1:?usage: steps.sh <server image> [out dir]}
here=$(cd "$(dirname "$0")" && pwd)
mkdir -p "${2:-$here/../../../docs/screenshots/steps}"
out=$(cd "${2:-$here/../../../docs/screenshots/steps}" && pwd)
name=kn-web-steps-$$
work=$(mktemp -d)
cleanup() {
    docker rm -fv "$name-server" "$name-browser" >/dev/null 2>&1 || true
    docker network rm "$name" >/dev/null 2>&1 || true
    rm -rf "$work"
}
trap cleanup EXIT
# Git Bash gives Docker paths of Windows; elsewhere they stay as they are.
host() { if command -v cygpath >/dev/null; then cygpath -m "$1"; else echo "$1"; fi; }
export MSYS_NO_PATHCONV=1

"$here/media.sh" "$work/home/anna/Videos"
docker build -q -t kn-web-setup-browser "$(host "$here")" >/dev/null
docker network create --internal --subnet 192.168.248.0/24 "$name" >/dev/null
for lang in en ru uk; do
    docker rm -fv "$name-server" >/dev/null 2>&1 || true
    # Copied and not mounted: of a mounted folder the page shows the real path
    # on the computer where the pictures are taken.
    docker create --name "$name-server" --network "$name" --ip 192.168.248.10 \
        -e ALPHA_MEDIA_ROOTS=/home/anna -e ALPHA_MEDIA_NAME=Kinolune "$image" >/dev/null
    docker cp -q "$(host "$work/home")" "$name-server:/"
    docker start "$name-server" >/dev/null
    for _ in $(seq 60); do
        code=$(docker exec "$name-server" cat /var/lib/kinolune-server/setup-code.txt 2>/dev/null) && break
        sleep 0.5
    done
    docker run --rm --name "$name-browser" --network "$name" --ipc=host \
        -v "$(host "$here"):/t:ro" -v "$(host "$out"):/out" kn-web-setup-browser \
        python3 -I /t/steps.py --url http://192.168.248.10:8487 --code "$code" --out "/out/$lang" --lang "$lang"
done
