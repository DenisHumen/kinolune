#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# People, notices and a power cut, in a QEMU VM booted from our image, under SELinux.
#
#   distro/admin/tests/vm-home-e2e.sh
#
# DIST-073: a notice goes out by itself to a stand-in for ntfy. DIST-075: a person gets the
# shared folders at once, a closed folder is closed in the middle of a connection, "sign out
# everywhere" ends it. DIST-076: a made-up UPS on a serial line (the real driver of NUT talks
# to it) has a short cut, then a long one: the server turns itself off, tells the UPS to cut
# the load, starts again and says why it was off. Checks: vm_home_check.py.
#
# Requirements as distro/tests/vm-switch-rollback.sh, QEMU_EXEC and the engine as there, and
# smbclient (SMB_EXEC="docker exec -i CONTAINER smbclient"). KEEP=1 leaves the VM running.
# VM_IMAGE=REF tests an image that is built already.
set -euo pipefail
source "$(dirname "$0")/../../scripts/lib.sh"

mkdir -p "${WORK_DIR}"
KEY="${WORK_DIR}/vm_key"
[[ -f "${KEY}" ]] || ssh-keygen -q -t ed25519 -N '' -C alpha-os-vm-test -f "${KEY}"
read -r -a qemu_exec <<< "${QEMU_EXEC:-}"
export VM_ADMIN_PORT="${VM_ADMIN_PORT:-$((VM_SSH_PORT + 2))}" VM_SMB_PORT="${VM_SMB_PORT:-$((VM_SSH_PORT + 3))}"
export VM_UPS="${WORK_DIR}/ups.sock"
LOCAL_REPO="localhost:${REGISTRY_PORT}/alpha-os"

SSH=(ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR
     -o ConnectTimeout=5 -o BatchMode=yes -i "${KEY}" -p "${VM_SSH_PORT}" root@127.0.0.1)
vm() { "${SSH[@]}" "$@"; }

stop_vm() { # as a power cut
    [[ -f "${WORK_DIR}/qemu.pid" ]] || return 0
    "${qemu_exec[@]}" sh -c "kill -9 \$(cat ${WORK_DIR}/qemu.pid); while kill -0 \$(cat ${WORK_DIR}/qemu.pid) 2>/dev/null; do sleep 0.5; done" 2>/dev/null || true
    rm -f "${WORK_DIR:?}/qemu.pid"
}
cleanup() {
    [[ "${KEEP:-0}" == 1 ]] && { log "KEEP=1: VM and registry left running"; return; }
    stop_vm
    "${ENGINE}" rm -fv "${REGISTRY_NAME}" >/dev/null 2>&1 || true
}
trap cleanup EXIT

start_vm() {
    "${DISTRO_DIR}/scripts/run-vm.sh" "${WORK_DIR}/disk.raw"
    for _ in $(seq 1 60); do
        if vm systemctl is-active --quiet alpha-admin.service 2>/dev/null; then return 0; fi
        sleep 5
    done
    die "VM did not come up (see ${WORK_DIR}/serial.log)"
}
check() {
    python3 "${DISTRO_DIR}/admin/tests/vm_home_check.py" --admin "https://127.0.0.1:${VM_ADMIN_PORT}" \
        --smb "${SMB_EXEC:-smbclient} -p ${VM_SMB_PORT}" --ups "${VM_UPS}" --ssh "${SSH[*]}" "$@"
}
log "Starting local registry on 127.0.0.1:${REGISTRY_PORT}"
"${ENGINE}" rm -fv "${REGISTRY_NAME}" >/dev/null 2>&1 || true
"${ENGINE}" run -d --name "${REGISTRY_NAME}" -p "127.0.0.1:${REGISTRY_PORT}:5000" docker.io/library/registry:2 >/dev/null
if [[ -n "${VM_IMAGE:-}" ]]; then
    "${ENGINE}" tag "${VM_IMAGE}" "${LOCAL_REPO}:home-e2e"
else
    ALPHA_SIGNATURE_POLICY=off "${DISTRO_DIR}/scripts/build-image.sh" "${LOCAL_REPO}:home-e2e" "0.0.1-home-e2e.1"
fi
"${ENGINE}" push -q "${LOCAL_REPO}:home-e2e" >/dev/null
"${DISTRO_DIR}/scripts/make-disk.sh" "docker://${LOCAL_REPO}:home-e2e" "10.0.2.2:${REGISTRY_PORT}/alpha-os:home-e2e" "${WORK_DIR}/disk.raw" "${KEY}.pub"

truncate -s 0 "${WORK_DIR}/one.raw" # an empty one, also after another run
truncate -s 8G "${WORK_DIR}/one.raw"
export VM_EXTRA_DISKS="${WORK_DIR}/one.raw"
start_vm
check first
log "The light is back: the server starts"
rm -f "${WORK_DIR:?}/qemu.pid"
start_vm
check second
log "ALL CHECKS PASSED"
