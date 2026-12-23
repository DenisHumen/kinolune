#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# End-to-end check of the terminal interface (DIST-039) in a QEMU VM booted
# from our image, against the real alpha-admin, UDisks2, firewalld, bootc:
#
#   distro/console/tests/vm-console-e2e.sh       # ~30 min, needs /dev/kvm
#
# Over SSH in a pseudo-terminal, 80x24 and 200x60: log-in with the password of
# an administrator, a mirror of two disks, a firewall opening closed and
# opened, the journal, an update installed and rolled back. On tty1: the unit
# is turned on as its comment says, keys come from the QEMU monitor, the text
# from /dev/vcsu1; the log-in on tty2 stays. SELinux enforcing, no denials.
#
# Not here: changing the address of the server. The API does not have it
# until the owner decides (docs/design/console-tui-spec.md, section 12).
#
# Requirements as distro/tests/vm-switch-rollback.sh. QEMU_EXEC="docker exec <c>" runs
# QEMU in a helper container (see scripts/run-vm.sh). KEEP=1 leaves the VM running.
set -euo pipefail
source "$(dirname "$0")/../../scripts/lib.sh"

TESTS="${DISTRO_DIR}/console/tests"
mkdir -p "${WORK_DIR}"
KEY="${WORK_DIR}/vm_key"
[[ -f "${KEY}" ]] || ssh-keygen -q -t ed25519 -N '' -C alpha-os-vm-test -f "${KEY}"
read -r -a qemu_exec <<< "${QEMU_EXEC:-}"

LOCAL_REPO="localhost:${REGISTRY_PORT}/alpha-os"
VM_REPO="10.0.2.2:${REGISTRY_PORT}/alpha-os"
V1="0.0.3-console.1"
V2="0.0.3-console.2"
PASSWORD="E2e-$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
export VM_MONITOR="${WORK_DIR}/monitor.sock"

SSH_OPTS=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR
          -o ConnectTimeout=5 -o BatchMode=yes -i "${KEY}" -p "${VM_SSH_PORT}")
# shellcheck disable=SC2029 # expanded here on purpose
vm() { ssh "${SSH_OPTS[@]}" root@127.0.0.1 "$@"; }

cleanup() {
    if [[ "${KEEP:-0}" == 1 ]]; then
        log "KEEP=1: VM and registry left running"
        return
    fi
    if [[ -f "${WORK_DIR}/qemu.pid" ]]; then
        "${qemu_exec[@]}" kill "$(cat "${WORK_DIR}/qemu.pid")" 2>/dev/null || true
        rm -f "${WORK_DIR:?}/qemu.pid" "${WORK_DIR:?}/monitor.sock"
    fi
    "${ENGINE}" rm -f "${REGISTRY_NAME}" >/dev/null 2>&1 || true
}
trap cleanup EXIT

wait_ssh() {
    for _ in $(seq 1 60); do
        if vm true 2>/dev/null; then return 0; fi
        sleep 5
    done
    die "VM did not come up over SSH (see ${WORK_DIR}/serial.log)"
}

wait_restart() {
    for _ in $(seq 1 150); do
        vm true 2>/dev/null || break
        sleep 2
    done
    vm true 2>/dev/null && die "the VM did not restart"
    wait_ssh
    vm systemctl is-system-running --wait >/dev/null || true
}

version() { vm 'sed -n "s/^ALPHA_OS_VERSION=//p" /usr/share/alpha/version'; }

# The program over SSH as anna; the password goes through the environment.
console() {
    E2E_PASSWORD="${PASSWORD}" python3 -B "${TESTS}/vm_console_e2e.py" "$@" -- \
        ssh -tt "${SSH_OPTS[@]}" anna@127.0.0.1 LANG=en_US.UTF-8 kinolune-console
}

# --- images, disk, VM ------------------------------------------------------------------
log "Starting local registry on 127.0.0.1:${REGISTRY_PORT}"
"${ENGINE}" rm -f "${REGISTRY_NAME}" >/dev/null 2>&1 || true
"${ENGINE}" run -d --name "${REGISTRY_NAME}" -p "127.0.0.1:${REGISTRY_PORT}:5000" \
    docker.io/library/registry:2 >/dev/null
export ALPHA_SIGNATURE_POLICY=off
"${DISTRO_DIR}/scripts/build-image.sh" "${LOCAL_REPO}:console-v1" "${V1}"
"${DISTRO_DIR}/scripts/build-image.sh" "${LOCAL_REPO}:console-v2" "${V2}"
"${ENGINE}" tag "${LOCAL_REPO}:console-v1" "${LOCAL_REPO}:console"
"${ENGINE}" push -q "${LOCAL_REPO}:console" >/dev/null
"${DISTRO_DIR}/scripts/make-disk.sh" "docker://${LOCAL_REPO}:console" "${VM_REPO}:console" \
    "${WORK_DIR}/disk.raw" "${KEY}.pub"
for d in pool1 pool2; do
    # Emptied first: no file system of an earlier run.
    truncate -s 0 "${WORK_DIR:?}/${d}.raw"
    truncate -s 4G "${WORK_DIR:?}/${d}.raw"
done
VM_EXTRA_DISKS="${WORK_DIR}/pool1.raw ${WORK_DIR}/pool2.raw" \
    "${DISTRO_DIR}/scripts/run-vm.sh" "${WORK_DIR}/disk.raw"
wait_ssh
vm systemctl is-system-running --wait >/dev/null || true
[[ "$(version)" == "${V1}" ]] || die "booted $(version), expected ${V1}"
[[ "$(vm getenforce)" == Enforcing ]] || die "SELinux is not enforcing"
vm "printf '[[registry]]\nlocation = \"10.0.2.2:${REGISTRY_PORT}\"\ninsecure = true\n' \
    > /etc/containers/registries.conf.d/50-alpha-local.conf"
vm "useradd -m -G wheel anna && install -d -m 700 -o anna -g anna ~anna/.ssh &&
    install -m 600 -o anna -g anna ~root/.ssh/authorized_keys ~anna/.ssh/authorized_keys &&
    restorecon -R ~anna/.ssh"
printf 'anna:%s\n' "${PASSWORD}" | vm chpasswd
log "OK ${V1} booted, SELinux enforcing"

# --- socket and program ----------------------------------------------------------------
[[ "$(vm "stat -c %a /run/alpha-admin/console.sock")" == 666 ]] || die "mode of console.sock"
[[ "$(vm "curl -s -o /dev/null -w '%{http_code}' --unix-socket /run/alpha-admin/console.sock \
    http://localhost/api/v1/storage")" == 401 ]] || die "root is served without a log-in"
code=0
vm "echo not-a-password | kinolune-console" >/dev/null 2>&1 || code=$?
[[ "${code}" == 2 ]] || die "a password from a pipe was read (exit code ${code})"
vm "test ! -e /etc/systemd/system/multi-user.target.wants/kinolune-console@tty1.service" \
    || die "the unit of tty1 is enabled by the image"
vm bash -s < "${TESTS}/socket_check.sh" || die "alpha-admin and its socket do not stop together"
log "OK the socket asks root for a log-in too, a pipe is refused, a stopped alpha-admin stays stopped, tty1 is untouched"

# --- over SSH --------------------------------------------------------------------------
console pool
vm "findmnt -n -o FSTYPE /var/srv/pools/console" | grep -qx btrfs || die "the pool is not mounted"
[[ "$(vm "btrfs filesystem show /var/srv/pools/console | grep -c devid")" == 2 ]] || die "the pool does not have two disks"
vm "btrfs filesystem df /var/srv/pools/console" | grep -q 'Data, RAID1' || die "the pool is not a mirror"
log "OK a mirror of two disks"

console opening off
if vm "firewall-cmd --zone=home --query-port=8487/tcp" >/dev/null; then die "the media port is still open"; fi
console opening on
vm "firewall-cmd --zone=home --query-port=8487/tcp" >/dev/null || die "the media port is not open again"
log "OK the network: a firewall opening closed and opened"

console journal
log "OK the journal at 200x60"

"${ENGINE}" tag "${LOCAL_REPO}:console-v2" "${LOCAL_REPO}:console"
"${ENGINE}" push -q "${LOCAL_REPO}:console" >/dev/null
console update "${V2}"
wait_restart
[[ "$(version)" == "${V2}" ]] || die "after the update booted $(version), expected ${V2}"
console rollback "${V1}"
wait_restart
[[ "$(version)" == "${V1}" ]] || die "after the rollback booted $(version), expected ${V1}"
vm "findmnt -n /var/srv/pools/console" >/dev/null || die "the pool is gone after the restarts"
log "OK updated to ${V2} and rolled back to ${V1}"

# --- tty1 --------------------------------------------------------------------------------
vm "systemctl mask --now getty@tty1.service kmsconvt@tty1.service &&
    systemctl enable --now kinolune-console@tty1.service && chvt 1"
E2E_PASSWORD="${PASSWORD}" python3 -B "${TESTS}/vm_console_e2e.py" tty1 "${VM_MONITOR}" -- \
    ssh "${SSH_OPTS[@]}" root@127.0.0.1
# shellcheck disable=SC2016 # expanded in the VM
[[ "$(vm 'stat -c %U /proc/$(systemctl show -p MainPID --value kinolune-console@tty1)')" == kinolune-console ]] \
    || die "tty1 does not run as its own user"
vm "systemctl start getty@tty2.service && systemctl is-active --quiet getty@tty2.service" \
    || die "no log-in on tty2"
vm "journalctl -k -b --no-pager | grep -q 'kinolune e2e'" || die "the kernel message is not in the journal"
log "OK tty1 under its own user, the kernel does not write over it, the log-in on tty2 stays"

denied="$(vm "journalctl -b --no-pager _TRANSPORT=audit | grep -E 'avc: +denied' | grep -E 'kinolune-console|console.sock|setfont'" || true)"
[[ -z "${denied}" ]] || die "SELinux denials: ${denied}"
# Searched here: a command line in the VM would put the password into its journal.
if vm "journalctl --no-pager" | grep -cF "${PASSWORD}" >/dev/null; then die "the password is in the journal"; fi
log "ALL CHECKS PASSED"
