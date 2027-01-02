#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Versions of files and backups (DIST-027) in QEMU VMs booted from our image.
#
#   distro/admin/tests/vm-backup-e2e.sh
#
# The first VM: a pool made through the API, a file changed and deleted over
# SMB from outside and taken back from "Previous Versions" (smbclient), our
# own restore; versions of the personal folders; a backup to a second disk,
# to an S3 server with versions and, with the media server's own data, to
# another NAS over SFTP;
# the S3 server gone → a notice, back → the notice leaves. Then this machine
# and its pool are thrown away. The second VM, a clean one with an empty
# disk: connected to both copies with their recovery keys, users with other
# numbers, everything restored and compared. Checks: vm_backup_check.py.
#
# Requirements as distro/tests/vm-switch-rollback.sh, plus smbclient here.
# QEMU_EXEC and the engine as there. The S3 server is versitygw (Apache-2.0)
# in a container. KEEP=1 leaves the last VM running. VM_IMAGE=REF tests an
# image that is built already.
set -euo pipefail
source "$(dirname "$0")/../../scripts/lib.sh"

mkdir -p "${WORK_DIR}"
KEY="${WORK_DIR}/vm_key"
[[ -f "${KEY}" ]] || ssh-keygen -q -t ed25519 -N '' -C alpha-os-vm-test -f "${KEY}"
read -r -a qemu_exec <<< "${QEMU_EXEC:-}"
export VM_SMB_PORT="${VM_SMB_PORT:-$((VM_SSH_PORT + 1))}" VM_ADMIN_PORT="${VM_ADMIN_PORT:-$((VM_SSH_PORT + 2))}"
S3_PORT="${S3_PORT:-7070}"
S3_NAME="${S3_NAME:-alpha-os-s3}"
S3_IMAGE="${S3_IMAGE:-docker.io/versity/versitygw:latest}"
SFTP_PORT="${SFTP_PORT:-7022}"
SFTP_NAME="${SFTP_NAME:-alpha-os-sftp}"
LOCAL_REPO="localhost:${REGISTRY_PORT}/alpha-os"
VERSION="0.0.1-backup-e2e.1"

SSH=(ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR
     -o ConnectTimeout=5 -o BatchMode=yes -i "${KEY}" -p "${VM_SSH_PORT}" root@127.0.0.1)
vm() { "${SSH[@]}" "$@"; }

stop_vm() {
    [[ -f "${WORK_DIR}/qemu.pid" ]] || return 0
    "${qemu_exec[@]}" sh -c "kill \$(cat ${WORK_DIR}/qemu.pid); while kill -0 \$(cat ${WORK_DIR}/qemu.pid) 2>/dev/null; do sleep 0.5; done" 2>/dev/null || true
    rm -f "${WORK_DIR}/qemu.pid"
}
cleanup() {
    [[ "${KEEP:-0}" == 1 ]] && { log "KEEP=1: VM, registry and S3 left running"; return; }
    stop_vm
    "${ENGINE}" rm -fv "${REGISTRY_NAME}" "${S3_NAME}" "${SFTP_NAME}" >/dev/null 2>&1 || true
}
trap cleanup EXIT

wait_up() {
    for _ in $(seq 1 60); do
        if vm systemctl is-active --quiet alpha-admin.service 2>/dev/null; then return 0; fi
        sleep 5
    done
    die "VM did not come up (see ${WORK_DIR}/serial.log)"
}
s3() {
    "${ENGINE}" rm -f "${S3_NAME}" >/dev/null 2>&1 || true
    [[ "$1" == start ]] || return 0
    "${ENGINE}" run -d --name "${S3_NAME}" --network host -v "${WORK_DIR}/s3:/data" "${S3_IMAGE}" \
        --access AKTEST --secret kinolune-lab-only --port ":${S3_PORT}" posix --versioning-dir /data/versions /data/buckets >/dev/null
}
check() {
    python3 "${DISTRO_DIR}/admin/tests/vm_backup_check.py" --admin "https://127.0.0.1:${VM_ADMIN_PORT}" --smb-port "${VM_SMB_PORT}" \
        --s3 "http://10.0.2.2:${S3_PORT}" --sftp "10.0.2.2:${SFTP_PORT}" --sftp-password "${WORK_DIR}/sftp.pass" --state "${WORK_DIR}/backup-state.json" --ssh "${SSH[*]}" "$@"
}

log "Starting local registry on 127.0.0.1:${REGISTRY_PORT}"
"${ENGINE}" rm -fv "${REGISTRY_NAME}" >/dev/null 2>&1 || true
"${ENGINE}" run -d --name "${REGISTRY_NAME}" -p "127.0.0.1:${REGISTRY_PORT}:5000" docker.io/library/registry:2 >/dev/null
if [[ -n "${VM_IMAGE:-}" ]]; then
    "${ENGINE}" tag "${VM_IMAGE}" "${LOCAL_REPO}:backup-e2e"
else
    ALPHA_SIGNATURE_POLICY=off "${DISTRO_DIR}/scripts/build-image.sh" "${LOCAL_REPO}:backup-e2e" "${VERSION}"
fi
"${ENGINE}" push -q "${LOCAL_REPO}:backup-e2e" >/dev/null
# btrfs, as our installer makes it: the personal folders have versions only there.
ROOT_FS=btrfs "${DISTRO_DIR}/scripts/make-disk.sh" "docker://${LOCAL_REPO}:backup-e2e" "10.0.2.2:${REGISTRY_PORT}/alpha-os:backup-e2e" "${WORK_DIR}/clean.raw" "${KEY}.pub"

rm -rf "${WORK_DIR}/s3"
mkdir -p "${WORK_DIR}/s3/versions" "${WORK_DIR}/s3/buckets"
rm -f "${WORK_DIR}/copies.raw"
truncate -s 6G "${WORK_DIR}/copies.raw"
new_vm() {
    cp --sparse=always "${WORK_DIR}/clean.raw" "${WORK_DIR}/disk.raw"
    rm -f "${WORK_DIR}/pool.raw"
    truncate -s 6G "${WORK_DIR}/pool.raw"
    VM_EXTRA_DISKS="${WORK_DIR}/pool.raw ${WORK_DIR}/copies.raw" "${DISTRO_DIR}/scripts/run-vm.sh" "${WORK_DIR}/disk.raw"
    wait_up
}

# A bucket that keeps versions, as we advise.
S3_LOGIN="AKTEST:kinolune-lab-only"
aws() { curl -fsS --retry 10 --retry-all-errors --aws-sigv4 "aws:amz:us-east-1:s3" --user "${S3_LOGIN}" -X PUT "$@"; }
s3 start
aws "http://127.0.0.1:${S3_PORT}/nas"
aws "http://127.0.0.1:${S3_PORT}/nas?versioning" \
    -d '<VersioningConfiguration xmlns="http://s3.amazonaws.com/doc/2006-03-01/"><Status>Enabled</Status></VersioningConfiguration>'

# Another NAS: an sshd with one user, its password made for this run.
(umask 077; od -An -N12 -tx1 /dev/urandom | tr -d ' \n' > "${WORK_DIR}/sftp.pass")
"${ENGINE}" rm -f "${SFTP_NAME}" >/dev/null 2>&1 || true
"${ENGINE}" run -d --name "${SFTP_NAME}" --network host "${BASE_IMAGE}" sleep infinity >/dev/null
"${ENGINE}" exec -i "${SFTP_NAME}" bash -ec 'dnf -y -q install openssh-server >/dev/null; useradd -m backup-lab; p=$(cat); echo "backup-lab:$p" | chpasswd
    mkdir -p /run/sshd; ssh-keygen -A >/dev/null; /usr/sbin/sshd -p "$1" -o ListenAddress=127.0.0.1 -o PasswordAuthentication=yes' - "${SFTP_PORT}" < "${WORK_DIR}/sftp.pass"

new_vm
log "First machine"
check first
log "S3 server off: the copy must fail loudly"
s3 stop
check s3-down
s3 start
check s3-up
stop_vm

log "The machine and its pool are gone; a clean one"
new_vm
check second
log "ALL CHECKS PASSED"
