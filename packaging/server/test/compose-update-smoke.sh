#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# install-server.sh updates a server that stands in somebody's own compose
# file (SRV-035): the number in the file changes and nothing else, the data
# stay; a version that does not start, one that ruins the data and an update
# that was killed give the old server and the old file back; a file changed by
# hand since the start is left alone; `latest` stays `latest`. And at night
# (--nightly on): the timer's service installs a signed release, leaves an
# unsigned one, a server that is in use and one switched off in the app alone,
# and tries a version that did not start only once.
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

echo "--- 5b. a file from before alpha.5 (BUG-752)"
# It takes every right and gives none back; the image starts as root.
root docker compose --project-directory /home/anna/server -f /home/anna/server/compose.yaml stop >/dev/null 2>&1
root sed -i -e '/cap_add:/,/DAC_OVERRIDE/d' -e "s|image: .*|image: $repo:9.0.1 # mine|" -e '/^    container_name:/a\    user: "10001:10001"' /home/anna/server/compose.yaml
up
wait_health
# As the server ran there before: the same user, said by the old image.
root sed -i '/^    user: "10001:10001"$/d' /home/anna/server/compose.yaml
version 9.0.7 'USER 10001:10001'
docker save "$repo:9.0.7" | docker exec -i "$ctr" docker load -q >/dev/null
docker rmi "$repo:9.0.7" >/dev/null
root sed -i "s|image: .*|image: $repo:9.0.7 # mine|" /home/anna/server/compose.yaml
up
wait_health
kept=$(file)
update 9.0.2 || fail "no update of a file without rights"
wait_health
[[ $(root docker container inspect -f '{{.Config.User}} {{.RestartCount}}' kinolune-server) == '10001:10001 0' ]] || fail "not the server's own user"
[[ $(file | grep -vF '    user: "10001:10001"') == "${kept/9.0.7/9.0.2}" && $(file | grep -cF '    user: "10001:10001"') == 1 ]] || fail "the file: $(file)"
# The line stays at the next update.
update 9.0.1 || fail "no second update"
wait_health
[[ $(file | grep -cF '    user: "10001:10001"') == 1 && $(runs) == "$repo:9.0.1" ]] || fail "the line is lost or there twice"
[[ $(sums) == "$before" ]] || fail "the data changed"
clean
root docker tag "$repo:9.0.2" "$repo:latest"
root sed -i "s|image: .*|image: $repo:latest|" /home/anna/server/compose.yaml
up
wait_health
echo "OK: the file gets the server's user, once"

echo "--- 6. at night"
# GitHub and cosign are played by files: this computer has no internet.
release() { # <number>
    root sh -c "mkdir -p /srv/releases && cd /srv/releases && cp /srv/install-server.sh . && echo sig > SHA256SUMS.cosign.bundle &&
        sha256sum install-server.sh > SHA256SUMS && printf '  \"tag_name\": \"%s\",\n' v99.0.0 server-v8.0.0 server-v$1 server-v9.9.9-alpha.1 > 'releases?per_page=100'"
    root sh -c "mkdir -p /etc/systemd/system/kinolune-server-night.service.d && printf '[Service]\nEnvironment=KINOLUNE_RELEASES=/srv/releases KINOLUNE_COSIGN=/srv/cosign KINOLUNE_NIGHT_WAIT=0 KINOLUNE_HEALTH_TIMEOUT=20 KINOLUNE_IMAGE=$repo:$1\n' > /etc/systemd/system/kinolune-server-night.service.d/test.conf && systemctl daemon-reload"
}
# A night has one start; here they follow each other, and after five in ten
# seconds systemd refuses. reset-failed begins its count anew.
night() { root systemctl reset-failed kinolune-server-night.service 2>/dev/null || true; root systemctl start kinolune-server-night.service || true; root journalctl -u kinolune-server-night.service -n 40 --no-pager -o cat > "$work/log"; }
says() { root docker run --rm --volumes-from kinolune-server:ro --entrypoint cat "$repo:9.0.2" /var/lib/kinolune-server/night-update.json; }
# shellcheck disable=SC2016 # expands there
root sh -c 'printf "%s\n" "#!/bin/sh" "[ ! -e /srv/unsigned ] || exit 1" "echo {\\\"docker-manifest-digest\\\":\\\"sha256:0\\\"}" > /srv/cosign; chmod +x /srv/cosign'
root sh /srv/install-server.sh --nightly on > "$work/log" 2>&1 || fail "--nightly on"
root systemctl -q is-active kinolune-server-night.timer || fail "no timer"
[[ $(says) == '{"result":"on","from":"9.0.2",'* ]] || fail "the server cannot say that it is on: $(says)"
release 9.0.2; night
[[ $(says) == '{"result":"current",'* && $(runs) == "$repo:latest" ]] || fail "an old or a test version looked newer"
release 9.0.3
root touch /srv/unsigned; night
[[ $(says) == '{"result":"unverified","from":"9.0.2","to":"9.0.3"'* ]] || fail "an unsigned release: $(says)"
root rm /srv/unsigned
root docker pause kinolune-server >/dev/null; night; root docker unpause kinolune-server >/dev/null
[[ $(says) == '{"result":"busy",'* ]] || fail "did not wait for a server that is in use: $(says)"
root docker exec kinolune-server touch /var/lib/kinolune-server/night-update.off; night
grep -q 'switched off in the app' "$work/log" || fail "the switch does nothing"
root docker exec kinolune-server rm /var/lib/kinolune-server/night-update.off
night
[[ $(says) == '{"result":"failed","from":"9.0.2","to":"9.0.3"'* ]] || fail "a bad version at night: $(says)"
wait_health
[[ $(sums) == "$before" ]] || fail "the data changed"
night
grep -q '9.0.3 did not start here' "$work/log" || fail "tried a bad version again"
version 9.0.6
docker save "$repo:9.0.6" | docker exec -i "$ctr" docker load -q >/dev/null
docker rmi "$repo:9.0.6" >/dev/null
release 9.0.6; night
[[ $(says) == '{"result":"updated","from":"9.0.2","to":"9.0.6"'* ]] || fail "no update at night: $(says)"
wait_health
[[ $(sums) == "$before" ]] || fail "the data changed"
clean
root sh /srv/install-server.sh --nightly off > "$work/log" 2>&1 || fail "--nightly off"
[[ -z $(root sh -c 'ls -d /etc/systemd/system/kinolune-server-night.timer /usr/local/lib/kinolune-server-night 2>/dev/null' || true) ]] || fail "--nightly off left something"
echo "OK: signed, free and switched on, or nothing"
