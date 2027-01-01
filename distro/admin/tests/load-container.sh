#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# The load by who takes it (DIST-074) against systemd-cgtop: services with the
# names of the media server and of an app, in a throwaway systemd container:
#
#   distro/admin/tests/load-container.sh
#
# ENGINE=docker|podman, NAME=container name, KEEP=1 leaves the container.
set -euo pipefail
source "$(dirname "$0")/../../scripts/lib.sh"

NAME="${NAME:-alpha-admin-load-test}"
BIN="$(mktemp -d)"
"${ENGINE}" rm -f "${NAME}" >/dev/null 2>&1 || true
# shellcheck disable=SC2064 # BIN is fixed here
trap "rm -rf '${BIN}'; [[ '${KEEP:-0}' == 1 ]] || '${ENGINE}' rm -f '${NAME}' >/dev/null 2>&1 || true" EXIT
(cd "${DISTRO_DIR}/admin" && CGO_ENABLED=0 go test -c -o "${BIN}/metrics.test" ./internal/metrics)
log "Starting ${BASE_IMAGE%%@*} container ${NAME}"
"${ENGINE}" run -d --name "${NAME}" --privileged --cgroupns=private --tmpfs /run --tmpfs /tmp \
    -v "${BIN}:/t:ro" "${BASE_IMAGE}" /sbin/init >/dev/null
"${ENGINE}" exec -i "${NAME}" bash -s <<'EOF'
set -euo pipefail
for _ in $(seq 60); do [[ -S /run/systemd/private ]] && break; sleep 1; done
# Out of the root group: with a process in it the kernel gives no memory controller below.
echo $$ > /sys/fs/cgroup/init.scope/cgroup.procs
# busy UNIT PERCENT: takes so much of a core and holds some memory.
busy() {
    systemd-run -q --unit="$1" -p CPUQuota="$2%" \
        bash -c 'x=$(head -c 30000000 /dev/zero | tr "\0" x); while :; do :; done'
}
busy alpha-media 40
busy kinolune-app-immich.server 20
busy kinolune-app-immich.db 10
sleep 5
ALPHA_LOAD_REAL=1 /t/metrics.test -test.run TestRealLoad -test.v
EOF
log "ALL CHECKS PASSED"
