#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# The Docker way of packaging/server/install-server.sh (SRV-026) on a clean
# Ubuntu: a container boots systemd with Docker and a user `anna` inside, so
# nothing is announced or opened on the real network. As a beginner does it,
# with the one line from the documentation and a terminal:
#   1. Docker is not running, then not allowed: the script says what to do;
#   2. the install: plan, question, addresses, QR code, setup code; no root,
#      no write access; port 8487 taken by another program -> the next one;
#   3. the computer reboots and the server comes back;
#   4. the same line again updates it, keeps the data, port and folders;
#      an image that does not start gives the old server back, also after it
#      ruined the database (SRV-027), and so does the next run after an
#      update that was killed;
#   5. --uninstall keeps the data, installing again brings it back, --purge
#      deletes it;
#   6. behind a bridge (as on Docker Desktop) the page gets the address;
#   7. without Docker: the system service through sudo (with <tarball>).
#
#   packaging/server/test/docker-install-smoke.sh <server image> [tarball] [name-prefix]
#
# KEEP=1 leaves the computer running after step 4 (tools/qa/srv026_live.sh).
# Needs privileged containers.
set -euo pipefail

image=${1:?usage: docker-install-smoke.sh <server image> [kinolune-server-*.tar.gz] [name-prefix]}
tarball=${2:-}
prefix=${3:-kinolune-docker-smoke}
here=$(cd "$(dirname "$0")/.." && pwd)
repo=$(cd "$here/../.." && pwd)
ctr=$prefix-home
work=$(mktemp -d)
kept=
cleanup() {
    rm -rf "$work"
    [[ -z $kept ]] || return 0
    docker rm -fv "$ctr" >/dev/null 2>&1 || true
    docker network rm "$prefix" >/dev/null 2>&1 || true
}
trap cleanup EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

cat > "$work/Dockerfile" <<'DOCKERFILE'
FROM ubuntu:24.04
RUN apt-get update -qq \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
      systemd systemd-sysv dbus docker.io iptables curl ca-certificates sudo acl iproute2 python3 bsdutils >/dev/null \
 && rm -rf /var/lib/apt/lists/* \
 && useradd -m -s /bin/bash anna && echo 'anna ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/anna \
 && systemctl mask systemd-resolved systemd-networkd
STOPSIGNAL SIGRTMIN+3
CMD ["/usr/lib/systemd/systemd"]
DOCKERFILE
docker build -q -t kinolune-docker-smoke-home "$work" >/dev/null
docker network inspect "$prefix" >/dev/null 2>&1 || docker network create --internal "$prefix" >/dev/null
docker rm -fv "$ctr" >/dev/null 2>&1 || true
docker run -d --name "$ctr" --hostname attic --network "$prefix" --privileged --cgroupns=private \
    --tmpfs /run --tmpfs /run/lock -v /var/lib/docker -v /var/lib/containerd kinolune-docker-smoke-home >/dev/null

boot() {
    for _ in $(seq 1 90); do
        state=$(docker exec "$ctr" systemctl is-system-running 2>/dev/null || true)
        [[ $state == running || $state == degraded ]] && return 0
        sleep 1
    done
    fail "systemd did not boot ($state)"
}
root() { docker exec "$ctr" "$@"; }
anna() { docker exec -u anna -e HOME=/home/anna -e LANG=C.UTF-8 -w /home/anna "$ctr" "$@"; }
# The documented line at a terminal; $1: what she answers, the rest: options.
line() {
    local answer=$1; shift
    local args=""; [[ $# -eq 0 ]] || args=" -s -- $*"
    printf '%s\n' "$answer" | docker exec -i -u anna -e HOME=/home/anna -e LANG=C.UTF-8 -e TERM=xterm-256color \
        -e KINOLUNE_IMAGE="${use_image:-$image}" -e KINOLUNE_INSTALLER_URL=file:///srv/install-server.sh \
        -e KINOLUNE_NETWORK="${use_network:-}" -e KINOLUNE_HEALTH_TIMEOUT="${use_timeout:-60}" -w /home/anna "$ctr" \
        script -qec "curl -fsSL file:///srv/install-server.sh | sh$args" /dev/null
}
health() { root curl -fsk --max-time 3 "https://127.0.0.1:$1/health"; }
wait_health() {
    for _ in $(seq 1 60); do health "$1" 2>/dev/null | grep '"status":"ok"' >/dev/null && return 0; sleep 1; done
    root docker logs --tail 30 kinolune-server >&2 || true
    fail "no answer on port $1"
}

boot
docker cp -q "$here/install-server.sh" "$ctr:/srv/install-server.sh"
root chmod 0644 /srv/install-server.sh
"$repo/tools/qa/web-setup/media.sh" "$work/Videos"
docker cp -q "$work/Videos" "$ctr:/home/anna/Videos"
root chown -R anna:anna /home/anna
root chmod 0750 /home/anna
docker save "$image" | docker exec -i "$ctr" docker load -q >/dev/null

echo "--- 1. what is wrong, in words"
root systemctl stop docker.socket docker
line n > "$work/1a.log" 2>&1 && fail "went on with a stopped Docker after «no»"
grep -q 'not running. Start it' "$work/1a.log" || { cat "$work/1a.log"; fail "no word about a stopped Docker"; }
root systemctl start docker
root rm /etc/sudoers.d/anna
line y > "$work/1b.log" 2>&1 < /dev/null && fail "installed without the right to use Docker"
grep -q 'neither Docker nor sudo' "$work/1b.log" || { cat "$work/1b.log"; fail "no word about the missing rights"; }
root sh -c 'echo "anna ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/anna'
root usermod -aG docker anna
line n > "$work/1c.log" && fail "went on after «no»"
root docker container inspect kinolune-server >/dev/null 2>&1 && fail "something was created after «no»"
line y --media /nowhere > "$work/1d.log" && fail "a missing folder was accepted"
grep -q 'there is no folder /nowhere' "$work/1d.log" || fail "no word about the missing folder"
echo "OK: stopped Docker, no rights, «no», a missing folder"

echo "--- 2. install, port 8487 is taken"
root systemd-run -q --unit squatter python3 -m http.server 8487
for _ in $(seq 30); do root curl -s -o /dev/null http://127.0.0.1:8487/ && break; sleep 1; done
line y --port 8487 > "$work/2a.log" && fail "a taken --port was accepted"
grep -q "port 8487 is taken by another program" "$work/2a.log" || { cat "$work/2a.log"; fail "no word about the taken port"; }
start=$(date +%s)
line y | tee "$work/2.log"
echo "installed in $(($(date +%s) - start)) s (the image was there already)"
grep -q 'uses 8488' "$work/2.log" || fail "did not take the next port"
grep -q 'what other users of this computer may read' "$work/2.log" || fail "the plan does not say what the server sees"
grep -q 'http://localhost:8488' "$work/2.log" || fail "no address for this computer"
ip=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$ctr")
grep -q "http://$ip:8488" "$work/2.log" || fail "no address for other devices"
grep -q '█' "$work/2.log" || fail "no QR code"
code=$(root docker exec kinolune-server cat /var/lib/kinolune-server/setup-code.txt)
grep -qF "Setup code: $code" "$work/2.log" || fail "no setup code"
wait_health 8488
[[ $(root docker inspect -f '{{.HostConfig.Privileged}} {{.HostConfig.CapDrop}}' kinolune-server) == 'false [ALL]' ]] && [[ $(root docker exec kinolune-server sed -n -e 's/^Uid:\t*//p' -e 's/^CapEff:\t*//p' /proc/1/status | tr -s '\t\n' ' ') == '10001 10001 10001 10001 0000000000000000 ' ]] || fail "the container has more rights than it needs"
root docker exec -u 10001 kinolune-server ls /home/anna/Videos/Films >/dev/null || fail "the server cannot read the films at home"
root docker exec -u 10001 kinolune-server touch /home/anna/Videos/x 2>/dev/null && fail "the server can write to the films"
echo "OK: plan, port, addresses, QR code, setup code; reads the films, cannot change them"

echo "--- 3. reboot"
docker restart "$ctr" >/dev/null
boot
wait_health 8488
[[ $(root docker exec kinolune-server cat /var/lib/kinolune-server/setup-code.txt) == "$code" ]] || fail "the printed setup code stopped working"
echo "OK: the server came back after a reboot, the printed setup code is still good"

echo "--- 4. update"
id_before=$(root docker exec kinolune-server sha256sum /var/lib/kinolune-server/tls/server.crt /var/lib/kinolune-keys/secrets.key)
line y > "$work/4.log"
grep -q 'updated and running' "$work/4.log" || { cat "$work/4.log"; fail "no update message"; }
wait_health 8488
[[ $(root docker exec kinolune-server sha256sum /var/lib/kinolune-server/tls/server.crt /var/lib/kinolune-keys/secrets.key) == "$id_before" ]] || fail "the server lost its identity"
root docker exec -u 10001 kinolune-server ls /home/anna/Videos/Films >/dev/null || fail "the folders were lost"
root docker container inspect kinolune-server-previous >/dev/null 2>&1 && fail "the old container is left"
printf 'FROM %s\nENTRYPOINT ["/bin/false"]\n' "$image" | docker build -q -t kinolune-docker-smoke-broken - >/dev/null
docker save kinolune-docker-smoke-broken | docker exec -i "$ctr" docker load -q >/dev/null
use_image=kinolune-docker-smoke-broken use_timeout=5 line y > "$work/4b.log" && fail "a broken update was called a success"
grep -q 'the old one is back' "$work/4b.log" || { cat "$work/4b.log"; fail "no word about the failed update"; }
wait_health 8488
# A new version that got as far as the data: the old one must get them back
# as they were (an older server cannot open a migrated database).
sums() { root docker exec kinolune-server sh -c 'cd /var/lib/kinolune-server && sha256sum secrets.enc devices.json tls/server.crt setup-code.txt'; }
sums_before=$(sums)
printf 'FROM %s\nENTRYPOINT ["/bin/sh", "-c", "cd /var/lib/kinolune-server; for f in *.sqlite3 secrets.enc; do echo ruined > $f; done; sleep %s; exit 1"]\n' "$image" 1 | docker build -q -t kinolune-docker-smoke-ruin - >/dev/null
printf 'FROM %s\nENTRYPOINT ["/bin/sh", "-c", "cd /var/lib/kinolune-server; for f in *.sqlite3 secrets.enc; do echo ruined > $f; done; sleep %s; exit 1"]\n' "$image" 600 | docker build -q -t kinolune-docker-smoke-hang - >/dev/null
docker save kinolune-docker-smoke-ruin kinolune-docker-smoke-hang | docker exec -i "$ctr" docker load -q >/dev/null
use_image=kinolune-docker-smoke-ruin line y > "$work/4c.log" && fail "an update that ruined the data was called a success"
grep -q 'the old one is back and works' "$work/4c.log" || { cat "$work/4c.log"; fail "the old server did not come back after its data were ruined"; }
[[ $(sums) == "$sums_before" ]] || fail "the data did not come back as they were"
use_image=kinolune-docker-smoke-hang line y > "$work/4d.log" 2>&1 &
for _ in $(seq 60); do root docker container inspect kinolune-server-previous >/dev/null 2>&1 && break; sleep 0.5; done
sleep 3
root pkill -9 -u anna -x sh || true
wait $! || true
line y > "$work/4e.log" || { cat "$work/4e.log"; fail "no update after an interrupted one"; }
grep -q 'was interrupted' "$work/4e.log" || fail "no word about the interrupted update"
wait_health 8488
[[ $(sums) == "$sums_before" ]] || fail "the data did not survive an interrupted update"
[[ $(root docker ps -aq | wc -l) == 1 ]] || fail "containers of the updates are left"
echo "OK: updated with the same data, port and folders; a broken version, ruined data and a killed update give the old one back"
if [[ -n ${KEEP:-} ]]; then
    kept=1
    echo "KEEP: container $ctr, http://$ip:8488, setup code $code"
    exit 0
fi

echo "--- 5. uninstall"
line y --uninstall > "$work/5.log"
root docker container inspect kinolune-server >/dev/null 2>&1 && fail "the container is left"
grep -q 'kinolune-server-data' "$work/5.log" || fail "no word about the data"
root systemctl stop squatter 2>/dev/null || true # gone with the reboot
# As on a real computer: mounts are shared, a disk plugged in later shows up.
root mount --make-rshared /
line y > /dev/null
root sh -c 'mkdir -p /media/usb && mount -t tmpfs tmpfs /media/usb && touch /media/usb/later'
root docker exec -u 10001 kinolune-server ls /media/usb/later >/dev/null || fail "a disk plugged in later is not seen"
root umount /media/usb
wait_health 8487
[[ $(root docker exec kinolune-server sha256sum /var/lib/kinolune-server/tls/server.crt /var/lib/kinolune-keys/secrets.key) == "$id_before" ]] || fail "the data did not come back"
line no --uninstall --purge > /dev/null && fail "deleted the data without a yes"
line yes --uninstall --purge > /dev/null
[[ -z $(root docker volume ls -q --filter name=kinolune) ]] || fail "--purge left the data"
echo "OK: --uninstall keeps the data, --purge asks and deletes it"

echo "--- 6. behind a bridge, only one folder"
use_network=bridge line y --media Videos > "$work/6.log"
wait_health 8487
[[ $(root docker exec kinolune-server printenv ALPHA_MEDIA_ADDRESS ALPHA_MEDIA_ROOTS | tr '\n' ' ') == "$ip:8487 /home/anna/Videos " ]] || fail "wrong address or folders"
line yes --uninstall --purge > /dev/null
echo "OK: the address is given to the server, only the named folder is mounted"

if [[ -n $tarball ]]; then
    echo "--- 7. without Docker: the system service"
    root sh -c 'systemctl disable --now docker.socket docker >/dev/null 2>&1; rm -f /usr/bin/docker'
    docker cp -q "$tarball" "$ctr:/srv/server.tar.gz"
    root chmod 0644 /srv/server.tar.gz
    line y --from-file /srv/server.tar.gz --media Videos | tee "$work/7.log"
    grep -q 'installed as a system service' "$work/7.log" || fail "no plan"
    [[ $(grep -c 'installed as a system service' "$work/7.log") == 1 ]] || fail "the plan was shown twice"
    grep -q 'http://localhost:8487' "$work/7.log" || fail "no page address"
    wait_health 8487
    root su -s /bin/sh kinolune-server -c 'cat /home/anna/Videos/Films/*.mkv' >/dev/null || fail "the service cannot read the films"
    root su -s /bin/sh kinolune-server -c 'touch /home/anna/Videos/x' 2>/dev/null && fail "the service can write to the films"
    line y --uninstall >/dev/null
    root test ! -e /usr/local/bin/alpha-media || fail "the program is left"
    echo "OK: the service through sudo"
fi
echo "OK: install-server.sh with Docker on a clean Ubuntu"
