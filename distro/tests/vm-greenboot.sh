#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# DIST-011: greenboot health checks of Kinolune OS updates, in QEMU.
#
#   distro/tests/vm-greenboot.sh       # ~30 min, needs what vm-os-update.sh needs
#
# 1. N-1 -> N: v1 on a disk, update to v2; the required checks pass on v2,
#    greenboot marks the boot good, the boot counter is gone.
# 2. A bad update: v3 is v2 with a media server that does not start. After
#    the update the required checks fail on every boot of v3; after
#    GREENBOOT_MAX_BOOT_ATTEMPTS boots the machine is back on v2 by itself,
#    stays there across another restart, and /var/lib/alpha/failed-updates
#    tells why.
# Env: ENGINE, QEMU_EXEC (see run-vm.sh), KEEP=1 leaves the VM and registry running.
set -euo pipefail
source "$(dirname "$0")/../scripts/lib.sh"

mkdir -p "${WORK_DIR}"
KEY="${WORK_DIR}/vm_key"
[[ -f "${KEY}" ]] || ssh-keygen -q -t ed25519 -N '' -C alpha-os-vm-test -f "${KEY}"
read -r -a QEMU_EXEC_ARR <<< "${QEMU_EXEC:-}"

LOCAL_REPO="localhost:${REGISTRY_PORT}/alpha-os"
VM_REPO="10.0.2.2:${REGISTRY_PORT}/alpha-os"
V1="0.0.3-test.1"
V2="0.0.3-test.2"
V3="0.0.3-test.3-broken"

SSH=(ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR
     -o ConnectTimeout=5 -o BatchMode=yes -i "${KEY}" -p "${VM_SSH_PORT}" root@127.0.0.1)
vm() { "${SSH[@]}" "$@"; }

cleanup() {
    if [[ "${KEEP:-0}" == 1 ]]; then
        log "KEEP=1: VM and registry left running"
        return
    fi
    local pid
    pid="$("${QEMU_EXEC_ARR[@]}" cat "${WORK_DIR}/qemu.pid" 2>/dev/null || true)"
    [[ -n "${pid}" ]] && "${QEMU_EXEC_ARR[@]}" kill "${pid}" 2>/dev/null || true
    "${QEMU_EXEC_ARR[@]}" rm -f "${WORK_DIR}/qemu.pid" 2>/dev/null || true
    "${ENGINE}" rm -fv "${REGISTRY_NAME}" >/dev/null 2>&1 || true
}
trap cleanup EXIT

wait_ssh() {
    local _
    for _ in $(seq 1 90); do
        if vm true 2>/dev/null; then return 0; fi
        sleep 5
    done
    die "VM did not come up over SSH (see ${WORK_DIR}/serial.log)"
}

# reboot_vm: restart and wait until the system finished starting.
reboot_vm() {
    vm systemctl reboot || true
    local _
    for _ in $(seq 1 90); do
        vm true 2>/dev/null || break
        sleep 2
    done
    wait_ssh
    vm systemctl is-system-running --wait >/dev/null || true
}

version() { vm 'sed -n "s/^ALPHA_OS_VERSION=//p" /usr/share/alpha/version'; }
healthy() { vm systemctl is-active --quiet greenboot-healthcheck.service; }
grubenv() { vm grub2-editenv list 2>/dev/null; }

push() { # push LOCAL_TAG: the tag the VM follows moves to it
    "${ENGINE}" tag "${LOCAL_REPO}:$1" "${LOCAL_REPO}:gb"
    "${ENGINE}" push -q "${LOCAL_REPO}:gb" >/dev/null
}

# --- images ---------------------------------------------------------------------------------
log "Starting local registry on 127.0.0.1:${REGISTRY_PORT}"
"${ENGINE}" rm -fv "${REGISTRY_NAME}" >/dev/null 2>&1 || true
"${ENGINE}" run -d --name "${REGISTRY_NAME}" -p "127.0.0.1:${REGISTRY_PORT}:5000" \
    docker.io/library/registry:2 >/dev/null
export ALPHA_SIGNATURE_POLICY=off
"${DISTRO_DIR}/scripts/build-image.sh" "${LOCAL_REPO}:gb-v1" "${V1}"
"${DISTRO_DIR}/scripts/build-image.sh" "${LOCAL_REPO}:gb-v2" "${V2}"
# v3: v2 whose media server never starts, the kind of update greenboot must undo.
printf '%s\n' "FROM ${LOCAL_REPO}:gb-v2" \
    "RUN mkdir -p /usr/lib/systemd/system/alpha-media.service.d && printf '[Service]\\nExecStart=\\nExecStart=/usr/bin/false\\n' > /usr/lib/systemd/system/alpha-media.service.d/99-broken.conf && sed -i 's/^ALPHA_OS_VERSION=.*/ALPHA_OS_VERSION=${V3}/' /usr/share/alpha/version" \
    > "${WORK_DIR}/Containerfile.broken"
"${ENGINE}" build -q -t "${LOCAL_REPO}:gb-v3" -f "${WORK_DIR}/Containerfile.broken" "${WORK_DIR}" >/dev/null
push gb-v1

# --- v1 on the disk -------------------------------------------------------------------------
"${DISTRO_DIR}/scripts/make-disk.sh" "docker://${LOCAL_REPO}:gb" "${VM_REPO}:gb" \
    "${WORK_DIR}/disk.raw" "${KEY}.pub"
"${DISTRO_DIR}/scripts/run-vm.sh" "${WORK_DIR}/disk.raw"
wait_ssh
vm systemctl is-system-running --wait >/dev/null || true
vm "printf '[[registry]]\nlocation = \"10.0.2.2:${REGISTRY_PORT}\"\ninsecure = true\n' \
    > /etc/containers/registries.conf.d/50-alpha-local.conf"
# Shorter waits of the required checks: the bad boots below take less time.
vm "mkdir -p /etc/alpha && echo ALPHA_HEALTH_WAIT=60 > /etc/alpha/health.conf"
[[ "$(version)" == "${V1}" ]] || die "booted $(version), expected ${V1}"
healthy || die "greenboot health check did not pass on ${V1}: $(vm journalctl -b -u greenboot-healthcheck --no-pager | tail -20)"
log "OK ${V1} booted, health checks passed"

# --- 1. N-1 -> N ----------------------------------------------------------------------------
push gb-v2
vm bootc upgrade --quiet >/dev/null
grubenv | grep -q '^boot_counter=' && die "boot counter set before the restart"
reboot_vm
[[ "$(version)" == "${V2}" ]] || die "after the update booted $(version), expected ${V2}"
healthy || die "health checks failed on ${V2}: $(vm journalctl -b -u greenboot-healthcheck --no-pager | tail -30)"
env="$(grubenv)"
grep -q '^boot_success=1' <<< "${env}" || die "boot not marked good: ${env}"
grep -q '^boot_counter=' <<< "${env}" && die "boot counter left after a good boot: ${env}"
log "OK N-1 -> N: ${V2} booted, health checks passed, boot marked good"

# --- 2. a bad update rolls back by itself ----------------------------------------------------
push gb-v3
vm bootc upgrade --quiet >/dev/null
vm systemctl reboot || true
log "Waiting for the failed boots of ${V3} and the way back to ${V2}"
back=""
for _ in $(seq 1 180); do
    sleep 10
    v="$(version 2>/dev/null || true)"
    if [[ "${v}" == "${V2}" ]] && healthy 2>/dev/null; then
        back=1
        break
    fi
done
[[ -n "${back}" ]] || die "not back on ${V2} (booted: '$(version 2>/dev/null || true)'; see ${WORK_DIR}/serial.log)"
vm systemctl is-system-running --wait >/dev/null || true
log "OK ${V3} failed its health checks and ${V2} booted again by itself"

failed="$(vm 'ls -1 /var/lib/alpha/failed-updates 2>/dev/null | wc -l')"
[[ "${failed}" -ge 1 ]] || die "no diagnostics in /var/lib/alpha/failed-updates"
vm "grep -qx '${V3}' /var/lib/alpha/failed-updates/*/version" || die "the diagnostics are not about ${V3}"
vm "grep -l . /var/lib/alpha/failed-updates/*/alpha-media.log" >/dev/null || die "no media server log in the diagnostics"
log "OK diagnostics of the failed update kept (${failed})"

reboot_vm
[[ "$(version)" == "${V2}" ]] || die "after another restart booted $(version): the bad update came back"
healthy || die "health checks failed on ${V2} after the restart"
log "OK ${V2} stays after another restart"
log "PASS: greenboot health checks and automatic rollback of a bad update"
