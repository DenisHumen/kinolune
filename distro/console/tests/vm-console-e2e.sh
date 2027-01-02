#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# End-to-end check of the terminal interface (DIST-039) in a QEMU VM booted
# from our image, against the real alpha-admin, UDisks2, firewalld, bootc:
#
#   distro/console/tests/vm-console-e2e.sh       # ~40 min, needs /dev/kvm
#
# Over SSH in a pseudo-terminal, 80x24 and 200x60: log-in with the password of
# an administrator, a mirror of two disks, a firewall opening closed and
# opened, the journal, an update installed and rolled back.
#
# On tty1, with keys from the QEMU monitor, the text from /dev/vcsu1 and a
# picture of every step in ${SHOTS}: the first boot shows the management; the
# command line, the log-in, menu, back, log out, none of it disturbed by a start
# of the usual log-in; a broken program and a
# stopped alpha-admin lead to the log-in; the log-in on tty2 stays.
#
# The address: the VM answers SSH on one port at its first address and on
# another at the second. Power cut during a trial, nobody confirms, alpha-admin
# killed and NetworkManager restarted meanwhile: the old address is back each
# time. A router that is not there is told before the confirmation. Confirmed on the screen, over SSH and in the web at the new address.
# SELinux enforcing, no denials.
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
SSH_PORT2="${VM_SSH_PORT2:-$((VM_SSH_PORT + 1))}"
WEB_PORT="${VM_WEB_PORT:-$((VM_SSH_PORT + 2))}"
FIRST=10.0.2.15 # DHCP of QEMU
SECOND=10.0.2.50
SHOTS="${SHOTS:-${WORK_DIR}/screen}"
PASSWORD="E2e-$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
export VM_MONITOR="${WORK_DIR}/monitor.sock"

# A connection to an address that is gone ends by itself.
SSH_ANY=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR
         -o ConnectTimeout=5 -o ServerAliveInterval=3 -o ServerAliveCountMax=3 -o BatchMode=yes -i "${KEY}")
SSH_OPTS=("${SSH_ANY[@]}" -p "${VM_SSH_PORT}")
# shellcheck disable=SC2029 # expanded here on purpose
vm() { ssh "${SSH_OPTS[@]}" root@127.0.0.1 "$@"; }
# shellcheck disable=SC2029
vm2() { ssh "${SSH_ANY[@]}" -p "${SSH_PORT2}" root@127.0.0.1 "$@"; } # at the second address
# The VM at whichever address it has now, for the steps on tty1.
ANYWHERE="${WORK_DIR}/vm-anywhere.sh"
{
    echo '#!/usr/bin/env bash'
    printf 'ssh=(ssh'
    printf ' %q' "${SSH_ANY[@]}"
    # The address that answered last comes first: a minute is short.
    printf ')\nlast="$(cat %q 2>/dev/null)"\nfor p in $last %q %q; do\n' "${ANYWHERE}.last" "${VM_SSH_PORT}" "${SSH_PORT2}"
    # shellcheck disable=SC2016 # for the script written here
    printf '%s\n' '    if "${ssh[@]}" -p "$p" root@127.0.0.1 true </dev/null 2>/dev/null; then' \
        "        echo \"\$p\" > '${ANYWHERE}.last'" \
        '        exec "${ssh[@]}" -p "$p" root@127.0.0.1 "$@"' '    fi' 'done' 'exit 255'
} > "${ANYWHERE}"
chmod 0700 "${ANYWHERE}"

cleanup() {
    if [[ "${KEEP:-0}" == 1 ]]; then
        log "KEEP=1: VM and registry left running"
        return
    fi
    if [[ -f "${WORK_DIR}/qemu.pid" ]]; then
        "${qemu_exec[@]}" kill "$(cat "${WORK_DIR}/qemu.pid")" 2>/dev/null || true
        rm -f "${WORK_DIR:?}/qemu.pid" "${WORK_DIR:?}/monitor.sock"
    fi
    "${ENGINE}" rm -fv "${REGISTRY_NAME}" >/dev/null 2>&1 || true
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

tty1() {
    E2E_PASSWORD="${PASSWORD}" python3 -B "${TESTS}/vm_console_e2e.py" tty1 "${VM_MONITOR}" "${SHOTS}" "$@" -- "${ANYWHERE}"
}

# answers vm|vm2 SECONDS: waits until the VM answers at that address.
answers() {
    local end=$((SECONDS + $2))
    until "$1" true 2>/dev/null; do
        if ((SECONDS > end)); then return 1; fi
        sleep 1
    done
}

ipv4() { "$1" "nmcli -g IP4.ADDRESS device show \$(nmcli -g DEVICE,TYPE device | sed -n 's/:ethernet\$//p' | head -1)"; }
# What a power cut would leave: the address settings in the files on the disk.
on_disk() { "$1" "grep -rhE '^(method|address1?)=' /etc/NetworkManager/system-connections/ | sort | uniq | tr '\n' ' '"; }

# back_to_first WHY: the trial of the second address ends by itself.
back_to_first() {
    answers vm 100 || die "$1: the first address is not back"
    [[ "$(ipv4 vm)" == "${FIRST}/24" ]] || die "$1: the address is $(ipv4 vm)"
    if vm2 true 2>/dev/null; then die "$1: the second address still answers"; fi
    case "$(on_disk vm)" in *"${SECOND}"*) die "$1: the second address is on the disk" ;; esac
    log "OK $1: the old address is back"
}

# --- images, disk, VM ------------------------------------------------------------------
log "Starting local registry on 127.0.0.1:${REGISTRY_PORT}"
"${ENGINE}" rm -fv "${REGISTRY_NAME}" >/dev/null 2>&1 || true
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
    VM_EXTRA_FWD="hostfwd=tcp:127.0.0.1:${SSH_PORT2}-${SECOND}:22,hostfwd=tcp:127.0.0.1:${WEB_PORT}-${SECOND}:443" \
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
vm "systemctl is-active --quiet kinolune-console@tty1.service" || die "the first boot does not show the management"
for u in getty@tty1 kmsconvt@tty1; do
    if vm "systemctl is-active --quiet ${u}.service"; then die "${u} runs beside the management"; fi
done
for name in menu меню; do
    [[ "$(vm "${name} --version")" == "${V1}" ]] || die "no command ${name}"
done

# --- the server's own screen -----------------------------------------------------------
tty1 screen
# shellcheck disable=SC2016 # expanded in the VM
[[ "$(vm 'stat -c %U /proc/$(systemctl show -p MainPID --value kinolune-console@tty1)')" == kinolune-console ]] \
    || die "tty1 does not run as its own user"
vm "journalctl -k -b --no-pager | grep -q 'kinolune e2e'" || die "the kernel message is not in the journal"
tty1 broken
vm "systemctl start autovt@tty2.service && systemctl is-active --quiet kmsconvt@tty2.service" || die "no log-in on tty2"
log "OK tty1: the management at the first boot, the command line and back, a log-in when the management does not work"

# --- the address -----------------------------------------------------------------------
[[ "$(ipv4 vm)" == "${FIRST}/24" ]] || die "the VM starts with $(ipv4 vm)"
# First of all the power cut, while NetworkManager still has the network it
# made up itself: that one is on no disk.
tty1 address "${SECOND}" start
answers vm2 20 || die "the second address does not answer during the trial"
python3 - "${VM_MONITOR}" <<'EOF'
import socket, sys, time
with socket.socket(socket.AF_UNIX) as m:
    m.connect(sys.argv[1])
    m.sendall(b"system_reset\n")
    time.sleep(1)
EOF
sleep 5
wait_ssh
back_to_first "power cut during the trial"
vm systemctl is-system-running --wait >/dev/null || true

tty1 address "${SECOND}" wait
back_to_first "nobody confirmed"

tty1 address "${SECOND}" silent
back_to_first "a router and a name server that are not there"

tty1 address "${SECOND}" start
vm2 "systemctl kill -s KILL alpha-admin.service" || die "the second address does not answer during the trial"
back_to_first "alpha-admin killed during the trial"
vm "systemctl restart kinolune-console@tty1.service"

tty1 address "${SECOND}" start
vm2 "systemctl restart NetworkManager.service" || true
back_to_first "NetworkManager restarted during the trial"
vm "systemctl restart kinolune-console@tty1.service"

tty1 address "${SECOND}" keep
answers vm2 20 || die "the confirmed address does not answer"
sleep 70 # longer than a trial
[[ "$(ipv4 vm2)" == "${SECOND}/24" ]] || die "the confirmed address did not stay: $(ipv4 vm2)"
case "$(on_disk vm2)" in *"${SECOND}/24"*) ;; *) die "the confirmed address is not on the disk: $(on_disk vm2)" ;; esac
log "OK confirmed on the screen: the new address stays"

# Back over SSH: this connection breaks, a new one at the other address
# confirms. Its log-in opens the question by itself.
E2E_PASSWORD="${PASSWORD}" python3 -B "${TESTS}/vm_console_e2e.py" address leave "${FIRST}" 24 10.0.2.2 10.0.2.3 -- \
    ssh -tt "${SSH_ANY[@]}" -p "${SSH_PORT2}" anna@127.0.0.1 LANG=en_US.UTF-8 menu
answers vm 20 || die "the first address does not answer during the trial"
console keep
sleep 65
[[ "$(ipv4 vm)" == "${FIRST}/24" ]] || die "the address confirmed over SSH did not stay: $(ipv4 vm)"
log "OK changed over SSH, confirmed after a new connection"

# And in the web, at the new address.
E2E_PASSWORD="${PASSWORD}" python3 -B "${TESTS}/vm_console_e2e.py" address leave "${SECOND}" 24 10.0.2.2 10.0.2.3 -- \
    ssh -tt "${SSH_OPTS[@]}" anna@127.0.0.1 LANG=en_US.UTF-8 menu
answers vm2 20 || die "the second address does not answer during the trial"
web="https://127.0.0.1:${WEB_PORT}/api/v1"
jar="$(mktemp)"
csrf="$(printf '{"username":"anna","password":"%s"}' "${PASSWORD}" | curl -fsSk -c "${jar}" -H 'Content-Type: application/json' -d @- "${web}/session" \
    | python3 -c 'import json,sys; print(json.load(sys.stdin)["csrf_token"])')"
curl -fsSk -b "${jar}" "${web}/network" | grep -q '"state":"waiting"' || die "the web does not show the trial"
curl -fsSk -b "${jar}" -H "X-CSRF-Token: ${csrf}" -X POST "${web}/network/address-change/confirm" | grep -q '"state":"kept"' || die "not kept in the web"
sleep 65
[[ "$(ipv4 vm2)" == "${SECOND}/24" ]] || die "the address confirmed in the web did not stay"
log "OK confirmed in the web at the new address"
# The rest of the test, and the restarts in it, at the first address.
curl -fsSk -b "${jar}" "${web}/network" >/dev/null
vm2 "nmcli -g UUID,TYPE connection show --active | sed -n 's/:802-3-ethernet//p' | head -1 | xargs -I{} sh -c \
    'nmcli connection modify {} ipv4.method auto ipv4.addresses \"\" ipv4.gateway \"\" ipv4.dns \"\" && systemd-run --on-active=1 nmcli connection up {}'" >/dev/null
answers vm 60 || die "DHCP does not give the first address back"
vm "systemctl restart kinolune-console@tty1.service"

vm bash -s < "${TESTS}/socket_check.sh" || die "alpha-admin and its socket do not stop together"
log "OK the socket asks root for a log-in too, a pipe is refused, a stopped alpha-admin stays stopped"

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

# --- the end -----------------------------------------------------------------------------
vm "systemctl is-active --quiet kinolune-console@tty1.service" || die "no management on tty1 after the update and the rollback"
# Without the name of the computer, which is "kinolune" too.
denied="$(vm "journalctl -b --no-pager -o cat _TRANSPORT=audit | grep -E 'avc: +denied' | grep -E 'kinolune|console.sock|setfont|agetty|NetworkManager'" || true)"
[[ -z "${denied}" ]] || die "SELinux denials: ${denied}"
# Searched here: a command line in the VM would put the password into its journal.
if vm "journalctl --no-pager" | grep -cF "${PASSWORD}" >/dev/null; then die "the password is in the journal"; fi
log "ALL CHECKS PASSED"
