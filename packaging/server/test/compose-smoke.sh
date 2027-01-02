#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# Test of packaging/server/docker/compose.yaml (SRV-020): `docker compose up -d`
# brings the server up, /health answers to a neighbour container and the
# neighbour sees the mDNS announcement (_projectalpha._tcp). BUG-044: the server
# makes the key of the secrets file in a volume of its own (one command, no
# key to prepare), the data volume has none, the key survives `compose down`,
# and a server started from the data volume alone does not open the secrets.
#
# SRV-033: the file works as it is and shows folders by their real names; a
# server from an older file, with the films at /media, goes over without a new
# scan; a container without folders says so.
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

compose() { KINOLUNE_IMAGE="$image" KINOLUNE_MEDIA="$work/media" HOME="$work" docker compose -p "$prefix" -f "$work/compose.yaml" "$@"; }
cleanup() {
    compose down -v --remove-orphans >/dev/null 2>&1 || true
    docker rm -fv "$prefix-probe" "$prefix-ask" "$prefix-bare" >/dev/null 2>&1 || true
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

compose up -d
probe() {
    docker run --rm --name "$prefix-probe" --network "$net" \
        -v "$here/test/mdns-probe.py:/probe/mdns-probe.py:ro" "$probe_image" "$@"
}

# /health answers to the neighbour; $1: what it must say about the setup.
wait_health() {
    for _ in $(seq 1 30); do
        if probe python3 -I -c "
import ssl, urllib.request, sys
ctx = ssl._create_unverified_context()
body = urllib.request.urlopen('https://$prefix-server:8487/health', context=ctx, timeout=3).read().decode()
print(body); sys.exit(0 if '\"status\":\"ok\"' in body and '$1' in body else 1)" 2>/dev/null; then
            return 0
        fi
        sleep 1
    done
    return 1
}
wait_health '"setup_required":true' || { compose logs >&2; echo "FAIL: /health did not answer" >&2; exit 1; }
echo "OK: docker compose up -d brought the server up, waiting to be set up"
# The health check of the image, and nothing writable but the data (SRV-027).
for _ in $(seq 1 40); do
    state=$(docker inspect -f '{{.State.Health.Status}}' "$prefix-server")
    [[ $state == healthy ]] && break
    sleep 1
done
[[ $state == healthy ]] || { docker inspect -f '{{json .State.Health}}' "$prefix-server" >&2; echo "FAIL: docker ps says $state" >&2; exit 1; }
[[ $(docker inspect -f '{{.HostConfig.ReadonlyRootfs}} {{.HostConfig.CapDrop}}' "$prefix-server") == 'true [ALL]' ]] \
    && [[ $(docker exec "$prefix-server" sed -n -e 's/^Uid:\t*//p' -e 's/^CapEff:\t*//p' /proc/1/status | tr -s '\t\n' ' ') == '10001 10001 10001 10001 0000000000000000 ' ]] \
    || { echo "FAIL: the container has more rights than it needs" >&2; exit 1; }
echo "OK: healthy, a read-only container, the server is not root and has no capability"
# Docker of Fedora keeps containers apart with SELinux: without this every
# folder of the computer is closed to the server (SRV-033).
[[ $(docker inspect -f '{{json .HostConfig.SecurityOpt}}' "$prefix-server") == *'"label:disable"'* ]] \
    || { echo "FAIL: SELinux would hide the folders of the computer" >&2; exit 1; }
echo "OK: SELinux does not hide the folders"
# Where the compose docs send people for the setup code.
compose exec -T kinolune-server cat /var/lib/kinolune-server/setup-code.txt | grep -E '^[A-Z0-9]{4}(-[A-Z0-9]{4}){3}$' >/dev/null \
    || { compose logs >&2; echo "FAIL: no setup code in the data volume" >&2; exit 1; }
compose logs kinolune-server 2>&1 | grep 'setup-code.txt' >/dev/null || { compose logs >&2; echo "FAIL: the log does not say where the setup code is" >&2; exit 1; }
echo "OK: the setup code is in the data volume and the log points to it"

probe python3 -I /probe/mdns-probe.py _projectalpha._tcp.local 20 || { compose logs >&2; exit 1; }
echo "OK: the mDNS announcement is visible from a neighbour container"

# BUG-044: the server made its key in the keys volume, not in the data volume.
compose exec -T kinolune-server test -s /var/lib/kinolune-server/secrets.enc \
    || { compose logs >&2; echo "FAIL: no secrets file in the data volume" >&2; exit 1; }
compose exec -T kinolune-server test ! -e /var/lib/kinolune-server/secrets.key \
    || { echo "FAIL: the secrets key is in the data volume" >&2; exit 1; }
[[ $(compose exec -T kinolune-server stat -c '%u %a' /var/lib/kinolune-keys/secrets.key) == "10001 600" ]] \
    || { compose logs >&2; echo "FAIL: no key in the keys volume, or readable by others" >&2; exit 1; }
compose logs kinolune-server 2>&1 | grep 'made a new key file' >/dev/null \
    || { compose logs >&2; echo "FAIL: the log does not say a key was made" >&2; exit 1; }
compose logs kinolune-server 2>&1 | grep 'no /etc/machine-id' >/dev/null \
    && { echo "FAIL: warned about a key in the volume although it has its own volume" >&2; exit 1; }
key_sum=$(compose exec -T kinolune-server sha256sum /var/lib/kinolune-keys/secrets.key)
echo "OK: the server made its secrets key in a volume of its own, the data volume has none"
# An update recreates the container: the key and the secrets stay.
compose down >/dev/null 2>&1
compose up -d >/dev/null 2>&1
wait_health '"status":"ok"' || { compose logs >&2; echo "FAIL: the recreated server does not open its secrets" >&2; exit 1; }
[[ $(compose exec -T kinolune-server sha256sum /var/lib/kinolune-keys/secrets.key) == "$key_sum" ]] \
    || { compose logs >&2; echo "FAIL: the key changed when the container was recreated" >&2; exit 1; }
echo "OK: the key survives docker compose down/up"
# The stolen volume: the same data without its key does not start.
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

# --- SRV-033: folders by their real names -------------------------------------
compose down -v --remove-orphans >/dev/null 2>&1

# The file of before: the films at /media, nothing else.
sed -e 's|^      - ${KINOLUNE_MEDIA:-/home}.*|      - ${KINOLUNE_MEDIA}:/media:ro|' \
    -e '/^      - \/\(mnt\|media\|srv\):/d' \
    -e '/ALPHA_MEDIA_\(ROOTS\|WHOLE_COMPUTER\|HOME\|MOVED\):/d' "$work/compose.yaml" > "$work/old.yaml"
[[ $(grep -c '/media:ro' "$work/old.yaml") == 1 ]] || { echo "FAIL: compose.yaml changed shape" >&2; exit 1; }
mkdir -p "$work/media/Film One (2020)"
head -c 200000 /dev/urandom > "$work/media/Film One (2020)/Film One (2020).mkv"
chmod -R a+rX "$work"

cat > "$work/api.py" <<'PY'
"""api.py HOST STEP: the calls of the web page. The token stays in /work."""
import json, os, ssl, sys, time, urllib.parse, urllib.request
host, step, media = sys.argv[1], sys.argv[2], os.environ["MEDIA"]
host = host if ":" in host else host + ":8487"
ctx = ssl._create_unverified_context()
def call(method, path, body=None, token=None):
    headers = {"Content-Type": "application/json"}
    if token:
        headers["Authorization"] = "Bearer " + token
    data = json.dumps(body).encode() if body is not None else None
    request = urllib.request.Request(f"https://{host}/api/v1/{path}", data, headers, method=method)
    with urllib.request.urlopen(request, context=ctx, timeout=10) as r:
        return json.loads(r.read() or b"null")
def login():
    return call("POST", "auth/login", {"name": "anna", "password": "a long home password"})["access_token"]
def scanned(token):
    for _ in range(60):
        s = call("GET", "libraries/status", token=token)
        if not s["scan"] and not s["queued_scans"] and s["libraries"][0]["last_scan_finished_ms"]:
            return s["libraries"][0]
        time.sleep(1)
    sys.exit(f"no end of the scan: {s}")
if step == "old":
    call("POST", "auth/setup", {"name": "anna", "password": "a long home password", "setup_code": os.environ["CODE"]})
    token = login()
    roots = call("GET", "folders/roots", token=token)
    assert roots["container"] and [r["path"] for r in roots["roots"]] == ["/media"], roots
    # The page says what the folder is on the computer (the end of it at least).
    assert roots["roots"][0]["real_path"].endswith(os.path.basename(media.rstrip("/"))), roots
    call("POST", "libraries", {"name": "Films", "path": "/media", "content": "video"}, token)
    lib = scanned(token)
    assert lib["files"] == 1, lib
    json.dump(lib, open("/work/lib.json", "w"))
elif step == "new":
    token, was = login(), json.load(open("/work/lib.json"))
    lib = scanned(token)
    assert (lib["path"], lib["id"], lib["files"]) == (media, was["id"], 1), lib
    assert "real_path" not in lib, lib
    roots = [r["path"] for r in call("GET", "folders/roots", token=token)["roots"]]
    assert media in roots or any(media.startswith(r) for r in roots), roots
elif step == "table":
    more = os.environ["MORE"]
    call("POST", "auth/setup", {"name": "anna", "password": "a long home password", "setup_code": os.environ["CODE"]})
    roots = call("GET", "folders/roots", token=login())
    assert roots["not_there"] == [more.replace("/more", "/moer")], roots
    listing = call("GET", "folders?path=" + urllib.parse.quote(more), token=login())
    assert listing["path"] == more, listing
elif step == "none":
    call("POST", "auth/setup", {"name": "anna", "password": "a long home password", "setup_code": os.environ["CODE"]})
    roots = call("GET", "folders/roots", token=login())
    assert roots["container"] and roots["roots"] == [], roots
PY
mkdir -p "$work/state"
chmod 777 "$work/state"
ask() { # HOST STEP CODE
    docker run --rm --name "$prefix-ask" --network "$net" -e "MEDIA=$work/media" -e "MORE=${MORE:-}" -e "CODE=$3" \
        -v "$work/api.py:/api.py:ro" -v "$work/state:/work" "$probe_image" python3 -I /api.py "$1" "$2"
}
older() { KINOLUNE_IMAGE="$image" KINOLUNE_MEDIA="$work/media" docker compose -p "$prefix" -f "$work/old.yaml" "$@"; }
older up -d >/dev/null 2>&1
wait_health '"setup_required":true' || { older logs >&2; echo "FAIL: the server of the older file" >&2; exit 1; }
code=$(older exec -T kinolune-server cat /var/lib/kinolune-server/setup-code.txt)
ask "$prefix-server" old "$code" || { older logs >&2; echo "FAIL: the library at /media" >&2; exit 1; }
echo "OK: a server with the films at /media says what that folder is on the computer"
compose up -d >/dev/null 2>&1
wait_health '"status":"ok"' || { compose logs >&2; echo "FAIL: the new file" >&2; exit 1; }
ask "$prefix-server" new - || { compose logs >&2; echo "FAIL: the library did not follow its folder" >&2; exit 1; }
compose logs kinolune-server 2>&1 | grep 'library follows its folder' >/dev/null \
    || { compose logs >&2; echo "FAIL: the log does not say that the library moved" >&2; exit 1; }
echo "OK: with the new file the library is at its real place, the same library"

# Nothing was given to the container: it says so instead of an empty list.
docker run -d --name "$prefix-bare" --network "$net" "$image" >/dev/null
for _ in $(seq 1 30); do
    code=$(docker exec "$prefix-bare" cat /var/lib/kinolune-server/setup-code.txt 2>/dev/null) && [[ $code ]] && break
    sleep 1
done
sleep 2
ask "$prefix-bare" none "$code" || { docker logs "$prefix-bare" >&2; echo "FAIL: a container without folders" >&2; exit 1; }
echo "OK: a container without folders knows that it has none"

# The table of the guide: one more folder, another port, the data in a folder
# of one's own. And a folder with a mistake in its name is named in the log and
# on the page.
mkdir -p "$work/more" "$work/data"
docker run --rm -v "$work/data:/d" "$probe_image" chown 10001:10001 /d
sed -e "s#^\( *\)- /srv:/srv#&\n\1- $work/more:$work/more#" \
    -e "s#\(ALPHA_MEDIA_ROOTS: .*\)#\1:$work/more:$work/moer#" \
    -e "s#^\( *\)\# ALPHA_MEDIA_LISTEN: .*#\1ALPHA_MEDIA_LISTEN: 0.0.0.0:9000#" \
    -e "s#- kinolune-data:/var/lib/kinolune-server#- $work/data:/var/lib/kinolune-server#" \
    "$work/compose.yaml" > "$work/table.yaml"
compose down >/dev/null 2>&1
table() { KINOLUNE_IMAGE="$image" KINOLUNE_MEDIA="$work/media" HOME="$work" docker compose -p "$prefix" -f "$work/table.yaml" "$@"; }
table up -d >/dev/null 2>&1
for _ in $(seq 1 30); do
    code=$(table exec -T kinolune-server cat /var/lib/kinolune-server/setup-code.txt 2>/dev/null) && [[ $code ]] && break
    sleep 1
done
sleep 2
docker run --rm -v "$work/data:/d:ro" "$probe_image" test -f /d/library.sqlite3 || { table logs >&2; echo "FAIL: the data are not in the folder that was named" >&2; exit 1; }
table logs kinolune-server 2>&1 | grep 'no such folder' | grep -F "$work/moer" >/dev/null \
    || { table logs >&2; echo "FAIL: the log does not name the folder that is not there" >&2; exit 1; }
MORE="$work/more" ask "$prefix-server:9000" table "$code" || { table logs >&2; echo "FAIL: the lines of the table" >&2; exit 1; }
table down >/dev/null 2>&1
docker run --rm -v "$work/data:/d" "$probe_image" sh -c 'rm -rf /d/* /d/.[!.]*'
echo "OK: one more folder, another port, the data in a folder of one's own; a wrong name is named"
