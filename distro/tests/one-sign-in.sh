#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# One sign-in for Kinolune OS and its media server (DIST-048): the real web
# administration, password helper (PAM) and media server under a real systemd
# with the units of the image.
#   - signed in to the system, its web page manages the films at the same
#     address, with no account, password or token of the media server;
#   - an app signs in to the films with the name and the password of the system;
#   - nobody in the network can set the media server up first;
#   - the door and the helper hear nobody but their own service, not even an
#     administrator at the shell;
#   - who is deleted from the system is signed out of the films.
#
#   distro/tests/one-sign-in.sh <alpha-media>    # the program, ~2 min
#
# No SELinux here (that is vm-install.sh). ENGINE=docker|podman, NAME, BASE,
# KEEP=1 leaves the container.
set -euo pipefail
source "$(dirname "$0")/../scripts/lib.sh"

BIN="${1:?usage: one-sign-in.sh <alpha-media>}"
NAME="${NAME:-kinolune-one-sign-in-test}"
BASE="${BASE:-docker.io/library/fedora:45}"
cleanup() {
    [[ "${KEEP:-0}" == 1 ]] && return 0
    "${ENGINE}" rm -fv "${NAME}" >/dev/null 2>&1 || true
    "${ENGINE}" rmi "${NAME}" >/dev/null 2>&1 || true
}
trap cleanup EXIT

log "Building the computer"
"${ENGINE}" rm -fv "${NAME}" >/dev/null 2>&1 || true
W="$(mktemp -d)"
cp -a "${DISTRO_DIR}/admin" "${DISTRO_DIR}/i18n" "${W}/"
cp -a "${DISTRO_DIR}/rootfs" "${W}/rootfs"
cp "${BIN}" "${W}/alpha-media"
cat > "${W}/Containerfile" <<EOD
FROM ${BASE} AS build
RUN dnf install -y -q --setopt=install_weak_deps=False golang gcc pam-devel >/dev/null
COPY admin /src/admin
COPY i18n /src/i18n
RUN cd /src/admin && mkdir /out && CGO_ENABLED=0 go build -o /out/ ./cmd/alpha-admin \
 && CGO_ENABLED=1 go build -tags pam -o /out/ ./cmd/alpha-admin-auth ./cmd/alpha-admin-priv
FROM ${BASE}
RUN dnf install -y -q --setopt=install_weak_deps=False systemd dbus-broker python3 util-linux passwd samba-common-tools >/dev/null && dnf clean all >/dev/null \
 && systemctl mask systemd-resolved systemd-networkd
COPY --from=build /out/ /usr/libexec/alpha/
COPY --chmod=0755 alpha-media /usr/libexec/alpha/alpha-media
COPY rootfs/usr/lib/systemd/system/alpha-admin*.s* rootfs/usr/lib/systemd/system/alpha-media*.s* /etc/systemd/system/
COPY rootfs/etc/pam.d/alpha-admin /etc/pam.d/alpha-admin
STOPSIGNAL SIGRTMIN+3
CMD ["/usr/lib/systemd/systemd"]
EOD
"${ENGINE}" build -q -t "${NAME}" -f "${W}/Containerfile" "${W}" >/dev/null
rm -rf "${W:?}"
"${ENGINE}" run -d --name "${NAME}" --network none --privileged --cgroupns=private --tmpfs /run --tmpfs /tmp "${NAME}" >/dev/null

"${ENGINE}" exec -i "${NAME}" bash -s <<'EOS'
set -euo pipefail
trap 'echo "FAIL: line $LINENO: $BASH_COMMAND"' ERR
fail() { echo "FAIL: $*"; journalctl -u 'alpha-*' --no-pager -n 60; exit 1; }
ok() { echo "OK $*"; }
timeout 60 systemctl is-system-running --wait >/dev/null || true
for g in render video alpha-users; do groupadd -r "$g" 2>/dev/null || true; done
useradd -r -U alpha-admin 2>/dev/null || true
install -d -m 2775 -g alpha-users /var/srv/media /var/srv/media/Films
install -d /var/srv/users /var/srv/timemachine /var/lib/alpha/samba /var/lib/alpha/notify
useradd -G wheel anna; useradd -G alpha-users boris; useradd stranger
for u in anna boris stranger; do echo "$u:Pass-of-$u-1" | chpasswd; done
systemctl daemon-reload
systemctl start alpha-admin-auth.socket alpha-admin-priv.socket alpha-media-auth.socket alpha-media alpha-admin

A=https://127.0.0.1; M=https://127.0.0.1:8487
c() { curl -sk --max-time 30 "$@"; }
code() { c -o /tmp/body -w '%{http_code}' "$@"; }
json() { python3 -Ic "import json,sys; d=json.load(open('/tmp/body')); print($1)"; }
for _ in $(seq 1 60); do c "$M/health" >/dev/null && c "$A/health" >/dev/null && break; sleep 0.5; done

[[ "$(c "$M/health" | grep -c '"setup_required":true' || true)" == 0 ]] || fail "the server waits for a setup"
[[ "$(code -H 'Content-Type: application/json' -d '{"name":"mallory","password":"long enough"}' "$M/api/v1/auth/setup")" == 409 ]] || fail "setup: $(cat /tmp/body)"
[[ ! -e /var/lib/alpha-media/setup-code.txt ]] || fail "a setup code nobody needs"
ok "there is nothing to set up"

sign() { code -c "/tmp/$1" -H 'Content-Type: application/json' -d "{\"username\":\"$1\",\"password\":\"Pass-of-$1-1\"}" "$A/api/v1/session"; }
[[ "$(sign anna)" == 200 ]] || fail "sign-in to the system: $(cat /tmp/body)"
csrf="$(json "d['csrf_token']")"
media() { code -b /tmp/anna -H "X-CSRF-Token: $csrf" -H 'Content-Type: application/json' -X "$1" "${@:3}" "$A/api/v1/media/$2"; }
[[ "$(media GET libraries)" == 200 ]] || fail "libraries: $(cat /tmp/body)"
[[ "$(media POST libraries -d '{"name":"Films","path":"/var/srv/media/Films"}')" == 201 ]] || fail "new library: $(cat /tmp/body)"
[[ "$(media GET users)" == 200 && "$(json "[(u['name'],u['role']) for u in d['users']]")" == "[('anna', 'admin')]" ]] || fail "people: $(cat /tmp/body)"
[[ "$(media GET auth/me)" == 404 ]] || fail "more than the table is open"
[[ "$(code "$A/api/v1/media/libraries")" == 401 ]] || fail "open without a sign-in"
ok "the system manages the films at its own address"

app() { code -H 'Content-Type: application/json' -d "{\"name\":\"$1\",\"password\":\"$2\"}" "$M/api/v1/auth/login"; }
[[ "$(app Anna Pass-of-anna-1)" == 200 && "$(json "d['scope']")" == admin ]] || fail "app, anna: $(cat /tmp/body)"
[[ "$(app boris Pass-of-boris-1)" == 200 && "$(json "d['scope']")" == member ]] || fail "app, boris: $(cat /tmp/body)"
token="$(json "d['access_token']")"
[[ "$(app boris wrong)" == 401 ]] || fail "a wrong password"
[[ "$(app stranger Pass-of-stranger-1)" == 401 ]] || fail "somebody the films are not for"
ok "an app signs in with the account of the system"

heard() { runuser -u anna -- python3 -Ic '
import socket, sys
s = socket.socket(socket.AF_UNIX); s.settimeout(10)
try:
    s.connect(sys.argv[1]); s.sendall(sys.argv[2].encode().decode("unicode_escape").encode()); print(len(s.recv(100)))
except OSError: print(0)' "$1" "$2"; }
gpasswd -a anna alpha-admin >/dev/null
[[ "$(heard /run/alpha-media/door.sock 'GET /api/v1/libraries HTTP/1.1\r\nHost: x\r\nX-Kinolune-System-User: anna\r\n\r\n')" == 0 ]] || fail "the door opened for a person"
[[ "$(heard /run/alpha-media-auth.sock '{"user":"boris","password":"Pass-of-boris-1"}\n')" == 0 ]] || fail "the helper answered a person"
ok "the door and the helper hear only their own"

me() { code -H "Authorization: Bearer $token" "$M/api/v1/auth/me"; }
[[ "$(me)" == 200 ]] || fail "boris: $(cat /tmp/body)"
[[ "$(code -b /tmp/anna -H "X-CSRF-Token: $csrf" -H 'Content-Type: application/json' -X DELETE -d '{"admin_password":"Pass-of-anna-1"}' "$A/api/v1/users/boris")" == 204 ]] || fail "delete boris: $(cat /tmp/body)"
for _ in $(seq 1 40); do [[ "$(me)" == 401 ]] && break; sleep 0.25; done
[[ "$(me)" == 401 ]] || fail "boris is gone and still watches"
ok "gone from the system, signed out of the films"

# The dynamic account of the server may get another number.
systemctl restart alpha-media
for _ in $(seq 1 60); do [[ "$(media GET libraries)" == 200 ]] && break; sleep 0.5; done
[[ "$(media GET libraries)" == 200 && "$(json "len(d['libraries'])")" == 1 ]] || fail "after a restart: $(cat /tmp/body)"
[[ "$(app anna Pass-of-anna-1)" == 200 ]] || fail "app after a restart: $(cat /tmp/body)"
ok "the same after a restart"
! journalctl -u alpha-media -u alpha-admin -u 'alpha-media-auth@*' --no-pager | grep -F 'Pass-of-' || fail "a password in the log"
EOS
log "ALL OK"
