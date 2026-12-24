#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# The units of alpha-admin and its terminal socket (DIST-039) with the real
# systemd of our base image in a throwaway privileged container, no VM needed:
#
#   distro/console/tests/socket-container.sh
#
# The checks are in socket_check.sh; vm-console-e2e.sh runs them in the VM too.
# ENGINE=docker|podman, NAME=container name, KEEP=1 leaves the container.
set -euo pipefail
source "$(dirname "$0")/../../scripts/lib.sh"

NAME="${NAME:-kinolune-socket-test}"
"${ENGINE}" rm -f "${NAME}" >/dev/null 2>&1 || true
[[ "${KEEP:-0}" == 1 ]] || trap '"${ENGINE}" rm -f "${NAME}" >/dev/null 2>&1 || true' EXIT

mkdir -p "${WORK_DIR}"
log "Building alpha-admin"
"${ENGINE}" run --rm -v "${DISTRO_DIR}:/src/distro:ro" -w /src/distro/admin -e CGO_ENABLED=0 \
    docker.io/library/golang:1.26 sh -c 'go build -buildvcs=false -o /tmp/a ./cmd/alpha-admin >&2 && cat /tmp/a' \
    > "${WORK_DIR:?}/alpha-admin-socket-test"
log "Starting systemd of ${BASE_IMAGE%%@*} in ${NAME}"
"${ENGINE}" run -d --name "${NAME}" --privileged --cgroupns=private --tmpfs /run --tmpfs /tmp \
    -v "${DISTRO_DIR}:/src/distro:ro" "${BASE_IMAGE}" /sbin/init >/dev/null
"${ENGINE}" exec -i "${NAME}" sh -c 'mkdir -p /usr/libexec/alpha && cat > /usr/libexec/alpha/alpha-admin && chmod 755 /usr/libexec/alpha/alpha-admin' \
    < "${WORK_DIR}/alpha-admin-socket-test"
rm -f "${WORK_DIR:?}/alpha-admin-socket-test"
"${ENGINE}" exec -i "${NAME}" bash -s <<'EOF'
set -euo pipefail
timeout 60 systemctl is-system-running --wait >/dev/null || true
rootfs=/src/distro/rootfs
install -m 0644 "${rootfs}"/usr/lib/systemd/system/alpha-admin{.service,-console.socket} /usr/lib/systemd/system/
systemd-sysusers "${rootfs}"/usr/lib/sysusers.d/alpha{,-admin}.conf
systemctl daemon-reload
systemctl enable --now alpha-admin.service
EOF
"${ENGINE}" exec -i "${NAME}" bash -s < "${DISTRO_DIR}/console/tests/socket_check.sh"
log "ALL CHECKS PASSED"
