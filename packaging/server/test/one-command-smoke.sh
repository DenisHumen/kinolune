#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# `install-server.sh --docker` on a computer without Docker (SRV-027): a
# container boots systemd with a user `anna` who has sudo and nothing else.
#   1. a download cut at any place runs nothing;
#   2. systems it cannot serve get a refusal in words and stay untouched, and so
#      do a foreign key and a containerd.io of somebody else;
#   3. nobody to answer and no --yes: nothing is installed;
#      a Docker that does not start goes away, the settings from before stay;
#   4. the documented line installs Docker Engine from Docker's repository,
#      starts the server, and leaves anna out of the group `docker`;
#   5. the computer restarts and the server is back; --uninstall --purge.
#
#   packaging/server/test/one-command-smoke.sh <debian|ubuntu|fedora> [name-prefix]
#
# Needs privileged containers and the internet: it installs the real Docker
# and the published image (:edge); docker-install-smoke.sh tests a new image.
set -euo pipefail

distro=${1:?usage: one-command-smoke.sh <debian|ubuntu|fedora> [name-prefix]}
ctr=${2:-kinolune-one-command}-$distro
here=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
cleanup() {
    docker rm -fv "$ctr" >/dev/null 2>&1 || true
    docker rmi "$ctr" >/dev/null 2>&1 || true
    rm -rf "$work"
}
trap cleanup EXIT
fail() { echo "FAIL [$distro]: $*" >&2; exit 1; }

apt='apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends systemd systemd-sysv dbus sudo curl ca-certificates iproute2 bsdutils >/dev/null && rm -rf /var/lib/apt/lists/*'
case $distro in
debian) base=debian:trixie-slim prep=$apt ;;
ubuntu) base=ubuntu:24.04 prep=$apt ;;
fedora) base=fedora:43 prep='dnf install -y -q systemd sudo curl iproute util-linux-script >/dev/null && dnf clean all >/dev/null' ;;
*) echo "unknown distro $distro" >&2; exit 2 ;;
esac
cat > "$work/Dockerfile" <<DOCKERFILE
FROM $base
RUN $prep
RUN useradd -m -s /bin/bash anna && echo 'anna ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/anna \\
 && systemctl mask systemd-resolved systemd-networkd
STOPSIGNAL SIGRTMIN+3
CMD ["/usr/lib/systemd/systemd"]
DOCKERFILE
docker build -q -t "$ctr" "$work" >/dev/null
docker run -d --name "$ctr" --hostname attic --privileged --cgroupns=private \
    --tmpfs /run --tmpfs /run/lock -v /var/lib/docker -v /var/lib/containerd "$ctr" >/dev/null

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
untouched() { root sh -c '! command -v docker && [ ! -e /var/lib/kinolune-server ] && ! grep -rqs download.docker.com /etc/apt /etc/yum.repos.d' >/dev/null || fail "$1: something was installed"; }

boot
docker cp -q "$here/install-server.sh" "$ctr:/srv/install.sh"
root chmod 0644 /srv/install.sh

echo "--- [$distro] 1. a cut download"
size=$(wc -c < "$here/install-server.sh")
for part in 2000 20000 $((size / 2)) $((size - 1000)) $((size - 24)) $((size - 12)) $((size - 3)); do
    anna sh -c "head -c $part /srv/install.sh | sh -s -- --docker --yes" > "$work/cut.log" 2>&1 || true
    grep -q '==>' "$work/cut.log" && { cat "$work/cut.log"; fail "the first $part bytes did something"; }
done
untouched "cut download"
echo "OK: seven cut downloads did nothing"

echo "--- [$distro] 2. refusals"
refuses() { # <words> <options…>
    local words=$1; shift
    anna sh /srv/install.sh --yes "$@" > "$work/no.log" 2>&1 && fail "installed where it cannot work ($words)"
    grep -q "$words" "$work/no.log" || { cat "$work/no.log"; fail "no word about: $words"; }
    untouched "$words"
}
root mkdir /run/WSL; refuses 'inside Windows (WSL)' --docker; refuses 'inside Windows (WSL)' --service; root rmdir /run/WSL
root touch /etc/synoinfo.conf; refuses 'Container Manager' --docker; refuses 'on Synology' --service; root rm /etc/synoinfo.conf
root touch /etc/unraid-version; refuses 'Settings → Docker' --docker; root rm /etc/unraid-version
root cp -L /etc/os-release /etc/os-release.real
root sh -c 'rm /etc/os-release; printf "ID=ubuntu\nID_LIKE=debian\nVERSION_ID=20.04\nVERSION_CODENAME=focal\nPRETTY_NAME=\"Ubuntu 20.04\"\n" > /etc/os-release'
refuses 'Ubuntu 20.04 is too old' --docker
root sh -c 'printf "ID=gentoo\nPRETTY_NAME=Gentoo\n" > /etc/os-release'; refuses 'by itself on Gentoo' --docker
root mv -f /etc/os-release.real /etc/os-release
echo "OK: WSL, Synology, Unraid, an old system, an unknown system"
# The key of the repository with one more key in it.
root sh -c 'printf "%s\n" "#!/bin/sh" "/usr/bin/curl \"\$@\" || exit" "for a; do [ \"\$p\" != -o ] || o=\$a; p=\$a; case \$a in */gpg) k=1 ;; esac; done" "[ -z \"\$k\" ] || echo another key >> \"\$o\"" > /usr/local/bin/curl; chmod 0755 /usr/local/bin/curl'
refuses 'known key' --docker; root rm /usr/local/bin/curl
root mv /usr/bin/curl /usr/bin/curl.away
root sh /srv/install.sh --docker --yes > "$work/no.log" 2>&1 && fail "installed without curl"
root mv /usr/bin/curl.away /usr/bin/curl
grep -q 'curl is needed' "$work/no.log" || { cat "$work/no.log"; fail "no word about curl"; }
if root sh -c 'command -v dpkg-deb' >/dev/null; then
    # As on a node of Kubernetes: containerd.io without Docker.
    root sh -c 'mkdir -p /tmp/p/DEBIAN && printf "Package: containerd.io\nVersion: 1.0\nArchitecture: all\nMaintainer: a <a@localhost>\nDescription: x\n" > /tmp/p/DEBIAN/control && dpkg-deb -b /tmp/p /tmp/p.deb && dpkg -i /tmp/p.deb' >/dev/null
    refuses 'stand in the way of Docker: containerd.io' --docker
    root dpkg -P containerd.io >/dev/null
fi
echo "OK: a foreign key, no curl, containerd.io of somebody else"

echo "--- [$distro] 3. nobody to ask"
anna sh /srv/install.sh --docker > "$work/3.log" 2>&1 < /dev/null && fail "installed Docker without a yes"
grep -q 'add --yes' "$work/3.log" || { cat "$work/3.log"; fail "no word about --yes"; }
untouched "nobody to ask"
echo "OK: no Docker without a yes"
# A repository line that a system upgrade switched off is not a repository.
root sh -c '[ ! -d /etc/apt ] || echo "# deb https://download.docker.com/linux/ubuntu jammy stable # disabled on upgrade" > /etc/apt/sources.list.d/docker.list'
root sh -c 'mkdir -p /etc/docker && echo "{\"data-root\": \"/srv/docker\", \"no-such-setting\": 1}" > /etc/docker/daemon.json'
anna sh /srv/install.sh --docker --yes > "$work/3b.log" 2>&1 && fail "a Docker that does not start was called a success"
grep -q 'does not start' "$work/3b.log" || { cat "$work/3b.log"; fail "no word about the Docker that does not start"; }
root grep -q no-such-setting /etc/docker/daemon.json || fail "the settings of Docker from before are gone"
root sh -c '! command -v docker && ! command -v containerd && ! [ -e /var/lib/docker/containers ] && ! ls /etc/apt/sources.list.d/docker.sources /etc/yum.repos.d/docker-ce.repo' >/dev/null 2>&1 || fail "something of Docker is left"
root rm -rf /etc/docker
echo "OK: a Docker that does not start is removed, the settings from before stay"

echo "--- [$distro] 4. the documented line"
start=$(date +%s)
echo y | docker exec -i -u anna -e HOME=/home/anna -e LANG=C.UTF-8 -e TERM=xterm -w /home/anna "$ctr" \
    script -qec "cat /srv/install.sh | sh -s -- --docker" /dev/null > "$work/4.log" || { cat "$work/4.log"; fail "the install failed"; }
echo "installed in $(($(date +%s) - start)) s"
grep -q 'First it will be installed' "$work/4.log" || fail "the plan does not name Docker"
grep -q 'Docker works' "$work/4.log" || fail "Docker was not tried"
grep -q 'full rights of root' "$work/4.log" || fail "no word about the docker group"
root systemctl is-enabled docker >/dev/null || fail "Docker does not start with the computer"
anna id -nG | grep -qw docker && fail "anna was put into the group docker"
root docker version -f '{{.Server.Platform.Name}}' | grep -q 'Docker Engine - Community' || fail "not Docker's own packages"
health() { root curl -fsk --max-time 3 https://127.0.0.1:8487/health; }
health | grep '"status":"ok"' >/dev/null || fail "the server does not answer"
echo "OK: Docker and the server"

echo "--- [$distro] 5. restart, purge"
docker restart "$ctr" >/dev/null
boot
for _ in $(seq 60); do health 2>/dev/null | grep '"status":"ok"' >/dev/null && break; sleep 1; done
health | grep '"status":"ok"' >/dev/null || fail "the server did not come back"
anna sh /srv/install.sh --docker --uninstall --purge --yes > "$work/5.log"
[[ -z $(root docker ps -aq)$(root docker volume ls -q --filter name=kinolune) ]] || fail "--purge left something"
echo "OK [$distro]: one command from nothing to a server"
