#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Test of packaging/server/docker/compose.yaml (SRV-020): `docker compose up -d`
# brings the server up, /health answers to a neighbour container and the
# neighbour sees the mDNS announcement (_projectalpha._tcp). BUG-044: the key
# of the secrets file comes from the Docker secret, the data volume has none,
# and a server started from the volume alone does not open the secrets.
#
#   packaging/server/test/compose-smoke.sh <image> [name-prefix]
#
# The shipped file uses the host network (mDNS must reach the home network).
# A test must not announce itself on a real network, so the copy under test
# gets its own Docker network and container name instead; everything else
# (image, volumes, environment) is the shipped file. Everything created is
# named <name-prefix>-* (default kinolune-compose-smoke) and removed at the end.
set -euo pipefail

image=${1:?usage: compose-smoke.sh <image> [name-prefix]}
prefix=${2:-kinolune-compose-smoke}
here=$(cd "$(dirname "$0")/.." && pwd)
probe_image=${PROBE_IMAGE:-python:3.13-alpine}
work=$(mktemp -d)
net="$prefix-net"

compose() { KINOLUNE_IMAGE="$image" KINOLUNE_MEDIA="$work/media" docker compose -p "$prefix" -f "$work/compose.yaml" "$@"; }
cleanup() {
    compose down -v --remove-orphans >/dev/null 2>&1 || true
    docker rm -f "$prefix-probe" >/dev/null 2>&1 || true
    rm -rf "$work"
}
trap cleanup EXIT

sed -e "s/^\( *\)network_mode: host/\1networks: [kinolune]/" \
    -e "s/container_name: kinolune-server/container_name: $prefix-server/" \
    "$here/docker/compose.yaml" > "$work/compose.yaml"
cat >> "$work/compose.yaml" <<YAML

networks:
  kinolune:
    name: $net
YAML
grep -q 'networks: \[kinolune\]' "$work/compose.yaml" || { echo "FAIL: compose.yaml changed shape" >&2; exit 1; }
mkdir -p "$work/media"
# As the compose docs say (`openssl rand -hex 32`), readable for uid 10001.
od -An -tx1 -N32 /dev/urandom | tr -d ' \n' > "$work/kinolune-secrets.key"
chmod 0644 "$work/kinolune-secrets.key"

compose up -d
probe() {
    docker run --rm --name "$prefix-probe" --network "$net" \
        -v "$here/test/mdns-probe.py:/probe/mdns-probe.py:ro" "$probe_image" "$@"
}

ok=
for _ in $(seq 1 30); do
    if probe python3 -I -c "
import ssl, urllib.request, sys
ctx = ssl._create_unverified_context()
body = urllib.request.urlopen('https://$prefix-server:8487/health', context=ctx, timeout=3).read().decode()
print(body); sys.exit(0 if '\"status\":\"ok\"' in body and '\"setup_required\":true' in body else 1)" 2>/dev/null; then
        ok=1; break
    fi
    sleep 1
done
[[ -n $ok ]] || { compose logs >&2; echo "FAIL: /health did not answer" >&2; exit 1; }
echo "OK: docker compose up -d brought the server up, waiting to be set up"
# Where the compose docs send people for the setup code.
compose exec -T kinolune-server cat /var/lib/kinolune-server/setup-code.txt | grep -qE '^[A-Z0-9]{4}(-[A-Z0-9]{4}){3}$' \
    || { compose logs >&2; echo "FAIL: no setup code in the data volume" >&2; exit 1; }
compose logs kinolune-server 2>&1 | grep -q 'setup-code.txt' || { compose logs >&2; echo "FAIL: the log does not say where the setup code is" >&2; exit 1; }
echo "OK: the setup code is in the data volume and the log points to it"

probe python3 -I /probe/mdns-probe.py _projectalpha._tcp.local 20 || { compose logs >&2; exit 1; }
echo "OK: the mDNS announcement is visible from a neighbour container"

# BUG-044: the key comes from the Docker secret, not from the volume.
compose exec -T kinolune-server test -s /var/lib/kinolune-server/secrets.enc \
    || { compose logs >&2; echo "FAIL: no secrets file in the data volume" >&2; exit 1; }
compose exec -T kinolune-server test ! -e /var/lib/kinolune-server/secrets.key \
    || { echo "FAIL: the secrets key is in the data volume" >&2; exit 1; }
compose logs kinolune-server 2>&1 | grep -q 'no /etc/machine-id' \
    && { echo "FAIL: warned about a key in the volume although it is a Docker secret" >&2; exit 1; }
echo "OK: the secrets key is a Docker secret, the data volume has none"
# The stolen volume: the same data without the secret does not start.
volume=$(docker volume ls -q --filter "label=com.docker.compose.project=$prefix" | grep kinolune-data)
compose stop >/dev/null
# The documented rotation: a new token signing key, every session ends.
compose run --rm -T kinolune-server rotate-token-key > "$work/rotate.log" 2>&1 \
    || { cat "$work/rotate.log" >&2; echo "FAIL: rotate-token-key" >&2; exit 1; }
grep -q 'session(s) ended' "$work/rotate.log" || { cat "$work/rotate.log" >&2; echo "FAIL: rotate-token-key said nothing" >&2; exit 1; }
echo "OK: docker compose run --rm kinolune-server rotate-token-key"
if docker run --rm --name "$prefix-nokey" -e ALPHA_MEDIA_TLS=off -e ALPHA_MEDIA_MDNS=off \
    -v "$volume:/var/lib/kinolune-server" "$image" > "$work/nokey.log" 2>&1; then
    cat "$work/nokey.log" >&2; echo "FAIL: the server started from the volume without its key" >&2; exit 1
fi
grep -q 'ALPHA_MEDIA_SECRETS_KEY_FILE' "$work/nokey.log" \
    || { cat "$work/nokey.log" >&2; echo "FAIL: no hint about the key file" >&2; exit 1; }
docker run --rm --entrypoint /bin/sh -v "$volume:/d" "$image" -c 'test ! -e /d/secrets.key' \
    || { echo "FAIL: a key appeared in the volume" >&2; exit 1; }
echo "OK: the data volume alone does not open the secrets"
