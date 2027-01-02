#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# How much memory Kinolune OS needs (BUG-772), in a QEMU VM of 4 GB booted from our image.
#
#   distro/admin/tests/vm-memory.sh
#
# At rest, while the media server goes through 20 000 files, with Immich (the heaviest app of
# the catalogue) beside it, and with both at work. Nothing may be killed. Checks and
# the table: vm_memory_check.py.
#
# Requirements as distro/tests/vm-switch-rollback.sh, and the internet (Immich is about 3 GB).
# VM_MEM_MB=N another memory, FILES=N another library, KEEP=1 leaves the VM running.
set -euo pipefail
VM_MEM_MB="${VM_MEM_MB:-4096}" VM_DISK_SIZE="${VM_DISK_SIZE:-20G}" # before lib.sh has its own
source "$(dirname "$0")/../../scripts/lib.sh"

mkdir -p "${WORK_DIR}"
KEY="${WORK_DIR}/vm_key"
[[ -f "${KEY}" ]] || ssh-keygen -q -t ed25519 -N '' -C alpha-os-vm-test -f "${KEY}"
read -r -a qemu_exec <<< "${QEMU_EXEC:-}"
export VM_ADMIN_PORT="${VM_ADMIN_PORT:-$((VM_SSH_PORT + 2))}" VM_MONITOR="${WORK_DIR}/monitor.sock"
export VM_MEM_MB VM_DISK_SIZE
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
    python3 "${DISTRO_DIR}/admin/tests/vm_memory_check.py" --admin "https://127.0.0.1:${VM_ADMIN_PORT}" \
        --ssh "${SSH[*]}"
}

log "Starting local registry on 127.0.0.1:${REGISTRY_PORT}"
"${ENGINE}" rm -fv "${REGISTRY_NAME}" >/dev/null 2>&1 || true
"${ENGINE}" run -d --name "${REGISTRY_NAME}" -p "127.0.0.1:${REGISTRY_PORT}:5000" docker.io/library/registry:2 >/dev/null
if [[ -n "${VM_IMAGE:-}" ]]; then
    "${ENGINE}" tag "${VM_IMAGE}" "${LOCAL_REPO}:memory"
else
    ALPHA_SIGNATURE_POLICY=off "${DISTRO_DIR}/scripts/build-image.sh" "${LOCAL_REPO}:memory" "0.0.1-memory.1"
fi
"${ENGINE}" push -q "${LOCAL_REPO}:memory" >/dev/null
"${DISTRO_DIR}/scripts/make-disk.sh" "docker://${LOCAL_REPO}:memory" "10.0.2.2:${REGISTRY_PORT}/alpha-os:memory" "${WORK_DIR}/disk.raw" "${KEY}.pub"

truncate -s 0 "${WORK_DIR}/films.raw"
truncate -s 60G "${WORK_DIR}/films.raw"
"${ENGINE}" run --rm -v "${WORK_DIR}:/out" registry.fedoraproject.org/fedora:45 sh -c "
    dnf -yq install ffmpeg-free >/dev/null 2>&1 &&
    ffmpeg -nostdin -y -v error -f lavfi -i testsrc2=size=1920x1080:rate=25 -f lavfi -i sine=440 \
        -t 3 -c:v mpeg4 -b:v 2M -c:a ac3 /out/clip.mkv && chmod 0644 /out/clip.mkv" || die "the test clip was not made"
export VM_EXTRA_DISKS="${WORK_DIR}/films.raw"
start_vm
scp -q -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -i "${KEY}" -P "${VM_SSH_PORT}" "${WORK_DIR}/clip.mkv" root@127.0.0.1:/var/tmp/clip.mkv
check
log "ALL CHECKS PASSED"
