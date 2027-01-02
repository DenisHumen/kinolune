#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# DIST-043: what a person sees from power on to the first screen of the system.
#   distro/tests/vm-boot-screen.sh [server|desktop]     # ~25 min, needs what vm-greenboot.sh needs
#
#  1. power on: the moon and its bar, no line of text before the session (Desktop) or the
#     management screen (Server); Esc shows the log and hides it again;
#  2. how long the start takes with the start screen and without it (START_LIMIT, seconds);
#  3. an update is put in place at the restart: a bar of its own and the time left;
#  4. shutdown: the moon goes dim, no text;
#  5. other screens: 3840x2160, 1024x768;
#  6. no video card: the computer starts as fast, nothing waits for a screen that is not there.
#     ONLY=headless does only this.
# Every picture is kept in FILMS (default distro/.work/boot-films).
# Env: ENGINE, QEMU_EXEC, VM_UEFI (see run-vm.sh), IMAGE=tag takes a built image instead of
#      building one, KEEP=1, ROUNDS=n starts of each kind for the times (3).
set -euo pipefail
source "$(dirname "$0")/../scripts/lib.sh"

EDITION="${1:-desktop}"
case "${EDITION}" in
    server) repo=alpha-os build=() ;;
    desktop) repo=alpha-os-desktop build=(--desktop); export VM_DISK_SIZE="${VM_DISK_SIZE_DESKTOP:-24G}" VM_MEM_MB="${VM_MEM_MB_DESKTOP:-4096}" ;;
    *) die "server or desktop?" ;;
esac
mkdir -p "${WORK_DIR}"
KEY="${WORK_DIR}/vm_key"
[[ -f "${KEY}" ]] || ssh-keygen -q -t ed25519 -N '' -C alpha-os-vm-test -f "${KEY}"
read -r -a QEMU_EXEC_ARR <<< "${QEMU_EXEC:-}"
LOCAL_REPO="localhost:${REGISTRY_PORT}/${repo}"
VM_REPO="10.0.2.2:${REGISTRY_PORT}/${repo}"
FILMS="${FILMS:-${WORK_DIR}/boot-films}"
ROUNDS="${ROUNDS:-3}"
START_LIMIT="${START_LIMIT:-1.0}"
DISK="${WORK_DIR}/disk-boot-screen.raw"
rm -rf "${FILMS}"
mkdir -p "${FILMS}"
FILMS="$(cd "${FILMS}" && pwd)"

SSH=(ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR
     -o ConnectTimeout=5 -o BatchMode=yes -i "${KEY}" -p "${VM_SSH_PORT}" root@127.0.0.1)
vm() { "${SSH[@]}" "$@"; }
scr() { python3 "${DISTRO_DIR}/tests/vm_screen.py" "${WORK_DIR}/qmp.sock" "$@"; }

# A wrong picture is remembered, the other films are still made.
failures=0
bad() { printf '\033[1;31mFAIL:\033[0m %s\n' "$*" >&2; failures=$((failures + 1)); }

stop_vm() {
    local pid
    pid="$("${QEMU_EXEC_ARR[@]}" cat "${WORK_DIR}/qemu.pid" 2>/dev/null || true)"
    [[ -z "${pid}" ]] || "${QEMU_EXEC_ARR[@]}" kill "${pid}" 2>/dev/null || true
    "${QEMU_EXEC_ARR[@]}" rm -f "${WORK_DIR}/qemu.pid" "${WORK_DIR}/qmp.sock" 2>/dev/null || true
    sleep 2
}
cleanup() {
    [[ "${KEEP:-0}" != 1 ]] || return 0
    stop_vm
    "${ENGINE}" rm -fv "${REGISTRY_NAME}" >/dev/null 2>&1 || true
    rm -f "${DISK}"
}
trap cleanup EXIT

wait_for() { # wait_for SECONDS WHAT CMD...
    local limit="$1" what="$2" start
    shift 2
    start="$(date +%s)"
    until "$@" >/dev/null 2>&1; do
        (($(date +%s) - start < limit)) || die "not within ${limit} s: ${what}"
        sleep 1
    done
}
boot_id() { vm cat /proc/sys/kernel/random/boot_id 2>/dev/null || true; }
restarted() { local now; now="$(boot_id)"; [[ -n "${now}" && "${now}" != "$1" ]]; }
settled() { wait_for 420 "SSH (see ${WORK_DIR}/serial.log)" vm true; vm systemctl is-system-running --wait >/dev/null || true; }
power_on() { # power_on SCREEN FILM SECONDS
    stop_vm
    VM_SCREEN="$1" "${DISTRO_DIR}/scripts/run-vm.sh" "${DISK}"
    [[ -S "${WORK_DIR}/qmp.sock" ]] || wait_for 10 "the screen of the VM" test -S "${WORK_DIR}/qmp.sock"
    scr film "${FILMS}/$2" "$3" | tee "${FILMS}/$2.txt" >&2
}
# quiet FILM [BARS]: the moon with a bar is seen BARS times (1), each time in one piece: a line of
# text between two pictures of it would make two. At a restart the moon of the shutdown has none.
quiet() {
    python3 - "${FILMS}/$1/film.json" "${2:-1}" <<'EOF' || bad "$1: see ${FILMS}/$1"
import json, sys
seen, pieces, piece = json.load(open(sys.argv[1])), [], []
for s in [*seen, {"kind": "other"}]:
    if s["kind"] == "other":
        if any(p["bar"] for p in piece):
            pieces.append([p["t"] for p in piece if p["kind"] == "splash"])
        piece = []
    else:
        piece.append(s)
print("the moon with a bar: " + ", ".join(f"{p[0]}-{p[-1]} s, {len(p)} pictures" for p in pieces))
sys.exit(len(pieces) != int(sys.argv[2]))
EOF
}
reboot_film() { # reboot_film FILM SECONDS [COMMAND]
    local old
    old="$(boot_id)"
    vm "${3:-systemctl reboot}" || true
    scr film "${FILMS}/$1" "$2" | tee "${FILMS}/$1.txt" >&2
    wait_for 420 "the machine restarted" restarted "${old}"
    settled
}

if [[ -z "${IMAGE:-}" ]]; then
    IMAGE="${LOCAL_REPO}:boot-screen"
    ALPHA_SIGNATURE_POLICY=off "${DISTRO_DIR}/scripts/build-image.sh" "${build[@]}" "${IMAGE}" 0.0.5-test.1
fi
ENGINE="${ENGINE}" "${DISTRO_DIR}/tests/boot-splash.sh" "${IMAGE}"
"${ENGINE}" rm -fv "${REGISTRY_NAME}" >/dev/null 2>&1 || true
"${ENGINE}" run -d --name "${REGISTRY_NAME}" -p "127.0.0.1:${REGISTRY_PORT}:5000" docker.io/library/registry:3 >/dev/null
push() { "${ENGINE}" tag "$1" "${LOCAL_REPO}:screen"; "${ENGINE}" push -q "${LOCAL_REPO}:screen" >/dev/null; }
push "${IMAGE}"
"${DISTRO_DIR}/scripts/make-disk.sh" "docker://${LOCAL_REPO}:screen" "${VM_REPO}:screen" "${DISK}" "${KEY}.pub"

# seconds from the kernel to the goal of this start
goal=multi-user.target
# graphical.target of Desktop waits for the health check, 10 s and more after the session is there.
[[ "${EDITION}" == server ]] || goal=plasmalogin.service
took() { vm "systemctl show -P ActiveEnterTimestampMonotonic ${goal}" | awk '{printf "%.1f\n", $1 / 1e6}'; }
headless() {
    local usual="$1" now failed
    stop_vm
    VM_HEADLESS=1 "${DISTRO_DIR}/scripts/run-vm.sh" "${DISK}"
    settled
    if vm "ls -d /sys/class/drm/card[0-9]" >/dev/null 2>&1; then bad "the VM still has a video card"; fi
    now="$(took)"
    vm "journalctl -b -o short-monotonic --no-pager" > "${FILMS}/7-headless.journal"
    vm "test ! -e /run/plymouth/pid" || bad "no video card: the start screen did not quit"
    failed="$(vm "systemctl --failed --no-legend --plain" || true)"
    [[ -z "${failed}" ]] || bad "no video card: ${failed}"
    python3 -c "import sys; sys.exit(${now} - ${usual} > 5)" || {
        bad "without a video card ${now} s, with one ${usual} s"
        vm "systemd-analyze critical-chain ${goal} --no-pager; systemd-analyze blame --no-pager | head -12; journalctl -b -o short-monotonic --no-pager | grep -i 'plymouth\\|drm\\|udev-settle'" >&2 || true
    }
    log "DONE no video card: ${now} s to ${goal}, with one ${usual} s"
}
if [[ "${ONLY:-}" == headless ]]; then
    stop_vm # the plain video card of QEMU is enough here, no pictures are taken
    "${DISTRO_DIR}/scripts/run-vm.sh" "${DISK}"
    settled
    old="$(boot_id)"
    vm systemctl reboot || true
    wait_for 420 "the machine restarted" restarted "${old}"
    settled
    headless "$(took)"
    ((failures == 0)) || die "${failures} checks failed"
    log "OK ${EDITION} without a video card"
    exit 0
fi

# --- 1. power on -------------------------------------------------------------------------------
power_on 1920x1080 1-first-start 75
settled
vm "journalctl -b -o short-monotonic --no-pager" > "${FILMS}/1-first-start.journal"
vm "test ! -e /run/plymouth/pid" || bad "the start screen did not quit"
reboot_film 2-restart 75
vm "journalctl -b -o short-monotonic --no-pager" > "${FILMS}/2-restart.journal"
quiet 2-restart
vm "cat /var/lib/plymouth/boot-duration" > "${FILMS}/boot-duration.txt" || bad "Plymouth did not remember the times of the start"
quiet 1-first-start
log "DONE start and restart"

vm systemctl reboot || true
scr bar 120 || bad "no bar after a restart"
scr key esc
scr film "${FILMS}/3-escape" 3 >&2
scr key esc
grep -q '"other"' "${FILMS}/3-escape/film.json" || bad "Esc does not show the log"
settled
log "DONE Esc"

# --- 2. times ----------------------------------------------------------------------------------
times() { # seconds from the kernel to the goal, the middle one of ROUNDS starts
    local i
    for ((i = 0; i < ROUNDS; i++)); do
        local old
        old="$(boot_id)"
        vm systemctl reboot || true
        wait_for 420 "the machine restarted" restarted "${old}"
        settled
        vm "systemctl show -P ActiveEnterTimestampMonotonic ${goal}"
    done | sort -n | awk '{t[NR] = $1} END {printf "%.1f\n", t[int((NR + 1) / 2)] / 1e6}'
}
with="$(times)"
vm "rpm-ostree kargs --append=plymouth.enable=0 --append=rd.plymouth=0" >/dev/null
settled
times >/dev/null # the first start of a new deployment is slower
without="$(times)"
vm "rpm-ostree kargs --delete=plymouth.enable=0 --delete=rd.plymouth=0" >/dev/null
old="$(boot_id)" # the arguments of the running kernel count for its shutdown too
vm systemctl reboot || true
wait_for 420 "the machine restarted" restarted "${old}"
settled
log "TIME kernel -> ${goal}: ${with} s with the start screen, ${without} s without"
echo "kernel to ${goal}: with ${with} s, without ${without} s" > "${FILMS}/times.txt"
python3 -c "import sys; sys.exit(${with} - ${without} > ${START_LIMIT})" || bad "the start is slower by more than ${START_LIMIT} s"

# --- 3. an update --------------------------------------------------------------------------------
printf 'FROM %s\nRUN sed -i "s/^ALPHA_OS_VERSION=.*/ALPHA_OS_VERSION=0.0.5-test.2/" /usr/share/alpha/version\n' "${IMAGE}" \
    > "${WORK_DIR}/Containerfile.screen2"
"${ENGINE}" build -q -t "${LOCAL_REPO}:screen2" -f "${WORK_DIR}/Containerfile.screen2" "${WORK_DIR}" >/dev/null
push "${LOCAL_REPO}:screen2"
vm "printf '[[registry]]\nlocation = \"10.0.2.2:${REGISTRY_PORT}\"\ninsecure = true\n' > /etc/containers/registries.conf.d/50-alpha-local.conf
    grep -q ^LANG=ru /etc/locale.conf 2>/dev/null || echo LANG=ru_RU.UTF-8 > /etc/locale.conf
    bootc upgrade" >&2
reboot_film 4-update 110
quiet 4-update 2
vm "grep -q 0.0.5-test.2 /usr/share/alpha/version" || die "the update is not there"
vm "cat /var/lib/kinolune-os/update-seconds" > "${FILMS}/update-seconds.txt" || bad "the time of the update was not remembered"
log "DONE update, $(cat "${FILMS}/update-seconds.txt") s, with a screen of its own"

# --- 4. shutdown --------------------------------------------------------------------------------
vm systemctl poweroff || true
scr film "${FILMS}/5-shutdown" 25 2>/dev/null | tee "${FILMS}/5-shutdown.txt" >&2 || true # ends with the VM

# --- 5. other screens ---------------------------------------------------------------------------
for size in 3840x2160 1024x768; do
    power_on "${size}" "6-${size}" 50
    quiet "6-${size}"
    settled
done

# --- 6. no video card ---------------------------------------------------------------------------
headless "${with}"
((failures == 0)) || die "${failures} checks failed; pictures in ${FILMS}"
log "OK start screen of ${EDITION}; pictures in ${FILMS}"
