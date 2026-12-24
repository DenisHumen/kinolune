#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# As root on a system with our units and systemd (DIST-039): a stopped or
# disabled alpha-admin is not started by a connection to console.sock, and the
# socket comes back with the service. socket-container.sh runs it in a
# container, vm-console-e2e.sh in the VM. Leaves alpha-admin enabled and running.
set -euo pipefail

SVC=alpha-admin.service
SOCK=alpha-admin-console.socket
die() { echo "FAIL: $*" >&2; exit 1; }
# Anyone may connect, so an account without rights does.
info() {
    setpriv --reuid=65534 --regid=65534 --clear-groups \
        curl -s -m 5 -o /dev/null --unix-socket /run/alpha-admin/console.sock http://localhost/api/v1/info
}
up() {
    for _ in $(seq 1 60); do
        if systemctl is-active -q "${SVC}" "${SOCK}" && info; then return 0; fi
        sleep 0.5
    done
    die "$1: $(systemctl is-active "${SVC}" "${SOCK}" | tr '\n' ' ')"
}
stays_down() {
    for _ in $(seq 1 30); do info || true; sleep 0.1; done
    for u in "${SVC}" "${SOCK}"; do
        if systemctl is-active -q "$u"; then die "$1: $u came back"; fi
    done
}

up "at the start"
( while :; do info || true; done ) &
knocking=$!
trap 'kill "${knocking}" 2>/dev/null || true' EXIT
systemctl stop "${SVC}"
stays_down "stop with connections coming in"
kill "${knocking}"
systemctl start "${SVC}"
up "start"
systemctl disable --now "${SVC}"
stays_down "disable --now"
if systemctl is-enabled -q "${SOCK}"; then die "the socket is still enabled"; fi
systemctl enable --now "${SVC}"
up "enable --now"
systemctl is-enabled -q "${SOCK}" || die "the socket is not enabled again"
systemctl restart "${SVC}"
up "restart"
pid="$(systemctl show -p MainPID --value "${SVC}")"
kill -9 "${pid}"
for _ in $(seq 1 60); do
    now="$(systemctl show -p MainPID --value "${SVC}")"
    if [[ "${now}" != 0 && "${now}" != "${pid}" ]]; then break; fi
    sleep 0.5
done
up "after a crash"
echo "OK alpha-admin and its socket stop and start together"
