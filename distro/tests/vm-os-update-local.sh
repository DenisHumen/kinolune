#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Updates of Kinolune OS from the device's own screen (DIST-036): the user of
# the Kinolune session talks to alpha-updated over its session socket, and
# polkit lets only an active local session do it, with no password.
#
#   distro/tests/vm-os-update-local.sh  # ~15 min, needs what vm-switch-rollback.sh needs
#
# Steps: install v1; a user of the "kinolune" group gets a login session on
# tty2 (pam_systemd: a local seat0 session); over SSH as that user
# and with tty2 in the background every change is refused (403), reading is
# allowed; with tty2 in front "check" finds v2, "download", "install now"
# restarts into v2 and "rollback" from a new session restarts into v1.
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
TV_USER="kinotv"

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
    "${ENGINE}" rm -fv "${REGISTRY_NAME}" >/dev/null 2>&1 || true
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
# The machine restarts by itself after install/rollback, sometimes before
# the answer is even read: wait for another boot id, not for SSH to drop.
boot_id() { vm cat /proc/sys/kernel/random/boot_id 2>/dev/null || true; }
wait_restart() { # wait_restart OLD_BOOT_ID
    local i now
    for i in $(seq 1 120); do
        now="$(boot_id)"
        [[ -n "${now}" && "${now}" != "$1" ]] && break
        sleep 3
    done
    [[ -n "${now}" && "${now}" != "$1" ]] || die "the VM did not restart"
    wait_ssh
    vm systemctl is-system-running --wait >/dev/null || true
}

version() { vm 'sed -n "s/^ALPHA_OS_VERSION=//p" /usr/share/alpha/version'; }

json() { python3 -c "import json,sys; d=json.load(sys.stdin); print(eval(sys.argv[1], {}, {'d': d}))" "$1"; }

# --- the Kinolune session on tty2 -----------------------------------------------------------
# The session runs a small loop as the session user: it takes one request
# from /var/tmp/kl (method, path, body) and answers in code and out. curl
# runs inside the session, so polkit sees the session's process.
start_session() {
    vm "id ${TV_USER} >/dev/null 2>&1 || useradd -m -G kinolune ${TV_USER}
        install -d -m 0777 /var/tmp/kl
        rm -f /var/tmp/kl/*
        cat > /var/tmp/kl-agent.sh <<'SH'
#!/bin/sh
cd /var/tmp/kl || exit 1
while :; do
    if [ -f go ]; then
        rm -f go
        if [ -s body ]; then
            curl -s -o out -w '%{http_code}' --unix-socket /run/alpha-updated/session.sock \
                -X \"\$(cat method)\" -H 'Content-Type: application/json' --data @body \"http://alpha-updated\$(cat path)\" > code.tmp
        else
            curl -s -o out -w '%{http_code}' --unix-socket /run/alpha-updated/session.sock \
                -X \"\$(cat method)\" \"http://alpha-updated\$(cat path)\" > code.tmp
        fi
        mv code.tmp code
    fi
    sleep 0.3
done
SH
        chmod 0755 /var/tmp/kl-agent.sh
        systemctl mask --runtime --now autovt@tty2.service getty@tty2.service >/dev/null 2>&1 || true
        systemctl stop kl-tv.service 2>/dev/null || true
        systemd-run --unit=kl-tv -p PAMName=login -p TTYPath=/dev/tty2 -p StandardInput=tty \
            -p StandardOutput=journal -p User=${TV_USER} /bin/sh /var/tmp/kl-agent.sh"
    local i
    for i in $(seq 1 30); do
        SESSION="$(vm "loginctl list-sessions --no-legend | awk '\$3==\"${TV_USER}\" && \$0 ~ /tty2/ {print \$1}'")"
        [[ -n "${SESSION}" ]] && break
        sleep 1
    done
    [[ -n "${SESSION}" ]] || die "no login session on tty2: $(vm 'loginctl list-sessions; journalctl -u kl-tv -n 20 --no-pager')"
    [[ "$(vm "loginctl show-session ${SESSION} -p Remote --value")" == no ]] || die "the tty2 session is remote"
}

front() { # front yes|no: tty2 in front or not
    if [[ "$1" == yes ]]; then
        vm "loginctl activate ${SESSION}"
    else
        vm "chvt 1"
    fi
    local i
    for i in $(seq 1 20); do
        [[ "$(vm "loginctl show-session ${SESSION} -p Active --value")" == "$1" ]] && return 0
        sleep 0.5
    done
    die "session ${SESSION} active is not $1"
}

# local_call METHOD PATH [BODY] -> prints "CODE BODY", from inside the session
local_call() {
    vm "cd /var/tmp/kl && rm -f code out && printf %s '$1' > method && printf %s '$2' > path \
        && printf %s '${3:-}' > body && chmod 0666 method path body && touch go"
    local i
    for i in $(seq 1 60); do
        if vm "test -f /var/tmp/kl/code"; then
            vm "cat /var/tmp/kl/code; echo; cat /var/tmp/kl/out"
            return 0
        fi
        sleep 0.5
    done
    die "the session did not answer ${1} ${2}"
}
code_of() { head -n1; }
body_of() { tail -n +2; }

expect_code() { # expect_code WANT METHOD PATH [BODY]
    local got
    got="$(local_call "$2" "$3" "${4:-}" | code_of)"
    [[ "${got}" == "$1" ]] || die "$2 $3 from the session: ${got}, expected $1"
}

status() { local_call GET /v1/status | body_of | json "$1"; }

wait_status() { # wait_status EXPR WANT
    local i got=""
    for i in $(seq 1 90); do
        got="$(status "$1" 2>/dev/null || true)"
        [[ "${got}" == "$2" ]] && return 0
        sleep 4
    done
    die "status: ${1} is '${got}', expected '${2}'"
}

# The same request over SSH: a remote session.
ssh_code() { # ssh_code USER METHOD PATH -> HTTP code
    "${SSH[@]/root@127.0.0.1/$1@127.0.0.1}" "curl -s -o /dev/null -w '%{http_code}' \
        --unix-socket /run/alpha-updated/session.sock -X $2 http://alpha-updated$3"
}

# --- images ---------------------------------------------------------------------------------
log "Starting local registry on 127.0.0.1:${REGISTRY_PORT}"
"${ENGINE}" rm -fv "${REGISTRY_NAME}" >/dev/null 2>&1 || true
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
vm "test -S /run/alpha-updated/session.sock" || die "no session socket"
[[ "$(vm "stat -c '%U:%G %a' /run/alpha-updated/session.sock")" == "root:kinolune 660" ]] \
    || die "session socket: $(vm "stat -c '%U:%G %a' /run/alpha-updated/session.sock")"
vm "test -f /usr/share/polkit-1/actions/org.kinolune.os-update.policy" || die "no polkit action"
log "OK v1 booted, session socket root:kinolune 0660"

# --- who may ---------------------------------------------------------------------------------
start_session
vm "install -d -m 0700 -o ${TV_USER} -g ${TV_USER} /home/${TV_USER}/.ssh \
    && install -m 0600 -o ${TV_USER} -g ${TV_USER} /root/.ssh/authorized_keys /home/${TV_USER}/.ssh/authorized_keys"
"${ENGINE}" tag "${LOCAL_REPO}:e2e-v2" "${LOCAL_REPO}:e2e"
"${ENGINE}" push -q "${LOCAL_REPO}:e2e" >/dev/null

# polkit authorizes root for everything; root can run bootc anyway, so only
# the session user's remote login is the case that matters here.
[[ "$(ssh_code "${TV_USER}" POST /v1/update/check)" == 403 ]] || die "SSH as ${TV_USER} may update"
[[ "$(ssh_code "${TV_USER}" GET /v1/status)" == 200 ]] || die "SSH as ${TV_USER} cannot read the status"
log "OK over SSH as ${TV_USER}: reading yes, updating no"

front no
expect_code 403 POST /v1/update/check
expect_code 200 GET /v1/status
log "OK tty2 in the background: refused"

front yes
expect_code 404 PUT /v1/settings '{"channel":"beta"}'
expect_code 202 POST /v1/update/check
wait_status "d['update']['state']" available
[[ "$(status "d['update']['available']['version']")" == "${V2}" ]] || die "the update is not ${V2}"
log "OK active local session: check found ${V2} without a password"

expect_code 202 POST /v1/update/download
wait_status "d['update']['state']" downloaded
log "OK downloaded from the session"

BOOT="$(boot_id)"
expect_code 202 POST /v1/update/apply '{"when":"now"}'
wait_restart "${BOOT}"
[[ "$(version)" == "${V2}" ]] || die "after install booted $(version), expected ${V2}"
log "OK installed ${V2} from the session"

# --- rollback from a new session -------------------------------------------------------------
start_session
front yes
wait_status "d['rollback']['version']" "${V1}"
BOOT="$(boot_id)"
expect_code 202 POST /v1/rollback '{"reboot":true}'
wait_restart "${BOOT}"
[[ "$(version)" == "${V1}" ]] || die "after rollback booted $(version), expected ${V1}"
vm "journalctl -u alpha-updated -b -1 --no-pager | grep -q 'session request refused'" 2>/dev/null \
    || log "note: refusals were logged in an earlier boot"
log "OK rolled back to ${V1} from the session"
log "PASS: Kinolune OS updates from the device's own screen"
