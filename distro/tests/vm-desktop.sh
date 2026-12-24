#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# DIST-042: the Desktop edition in QEMU with a (virtual) screen.
#
#   distro/tests/vm-desktop.sh         # ~40 min, needs what vm-greenboot.sh needs
#
#  1. power on -> Kinolune in TV mode on the whole screen, no password, no wizard;
#  2. TV mode -> desktop -> TV mode without a restart, by command and by keys; nothing of
#     the old session stays; the time until the picture settles (SWITCH_LIMIT);
#  3. the app is killed: it is back; the compositor of TV mode does not start: the
#     fallback one does; the app never starts: the desktop opens; no black screen at the end;
#  4. a password stored in TV mode is there on the desktop and after a restart;
#  5. a virtual TV remote over HDMI-CEC: arrows, OK and Back arrive as keys;
#  6. the setting "what opens after a restart"; the login screen when automatic login is off;
#  7. update v1 -> v2 and rollback from the session, without a password (alpha-updated);
#  8. no screen connected: the health checks pass;
#  9. an update with a broken session returns to v2 by itself.
# Env: ENGINE, QEMU_EXEC (see run-vm.sh), KEEP=1 leaves the VM and registry running,
#      SHOTS=dir keeps pictures of every step, SWITCH_LIMIT=seconds (10; CI has no GPU and
#      few cores), SKIP_BUILD=1 takes the images of the last run, ONLY="tv switch ..." runs
#      only these steps: tv switch crash secret cec boot login update noscreen rollback.
set -euo pipefail
source "$(dirname "$0")/../scripts/lib.sh"

mkdir -p "${WORK_DIR}"
KEY="${WORK_DIR}/vm_key"
[[ -f "${KEY}" ]] || ssh-keygen -q -t ed25519 -N '' -C alpha-os-vm-test -f "${KEY}"
read -r -a QEMU_EXEC_ARR <<< "${QEMU_EXEC:-}"

LOCAL_REPO="localhost:${REGISTRY_PORT}/alpha-os-desktop"
VM_REPO="10.0.2.2:${REGISTRY_PORT}/alpha-os-desktop"
V1="0.0.4-test.1"
V2="0.0.4-test.2"
V3="0.0.4-test.3-broken"
TV_USER=viewer
SWITCH_LIMIT="${SWITCH_LIMIT:-10}"
SHOTS="${SHOTS:-}"
export VM_SCREEN="${VM_SCREEN:-1920x1080}"
export VM_DISK_SIZE="${VM_DISK_SIZE_DESKTOP:-24G}"
export VM_MEM_MB="${VM_MEM_MB_DESKTOP:-4096}"

SSH=(ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR
     -o ConnectTimeout=5 -o BatchMode=yes -i "${KEY}" -p "${VM_SSH_PORT}" root@127.0.0.1)
vm() { "${SSH[@]}" "$@"; }
# In the session of the user, as a program of the app or the desktop would run.
us() { vm "systemd-run --quiet --user --machine=${TV_USER}@.host --pipe --wait --collect $*"; }
scr() { python3 "${DISTRO_DIR}/tests/vm_screen.py" "${WORK_DIR}/qmp.sock" "$@"; }
shot() { [[ -z "${SHOTS}" ]] || { mkdir -p "${SHOTS}" && scr shot "$(cd "${SHOTS}" && pwd)/$1.png"; }; }
step() { [[ -z "${ONLY:-}" || " ${ONLY} " == *" $1 "* ]]; }

cleanup() {
    if [[ "${KEEP:-0}" == 1 ]]; then
        log "KEEP=1: VM and registry left running"
        return
    fi
    local pid
    pid="$("${QEMU_EXEC_ARR[@]}" cat "${WORK_DIR}/qemu.pid" 2>/dev/null || true)"
    [[ -n "${pid}" ]] && "${QEMU_EXEC_ARR[@]}" kill "${pid}" 2>/dev/null || true
    "${QEMU_EXEC_ARR[@]}" rm -f "${WORK_DIR}/qemu.pid" 2>/dev/null || true
    "${ENGINE}" rm -f "${REGISTRY_NAME}" >/dev/null 2>&1 || true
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
wait_restart() { # wait_restart OLD_BOOT_ID
    wait_for 420 "the machine restarted" restarted "$1"
    vm systemctl is-system-running --wait >/dev/null || true
}
reboot_vm() {
    local old
    old="$(boot_id)"
    vm systemctl reboot || true
    wait_restart "${old}"
}
version() { vm 'sed -n "s/^ALPHA_OS_VERSION=//p" /usr/share/alpha/version'; }
on_version() { [[ "$(version 2>/dev/null)" == "$1" ]]; }
healthy() { vm systemctl is-active --quiet greenboot-healthcheck.service; }
running() { vm "runuser -u ${TV_USER} -- env XDG_RUNTIME_DIR=/run/user/1000 kinolune-session-select --status | sed -n 's/^running=//p'"; }
app_pid() { vm "pgrep -xo -u ${TV_USER} kinolune"; }
in_tv() { [[ "$(running)" == tv ]] && app_pid; }
in_desktop() { [[ "$(running)" == desktop ]]; }
lit() { [[ "$(scr light | awk '{print ($2 > 0.002)}')" == 1 ]]; }
new_app() { local p; p="$(app_pid)"; [[ -n "${p}" && "${p}" != "$1" ]]; }
select_session() { us "/usr/bin/kinolune-session-select $1"; }

# judge LIMIT WHAT: the watched screen (settle.json) is not black and settled in time.
judge() {
    local out settled
    out="$(cat "${WORK_DIR}/settle.json")"
    settled="$(python3 -c 'import json,sys; print(json.load(sys.stdin)["settled_s"])' <<< "${out}")"
    log "TIME $2: ${settled} s ${out}"
    python3 -c 'import json,sys; d=json.load(sys.stdin); sys.exit(d["end_lit"] < 0.002)' <<< "${out}" \
        || die "$2: the screen is black at the end"
    python3 -c "import sys; sys.exit(float('${settled}') > $1)" || die "$2: ${settled} s, the limit is $1 s"
}
# by_keys WHAT: Super+Shift+T, timed from the key press to the picture that stays.
by_keys() {
    scr settle 30 meta_l+shift+t > "${WORK_DIR}/settle.json"
    judge "${SWITCH_LIMIT}" "$1"
}

push() { # push LOCAL_TAG: the tag the VM follows moves to it
    "${ENGINE}" tag "${LOCAL_REPO}:$1" "${LOCAL_REPO}:e2e"
    "${ENGINE}" push -q "${LOCAL_REPO}:e2e" >/dev/null
}

# --- images ---------------------------------------------------------------------------------
if [[ "${SKIP_BUILD:-0}" != 1 ]]; then
    log "Starting local registry on 127.0.0.1:${REGISTRY_PORT}"
    "${ENGINE}" rm -f "${REGISTRY_NAME}" >/dev/null 2>&1 || true
    "${ENGINE}" run -d --name "${REGISTRY_NAME}" -p "127.0.0.1:${REGISTRY_PORT}:5000" \
        docker.io/library/registry:2 >/dev/null
    export ALPHA_SIGNATURE_POLICY=off
    "${DISTRO_DIR}/scripts/build-image.sh" --desktop "${LOCAL_REPO}:v1" "${V1}"
    "${DISTRO_DIR}/scripts/build-image.sh" --desktop "${LOCAL_REPO}:v2" "${V2}"
    # v3: v2 whose session ends at once, the kind of update greenboot must undo.
    printf '%s\n' "FROM ${LOCAL_REPO}:v2" \
        "RUN printf '#!/usr/bin/bash\\nexit 1\\n' > /usr/libexec/kinolune/kinolune-session && sed -i 's/^ALPHA_OS_VERSION=.*/ALPHA_OS_VERSION=${V3}/' /usr/share/alpha/version" \
        > "${WORK_DIR}/Containerfile.broken"
    "${ENGINE}" build -q -t "${LOCAL_REPO}:v3" -f "${WORK_DIR}/Containerfile.broken" "${WORK_DIR}" >/dev/null
    push v1
    "${DISTRO_DIR}/scripts/make-disk.sh" "docker://${LOCAL_REPO}:e2e" "${VM_REPO}:e2e" \
        "${WORK_DIR}/disk.raw" "${KEY}.pub"
fi
if ! vm true 2>/dev/null; then
    "${DISTRO_DIR}/scripts/run-vm.sh" "${WORK_DIR}/disk.raw"
fi
wait_for 420 "SSH (see ${WORK_DIR}/serial.log)" vm true
vm "printf '[[registry]]\nlocation = \"10.0.2.2:${REGISTRY_PORT}\"\ninsecure = true\n' \
    > /etc/containers/registries.conf.d/50-alpha-local.conf"
vm "mkdir -p /etc/alpha && echo ALPHA_HEALTH_WAIT=90 > /etc/alpha/health.conf"

# --- 1. power on -> TV mode ------------------------------------------------------------------
if step tv; then
    wait_for 180 "Kinolune in TV mode after power on" in_tv
    wait_for 60 "a picture on the screen" lit
    [[ "$(vm "loginctl show-session \$(loginctl show-seat seat0 -p ActiveSession --value) -p Name --value")" == "${TV_USER}" ]] \
        || die "the session on the screen is not ${TV_USER}'s"
    [[ "$(vm "systemctl is-enabled plasma-setup.service" || true)" == masked ]] || die "plasma-setup is not masked"
    vm "pgrep -f plasma-login-greeter" >/dev/null && die "the login screen is running"
    vm systemctl is-system-running --wait >/dev/null || true
    wait_for 240 "health checks" healthy
    failed="$(vm systemctl --failed --no-legend --plain)"
    [[ -z "${failed}" ]] || die "failed units: ${failed}"
    sleep 5
    shot 01-tv-mode
    log "OK power on -> TV mode of ${TV_USER}, health checks passed, no failed units"
fi

# --- 2. switching ----------------------------------------------------------------------------
if step switch; then
    before="$(boot_id)"
    wait_for 60 "TV mode" in_tv
    # The first desktop of a new user writes its settings: not timed.
    select_session desktop
    wait_for 60 "the desktop" in_desktop
    wait_for 30 "a picture" lit
    sleep 10
    [[ -z "$(vm "pgrep -x -u ${TV_USER} 'cage' || pgrep -u ${TV_USER} -f kinolune-tv-app" || true)" ]] || die "TV mode still runs"
    shot 02-desktop
    scr key meta_l
    sleep 4
    shot 03-desktop-menu
    scr key esc
    select_session tv
    wait_for 60 "TV mode" in_tv
    sleep 10
    by_keys "TV mode -> desktop"
    in_desktop || die "the keys did not open the desktop"
    by_keys "desktop -> TV mode"
    in_tv || die "the keys did not open TV mode"
    [[ -z "$(vm "pgrep -x -u ${TV_USER} plasmashell" || true)" ]] || die "plasmashell still runs"
    shot 04-tv-mode-again
    [[ "$(boot_id)" == "${before}" ]] || die "the machine restarted"
    crashed="$(vm "coredumpctl --no-pager --no-legend list" 2>/dev/null || true)"
    [[ -z "${crashed}" ]] || die "programs crashed: ${crashed}"
    log "OK switched both ways by command and by Super+Shift+T"
fi

# --- 3. crashes ------------------------------------------------------------------------------
if step crash; then
    wait_for 60 "TV mode" in_tv
    sleep 5
    pid="$(app_pid)"
    session="$(vm "loginctl show-seat seat0 -p ActiveSession --value")"
    scr settle 20 > "${WORK_DIR}/settle.json" &
    vm "kill -KILL ${pid}"
    wait $!
    judge 15 "app killed -> back on the screen"
    new_app "${pid}" || die "no new app after the crash"
    [[ "$(vm "loginctl show-seat seat0 -p ActiveSession --value")" == "${session}" ]] || die "a crash of the app ended the session"
    shot 05-after-crash
    log "OK the app is back after kill -9, in the same session"

    vm "printf '#!/usr/bin/bash\nexit 1\n' > /run/broken && chmod 755 /run/broken && chcon --reference=/usr/bin/cage /run/broken
        mount --bind /run/broken /usr/bin/kwin_wayland"
    vm "pkill -KILL -x -u ${TV_USER} kwin_wayland" || true
    wait_for 60 "the fallback compositor" vm "pgrep -x -u ${TV_USER} cage"
    wait_for 60 "the app in it" in_tv
    wait_for 30 "a picture" lit
    sleep 5
    shot 06-fallback-compositor
    vm "umount /usr/bin/kwin_wayland"
    log "OK KWin does not start -> cage"

    vm "mount --bind /run/broken /opt/kinolune/kinolune && pkill -KILL -x -u ${TV_USER} kinolune" || true
    wait_for 90 "the desktop instead of an app that never starts" in_desktop
    wait_for 60 "a picture" lit
    sleep 8
    shot 07-app-never-starts
    vm "umount /opt/kinolune/kinolune; rm -f /run/broken"
    select_session tv
    wait_for 60 "TV mode when asked for again" in_tv
    vm "journalctl -b -t kinolune-session --no-pager -o cat" > "${WORK_DIR}/session.log"
    log "OK an app that never starts -> the desktop, and back by hand"
fi

# --- 4. passwords ----------------------------------------------------------------------------
if step secret; then
    wait_for 60 "TV mode" in_tv
    vm "printf stored-in-tv > /run/secret-test"
    vm "systemd-run --quiet --user --machine=${TV_USER}@.host --pipe --wait --collect \
        timeout 20 secret-tool store --label=test kinolune test < /run/secret-test" || die "a password was not stored"
    # ksecretd writes a few seconds later.
    sleep 8
    select_session desktop
    wait_for 60 "the desktop" in_desktop
    sleep 8
    [[ "$(us timeout 20 secret-tool lookup kinolune test)" == stored-in-tv ]] || die "the desktop does not see the password"
    reboot_vm
    wait_for 180 "TV mode" in_tv
    [[ "$(us timeout 20 secret-tool lookup kinolune test)" == stored-in-tv ]] || die "the password is gone after a restart"
    [[ "$(vm "stat -c %a /home/${TV_USER}/.local/share/kinolune-session/keyring.key")" == 600 ]] || die "the key is readable by others"
    log "OK a password stored in TV mode is there on the desktop and after a restart, without a question"
fi

# --- 5. TV remote ------------------------------------------------------------------------------
if step cec; then
    if vm "modprobe vivid node_types=0x101 num_inputs=1 input_types=0x3 num_outputs=1 output_types=0x1"; then
        vm "timeout 40 python3 -" < "${DISTRO_DIR}/desktop/tests/cec_check.py" || die "the TV remote does not work"
        vm "systemctl stop 'kinolune-cec@*'; rmmod vivid" || true
        log "OK keys of a TV remote over HDMI-CEC"
    else
        log "SKIP no vivid module in this kernel"
    fi
fi

# --- 6. the setting ----------------------------------------------------------------------------
if step boot; then
    us "/usr/bin/kinolune-session-select --boot desktop"
    reboot_vm
    wait_for 180 "the desktop after the restart" in_desktop
    us "/usr/bin/kinolune-session-select --boot tv"
    reboot_vm
    wait_for 180 "TV mode after the restart" in_tv
    log "OK the setting decides what opens after a restart"
fi

# --- login screen instead of automatic login -----------------------------------------------------
if step login; then
    vm "mkdir -p /etc/kinolune && echo KINOLUNE_AUTOLOGIN=no > /etc/kinolune/session.conf"
    reboot_vm
    wait_for 120 "the login screen" vm "pgrep -f plasma-login-greeter"
    wait_for 60 "a picture" lit
    wait_for 240 "health checks on the login screen" healthy
    sleep 8
    # A key shows the password field.
    scr key shift
    sleep 3
    shot 11-login-screen
    vm "rm /etc/kinolune/session.conf"
    reboot_vm
    wait_for 180 "TV mode" in_tv
    log "OK automatic login off -> the login screen, health checks pass"
fi

# --- 7. update and rollback from the session ---------------------------------------------------
api() { # api METHOD PATH [BODY]: HTTP code, then the answer
    us "curl -s -w '\\n%{http_code}' --unix-socket /run/alpha-updated/session.sock -X $1 \
        -H 'Content-Type:application/json' ${3:+--data '$3'} http://alpha-updated$2"
}
state_is() { api GET /v1/status | head -1 | python3 -c 'import json,sys; sys.exit(json.load(sys.stdin)["update"]["state"] != sys.argv[1])' "$1"; }
code() { api "$@" | tail -1; }
# 409: the agent is busy, it also checks and downloads by itself. Ask again.
allowed() {
    local c
    c="$(code "$@")"
    [[ "${c}" != 403 ]] || die "$1 $2: the session may not update"
    [[ "${c}" == 202 ]]
}
downloaded() {
    state_is downloaded && return 0
    if state_is available; then allowed POST /v1/update/download; else allowed POST /v1/update/check; fi
    return 1
}
if step update; then
    [[ "$(version)" == "${V1}" ]] || die "booted $(version), expected ${V1}"
    wait_for 180 "TV mode" in_tv
    vm "runuser -u ${TV_USER} -- sh -c 'echo mine > ~/kept.txt'"
    push v2
    wait_for 900 "the update is found and downloaded" downloaded
    old="$(boot_id)"
    wait_for 120 "the update is installed" allowed POST /v1/update/apply '{"when":"now"}'
    wait_restart "${old}"
    [[ "$(version)" == "${V2}" ]] || die "after the update booted $(version), expected ${V2}"
    wait_for 180 "TV mode of ${V2}" in_tv
    wait_for 240 "health checks of ${V2}" healthy
    sleep 5
    shot 08-updated
    log "OK updated to ${V2} from the session without a password"
    old="$(boot_id)"
    wait_for 120 "the rollback" allowed POST /v1/rollback '{"reboot":true}'
    wait_restart "${old}"
    [[ "$(version)" == "${V1}" ]] || die "after the rollback booted $(version), expected ${V1}"
    wait_for 180 "TV mode of ${V1}" in_tv
    [[ "$(vm "cat /home/${TV_USER}/kept.txt")" == mine ]] || die "a file of the user is gone"
    shot 09-rolled-back
    log "OK rolled back to ${V1}, the files are there"
fi

# --- 8. no screen --------------------------------------------------------------------------------
if step noscreen; then
    vm "rpm-ostree kargs --append=video=Virtual-1:d" >/dev/null
    reboot_vm
    vm "grep -qsx connected /sys/class/drm/*/status" && die "the screen is still connected"
    wait_for 240 "health checks without a screen" healthy
    vm systemctl is-active --quiet plasmalogin.service || die "the login manager gave up without a screen"
    vm "rpm-ostree kargs --delete=video=Virtual-1:d" >/dev/null
    reboot_vm
    wait_for 180 "TV mode with the screen again" in_tv
    log "OK no screen connected: health checks pass"
fi

# --- 9. a broken session rolls back by itself ------------------------------------------------------
if step rollback; then
    good="$(version)"
    push v3
    vm bootc upgrade --quiet >/dev/null
    vm systemctl reboot || true
    log "Waiting for the failed boots of ${V3} and the way back to ${good}"
    start="$(date +%s)"
    wait_for 300 "${V3} booted" on_version "${V3}"
    back() { on_version "${good}" && healthy; }
    wait_for 1800 "back on ${good}" back
    wait_for 180 "TV mode of ${good}" in_tv
    vm "grep -qx '${V3}' /var/lib/alpha/failed-updates/*/version" || die "no diagnostics about ${V3}"
    vm "test -s \$(ls -d /var/lib/alpha/failed-updates/* | tail -1)/plasmalogin.log" || die "no log of the login manager in the diagnostics"
    shot 10-automatic-rollback
    reboot_vm
    on_version "${good}" || die "after another restart booted $(version): the bad update came back"
    wait_for 240 "health checks after another restart" healthy
    log "OK ${V3} failed its health checks, ${good} is back by itself after $(($(date +%s) - start)) s"
fi
log "PASS: Kinolune OS Desktop"
