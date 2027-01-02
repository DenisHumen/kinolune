#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# A big file from the browser and a lost disk, in a QEMU VM booted from our image.
#
#   distro/admin/tests/vm-disks-e2e.sh
#
# DIST-049: 20 GB go up in parts as the page sends them; the connection dies in the
# middle, then the whole machine does, and the file goes on from there. DIST-070: the
# numbers of the bays outlive a restart, a disk in use is not erased, and a disk pulled
# out of the running mirror is replaced by the spare one without anybody. The file is the
# same at the end. Then a key of SSH (DIST-067) and a folder that goes to another storage
# with its versions (DIST-072). Then the other disk goes too, and a person puts a new one in
# its place on the page (DIST-040). SELinux has refused nothing in all of it. Checks: vm_disks_check.py.
#
# The file is mostly zeros and the pool compresses: the disks here take about 1 GB, not 60.
# Requirements as distro/tests/vm-switch-rollback.sh, QEMU_EXEC and the engine as there.
# KEEP=1 leaves the VM running. VM_IMAGE=REF tests an image that is built already.
set -euo pipefail
source "$(dirname "$0")/../../scripts/lib.sh"

mkdir -p "${WORK_DIR}"
KEY="${WORK_DIR}/vm_key"
[[ -f "${KEY}" ]] || ssh-keygen -q -t ed25519 -N '' -C alpha-os-vm-test -f "${KEY}"
read -r -a qemu_exec <<< "${QEMU_EXEC:-}"
export VM_ADMIN_PORT="${VM_ADMIN_PORT:-$((VM_SSH_PORT + 2))}" VM_MONITOR="${WORK_DIR}/monitor.sock" VM_DISK_NAMES=1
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
    python3 "${DISTRO_DIR}/admin/tests/vm_disks_check.py" --admin "https://127.0.0.1:${VM_ADMIN_PORT}" \
        --state "${WORK_DIR}/disks-state.json" --ssh "${SSH[*]}" "$@"
}
pull() { # the disk leaves the running machine, as when somebody takes it out
    "${qemu_exec[@]}" python3 -c 'import socket, sys, time
s = socket.socket(socket.AF_UNIX); s.connect(sys.argv[1]); time.sleep(0.5); s.sendall(f"device_del {sys.argv[2]}\n".encode()); time.sleep(1)' "${VM_MONITOR}" "$1"
}

log "Starting local registry on 127.0.0.1:${REGISTRY_PORT}"
"${ENGINE}" rm -fv "${REGISTRY_NAME}" >/dev/null 2>&1 || true
"${ENGINE}" run -d --name "${REGISTRY_NAME}" -p "127.0.0.1:${REGISTRY_PORT}:5000" docker.io/library/registry:2 >/dev/null
if [[ -n "${VM_IMAGE:-}" ]]; then
    "${ENGINE}" tag "${VM_IMAGE}" "${LOCAL_REPO}:disks-e2e"
else
    ALPHA_SIGNATURE_POLICY=off "${DISTRO_DIR}/scripts/build-image.sh" "${LOCAL_REPO}:disks-e2e" "0.0.1-disks-e2e.1"
fi
"${ENGINE}" push -q "${LOCAL_REPO}:disks-e2e" >/dev/null
"${DISTRO_DIR}/scripts/make-disk.sh" "docker://${LOCAL_REPO}:disks-e2e" "10.0.2.2:${REGISTRY_PORT}/alpha-os:disks-e2e" "${WORK_DIR}/disk.raw" "${KEY}.pub"

[[ -f "${WORK_DIR}/anna" ]] || ssh-keygen -q -t ed25519 -N '' -C anna@laptop -f "${WORK_DIR}/anna"
for d in one two spare other fresh; do # empty ones, also after another run
    truncate -s 0 "${WORK_DIR}/${d}.raw"
    truncate -s 24G "${WORK_DIR}/${d}.raw"
done
export VM_EXTRA_DISKS="${WORK_DIR}/one.raw ${WORK_DIR}/two.raw ${WORK_DIR}/spare.raw ${WORK_DIR}/other.raw ${WORK_DIR}/fresh.raw"
start_vm
check first
log "The power goes off in the middle of the upload"
stop_vm
start_vm
check second
log "A disk is pulled out"
pull two
check lost
check people
log "The other disk is pulled out, a person replaces it in the browser"
pull one
check degraded
ADMIN_TESTS="${DISTRO_DIR}/admin/tests" OUT="${WORK_DIR}/disks-ui"
export UI_URL="https://127.0.0.1:${VM_ADMIN_PORT}/" UI_USER=anna UI_PASS="correct horse battery"
mkdir -p "${OUT}"
chmod 0777 "${OUT}"
# shellcheck source=distro/admin/tests/browser.sh
source "${ADMIN_TESTS}/browser.sh"
browser ui_replace_disk.py || die "the disk was not replaced from the page (pictures in ${OUT})"
check replaced
check refused
log "ALL CHECKS PASSED"
