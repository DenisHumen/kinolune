#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Updates of Kinolune OS through the media server, the way the Kinolune app
# asks for them (DIST-035, DIST-019): a VM with our image talks to its own
# alpha-media over HTTPS, which drives alpha-updated over its socket.
#
#   distro/tests/vm-os-update.sh        # ~15 min, needs what vm-switch-rollback.sh needs
#
# Steps: install v1 on a disk, sign in as the first administrator, publish v2,
# "check" sees it, "install" restarts into v2, "rollback" restarts into v1.
# Env: ENGINE, QEMU_EXEC (see run-vm.sh), KEEP=1 leaves the VM and registry running.
set -euo pipefail
source "$(dirname "$0")/../scripts/lib.sh"

mkdir -p "${WORK_DIR}"
KEY="${WORK_DIR}/vm_key"
[[ -f "${KEY}" ]] || ssh-keygen -q -t ed25519 -N '' -C alpha-os-vm-test -f "${KEY}"
read -r -a QEMU_EXEC_ARR <<< "${QEMU_EXEC:-}"

LOCAL_REPO="localhost:${REGISTRY_PORT}/alpha-os"
VM_REPO="10.0.2.2:${REGISTRY_PORT}/alpha-os"
V1="0.0.2-test.1"
V2="0.0.2-test.2"
ADMIN="kinolune-e2e"
PASSWORD="e2e-$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"

SSH=(ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR
     -o ConnectTimeout=5 -o BatchMode=yes -i "${KEY}" -p "${VM_SSH_PORT}" root@127.0.0.1)
vm() { "${SSH[@]}" "$@"; }

cleanup() {
    if [[ "${KEEP:-0}" == 1 ]]; then
        log "KEEP=1: VM and registry left running"
        return
    fi
    if [[ -f "${WORK_DIR}/qemu.pid" ]]; then
        "${QEMU_EXEC_ARR[@]}" kill "$(cat "${WORK_DIR}/qemu.pid")" 2>/dev/null || true
        rm -f "${WORK_DIR}/qemu.pid"
    fi
    "${ENGINE}" rm -f "${REGISTRY_NAME}" >/dev/null 2>&1 || true
}
trap cleanup EXIT

wait_ssh() {
    local i
    for i in $(seq 1 60); do
        if vm true 2>/dev/null; then return 0; fi
        sleep 5
    done
    die "VM did not come up over SSH (see ${WORK_DIR}/serial.log)"
}

# The machine restarts by itself after install/rollback: wait for it to go
# down, then to come back.
wait_restart() {
    local i
    for i in $(seq 1 90); do
        vm true 2>/dev/null || break
        sleep 2
    done
    vm true 2>/dev/null && die "the VM did not restart"
    wait_ssh
    vm systemctl is-system-running --wait >/dev/null || true
}

version() { vm 'sed -n "s/^ALPHA_OS_VERSION=//p" /usr/share/alpha/version'; }

# --- API of the media server, called on the VM itself -----------------------------------
# JSON is read on the host (python3); the VM only needs curl.
api() { # api METHOD PATH [BODY] -> body; fails on a non-2xx answer
    local method="$1" path="$2" body="${3:-}" auth=""
    [[ -n "${TOKEN:-}" ]] && auth="-H 'Authorization: Bearer ${TOKEN}'"
    vm "curl -fsSk -X ${method} ${auth} -H 'Content-Type: application/json' \
        ${body:+--data '${body}'} https://127.0.0.1:8487${path}"
}
json() { python3 -c "import json,sys; d=json.load(sys.stdin); print(eval(sys.argv[1], {}, {'d': d}))" "$1"; }

sign_in() {
    local i
    for i in $(seq 1 30); do
        vm "curl -fsSk https://127.0.0.1:8487/health" >/dev/null 2>&1 && break
        sleep 2
    done
    TOKEN="$(TOKEN='' api POST /api/v1/auth/login "{\"name\":\"${ADMIN}\",\"password\":\"${PASSWORD}\"}" \
        | json "d['access_token'] if 'access_token' in d else d['tokens']['access_token']")"
    [[ -n "${TOKEN}" ]] || die "no access token"
}

state() { api GET /api/v1/system/update | json "$1"; }

wait_state() { # wait_state EXPR WANT
    local i got=""
    for i in $(seq 1 90); do
        got="$(state "$1" 2>/dev/null || true)"
        [[ "${got}" == "$2" ]] && return 0
        sleep 4
    done
    die "update state: ${1} is '${got}', expected '${2}' ($(api GET /api/v1/system/update || true))"
}

# --- images ---------------------------------------------------------------------------------
log "Starting local registry on 127.0.0.1:${REGISTRY_PORT}"
"${ENGINE}" rm -f "${REGISTRY_NAME}" >/dev/null 2>&1 || true
"${ENGINE}" run -d --name "${REGISTRY_NAME}" -p "127.0.0.1:${REGISTRY_PORT}:5000" \
    docker.io/library/registry:2 >/dev/null
export ALPHA_SIGNATURE_POLICY=off
"${DISTRO_DIR}/scripts/build-image.sh" "${LOCAL_REPO}:e2e-v1" "${V1}"
"${DISTRO_DIR}/scripts/build-image.sh" "${LOCAL_REPO}:e2e-v2" "${V2}"
"${ENGINE}" tag "${LOCAL_REPO}:e2e-v1" "${LOCAL_REPO}:e2e"
"${ENGINE}" push -q "${LOCAL_REPO}:e2e" >/dev/null

# --- v1 on the disk -------------------------------------------------------------------------
"${DISTRO_DIR}/scripts/make-disk.sh" "docker://${LOCAL_REPO}:e2e" "${VM_REPO}:e2e" \
    "${WORK_DIR}/disk.raw" "${KEY}.pub"
"${DISTRO_DIR}/scripts/run-vm.sh" "${WORK_DIR}/disk.raw"
wait_ssh
vm systemctl is-system-running --wait >/dev/null || true
vm "printf '[[registry]]\nlocation = \"10.0.2.2:${REGISTRY_PORT}\"\ninsecure = true\n' \
    > /etc/containers/registries.conf.d/50-alpha-local.conf"
[[ "$(version)" == "${V1}" ]] || die "booted $(version), expected ${V1}"
log "OK v1 booted"

# --- the first administrator, from the server itself (no setup code) -------------------
TOKEN='' api POST /api/v1/auth/setup "{\"name\":\"${ADMIN}\",\"password\":\"${PASSWORD}\"}" >/dev/null \
    || die "could not create the first administrator"
sign_in
[[ "$(state "d['version']")" == "${V1}" ]] || die "the server does not report ${V1}"
[[ "$(vm "curl -sk -o /dev/null -w '%{http_code}' https://127.0.0.1:8487/api/v1/system/update")" == 401 ]] \
    || die "the update API answers without a sign-in"
log "OK the media server reports Kinolune OS ${V1}"

# --- check, install ------------------------------------------------------------------------
"${ENGINE}" tag "${LOCAL_REPO}:e2e-v2" "${LOCAL_REPO}:e2e"
"${ENGINE}" push -q "${LOCAL_REPO}:e2e" >/dev/null
api POST /api/v1/system/update '{"action":"check"}' >/dev/null
wait_state "d['state']" available
[[ "$(state "d['available_version']")" == "${V2}" ]] || die "the update is not ${V2}"
log "OK check found ${V2}"

api POST /api/v1/system/update '{"action":"install"}' >/dev/null
wait_restart
[[ "$(version)" == "${V2}" ]] || die "after install booted $(version), expected ${V2}"
sign_in
[[ "$(state "d['version']")" == "${V2}" ]] || die "the server does not report ${V2}"
wait_state "d['previous_version']" "${V1}"
log "OK installed ${V2} from the server, ${V1} is the way back"

# --- rollback -------------------------------------------------------------------------------
api POST /api/v1/system/update '{"action":"rollback"}' >/dev/null
wait_restart
[[ "$(version)" == "${V1}" ]] || die "after rollback booted $(version), expected ${V1}"
sign_in
[[ "$(state "d['version']")" == "${V1}" ]] || die "the server does not report ${V1} after rollback"
log "OK rolled back to ${V1} from the server"
log "PASS: updates of Kinolune OS through the media server"
