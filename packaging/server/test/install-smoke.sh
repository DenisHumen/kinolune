#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# End-to-end test of packaging/server/install-server.sh (SRV-020) in a clean
# distribution container that boots systemd:
#   1. install from a release tarball (the script installs its own deps);
#   2. the service is enabled and /health answers;
#   3. the container reboots and the service comes back by itself;
#   4. running the script again updates the server and keeps the data;
#   5. --uninstall removes the service and keeps the data and the user;
#   6. installing again brings the old data back.
# Throughout: the key of the secrets file lives in /etc/kinolune-server
# (root, service group read-only), never in the data directory (BUG-044), and an
# older data directory with the key inside moves to it on update.
#
#   packaging/server/test/install-smoke.sh <debian|ubuntu|fedora|arch> <kinolune-server-*.tar.gz> [name-prefix]
#
# Needs Docker (privileged containers for systemd). Everything it creates is
# named <name-prefix>-<distro> (default kinolune-install-smoke) and removed at
# the end; base images it pulls are left alone.
set -euo pipefail

distro=${1:?usage: install-smoke.sh <debian|ubuntu|fedora|arch> <tarball> [name-prefix]}
tarball=${2:?missing kinolune-server-*.tar.gz}
prefix=${3:-kinolune-install-smoke}
here=$(cd "$(dirname "$0")/.." && pwd)
image="$prefix-$distro:latest"
ctr="$prefix-$distro"

firewall=
case $distro in
debian) base=debian:trixie-slim
    prep='apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends systemd systemd-sysv dbus >/dev/null && rm -rf /var/lib/apt/lists/*' ;;
ubuntu) base=ubuntu:24.04 firewall=ufw
    prep='apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends systemd systemd-sysv dbus ufw >/dev/null && rm -rf /var/lib/apt/lists/*' ;;
fedora) base=fedora:42 firewall=firewalld
    prep='dnf install -y -q systemd firewalld >/dev/null && dnf clean all >/dev/null' ;;
arch) base=archlinux:base
    # The image enables systemd-networkd-wait-online, but nothing configures
    # networkd in a container: network-online.target (the unit wants it)
    # would hang every boot for two minutes. Not a problem on a real host.
    prep='systemctl mask systemd-networkd-wait-online.service' ;;
*) echo "unknown distro $distro" >&2; exit 2 ;;
esac

work=$(mktemp -d)
cleanup() {
    [[ -n ${KEEP:-} ]] || docker rm -f "$ctr" >/dev/null 2>&1 || true
    [[ -n ${KEEP:-} ]] || docker rmi "$image" >/dev/null 2>&1 || true
    rm -rf "$work"
}
trap cleanup EXIT

# Only systemd is added to the stock image: curl, CA certificates and the rest
# are the installer's job.
cat > "$work/Dockerfile" <<DOCKERFILE
FROM $base
RUN $prep
STOPSIGNAL SIGRTMIN+3
CMD ["/usr/lib/systemd/systemd"]
DOCKERFILE
docker build -q -t "$image" "$work" >/dev/null || docker build --progress=plain -t "$image" "$work"

boot() {
    for _ in $(seq 1 60); do
        state=$(docker exec "$ctr" systemctl is-system-running 2>/dev/null || true)
        [[ $state == running || $state == degraded ]] && return 0
        sleep 1
    done
    echo "FAIL: systemd did not boot ($state)" >&2
    return 1
}
in_ctr() { docker exec -e LANG=C.UTF-8 "$ctr" "$@"; }
health() {
    for _ in $(seq 1 60); do
        if in_ctr sh -c 'curl -fsk --max-time 3 https://127.0.0.1:8487/health' 2>/dev/null | grep '"status":"ok"' >/dev/null; then
            return 0
        fi
        sleep 1
    done
    in_ctr journalctl -u kinolune-server --no-pager -n 30 >&2 || true
    echo "FAIL: /health did not answer" >&2
    return 1
}
fail() { echo "FAIL: $*" >&2; exit 1; }

# Privileged with a private cgroup namespace: the inner systemd needs a
# writable cgroup tree and applies the unit's sandboxing itself.
docker run -d --name "$ctr" --privileged --cgroupns=private --tmpfs /run --tmpfs /run/lock "$image" >/dev/null
boot
# Ubuntu runs ufw and Fedora firewalld (in the container's own network
# namespace): the installer must open the port for private networks only.
case $firewall in
ufw) docker exec "$ctr" ufw --force enable >/dev/null ;;
firewalld) docker exec "$ctr" systemctl enable --now firewalld >/dev/null 2>&1; docker exec "$ctr" firewall-cmd --state ;;
esac
fw_rules() {
    case $firewall in
    ufw) docker exec "$ctr" ufw status | grep -E '(8487|5353)' || true ;;
    firewalld) docker exec "$ctr" firewall-cmd --list-rich-rules | grep -E 'port="(8487|5353)"' || true ;;
    esac
}
docker cp "$here/install-server.sh" "$ctr:/root/install-server.sh"
docker cp "$tarball" "$ctr:/root/kinolune-server.tar.gz"

echo "--- [$distro] 1. install"
in_ctr sh /root/install-server.sh --yes --from-file /root/kinolune-server.tar.gz | tee "$work/1.log"
grep -q 'found automatically' "$work/1.log" || fail "no final message"
grep -q 'On other devices:  http://' "$work/1.log" || fail "no address printed"
# A fresh server has no owner: /health says so and the installer prints the
# one-time setup code the app asks for (ADR-0162, ADR-0188).
in_ctr sh -c 'curl -fsk --max-time 3 https://127.0.0.1:8487/health' | grep '"setup_required":true' >/dev/null || fail "/health: setup_required is not true on a fresh server"
code=$(in_ctr cat /var/lib/kinolune-server/setup-code.txt | tr -d '[:space:]')
[[ -n $code ]] || fail "no setup code file"
grep -qF "Setup code: $code" "$work/1.log" || fail "the setup code was not printed"
echo "OK: setup_required on /health and the setup code printed"

echo "--- [$distro] 2. service"
[[ $(in_ctr systemctl is-enabled kinolune-server) == enabled ]] || fail "service not enabled"
[[ $(in_ctr systemctl is-active kinolune-server) == active ]] || fail "service not active"
# shellcheck disable=SC2016 # expands inside the container
in_ctr sh -c 'pid=$(systemctl show -P MainPID kinolune-server); stat -c "%U" /proc/$pid' | grep -x kinolune-server >/dev/null || fail "not running as kinolune-server"
health
if [[ -n $firewall ]]; then
    fw_rules | tee "$work/fw.txt"
    [[ $(wc -l < "$work/fw.txt") -ge 12 ]] || fail "$firewall: expected 12 rules (6 private ranges x 2 ports)"
    grep -qiE 'anywhere|0\.0\.0\.0/0' "$work/fw.txt" && fail "$firewall: port opened to everybody"
    echo "OK: $firewall opens 8487/tcp and 5353/udp for private networks only"
fi
# BUG-044: the secrets key is outside the data, readable by root only.
[[ $(in_ctr stat -c '%U %G %a' /etc/kinolune-server/secrets.key) == "root kinolune-server 640" ]] || fail "secrets key: wrong owner or mode"
in_ctr test -s /var/lib/kinolune-server/secrets.enc || fail "no secrets file"
in_ctr test ! -e /var/lib/kinolune-server/secrets.key || fail "secrets key inside the data directory"
key_sum=$(in_ctr sha256sum /etc/kinolune-server/secrets.key)
echo "OK: the secrets key is in /etc/kinolune-server, not in the data"
in_ctr sh -c 'echo keep > /var/lib/kinolune-server/smoke-marker'

echo "--- [$distro] 3. reboot"
docker restart "$ctr" >/dev/null
boot
health
echo "OK: the service came back after a reboot"

echo "--- [$distro] 4. update"
# An install from before BUG-044: no key file, the key inside the data.
in_ctr systemctl stop kinolune-server
in_ctr rm -f /etc/systemd/system/kinolune-server.service.d/secrets-key.conf /etc/kinolune-server/secrets.key \
    /var/lib/kinolune-server/secrets.enc /var/lib/kinolune-server/devices.json
in_ctr systemctl daemon-reload
in_ctr systemctl start kinolune-server
health
in_ctr test -s /var/lib/kinolune-server/secrets.key || fail "the old layout did not come up"
in_ctr test -s /var/lib/kinolune-server/secrets.enc || fail "the old layout has no secrets to move"
# Pretend an older server is installed: --version says 0.0.0-old.
# shellcheck disable=SC2016 # expands inside the container
in_ctr sh -c 'mv /usr/local/bin/alpha-media /usr/local/bin/alpha-media.real && printf "%s\n" "#!/bin/sh" "[ \"\$1\" = --version ] && { echo alpha-media 0.0.0-old; exit 0; }" "exec /usr/local/bin/alpha-media.real \"\$@\"" > /usr/local/bin/alpha-media && chmod 0755 /usr/local/bin/alpha-media'
in_ctr sh -c 'echo install-server.sh 0.0.0-old > /etc/kinolune-server/installed-by'
in_ctr sh /root/install-server.sh --from-file /root/kinolune-server.tar.gz | tee "$work/4.log"
grep -q 'updated: 0.0.0-old -> ' "$work/4.log" || fail "no update message"
grep -q 'Setup code: ' "$work/4.log" || fail "the setup code was not printed again while the server is unclaimed"
in_ctr sh -c 'head -c 2 /usr/local/bin/alpha-media' | grep '#!' >/dev/null && fail "binary was not replaced"
in_ctr rm -f /usr/local/bin/alpha-media.real
health
in_ctr test -f /var/lib/kinolune-server/smoke-marker || fail "data lost on update"
in_ctr test ! -e /var/lib/kinolune-server/secrets.key || fail "the key stayed in the data after the update"
in_ctr test -s /etc/kinolune-server/secrets.key || fail "no secrets key after the update"
# Read the whole journal (grep -q would close the pipe early: SIGPIPE under
# pipefail, #565). journald takes the output asynchronously, so wait a little.
migrated=
for _ in $(seq 1 20); do
    if in_ctr journalctl -u kinolune-server --no-pager | grep 'moved to the separate key file' >/dev/null; then
        migrated=1; break
    fi
    sleep 0.5
done
[[ -n $migrated ]] || { in_ctr journalctl -u kinolune-server --no-pager -n 40 >&2 || true; fail "no migration in the log"; }
key_sum=$(in_ctr sha256sum /etc/kinolune-server/secrets.key)
echo "OK: running again updated the server, kept the data and moved the key out of it"
# A new version that ruins the databases and dies: the old program and the old
# data come back (SRV-027).
sums() { in_ctr sh -c 'sha256sum /usr/local/bin/alpha-media /var/lib/kinolune-server/secrets.enc /var/lib/kinolune-server/setup-code.txt /etc/kinolune-server/secrets.key'; }
sums_before=$(sums)
# shellcheck disable=SC2016 # expands inside the container
in_ctr sh -c 'printf "%s\n" "#!/bin/sh" "[ \"\$1\" = --version ] && { echo alpha-media 9.9.9; exit 0; }" "cd /var/lib/kinolune-server" "for f in *.sqlite3 secrets.enc; do echo ruined > \$f; done" "exit 1" > /root/ruin && chmod 0755 /root/ruin'
in_ctr sh /root/install-server.sh --from-file /root/ruin > "$work/4b.log" 2>&1 && fail "a broken update was called a success"
grep -q 'the old one is back and works' "$work/4b.log" || { cat "$work/4b.log"; fail "the old server did not come back"; }
health
[[ $(sums) == "$sums_before" ]] || fail "the program or the data did not come back as they were"
[[ -z $(in_ctr sh -c 'ls -d /usr/local/lib/kinolune-server.before-update* /var/lib/kinolune-server.before-update* 2>/dev/null') ]] || fail "copies of the update are left"
echo "OK: a broken update gives the old server back with its data"
# The documented rotation of the token signing key (docs/user/*/13-server.md).
in_ctr systemctl stop kinolune-server
# (sudo -u in the docs; the stock images have no sudo, systemd-run is everywhere)
in_ctr systemd-run --wait --pipe -q -p User=kinolune-server \
    -E ALPHA_MEDIA_DATA_DIR=/var/lib/kinolune-server -E ALPHA_MEDIA_SECRETS_KEY_FILE=/etc/kinolune-server/secrets.key \
    /usr/local/bin/alpha-media rotate-token-key | tee "$work/rotate.log"
grep -q 'session(s) ended' "$work/rotate.log" || fail "rotate-token-key"
in_ctr systemctl start kinolune-server
health
echo "OK: rotate-token-key as the service user"

echo "--- [$distro] 4d. at night (SRV-035)"
# GitHub and cosign are played by files.
arch=$(in_ctr uname -m)
# shellcheck disable=SC2016 # expands inside the container
in_ctr sh -c 'mkdir -p /srv/releases && cd /srv/releases && cp /root/kinolune-server.tar.gz "kinolune-server-9.0.0-$1-unknown-linux-musl.tar.gz" && cp /root/install-server.sh . &&
    sha256sum -- *.tar.gz install-server.sh > SHA256SUMS && echo sig > SHA256SUMS.cosign.bundle &&
    echo "  \"tag_name\": \"server-v9.0.0\"," > "releases?per_page=100" &&
    printf "%s\n" "#!/bin/sh" "[ ! -e /srv/unsigned ]" > /srv/cosign && chmod +x /srv/cosign' sh "$arch"
in_ctr sh /root/install-server.sh --nightly on
in_ctr systemctl -q is-active kinolune-server-night.timer || fail "no timer for the night"
in_ctr sh -c 'mkdir -p /etc/systemd/system/kinolune-server-night.service.d && printf "[Service]\nEnvironment=KINOLUNE_RELEASES=/srv/releases KINOLUNE_COSIGN=/srv/cosign KINOLUNE_NIGHT_WAIT=0\n" > /etc/systemd/system/kinolune-server-night.service.d/test.conf && touch /srv/unsigned && systemctl daemon-reload'
says() { in_ctr cat /var/lib/kinolune-server/night-update.json; }
in_ctr systemctl start kinolune-server-night.service && fail "an unsigned release at night was called a success"
[[ $(says) == '{"result":"unverified"'* && $(in_ctr cat /etc/kinolune-server/installed-by) != *9.0.0 ]] || fail "an unsigned release at night: $(says)"
in_ctr rm /srv/unsigned
in_ctr systemctl start kinolune-server-night.service || { in_ctr journalctl -u kinolune-server-night --no-pager -n 40 >&2; fail "no update at night"; }
[[ $(says) == '{"result":"updated"'*'"to":"9.0.0"'* && $(in_ctr cat /etc/kinolune-server/installed-by) == *9.0.0 ]] || { in_ctr journalctl -u kinolune-server-night --no-pager -n 40 >&2; fail "no update at night: $(says)"; }
health
in_ctr test -f /var/lib/kinolune-server/smoke-marker || fail "the data are gone after the night"
echo "OK: a signed release is installed at night, an unsigned one is not"

echo "--- [$distro] 5. uninstall"
in_ctr sh /root/install-server.sh --uninstall
in_ctr test ! -e /usr/local/bin/alpha-media || fail "binary left"
in_ctr test ! -e /usr/local/lib/kinolune-server || fail "libraries left"
in_ctr test ! -e /etc/systemd/system/kinolune-server.service || fail "unit left"
in_ctr test ! -e /etc/systemd/system/kinolune-server-night.timer || fail "the timer of the night is left"
in_ctr systemctl is-active kinolune-server >/dev/null 2>&1 && fail "service still running"
in_ctr test -f /var/lib/kinolune-server/smoke-marker || fail "data removed by --uninstall"
in_ctr getent passwd kinolune-server >/dev/null || fail "user removed by --uninstall"
[[ -z $firewall || -z $(fw_rules) ]] || fail "$firewall rules left after --uninstall"
echo "OK: --uninstall removed the server and kept the data"

echo "--- [$distro] 6. reinstall"
in_ctr sh /root/install-server.sh --yes --from-file /root/kinolune-server.tar.gz >/dev/null
health
in_ctr test -f /var/lib/kinolune-server/smoke-marker || fail "data not back"
[[ $(in_ctr sha256sum /etc/kinolune-server/secrets.key) == "$key_sum" ]] || fail "the secrets key changed on reinstall"
# The server came with an FFmpeg of its own and reads durations and tracks.
python3 -I "$here/test/probe-check.py" "$ctr" || { in_ctr journalctl -u kinolune-server --no-pager -n 40 >&2; fail "no media analysis"; }
in_ctr sh /root/install-server.sh --uninstall --purge --yes >/dev/null
in_ctr test ! -e /var/lib/kinolune-server || fail "--purge left the data"
in_ctr test ! -e /etc/kinolune-server/secrets.key || fail "--purge left the secrets key"
echo "OK [$distro]: install, reboot, update, uninstall, reinstall, purge"
