#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# install-server.sh updates a server that stands in somebody's own compose
# file (SRV-035): the number in the file changes and nothing else, the data
# stay; a version that does not start, one that ruins the data and an update
# that was killed give the old server and the old file back; a file changed by
# hand since the start is left alone; `latest` stays `latest`.
#
#   packaging/server/test/compose-update-smoke.sh <server image> [name-prefix]
#
# Runs in a computer of its own (a container with Docker inside), so nothing is
# announced on the real network. Needs privileged containers.
set -euo pipefail

image=${1:?usage: compose-update-smoke.sh <server image> [name-prefix]}
prefix=${2:-kinolune-compose-update}
here=$(cd "$(dirname "$0")/.." && pwd)
repo=ghcr.io/denishumen/kinolune-server
ctr=$prefix-home
work=$(mktemp -d)
cleanup() {
    docker rm -fv "$ctr" >/dev/null 2>&1 || true
    docker network rm "$prefix" >/dev/null 2>&1 || true
    rm -rf "$work"
}
trap cleanup EXIT
fail() { echo "FAIL: $*" >&2; [[ ! -f $work/log ]] || cat "$work/log" >&2; exit 1; }

cat > "$work/Dockerfile" <<'DOCKERFILE'
FROM ubuntu:24.04
RUN apt-get update -qq \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
      systemd systemd-sysv dbus docker.io docker-compose-v2 iptables curl ca-certificates sudo >/dev/null \
 && rm -rf /var/lib/apt/lists/* \
 && useradd -m -s /bin/bash anna \
 && systemctl mask systemd-resolved systemd-networkd
STOPSIGNAL SIGRTMIN+3
CMD ["/usr/lib/systemd/systemd"]
DOCKERFILE
docker build -q -t kinolune-compose-update-home "$work" >/dev/null
docker network inspect "$prefix" >/dev/null 2>&1 || docker network create --internal "$prefix" >/dev/null
docker rm -fv "$ctr" >/dev/null 2>&1 || true
docker run -d --name "$ctr" --hostname attic --network "$prefix" --privileged --cgroupns=private \
    --tmpfs /run --tmpfs /run/lock -v /var/lib/docker -v /var/lib/containerd kinolune-compose-update-home >/dev/null
root() { docker exec "$ctr" "$@"; }
for _ in $(seq 90); do root docker info >/dev/null 2>&1 && break; sleep 1; done

# The versions: the same server under other numbers, and two bad ones.
version() { # <number> <rest of the Dockerfile>
    printf 'FROM %s\nLABEL org.opencontainers.image.version=%s\n%s\n' "$image" "$1" "${2:-}" | docker build -q -t "$repo:$1" - >/dev/null
    tags+=("$repo:$1")
}
tags=()
version 9.0.1
version 9.0.2
version 9.0.3 'ENTRYPOINT ["/bin/false"]'
# shellcheck disable=SC2016 # expands in the container
version 9.0.4 'ENTRYPOINT ["/bin/sh", "-c", "cd /var/lib/kinolune-server; for f in *.sqlite3 secrets.enc; do echo ruined > $f; done; sleep 1; exit 1"]'
# shellcheck disable=SC2016
version 9.0.5 'ENTRYPOINT ["/bin/sh", "-c", "cd /var/lib/kinolune-server; for f in *.sqlite3 secrets.enc; do echo ruined > $f; done; sleep 600; exit 1"]'
docker save "${tags[@]}" | docker exec -i "$ctr" docker load -q >/dev/null
docker rmi "${tags[@]}" >/dev/null

docker cp -q "$here/install-server.sh" "$ctr:/srv/install-server.sh"
root install -d -o anna -g anna /home/anna/media /home/anna/server
# Our own file with a number in it, as people keep it, and a line of theirs.
sed -e "s|image: .*|image: $repo:9.0.1 # mine|" "$here/docker/compose.yaml" > "$work/compose.yaml"
docker cp -q "$work/compose.yaml" "$ctr:/home/anna/server/compose.yaml"
root chown -R anna:anna /home/anna/server
root chmod 0640 /home/anna/server/compose.yaml
file() { root cat /home/anna/server/compose.yaml; }
up() { root env HOME=/home/anna docker compose --project-directory /home/anna/server -f /home/anna/server/compose.yaml up -d >/dev/null 2>&1; }
wait_health() {
    for _ in $(seq 60); do root curl -fsk --max-time 3 https://127.0.0.1:8487/health 2>/dev/null | grep '"status":"ok"' >/dev/null && return 0; sleep 1; done
    fail "the server does not answer"
}
# As at night: root, with a home of its own.
update() { root env HOME=/root LANG=C.UTF-8 KINOLUNE_IMAGE="$repo:$1" KINOLUNE_HEALTH_TIMEOUT="${2:-60}" sh /srv/install-server.sh --docker --yes --no-open > "$work/log" 2>&1; }
sums() { root docker exec kinolune-server sh -c 'cd /var/lib/kinolune-server && sha256sum secrets.enc tls/server.crt setup-code.txt'; }
runs() { root docker container inspect -f '{{.Config.Image}}' kinolune-server; }
clean() {
    [[ -z $(root docker exec kinolune-server sh -c 'ls -d /var/lib/kinolune-server/.before-update* /var/lib/kinolune-server/.update* 2>/dev/null' || true) ]] || fail "the copy of the data is left"
    [[ -z $(root sh -c 'ls /home/anna/server/*before* 2>/dev/null' || true) ]] || fail "the copy of the file is left"
}

up
wait_health
before=$(sums)

echo "--- 1. update"
update 9.0.2 || fail "no update"
wait_health
[[ $(runs) == "$repo:9.0.2" ]] || fail "runs $(runs)"
[[ $(file) == "$(sed "s/9\.0\.1/9.0.2/" "$work/compose.yaml")" ]] || fail "more than the number changed in the file"
[[ $(root stat -c '%U %a' /home/anna/server/compose.yaml) == 'anna 640' ]] || fail "the file has another owner or rights"
[[ $(sums) == "$before" ]] || fail "the data changed"
clean
update 9.0.2 || fail "a second run failed"
grep -q 'up to date' "$work/log" || fail "no word that there is nothing new"
echo "OK: the number in the file, the same data"

echo "--- 2. bad versions"
for bad in 9.0.3 9.0.4; do
    update "$bad" 15 && fail "$bad was called a success"
    grep -q 'the old one is back and works' "$work/log" || fail "$bad: the old server did not come back"
    [[ $(runs) == "$repo:9.0.2" && $(file) == *"$repo:9.0.2 # mine"* ]] || fail "$bad: the old number did not come back"
    [[ $(sums) == "$before" ]] || fail "$bad: the data did not come back"
    clean
done
echo "OK: the old server, file and data are back"

echo "--- 3. an update that was killed"
update 9.0.5 &
for _ in $(seq 120); do [[ $(runs 2>/dev/null) == "$repo:9.0.5" ]] && break; sleep 0.5; done
sleep 3
root pkill -9 -f install-server.sh || true
wait $! || true
update 9.0.1 15 || fail "no update after a killed one"
grep -q 'was interrupted' "$work/log" || fail "no word about the killed update"
wait_health
[[ $(runs) == "$repo:9.0.1" && $(sums) == "$before" ]] || fail "not the server from before"
clean
echo "OK: the next run puts everything right"

echo "--- 4. a file changed by hand"
root sed -i 's/ALPHA_MEDIA_LOG: info/ALPHA_MEDIA_LOG: debug/' /home/anna/server/compose.yaml
update 9.0.2 && fail "applied changes of somebody else"
grep -q 'Nothing was changed' "$work/log" && [[ $(runs) == "$repo:9.0.1" ]] || fail "something was changed"
echo "OK: left alone"

echo "--- 5. latest"
root docker tag "$repo:9.0.1" "$repo:latest"
root sed -i "s|image: .*|image: $repo:latest|" /home/anna/server/compose.yaml
up
wait_health
update 9.0.3 15 && fail "a broken latest was called a success"
wait_health
[[ $(root docker container inspect -f '{{index .Config.Labels "org.opencontainers.image.version"}}' kinolune-server) == 9.0.1 ]] || fail "latest did not come back"
update 9.0.2 || fail "no update of latest"
wait_health
[[ $(runs) == "$repo:latest" && $(root docker container inspect -f '{{index .Config.Labels "org.opencontainers.image.version"}}' kinolune-server) == 9.0.2 ]] || fail "latest is not the new version"
file | grep -q "image: $repo:latest" || fail "latest became a number"
[[ $(sums) == "$before" ]] || fail "the data changed"
clean
echo "OK: latest stays latest"
