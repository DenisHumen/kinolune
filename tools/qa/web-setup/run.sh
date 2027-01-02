#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# End-to-end test of the first-run wizard (SRV-026, SRV-014): a fresh server
# from <image> and a browser as another device on one private Docker network.
#
#   tools/qa/web-setup/run.sh <server image> <out dir> [ru|uk|en] [chromium|firefox|webkit]
#
# Everything created is named kn-web-setup-* and removed at the end.
set -euo pipefail

image=${1:?usage: run.sh <server image> <out dir> [lang] [engine]}
out=$(realpath -m "${2:?out dir}")
lang=${3:-ru}
engine=${4:-chromium}
here=$(cd "$(dirname "$0")" && pwd)
name=kn-web-setup-$$
work=$(mktemp -d)
cleanup() {
    docker rm -f "$name-server" "$name-browser" >/dev/null 2>&1 || true
    docker network rm "$name" >/dev/null 2>&1 || true
    # The trash is made by the server (SRV-030).
    docker run --rm --network none --user 0:0 --entrypoint rm -v "$work:/w" "$image" -rf /w/Videos >/dev/null 2>&1 || true
    rm -rf "$work"
}
trap cleanup EXIT
mkdir -p "$out"
"$here/media.sh" "$work/Videos"
# SRV-028: folders the server (another user) has no rights to read.
mkdir -m 0700 "$work/Videos/Private" "$work/Videos/Films/Attic"

# SUB-030: a build with a backend address shows the notice about the count of installs. The
# network is closed and `.invalid` never resolves: no mark can leave the machine.
printf '[stats]\nurl = "https://stats.invalid"\n' >"$work/server.toml"
chmod 755 "$work" && chmod 644 "$work/server.toml"

docker build -q -t kn-web-setup-browser "$here" >/dev/null
docker network create --internal "$name" >/dev/null
docker run -d --name "$name-server" --network "$name" -v "$work/Videos:/media/Videos" \
    -v "$work/server.toml:/etc/kinolune-server.toml:ro" -e ALPHA_MEDIA_CONFIG=/etc/kinolune-server.toml \
    -e ALPHA_MEDIA_NAME=Attic "$image" >/dev/null
for _ in $(seq 60); do
    code=$(docker exec "$name-server" cat /var/lib/kinolune-server/setup-code.txt 2>/dev/null) && break
    sleep 0.5
done
# SRV-035: as the timer of the computer writes it.
docker exec -u 10001 "$name-server" sh -c 'echo "{\"result\":\"updated\",\"from\":\"9.9.8\",\"to\":\"9.9.9\",\"at\":1798772400}" > /var/lib/kinolune-server/night-update.json'
ip=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$name-server")
docker run --rm --name "$name-browser" --network "$name" --ipc=host -u "$(id -u):$(id -g)" -e HOME=/tmp \
    -v "$here:/t:ro" -v "$out:/out" kn-web-setup-browser \
    python3 -I /t/wizard.py --url "http://$ip:8487" --code "$code" --media /media/Videos \
        --computer "${work##*/}/Videos" --out /out --lang "$lang" --engine "$engine" ||
    { docker logs "$name-server" 2>&1 | tail -40 >&2; exit 1; }
# No secret in the server's log either.
if docker logs "$name-server" 2>&1 | grep -F -e "$code" -e 'a long home password' -e v4.public; then
    echo "FAIL: a secret in the log" >&2
    exit 1
fi
echo "OK: no secret in the log"
