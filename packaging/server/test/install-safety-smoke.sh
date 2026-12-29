#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# What install-server.sh must never do to a stranger's computer (SRV-027).
# One case per way in which it once lost data, deleted what was not its own,
# ran somebody else's file or said something untrue; each case fails on the
# script from before its fix. A clean Ubuntu with systemd and Docker inside a
# container, without the internet; power cuts are kill -9 and a restart.
#
#   packaging/server/test/install-safety-smoke.sh <server image> [name-prefix]
#
# ONLY="case case" runs some of them; INSTALLER=<file> tries another script.
# Needs privileged containers.
set -euo pipefail

image=${1:?usage: install-safety-smoke.sh <server image> [name-prefix]}
prefix=${2:-kinolune-safety}
here=$(cd "$(dirname "$0")/.." && pwd)
installer=${INSTALLER:-$here/install-server.sh}
ctr=$prefix-home
work=$(mktemp -d)
cleanup() {
    rm -rf "$work"
    [[ -n ${KEEP:-} ]] && return 0
    docker rm -fv "$ctr" >/dev/null 2>&1 || true
    docker network rm "$prefix" >/dev/null 2>&1 || true
    docker rmi "$prefix-home" "$prefix-hang" "$prefix-slow" "$prefix-next" >/dev/null 2>&1 || true
}
trap cleanup EXIT

cat > "$work/Dockerfile" <<'DOCKERFILE'
FROM ubuntu:24.04
RUN apt-get update -qq \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
      systemd systemd-sysv dbus docker.io iptables ufw curl ca-certificates sudo acl iproute2 python3 bsdutils procps >/dev/null \
 && rm -rf /var/lib/apt/lists/* \
 && useradd -m -s /bin/bash anna && echo 'anna ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/anna \
 && systemctl mask systemd-resolved systemd-networkd
STOPSIGNAL SIGRTMIN+3
CMD ["/usr/lib/systemd/systemd"]
DOCKERFILE
docker build -q -t "$prefix-home" "$work" >/dev/null
docker network inspect "$prefix" >/dev/null 2>&1 || docker network create --internal "$prefix" >/dev/null
docker rm -fv "$ctr" >/dev/null 2>&1 || true
docker run -d --name "$ctr" --hostname attic --network "$prefix" --privileged --cgroupns=private --cpus 2 --memory 2g \
    --tmpfs /run --tmpfs /run/lock -v /var/lib/docker -v /var/lib/containerd "$prefix-home" >/dev/null

root() { docker exec -i "$ctr" "$@"; }
boot() {
    local state=
    for _ in $(seq 90); do
        state=$(root systemctl is-system-running 2>/dev/null || true)
        [[ $state == running || $state == degraded ]] && return 0
        sleep 1
    done
    echo "systemd did not boot ($state)" >&2
    return 1
}
reboot() { docker restart -t 3 "$ctr" >/dev/null; boot; }
fail() { echo "    $*" >&2; exit 1; }
boot

# --- things on the computer
root mkdir -p /srv/shim /srv/web
docker cp -q "$installer" "$ctr:/srv/install.sh"
# The package of the service, with the program and the libraries of the image.
mkdir -p "$work/pkg/k"
id=$(docker create "$image")
docker cp -q "$id:/usr/local/bin/alpha-media" "$work/pkg/k/"
docker cp -q "$id:/usr/lib/kinolune-server" "$work/pkg/k/kinolune-server"
docker rm "$id" >/dev/null
cp -r "$here/systemd" "$work/pkg/k/"
tar -C "$work/pkg" -czf "$work/server.tar.gz" k
docker cp -q "$work/server.tar.gz" "$ctr:/srv/server.tar.gz"
root chmod 0644 /srv/install.sh /srv/server.tar.gz

# A program put before the real one: cuts the power (kills the installer) when
# the command matches /srv/kill-at, or answers as /srv/shim/<name>.fake says.
root sh -c 'cat > /srv/shim/.shim && chmod 0755 /srv/shim/.shim && for c in docker runuser ln curl ip; do cp /srv/shim/.shim /srv/shim/$c; done' <<'SHIM'
#!/bin/sh
me=${0##*/}
if [ -e /srv/kill-at ]; then
    pat=$(cat /srv/kill-at)
    # shellcheck disable=SC2254
    case "$me $*" in $pat) rm /srv/kill-at; kill -9 $PPID; pkill -9 -f /srv/install.sh; exit 9 ;; esac
fi
[ ! -e "/srv/$me.fake" ] || . "/srv/$me.fake"
PATH=$(echo "$PATH" | sed 's|/srv/shim:||')
exec "$me" "$@"
SHIM

# The API of the server: owner, libraries.
root sh -c 'cat > /srv/api.py' <<'API'
import json, ssl, sys, urllib.request as u
tls = ssl._create_unverified_context()
who = {"name": "Lab", "password": "lab only password"}
def call(path, body=None, key=None):
    r = u.Request("https://127.0.0.1:8487" + path, data=json.dumps(body).encode() if body else None)
    r.add_header("Content-Type", "application/json")
    if key: r.add_header("Authorization", "Bearer " + key)
    return json.load(u.urlopen(r, context=tls, timeout=20))
what = sys.argv[1]
if what == "owner":
    key = call("/api/v1/auth/setup", who)["tokens"]["access_token"]
else:
    j = call("/api/v1/auth/login", who)
    key = (j.get("tokens") or j)["access_token"]
if what in ("owner", "add"):
    call("/api/v1/libraries", {"name": sys.argv[2], "path": sys.argv[3]}, key)
else:
    libs = call("/api/v1/libraries", key=key)
    libs = libs if isinstance(libs, list) else libs["libraries"]
    print(",".join(sorted(l["name"] for l in libs)))
API

# Server images: «hang» ruins the data and never answers, «slow» answers
# after a while, «next» is just another good one.
printf 'FROM %s\nENTRYPOINT ["/bin/sh", "-c", "cd /var/lib/kinolune-server; for f in *.sqlite3 secrets.enc; do echo ruined > $f; done; sleep 600"]\n' "$image" | docker build -q -t "$prefix-hang" - >/dev/null
printf 'FROM %s\nENTRYPOINT ["/bin/sh", "-c", "sleep 8; [ ! -e /var/lib/kinolune-server/.broken ] || exit 1; exec /usr/local/bin/alpha-media"]\n' "$image" | docker build -q -t "$prefix-slow" - >/dev/null
printf 'FROM %s\nLABEL next=1\n' "$image" | docker build -q -t "$prefix-next" - >/dev/null
docker tag "$image" "$prefix-good"
docker save "$prefix-good" "$prefix-hang" "$prefix-slow" "$prefix-next" | root docker load -q >/dev/null
docker rmi "$prefix-good" >/dev/null 2>&1 || true
# An update removes the image it replaced; with a second name it stays.
for i in good hang slow next; do root docker tag "$prefix-$i" "keep-$i"; done

# The same as packages of the service. /srv/x/k is the unpacked release.
root sh -s <<'PACK'
set -e
mkdir -p /srv/x /srv/films /srv/more && tar -xzf /srv/server.tar.gz -C /srv/x
cp /srv/x/k/alpha-media /srv/real && chmod 0755 /srv/real
pack() { # <name>, the program on stdin
    mkdir -p "/srv/x/$1/k"; cp -r /srv/x/k/systemd "/srv/x/$1/k/"
    { printf '#!/bin/sh\n[ "$1" = --version ] && { echo alpha-media 9.9.9; exit 0; }\ncd /var/lib/kinolune-server\n'; cat; } > "/srv/x/$1/k/alpha-media"
    chmod 0755 "/srv/x/$1/k/alpha-media"; tar -C "/srv/x/$1" -czf "/srv/$1.tar.gz" k
}
echo 'exit 1' | pack dead
echo 'for f in *.sqlite3 secrets.enc; do echo ruined > $f; done; ln -s /srv/target .failed-update; exit 1' | pack ruin
# Fails on the data it ruined, works on an empty folder.
echo '[ ! -e .once ] || exec /srv/real; : > .once; for f in *.sqlite3 secrets.enc; do echo ruined > $f; done; exit 1' | pack wreck
echo 'sleep 8; exec /srv/real' | pack slow
PACK

# --- words of the cases
D() { root env PATH="/srv/shim:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" LANG=C.UTF-8 KINOLUNE_IMAGE="${img-$prefix-good}" KINOLUNE_HEALTH_TIMEOUT="${wait:-40}" \
    sh /srv/install.sh --docker "$@" < /dev/null 2>&1; }
S() { root env PATH="/srv/shim:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" LANG=C.UTF-8 KINOLUNE_HEALTH_TIMEOUT="${wait:-40}" \
    sh /srv/install.sh --service "$@" < /dev/null 2>&1; }
SF() { S --yes --from-file "/srv/${pkg:-server}.tar.gz" "$@"; }
answers() {
    for _ in $(seq "${1:-40}"); do
        root curl -fsk --max-time 3 "https://${2:-127.0.0.1}:${3:-8487}/health" 2>/dev/null | grep '"status":"ok"' >/dev/null && return 0
        sleep 1
    done
    fail "the server does not answer"
}
api() { root python3 -I /srv/api.py "$@"; }
libraries() { local l; l=$(api list) || fail "cannot sign in: the accounts are lost"; [[ $l == "$1" ]] || fail "libraries: «$l», expected «$1»"; }
has() { grep -qF -- "$1" <<< "$2" || fail "no «$1» in: $2"; }
hasnt() { ! grep -qF -- "$1" <<< "$2" || fail "«$1» in: $2"; }
clean() {
    root sh -s >/dev/null 2>&1 <<'CLEAN' || true
systemctl disable --now kinolune-server; systemctl reset-failed kinolune-server
docker ps -aq | xargs -r docker rm -f; docker volume ls -q | xargs -r docker volume rm
umount /var/lib/kinolune-server/films
rm -rf /srv/*.fake /srv/kill-at /srv/target /var/lib/kinolune-server* /etc/kinolune-server* /etc/systemd/system/kinolune-server.service* \
    /usr/local/bin/alpha-media* /usr/local/lib/kinolune-server* /etc/sysusers.d/kinolune-server.conf /root/.config
userdel kinolune-server; systemctl daemon-reload
ufw --force reset; ufw --force disable
CLEAN
}

# --- Docker

case_docker_cut_before_new() { # weeks of work after a power cut
    D --yes --media /srv >/dev/null; answers; api owner Films /srv/films
    root sh -c 'echo "docker create *" > /srv/kill-at'
    img=$prefix-next D --yes >/dev/null && fail "the power was not cut"
    reboot; answers; api add Later /srv/more; libraries Films,Later
    img=$prefix-next D --yes >/dev/null; answers; libraries Films,Later
}
case_docker_cut_while_waiting() {
    D --yes --media /srv >/dev/null; answers; api owner Films /srv/films
    img=$prefix-slow D --yes >/dev/null & sleep 1
    for _ in $(seq 60); do root docker container inspect -f '{{.State.Running}}' kinolune-server-previous 2>/dev/null | grep -q false && root docker container inspect -f '{{.State.Running}}' kinolune-server 2>/dev/null | grep -q true && break; sleep 0.3; done
    root pkill -9 -f /srv/install.sh; wait || true
    reboot; answers; api add Later /srv/more
    root docker stop kinolune-server >/dev/null
    img=$prefix-next D --yes >/dev/null; answers; libraries Films,Later
}
case_docker_worked_then_broke() { # its data are newer than the copy, also when it is down
    D --yes --media /srv >/dev/null; answers; api owner Films /srv/films
    img=$prefix-slow D --yes >/dev/null & sleep 1
    for _ in $(seq 60); do root docker container inspect -f '{{.State.Running}}' kinolune-server-previous 2>/dev/null | grep -q false && root docker container inspect -f '{{.State.Running}}' kinolune-server 2>/dev/null | grep -q true && break; sleep 0.3; done
    root pkill -9 -f /srv/install.sh; wait || true
    answers; api add Later /srv/more
    root docker exec kinolune-server touch /var/lib/kinolune-server/.broken
    root docker stop kinolune-server >/dev/null
    out=$(img=$prefix-next D --yes) || fail "$out"; has .saved-before-update "$out"; answers; libraries Films,Later
}
case_docker_cut_in_rollback() { # the copy comes back, whole, at the next run
    D --yes --media /srv >/dev/null; answers; api owner Films /srv/films
    root sh -c 'echo "docker rename * kinolune-server" > /srv/kill-at'
    img=$prefix-hang wait=3 D --yes >/dev/null && fail "the power was not cut"
    reboot
    img=$prefix-next D --yes >/dev/null; answers; libraries Films
}
case_docker_two_updates() {
    D --yes --media /srv >/dev/null; answers; api owner Films /srv/films
    root docker exec kinolune-server sh -c 'head -c 700000000 /dev/zero > /var/lib/kinolune-server/big.bin'
    img=$prefix-next D --yes > "$work/a" & sleep 4
    img=$prefix-next D --yes > "$work/b" || true
    wait
    answers; libraries Films
    [[ $(root docker ps -aq | wc -l) == 1 ]] || fail "more than one container is left"
    cat "$work/a" "$work/b" | grep -q 'already running' || [[ $(grep -c 'updated and running' "$work/a" "$work/b" | grep -c ':1') == 2 ]] || fail "neither waited nor refused"
}
case_docker_two_installs() {
    img=$prefix-slow D --yes --media /srv > "$work/a" & sleep 1
    img=$prefix-slow D --yes --media /srv > "$work/b" || true
    wait || true
    answers 20
}
case_docker_foreign_previous() {
    D --yes --media /srv >/dev/null; answers; api owner Films /srv/films
    root docker run -d --name kinolune-server-previous -e MINE=yes --entrypoint sleep "$prefix-good" 9999 >/dev/null
    out=$(D --yes) && fail "went on beside a foreign container"
    has "is not ours" "$out"; answers; libraries Films
    D --uninstall >/dev/null
    root docker inspect -f '{{.Config.Env}}' kinolune-server-previous | grep -q MINE=yes || fail "the foreign container is gone"
}
case_docker_purge_in_use() {
    D --yes --media /srv >/dev/null; answers
    root docker run -d --name other -v kinolune-server-data:/d --entrypoint sleep "$prefix-good" 9999 >/dev/null
    out=$(D --uninstall --purge --yes) && fail "called it a success"
    hasnt "together with all data" "$out"; has other "$out"
}
case_docker_disk_away() {
    root mkdir -p /media/usb/films
    D --yes --media /srv --media /media/usb/films >/dev/null; answers
    root mv /media/usb /media/away
    out=$(D) && fail "forgot a folder without asking"
    has /media/usb/films "$out"; answers 1
    D --yes >/dev/null
    root mv /media/away /media/usb
    D --yes >/dev/null
    has /media/usb/films "$(root docker exec kinolune-server printenv ALPHA_MEDIA_ROOTS)"
}
case_docker_without_home() {
    root systemd-run -q --wait --pipe -E KINOLUNE_IMAGE="$prefix-good" sh -c 'cat /srv/install.sh | sh -s -- --docker --yes --media /srv' >/dev/null
    answers
}
case_docker_purge_names_its_kind() { # the printed advice must not delete the other server's data
    D --yes --media /srv >/dev/null
    root sh -c 'mkdir -p /var/lib/kinolune-server /etc/kinolune-server; echo x > /var/lib/kinolune-server/library.sqlite3; echo x > /etc/kinolune-server/secrets.key'
    out=$(D --uninstall); has "--docker --uninstall --purge" "$out"
    root sh -c 'cat /srv/install.sh | sh -s -- --uninstall --purge --yes' >/dev/null 2>&1 && fail "guessed which data to delete"
    root test -s /etc/kinolune-server/secrets.key || fail "the data of the service are gone"
    [[ $(root docker volume ls -q | wc -l) == 2 ]] || fail "the data of the container are gone"
}
case_docker_says_test_build() {
    root sh -c "printf 'FROM $prefix-good\nLABEL app.kinolune.web-setup=0\n' | docker build -q -t ghcr.io/denishumen/kinolune-server:latest - && docker tag $prefix-good ghcr.io/denishumen/kinolune-server:edge" >/dev/null
    root sh -c "echo '[ \"\$1\" != pull ] || exit 0' > /srv/docker.fake"
    has "test build" "$(img='' D --yes --media /srv)"
}
case_docker_desktop_truth() {
    out=$(root env KINOLUNE_NETWORK=bridge KINOLUNE_IMAGE="$prefix-good" sh /srv/install.sh --docker --yes --media /srv < /dev/null 2>&1)
    has "do not forward port" "$out"; hasnt "only your home network" "$out"; hasnt "found automatically" "$out"
}
case_docker_public_address() {
    root sh -c 'echo "echo \"1.1.1.1 dev eth0 src 198.51.100.2 uid 0\"; exit 0" > /srv/ip.fake'
    out=$(D --yes --media /srv)
    has "refuses connections from the internet" "$out"; hasnt "http://198.51.100.2" "$out"; hasnt "found automatically" "$out"
}
case_docker_behind_proxy() {
    out=$(root env http_proxy=http://127.0.0.1:9 https_proxy=http://127.0.0.1:9 KINOLUNE_HEALTH_TIMEOUT=20 KINOLUNE_IMAGE="$prefix-good" sh /srv/install.sh --docker --yes --media /srv < /dev/null 2>&1) || fail "$out"
    has "uses a proxy" "$(root env https_proxy=http://127.0.0.1:9 KINOLUNE_IMAGE=127.0.0.1:9/nothing sh /srv/install.sh --docker --yes < /dev/null 2>&1)"
}

# --- service

case_service_cut_while_waiting() {
    SF >/dev/null; answers; api owner Films /srv/films
    pkg=slow SF >/dev/null & sleep 1
    for _ in $(seq 60); do root grep -q 9.9.9 /usr/local/bin/alpha-media 2>/dev/null && root systemctl -q is-active kinolune-server && break; sleep 0.3; done
    root pkill -9 -f /srv/install.sh; wait || true
    reboot; answers; api add Later /srv/more
    root systemctl stop kinolune-server
    SF >/dev/null; answers; libraries Films,Later
}
case_service_worked_then_broke() {
    SF >/dev/null; answers; api owner Films /srv/films
    pkg=slow SF >/dev/null & sleep 1
    for _ in $(seq 60); do root grep -q 9.9.9 /usr/local/bin/alpha-media 2>/dev/null && root systemctl -q is-active kinolune-server && break; sleep 0.3; done
    root pkill -9 -f /srv/install.sh; wait || true
    answers; api add Later /srv/more
    root sh -c 'systemctl stop kinolune-server; printf "#!/bin/sh\nexit 1\n" > /usr/local/bin/alpha-media'
    out=$(SF) || fail "$out"; has .saved-before-update "$out"; answers; libraries Films,Later
}
case_service_cut_in_rollback() {
    SF >/dev/null; answers; api owner Films /srv/films
    # The first command that puts the copy back: tar as the server's user.
    root sh -c 'echo "runuser *tar -xpf*" > /srv/kill-at'
    [[ -z ${INSTALLER:-} ]] || root sh -c 'echo "ln .before-update*" > /srv/kill-at'
    pkg=wreck wait=5 SF >/dev/null && fail "the power was not cut"
    root test ! -e /srv/kill-at || fail "the power was not cut"
    reboot; sleep 5
    SF >/dev/null; answers; libraries Films
}
case_service_two_at_once() {
    SF >/dev/null; answers; api owner Films /srv/films
    pkg=slow SF > "$work/a" & sleep 3
    SF > "$work/b" || true
    wait || true
    answers; libraries Films
    has "already running" "$(cat "$work/a" "$work/b")"
}
case_service_media_with_space() {
    SF >/dev/null; answers
    root sh -c 'rm -rf "/srv/my" "/srv/my films"; mkdir -m 0700 /srv/my; mkdir -m 0750 "/srv/my films"; echo x > "/srv/my films/a.mkv"'
    root timeout 60 env KINOLUNE_HEALTH_TIMEOUT=20 sh /srv/install.sh --service --yes --from-file /srv/server.tar.gz --media '/srv/my films' >/dev/null 2>&1 < /dev/null || fail "did not finish"
    answers
    root getfacl -p /srv/my | grep -q kinolune-server && fail "access to another folder was given"
    root su -s /bin/sh kinolune-server -c 'cat "/srv/my films/a.mkv"' >/dev/null || fail "no access to the folder"
}
case_service_purge_keeps_films() {
    SF >/dev/null; answers
    root sh -c 'mkdir -p /srv/disk /var/lib/kinolune-server/films; echo film > /srv/disk/only-copy.mkv; mount --bind /srv/disk /var/lib/kinolune-server/films'
    out=$(S --uninstall --purge --yes) && fail "called it a success"
    root test -s /srv/disk/only-copy.mkv || fail "THE FILM IS GONE"
    has /var/lib/kinolune-server/films "$out"; answers 1
    root umount /var/lib/kinolune-server/films
    has "together with all data" "$(S --uninstall --purge --yes)"
    root test ! -e /var/lib/kinolune-server || fail "data left"
}
case_service_purge_of_a_link() {
    SF >/dev/null; answers
    root sh -c 'systemctl stop kinolune-server; mkdir -p /srv/big; rm -rf /srv/big/k; mv /var/lib/kinolune-server /srv/big/k; ln -s /srv/big/k /var/lib/kinolune-server'
    out=$(S --uninstall --purge --yes) && fail "called it a success"
    has /srv/big/k "$out"; hasnt "together with all data" "$out"
}
case_service_failed_install_keeps_yours() {
    root sh -c 'mkdir -p /etc/kinolune-server /etc/systemd/system/kinolune-server.service.d; echo mykey > /etc/kinolune-server/secrets.key; echo "# mine" > /etc/kinolune-server/server.toml; printf "[Service]\nNice=5\n" > /etc/systemd/system/kinolune-server.service.d/mine.conf; echo mine > /usr/local/bin/alpha-media'
    out=$(pkg=dead wait=5 SF) && fail "a dead program was installed over a foreign one"
    has "did not install it" "$out"
    root rm /usr/local/bin/alpha-media
    out=$(pkg=dead wait=5 SF) && fail "a dead program was called a success"
    has "did not start" "$out"
    root sh -c 'grep -q mykey /etc/kinolune-server/secrets.key && test -s /etc/kinolune-server/server.toml && test -s /etc/systemd/system/kinolune-server.service.d/mine.conf' || fail "files from before are gone"
    root sh -c 'test ! -e /usr/local/bin/alpha-media && test ! -e /var/lib/kinolune-server && test ! -e /etc/systemd/system/kinolune-server.service && ! getent passwd kinolune-server' || fail "something of ours is left"
}
case_service_uninstall_keeps_dropins() {
    SF >/dev/null; root sh -c 'printf "[Service]\nNice=5\n" > /etc/systemd/system/kinolune-server.service.d/mine.conf'
    S --uninstall >/dev/null
    root test -s /etc/systemd/system/kinolune-server.service.d/mine.conf || fail "a drop-in of the person is gone"
}
case_service_link_of_the_server() { # the new version, or who broke into it, lays a link
    SF >/dev/null; answers; api owner Films /srv/films
    # An image from before the keeper has none (SRV-030).
    keeper=$(root systemctl is-active kinolune-server-keeper || true)
    root mkdir -m 0700 /srv/target
    out=$(pkg=ruin wait=5 SF) && fail "a dead program was called a success"
    has "back and works" "$out"
    [[ -z $(root ls -A /srv/target) ]] || fail "root moved files through the link"
    answers; libraries Films
    [[ $keeper != active || $(root systemctl is-active kinolune-server-keeper) == active ]] || fail "the keeper of the old version is not back"
}
case_service_firewall() {
    root sh -c 'ufw --force enable && ufw allow from 192.168.0.0/16 to any port 5353 proto udp comment "my avahi"' >/dev/null
    SF >/dev/null
    root ufw status | grep 8487 >/dev/null || fail "the port was not opened"
    root ufw status | grep 'my avahi' >/dev/null || fail "the person's rule was renamed"
    SF --port 9000 >/dev/null
    root ufw status | grep 8487 >/dev/null && fail "the old port stays open"
    root ufw status | grep 9000 >/dev/null || fail "the new port was not opened"
    S --uninstall --purge --yes >/dev/null
    [[ $(root ufw show added | grep -c '^ufw') == 1 ]] || fail "rules are left or lost: $(root ufw show added)"
    root ufw show added | grep 'my avahi' >/dev/null || fail "the person's rule is gone"
    SF --no-firewall >/dev/null; SF >/dev/null
    [[ $(root ufw show added | grep -c '^ufw') == 1 ]] || fail "an update opened what --no-firewall kept shut"
}
case_service_own_address() {
    SF >/dev/null; answers
    ip=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$ctr")
    root sh -c "echo ALPHA_MEDIA_LISTEN=$ip:8487 >> /etc/kinolune-server/env; systemctl restart kinolune-server"
    answers 20 "$ip"
    wait=10 SF >/dev/null || fail "an update of a working server failed"
    root sed -i 's/^ALPHA_MEDIA_LISTEN=.*/ALPHA_MEDIA_LISTEN=127.0.0.1:8487/' /etc/kinolune-server/env; root systemctl restart kinolune-server
    SF --port 9000 >/dev/null
    has 127.0.0.1:9000 "$(root ss -ltn)"; hasnt 0.0.0.0:9000 "$(root ss -ltn)"
}
case_service_file_named_sh() {
    root su anna -c 'rm -rf /tmp/shared; mkdir /tmp/shared; printf "#!/bin/sh\necho owned > /srv/owned\n" > /tmp/shared/sh'
    root rm -f /srv/owned
    docker exec -i -u anna -e LANG=C.UTF-8 -e KINOLUNE_INSTALLER_URL=file:///srv/install.sh -w /tmp/shared "$ctr" sh -c 'cat /srv/install.sh | sh -s -- --service --yes --from-file /srv/server.tar.gz' >/dev/null 2>&1 || true
    root test ! -e /srv/owned || fail "a file from the folder was run by root"
    answers
}
case_service_behind_proxy() {
    root env http_proxy=http://127.0.0.1:9 https_proxy=http://127.0.0.1:9 KINOLUNE_HEALTH_TIMEOUT=20 sh /srv/install.sh --service --yes --from-file /srv/server.tar.gz < /dev/null >/dev/null 2>&1 || fail "a working server was judged dead"
    answers; clean
    # sudo must not lose the proxy, and a refusal is not «no release».
    root sh -c 'cat > /srv/proxy.py' <<'PROXY'
import http.server
class P(http.server.BaseHTTPRequestHandler):
    def do_CONNECT(self):
        open("/srv/proxy.log", "a").write(self.path + "\n"); self.send_error(502)
http.server.ThreadingHTTPServer(("127.0.0.1", 3128), P).serve_forever()
PROXY
    root sh -c 'rm -f /srv/proxy.log; systemctl stop testproxy 2>/dev/null; systemd-run -q --collect --unit testproxy python3 -I /srv/proxy.py'; sleep 2
    out=$(docker exec -i -u anna -e LANG=C.UTF-8 -e https_proxy="http://an'na:x@127.0.0.1:3128" "$ctr" sh /srv/install.sh --service --yes 2>&1 < /dev/null) && fail "installed from nowhere"
    root grep -q api.github.com /srv/proxy.log || fail "sudo lost the proxy"
    has "cannot ask GitHub" "$out"; hasnt ":edge" "$out"
}
case_service_missing_signature() {
    root sh -s <<'WEB'
rm -rf /srv/web/*; n=kinolune-server-1.0.0-x86_64-unknown-linux-musl.tar.gz
[ "$(uname -m)" = x86_64 ] || n=kinolune-server-1.0.0-aarch64-unknown-linux-musl.tar.gz
cp /srv/server.tar.gz /srv/web/$n; cd /srv/web && sha256sum $n > SHA256SUMS
printf '#!/bin/sh\nexit 0\n' > /srv/shim/cosign; chmod 0755 /srv/shim/cosign
cat > /srv/curl.fake <<'FAKE'
out=; url=
for a; do case $a in https://github.com/*) url=$a ;; esac; [ "${p:-}" != -o ] || out=$a; p=$a; done
if [ -n "$url" ]; then [ -f "/srv/web/${url##*/}" ] || exit 22; cp "/srv/web/${url##*/}" "$out"; exit 0; fi
FAKE
WEB
    out=$(S --yes --version 1.0.0) && { root rm -f /srv/shim/cosign; fail "installed without the signature"; }
    has signature "$out"
    root touch /srv/web/SHA256SUMS.cosign.bundle
    out=$(S --yes --version 1.0.0) || { root rm -f /srv/shim/cosign; fail "a signed one was refused: $out"; }
    has "ok (cosign)" "$out"
    root rm -f /srv/shim/cosign
    has "signature is not checked" "$(S --yes --version 1.0.0)"
}
case_service_consent() {
    out=$(S --from-file /srv/server.tar.gz) && fail "installed as root without a yes"
    has "add --yes" "$out"; has "command with  --uninstall  at the end" "$out"
    root test ! -e /usr/local/bin/alpha-media || fail "something was installed"
}

bad=
all=$(declare -F | sed -n 's/^declare -f case_//p')
for c in ${ONLY:-$all}; do
    clean
    start=$(date +%s)
    # A case ends at its first failure; errexit is on inside it.
    set +e
    (set -e; "case_$c") > "$work/log" 2>&1
    rc=$?
    set -e
    if [[ $rc == 0 ]]; then echo "ok   $c ($(($(date +%s) - start)) s)"; else echo "FAIL $c"; tail -n 6 "$work/log" | cut -c1-500; bad="$bad $c"; fi
done
[[ -z $bad ]] || { echo "FAIL:$bad"; exit 1; }
echo "OK: install-server.sh harms nothing"
