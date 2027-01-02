#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# DIST-039: the recovery screen in the initramfs, in QEMU.
#
#   distro/tests/vm-recovery.sh       # ~20 min, needs what vm-os-update.sh needs
#
# 1. A version that does not start: v2 loses its files on the disk. Instead of the shell of
#    dracut there is the recovery screen with the reason; nobody presses a key, and after the
#    countdown the computer starts v1 by itself.
# 2. A good start allows the countdown again and leaves the language for the screen; the
#    choice of the previous version was for once.
# 3. A disk that is not there: the screen says so, there is no countdown, the computer waits.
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
    "${ENGINE}" tag "${LOCAL_REPO}:$1" "${LOCAL_REPO}:rec"
    "${ENGINE}" push -q "${LOCAL_REPO}:rec" >/dev/null
}

# --- images ---------------------------------------------------------------------------------
log "Starting local registry on 127.0.0.1:${REGISTRY_PORT}"
"${ENGINE}" rm -fv "${REGISTRY_NAME}" >/dev/null 2>&1 || true
"${ENGINE}" run -d --name "${REGISTRY_NAME}" -p "127.0.0.1:${REGISTRY_PORT}:5000" \
    docker.io/library/registry:2 >/dev/null
export ALPHA_SIGNATURE_POLICY=off
"${DISTRO_DIR}/scripts/build-image.sh" "${LOCAL_REPO}:rec-v1" "${V1}"
"${DISTRO_DIR}/scripts/build-image.sh" "${LOCAL_REPO}:rec-v2" "${V2}"
push rec-v1

# --- v1 on the disk -------------------------------------------------------------------------
"${DISTRO_DIR}/scripts/make-disk.sh" "docker://${LOCAL_REPO}:rec" "${VM_REPO}:rec" \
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


# --- v2 beside it ---------------------------------------------------------------------------
push rec-v2
vm "echo LANG=en_US.UTF-8 > /etc/locale.conf"
vm bootc upgrade --quiet >/dev/null
reboot_vm
[[ "$(version)" == "${V2}" ]] || die "after the update booted $(version), expected ${V2}"
healthy || die "health checks failed on ${V2}"
grep -q '^kinolune_lang=en$' <<< "$(grubenv)" || die "the language is not left for the recovery screen: $(grubenv)"

# screen_has TEXT SECONDS: on the serial line, which is the console of the VM, since the mark.
mark=0
mark() { mark="$(stat -c %s "${WORK_DIR}/serial.log")"; }
screen_has() {
    local _
    for _ in $(seq 1 "$2"); do
        if grep -aqF "$1" <<< "$(tail -c "+$((mark + 1))" "${WORK_DIR}/serial.log" | tr -d '\000')"; then return 0; fi
        sleep 1
    done
    return 1
}
no_screen() { # what was there instead
    tail -c "+$((mark + 1))" "${WORK_DIR}/serial.log" | tr -d '\000' | tail -c 6000 >&2
    die "$1"
}
# The entry of the version in use, and a way to break its start.
# shellcheck disable=SC2016 # expands in the VM
entry() { vm 'grep -l "$(grep -o "ostree=[^ ]*" /proc/cmdline)" /boot/loader/entries/*.conf | head -1'; }
# The quiet start writes nothing to the serial line, the only thing read here, so a broken
# entry gets it as its console.
restart_broken() { # SED: what is changed in the first entry
    mark
    vm "mount -o remount,rw /boot 2>/dev/null; cp '${first}' /root/entry && sed -i -e '$1' -e '/^options /s/\$/ console=tty0 console=ttyS0/' '${first}' && sync"
    vm systemctl reboot || true
}

# --- 1. a version that does not start -------------------------------------------------------
first="$(entry)"
restart_broken 's,ostree=/ostree/boot,ostree=/ostree/gone,'
screen_has "The system did not start" 180 || no_screen "no recovery screen (see ${WORK_DIR}/serial.log)"
screen_has "Code: boot-version" 5 || no_screen "another reason is on the screen"
screen_has "starts by itself in" 5 || no_screen "no countdown"
log "OK a version that does not start: the recovery screen says so"
sleep 20
wait_ssh
vm systemctl is-system-running --wait >/dev/null || true
[[ "$(version)" == "${V1}" ]] || die "booted $(version), expected ${V1}"
log "OK nobody was near: ${V1} started by itself"

# --- 2. a good start ------------------------------------------------------------------------
healthy || die "health checks failed on ${V1}"
env="$(grubenv)"
grep -q '^kinolune_recovered=' <<< "${env}" &&
    die "the countdown is not allowed again: ${env}; $(vm journalctl -b -u greenboot-healthcheck -o cat --no-pager | tail -30)"
grep -q '^kinolune_previous=' <<< "${env}" && die "the previous version was chosen for more than once: ${env}"
vm "mount -o remount,rw /boot 2>/dev/null; cp /root/entry '${first}' && sync"
reboot_vm
[[ "$(version)" == "${V2}" ]] || die "after the repair booted $(version), expected ${V2}"
log "OK the previous version was for once; the repaired ${V2} starts as usual"

# --- 3. no disk -----------------------------------------------------------------------------
restart_broken 's,root=UUID=[^ ]*,root=UUID=deadbeef-0000-4000-8000-000000000000 rd.timeout=15,'
screen_has "Code: boot-disk" 300 || no_screen "no recovery screen without a disk (see ${WORK_DIR}/serial.log)"
screen_has "starts by itself in" 40 && die "a countdown, although the previous version would not help"
log "OK without the system disk: the screen says so and waits"
pid="$("${QEMU_EXEC_ARR[@]}" cat "${WORK_DIR}/qemu.pid")"
"${QEMU_EXEC_ARR[@]}" kill "${pid}"
sleep 3
log "PASS: the recovery screen"
