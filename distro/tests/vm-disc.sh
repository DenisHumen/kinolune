#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# PLAY-020: a disc in the drive of a Kinolune OS server, in QEMU.
#
#   distro/tests/vm-disc.sh           # ~15 min, needs what vm-os-update.sh needs
#
# The media server runs without rights, so this is where a drive could stay closed to it:
# 1. a DVD in /dev/sr0 is seen with its film, tracks and chapters, nothing mounts it;
# 2. its clip is read over the API, whole ranges equal to the bytes of the disc;
# 3. the disc is taken out in the middle: the list empties and the clip is gone;
# 4. put in again it has the same id, so a film goes on from its place.
# Env: ENGINE, QEMU_EXEC (see run-vm.sh), KEEP=1 leaves the VM running,
# DISC=file.iso takes another disc.
set -euo pipefail
source "$(dirname "$0")/../scripts/lib.sh"

mkdir -p "${WORK_DIR}"
KEY="${WORK_DIR}/vm_key"
[[ -f "${KEY}" ]] || ssh-keygen -q -t ed25519 -N '' -C alpha-os-vm-test -f "${KEY}"
read -r -a QEMU_EXEC_ARR <<< "${QEMU_EXEC:-}"
IMAGE="localhost:${REGISTRY_PORT}/alpha-os:disc"
DISC="${DISC:-${WORK_DIR}/dvd.iso}"
MON="${WORK_DIR}/mon.sock"

SSH=(ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR
     -o ConnectTimeout=5 -o BatchMode=yes -i "${KEY}" -p "${VM_SSH_PORT}" root@127.0.0.1)
vm() { "${SSH[@]}" "$@"; }

cleanup() {
    if [[ "${KEEP:-0}" == 1 ]]; then
        log "KEEP=1: the VM is left running"
        return
    fi
    local pid
    pid="$("${QEMU_EXEC_ARR[@]}" cat "${WORK_DIR}/qemu.pid" 2>/dev/null || true)"
    [[ -n "${pid}" ]] && "${QEMU_EXEC_ARR[@]}" kill "${pid}" 2>/dev/null || true
    "${QEMU_EXEC_ARR[@]}" rm -f "${WORK_DIR}/qemu.pid" 2>/dev/null || true
    "${ENGINE}" rm -fv "${REGISTRY_NAME}" >/dev/null 2>&1 || true
}
trap cleanup EXIT

monitor() { # COMMAND
    "${QEMU_EXEC_ARR[@]}" python3 -c '
import socket, sys, time
s = socket.socket(socket.AF_UNIX)
s.connect(sys.argv[1])
time.sleep(0.3)
s.sendall(sys.argv[2].encode() + b"\n")
time.sleep(1)
print(s.recv(65536).decode(errors="replace"))' "${MON}" "$1"
}
# The door of the media server for the system: only alpha-admin gets in, and whoever the
# header names is signed in.
api() { # PATH [CURL OPTIONS]
    local path="$1"
    shift
    vm runuser -u alpha-admin -- curl -sS --unix-socket /run/alpha-media/door.sock -H "'X-Kinolune-System-User: anna'" "$@" "'http://localhost${path}'"
}
discs() { api /api/v1/discs; }
field() { python3 -c 'import json,sys; d=json.load(sys.stdin)["discs"]; print(eval(sys.argv[1]))' "$1"; }
wait_discs() { # NUMBER
    local _
    for _ in $(seq 1 45); do
        [[ "$(discs | field 'len(d)' 2>/dev/null)" == "$1" ]] && return 0
        sleep 2
    done
    return 1
}

[[ -s "${DISC}" ]] || "${DISTRO_DIR}/tests/make-dvd.sh" "${DISC}"
"${ENGINE}" rm -fv "${REGISTRY_NAME}" >/dev/null 2>&1 || true
"${ENGINE}" run -d --name "${REGISTRY_NAME}" -p "127.0.0.1:${REGISTRY_PORT}:5000" \
    docker.io/library/registry:2 >/dev/null
export ALPHA_SIGNATURE_POLICY=off
"${DISTRO_DIR}/scripts/build-image.sh" "${IMAGE}" "0.0.3-disc.1"
"${ENGINE}" push -q "${IMAGE}" >/dev/null
"${DISTRO_DIR}/scripts/make-disk.sh" "docker://${IMAGE}" "10.0.2.2:${REGISTRY_PORT}/alpha-os:disc" \
    "${WORK_DIR}/disk.raw" "${KEY}.pub"
VM_DISC="${DISC}" VM_MONITOR="${MON}" "${DISTRO_DIR}/scripts/run-vm.sh" "${WORK_DIR}/disk.raw"
for _ in $(seq 1 90); do vm true 2>/dev/null && break; sleep 5; done
vm systemctl is-system-running --wait >/dev/null || true
[[ "$(vm getenforce)" == Enforcing ]] || die "SELinux is not enforcing"
vm test -b /dev/sr0 || die "no drive in the VM"
vm useradd -m -G wheel anna
vm "runuser -u alpha-admin -- curl -fsS --unix-socket /run/alpha-media/door.sock -X PUT -H 'Content-Type: application/json' \
    -d '{\"users\":[{\"name\":\"anna\",\"admin\":true}]}' http://localhost/system/users" || die "no anna at the media server"

# --- 1. seen ---------------------------------------------------------------------------------
wait_discs 1 || die "the disc is not seen: $(discs); $(vm journalctl -b -u alpha-media --no-pager | tail -20)"
list="$(discs)"
echo "${list}"
[[ "$(field 'd[0]["kind"], d[0]["name"], d[0].get("protection")' <<< "${list}")" == "('dvd', 'KINOLUNE_TEST', None)" ]] || die "another disc: ${list}"
[[ "$(field 'len(d[0]["main"]["chapters_ms"]), sorted(t["language"] for t in d[0]["main"]["streams"])' <<< "${list}")" == "(3, ['en', 'uk'])" ]] ||
    die "tracks or chapters: ${list}"
[[ "$(field '175000 < d[0]["main"]["duration_ms"] < 185000' <<< "${list}")" == True ]] || die "length: ${list}"
vm findmnt -n /dev/sr0 && die "something mounted the disc"
id="$(field 'd[0]["id"]' <<< "${list}")"
clip="$(field 'd[0]["main"]["angles"][0][0]["name"]' <<< "${list}")"
size="$(field 'd[0]["main"]["angles"][0][0]["size"]' <<< "${list}")"
log "OK the media server sees the DVD: film, two languages, three chapters; nothing mounted it"

# --- 2. read ---------------------------------------------------------------------------------
from=$((size / 2 / 2048 * 2048))
got="$(api "/api/v1/discs/${id}/clips/${clip}" -r "${from}-$((from + 1048575))" -o /tmp/part -w "'%{http_code} %{size_download}'")"
[[ "${got}" == "206 1048576" ]] || die "a part of the clip: ${got}"
vm python3 - <<'PY' || die "the part is not what is on the disc"
part = open("/tmp/part", "rb").read()
disc = open("/dev/sr0", "rb")
block, tail = disc.read(1 << 24), b""
while block:
    if part in tail + block:
        raise SystemExit(0)
    tail, block = block[-(1 << 20):], disc.read(1 << 24)
raise SystemExit(1)
PY
log "OK a part from the middle equals the disc"

# --- 3. taken out ----------------------------------------------------------------------------
monitor "eject -f disc0" >/dev/null
wait_discs 0 || die "the disc is still in the list: $(discs)"
got="$(api "/api/v1/discs/${id}/clips/${clip}" -o /dev/null -w "'%{http_code}'")"
[[ "${got}" == 404 ]] || die "a clip of a disc that is not there: ${got}"
log "OK taken out: the list is empty, the clip is gone"

# --- 4. put in again -------------------------------------------------------------------------
monitor "change disc0 ${DISC} raw" >/dev/null
wait_discs 1 || die "the disc is not seen again: $(discs)"
[[ "$(discs | field 'd[0]["id"]')" == "${id}" ]] || die "another id: a film would start over"
got="$(api "/api/v1/discs/${id}/clips/${clip}" -r 0-2047 -o /dev/null -w "'%{http_code}'")"
[[ "${got}" == 206 ]] || die "the clip after the second time: ${got}"
denied="$(vm "journalctl -b -o cat --no-pager | grep -i 'avc.*denied' | grep -E 'alpha-media|sr0'" || true)"
[[ -z "${denied}" ]] || die "SELinux denials: ${denied}"
log "OK put in again: the same id, it plays on; no SELinux denials"
log "ALL CHECKS PASSED"
