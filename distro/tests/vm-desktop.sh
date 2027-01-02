#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# DIST-042: the Desktop edition in QEMU with a (virtual) screen.
#
#   distro/tests/vm-desktop.sh         # ~90 min, needs what vm-greenboot.sh needs
#
#  1. power on -> Kinolune in TV mode on the whole screen, no password, no wizard;
#  2. TV mode -> desktop -> TV mode without a restart, by command and by keys; nothing of
#     the old session stays; the time until the picture settles (SWITCH_LIMIT);
#  3. the app is killed: it is back; the compositor of TV mode does not start: the
#     fallback one does; the app never starts: the desktop opens; the desktop does not start:
#     a clean profile, then TV mode; no black screen at the end;
#  4. a password stored in TV mode is there on the desktop and after a restart;
#  5. a virtual TV remote over HDMI-CEC: arrows, OK and Back arrive as keys;
#  6. the setting "what opens after a restart"; automatic login off: ignored without a password,
#     with one the login screen lets the user in; locking only for a user with a password;
#     the computer becomes a server and stops being one (DIST-062);
#  7. update v1 -> v2 and rollback from the session, without a password (alpha-updated); by itself
#     the machine only downloads; told to install at night it waits for the desktop and for sound;
#  8. no screen connected: the health checks pass;
#  9. the recovery mode: an administrator signs in at the keyboard and goes on (BUG-381);
# 10. an update whose session ends, whose automatic login is refused or whose app never starts
#     returns to the previous version by itself.
# Env: ENGINE, QEMU_EXEC (see run-vm.sh), KEEP=1 leaves the VM and registry running,
#      SHOTS=dir keeps pictures of every step, SWITCH_LIMIT=seconds (10; CI has no GPU and
#      few cores), SKIP_BUILD=1 takes the images of the last run, ONLY="tv switch ..." runs
#      only these steps: tv switch crash secret cec boot login server update night noscreen rescue
#      rollback;
#      INSTALLED=disk.raw takes the system that iso-boot.sh installed from the ISO with START=tv and
#      SSH_KEY (UEFI, a person with a password) instead of an image written to a disk; nothing is
#      built, the updates are the images of the last run, and its version has to be that of v1;
#      BROKEN="session login app" are the broken updates of the last step.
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
INSTALLED="${INSTALLED:-}"
read -r -a BROKEN <<< "${BROKEN:-session login app}"
PASSWORD=kinotest
TV_USER=viewer
NAME=kinolune-tv
DISK="${WORK_DIR}/disk.raw"
if [[ -n "${INSTALLED}" ]]; then # the person and the password of iso-boot.sh
    PASSWORD=smoke-test-pw TV_USER=tester NAME=kinolune-iso DISK="$(realpath "${INSTALLED}")" SKIP_BUILD=1
    export VM_UEFI=1
fi
SWITCH_LIMIT="${SWITCH_LIMIT:-10}"
SHOTS="${SHOTS:-}"
export VM_SCREEN="${VM_SCREEN:-1920x1080}"
export VM_DISK_SIZE="${VM_DISK_SIZE_DESKTOP:-24G}"
export VM_MEM_MB="${VM_MEM_MB_DESKTOP:-4096}"

SSH=(ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR
     -o ConnectTimeout=5 -o BatchMode=yes -i "${KEY}" -p "${VM_SSH_PORT}" root@127.0.0.1)
vm() { "${SSH[@]}" "$@"; }
# answer CMD: what it printed, whatever its exit code; a lost connection is not an empty answer.
answer() {
    local rc=0
    vm "$1" || rc=$?
    [[ "${rc}" != 255 ]] || die "no answer over SSH: $1"
}
# absent WHY CMD: CMD has to fail in the machine, not on the way there.
absent() {
    local rc=0
    vm "$2" >/dev/null || rc=$?
    case "${rc}" in 0) die "$1" ;; 255) die "no answer over SSH: $2" ;; esac
}
# In the session of the user, as a program of the app or the desktop would run.
us() { vm "systemd-run --quiet --user --machine=${TV_USER}@.host --pipe --wait --collect $*"; }
scr() { python3 "${DISTRO_DIR}/tests/vm_screen.py" "${WORK_DIR}/qmp.sock" "$@"; }
shot() { [[ -z "${SHOTS}" ]] || { mkdir -p "${SHOTS}" && scr shot "$(cd "${SHOTS}" && pwd)/$1.png"; }; }
typed() { sed 's/./& /g; s/- /minus /g' <<< "${PASSWORD}"; } # one key per letter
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
    "${ENGINE}" rm -fv "${REGISTRY_NAME}" >/dev/null 2>&1 || true
}
trap cleanup EXIT
exec 3>&2 # messages of a function that wait_for runs quietly

wait_for() { # wait_for SECONDS WHAT CMD...
    local limit="$1" what="$2" start
    shift 2
    start="$(date +%s)"
    until "$@" >/dev/null 2> "${WORK_DIR}/wait.err"; do
        (($(date +%s) - start < limit)) || die "not within ${limit} s: ${what} $(tail -3 "${WORK_DIR}/wait.err")"
        sleep 1
    done
}
health_check() { vm "/usr/lib/greenboot/check/required.d/$1"; }
journal_has() { vm "journalctl -b -o cat --no-pager $1 | grep -qF '$2'"; }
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
written() { [[ "$(scr light | awk '{print ($2 > 0.001)}')" == 1 ]]; } # a few lines of a text console
new_app() { local p; p="$(app_pid)"; [[ -n "${p}" && "${p}" != "$1" ]]; }
select_session() { us "/usr/bin/kinolune-session-select $1"; }
# Asks the desktop to lock itself: "b true" when it did.
lock() {
    local saver="org.freedesktop.ScreenSaver /ScreenSaver org.freedesktop.ScreenSaver"
    us "busctl --user call ${saver} Lock" >/dev/null || true
    sleep 4
    us "busctl --user call ${saver} GetActive"
}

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
log "Starting local registry on 127.0.0.1:${REGISTRY_PORT}"
"${ENGINE}" rm -fv "${REGISTRY_NAME}" >/dev/null 2>&1 || true
"${ENGINE}" run -d --name "${REGISTRY_NAME}" -p "127.0.0.1:${REGISTRY_PORT}:5000" \
    docker.io/library/registry:2 >/dev/null
if [[ "${SKIP_BUILD:-0}" != 1 ]]; then
    export ALPHA_SIGNATURE_POLICY=off
    "${DISTRO_DIR}/scripts/build-image.sh" --desktop "${LOCAL_REPO}:v1" "${V1}"
    "${DISTRO_DIR}/scripts/build-image.sh" --desktop "${LOCAL_REPO}:v2" "${V2}"
    # The update of the night: v2 again, as another build. The v2 of the step before was
    # rolled back by hand, and the agent does not install such a version by itself (BUG-392).
    printf '%s\n' "FROM ${LOCAL_REPO}:v2" "RUN echo night > /usr/share/alpha/build-of-the-night" \
        > "${WORK_DIR}/Containerfile.night"
    "${ENGINE}" build -q -t "${LOCAL_REPO}:v2-night" -f "${WORK_DIR}/Containerfile.night" "${WORK_DIR}" >/dev/null
    # v3: v2 with one thing broken, the kinds of update greenboot must undo.
    for kind in "${BROKEN[@]}"; do
        case "${kind}" in
            session) break_it="printf '#!/usr/bin/bash\\nexit 1\\n' > /usr/libexec/kinolune/kinolune-session" ;;
            login) break_it="printf 'auth required pam_deny.so\\naccount required pam_deny.so\\n' > \$(ls /etc/pam.d/plasmalogin-autologin /usr/lib/pam.d/plasmalogin-autologin 2>/dev/null | head -1)" ;;
            app) break_it="printf '#!/usr/bin/bash\\nexit 1\\n' > /opt/kinolune/kinolune" ;;
            *) die "unknown broken update ${kind}" ;;
        esac
        printf '%s\n' "FROM ${LOCAL_REPO}:v2" \
            "RUN ${break_it} && sed -i 's/^ALPHA_OS_VERSION=.*/ALPHA_OS_VERSION=${V3}-${kind}/' /usr/share/alpha/version" \
            > "${WORK_DIR}/Containerfile.broken"
        "${ENGINE}" build -q -t "${LOCAL_REPO}:v3-${kind}" -f "${WORK_DIR}/Containerfile.broken" "${WORK_DIR}" >/dev/null
    done
    ENGINE="${ENGINE}" "${DISTRO_DIR}/desktop/tests/image-test.sh" "${LOCAL_REPO}:v1"
    push v1
    "${DISTRO_DIR}/scripts/make-disk.sh" "docker://${LOCAL_REPO}:e2e" "${VM_REPO}:e2e" \
        "${DISK}" "${KEY}.pub"
fi
if ! vm true 2>/dev/null; then
    "${DISTRO_DIR}/scripts/run-vm.sh" "${DISK}"
fi
wait_for 420 "SSH (see ${WORK_DIR}/serial.log)" vm true
vm "printf '[[registry]]\nlocation = \"10.0.2.2:${REGISTRY_PORT}\"\ninsecure = true\n' \
    > /etc/containers/registries.conf.d/50-alpha-local.conf"
# HEALTH_WAIT: alpha-health-lib.sh reads the file after it has used ALPHA_HEALTH_WAIT.
vm "mkdir -p /etc/alpha && echo HEALTH_WAIT=90 > /etc/alpha/health.conf"
if [[ -n "${INSTALLED}" ]] && ! grep -qF "${VM_REPO}:e2e" <<< "$(vm "bootc status --format json")"; then
    # It follows the public channel and wants a signature; the registry of the test has none.
    push v1
    vm "python3 -c 'import json
p = \"/etc/containers/policy.json\"
j = json.load(open(p))
j[\"transports\"].setdefault(\"docker\", {})[\"10.0.2.2:${REGISTRY_PORT}\"] = [{\"type\": \"insecureAcceptAnything\"}]
json.dump(j, open(p, \"w\"), indent=1)'"
    vm "bootc switch --quiet ${VM_REPO}:e2e" >/dev/null
    reboot_vm
fi

# --- 1. power on -> TV mode ------------------------------------------------------------------
if step tv; then
    wait_for 180 "Kinolune in TV mode after power on" in_tv
    wait_for 60 "a picture on the screen" lit
    [[ "$(vm "loginctl show-session \$(loginctl show-seat seat0 -p ActiveSession --value) -p Name --value")" == "${TV_USER}" ]] \
        || die "the session on the screen is not ${TV_USER}'s"
    [[ "$(vm "systemctl is-enabled plasma-setup.service" || true)" == masked ]] || die "plasma-setup is not masked"
    absent "the login screen is running" "pgrep -f plasma-login-greete[r]"
    [[ "$(vm hostname)" == "${NAME}" ]] || die "the machine is called $(vm hostname)"
    remotes="$(vm "flatpak remotes --system --columns=name,url")"
    [[ "${remotes}" == flathub*https://dl.flathub.org/repo/ && "$(wc -l <<< "${remotes}")" == 1 ]] \
        || die "the sources of programs are not Flathub alone: ${remotes}"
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
    absent "TV mode still runs" "pgrep -x -u ${TV_USER} cage || pgrep -u ${TV_USER} -f kinolune-tv-ap[p]"
    shot 02-desktop
    scr key meta_l
    sleep 4
    shot 03-desktop-menu
    scr key esc
    # The panel (DSN-078): our blocks in their order, none of them complains. What they do
    # is asked by desktop/tests/panel-test.sh, without a machine.
    panel="$(us "busctl --user --json=short call org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell evaluateScript s '$(grep -v '^//' "${DISTRO_DIR}/desktop/tests/panel/order.js" | tr '\n' ' ')'")"
    grep -qF 'org.kinolune.panel 56 launcher film | tasks | status systemtray clock tvmode' <<< "${panel}" || die "the panel of a new person: ${panel}"
    complaints="$(answer "journalctl -b -o cat --no-pager _COMM=plasmashell | grep -E 'org[./]kinolune' | grep -iE 'error|cannot|undefined|not a type|unavailable' | sort -u")"
    [[ -z "${complaints}" ]] || die "the panel complains: ${complaints}"
    # The list of programs was made in TV mode, before there was a desktop.
    vm "grep -q 'systemsettings.desktop.*server-setup.desktop' /var/home/${TV_USER}/.config/kactivitymanagerd-statsrc" \
        || die "System Settings or Server Setup are missing in the menu"
    sleep 20
    log "TIME at rest, 30 s: $(vm "p=\$(pgrep -xo -u ${TV_USER} plasmashell); t() { awk '{print \$14 + \$15}' /proc/\$p/stat; }; a=\$(t); sleep 30
        echo plasmashell \$(( (\$(t) - a) )) hundredths of a second, \$(( \$(sed -n 's/^VmRSS:[^0-9]*\([0-9]*\).*/\1/p' /proc/\$p/status) / 1024 )) MB")"
    [[ -n "${INSTALLED}" || "$(lock)" == "b false" ]] || die "a user without a password can lock the screen"
    select_session tv
    wait_for 60 "TV mode" in_tv
    sleep 10
    by_keys "TV mode -> desktop"
    in_desktop || die "the keys did not open the desktop"
    by_keys "desktop -> TV mode"
    in_tv || die "the keys did not open TV mode"
    select_session desktop
    wait_for 60 "the desktop" in_desktop
    wait_for 30 "a picture" lit
    sleep 10
    # From the keyboard through the panel: its last block is TV mode. The welcome program is open,
    # so it asks first, closes it and then goes.
    scr key meta_l+alt+p
    sleep 2
    scr key shift+tab
    sleep 1
    shot 03-panel-keyboard
    scr key ret
    sleep 3
    shot 03-panel-question
    in_desktop || die "the panel opens TV mode without a question about the open program"
    scr key ret
    wait_for 60 "TV mode from the panel" in_tv
    wait_for 30 "a picture" lit
    sleep 10
    absent "plasmashell still runs" "pgrep -x -u ${TV_USER} plasmashell"
    shot 04-tv-mode-again
    [[ "$(boot_id)" == "${before}" ]] || die "the machine restarted"
    crashed="$(answer "command -v coredumpctl >/dev/null || echo no coredumpctl; coredumpctl --no-pager --no-legend list 2>/dev/null")"
    [[ -z "${crashed}" ]] || die "programs crashed: ${crashed}"
    # Changed one's mind at once: nothing of the half open desktop comes up in TV mode.
    # (Its kded6 may abort without a screen, hence after the check for crashes.)
    for _ in 1 2 3 4 5 6; do
        select_session desktop
        wait_for 60 "the desktop" in_desktop
        select_session tv
        wait_for 60 "TV mode right after the desktop opened" in_tv
        sleep 6
        absent "plasmashell came up in TV mode" "pgrep -x -u ${TV_USER} plasmashell"
    done
    log "OK switched both ways by command and by Super+Shift+T, also at once"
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
    absent "the health check is content with a given up TV mode" /usr/lib/greenboot/check/required.d/46_kinolune_sessions_work.sh
    vm "umount /opt/kinolune/kinolune"
    select_session tv
    wait_for 60 "TV mode when asked for again" in_tv
    health_check 46_kinolune_sessions_work.sh || die "the health check does not see TV mode back"
    vm "journalctl -b -t kinolune-session --no-pager -o cat" > "${WORK_DIR}/session.log"
    log "OK an app that never starts -> the desktop, and back by hand"

    # Damaged settings of the user: Plasma starts only without them.
    vm "cp -a /usr/bin/startplasma-wayland /run/startplasma.real
        printf '#!/usr/bin/bash\n[[ -n \"\${XDG_CONFIG_HOME:-}\" ]] || exit 1\nexec /run/startplasma.real\n' > /run/picky
        chmod 755 /run/picky && chcon --reference=/usr/bin/cage /run/picky
        mount --bind /run/picky /usr/bin/startplasma-wayland"
    select_session desktop
    wait_for 120 "the desktop with a clean profile" in_desktop
    wait_for 60 "a picture" lit
    vm "tr '\0' '\n' < /proc/\$(pgrep -xo -u ${TV_USER} plasmashell)/environ | grep -qx 'XDG_CONFIG_HOME=.*/clean/config'" \
        || die "the desktop does not have a clean profile"
    sleep 12
    shot 12-clean-profile
    health_check 46_kinolune_sessions_work.sh || die "the health check fails on the clean profile"
    log "OK damaged settings of the desktop -> a clean profile"

    vm "umount /usr/bin/startplasma-wayland && mount --bind /run/broken /usr/bin/startplasma-wayland"
    select_session tv
    wait_for 60 "TV mode" in_tv
    left="$(us systemctl --user show-environment)"
    grep -q '^XDG_C[A-Z]*_HOME=.*/clean/' <<< "${left}" && die "the clean profile stays in the services of the user"
    select_session desktop
    wait_for 120 "the desktop is given up" journal_has "-t kinolune-session" "the desktop keeps failing: level 2"
    wait_for 60 "TV mode instead of a desktop that never starts" in_tv
    wait_for 30 "a picture" lit
    absent "the health check is content with a given up desktop" /usr/lib/greenboot/check/required.d/46_kinolune_sessions_work.sh
    vm "umount /usr/bin/startplasma-wayland; rm -f /run/broken /run/picky /run/startplasma.real"
    select_session desktop
    wait_for 60 "the desktop when asked for again" in_desktop
    select_session tv
    wait_for 60 "TV mode" in_tv
    vm "journalctl -b -t kinolune-session --no-pager -o cat" > "${WORK_DIR}/session.log"
    log "OK a desktop that never starts -> TV mode"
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
        [[ -z "${CI:-}" ]] || die "no vivid module in this kernel: the TV remote was not checked"
        log "SKIP no vivid module in this kernel: the TV remote was NOT checked"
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
    if [[ -z "${INSTALLED}" ]]; then
        reboot_vm
        wait_for 180 "TV mode: nobody has a password for the login screen" in_tv
        journal_has "-u kinolune-session-user" "is ignored: no user has a password" || die "no word about the ignored setting"
        log "OK automatic login stays while nobody has a password"
        vm "echo ${TV_USER}:${PASSWORD} | chpasswd"
    fi
    reboot_vm
    wait_for 120 "the login screen" vm "pgrep -f plasma-login-greete[r]"
    wait_for 60 "a picture" lit
    wait_for 240 "health checks on the login screen" healthy
    sleep 8
    # A key shows the password field.
    scr key shift
    sleep 3
    shot 11-login-screen
    # shellcheck disable=SC2046 # one key per letter
    scr key $(typed) ret
    wait_for 60 "TV mode after the password" in_tv
    # Switching does not ask for the password again.
    select_session desktop
    wait_for 60 "the desktop" in_desktop
    select_session tv
    wait_for 60 "TV mode" in_tv
    wait_for 30 "a picture" lit
    sleep 5
    select_session desktop
    wait_for 60 "the desktop again" in_desktop
    wait_for 30 "a picture" lit
    sleep 8
    [[ "$(lock)" == "b true" ]] || die "a user with a password cannot lock the screen"
    shot 13-locked
    scr key shift
    sleep 3
    # shellcheck disable=SC2046
    scr key $(typed) ret
    sleep 5
    [[ "$(us "busctl --user call org.freedesktop.ScreenSaver /ScreenSaver org.freedesktop.ScreenSaver GetActive")" == "b false" ]] \
        || die "the password does not unlock the screen"
    [[ -n "${INSTALLED}" ]] || vm "passwd -l ${TV_USER} >/dev/null"
    vm "rm /etc/kinolune/session.conf"
    reboot_vm
    wait_for 180 "TV mode" in_tv
    log "OK automatic login off -> the login screen lets in with the password once, locking works, health checks pass"
fi

# --- 6a. a server on this computer (DIST-062) ---------------------------------------------------
# The container test does the whole of it; here are SELinux, the real firewall and a restart.
if step server; then
    vm "useradd -m -G wheel anna; echo anna:${PASSWORD} | chpasswd
        runuser -u anna -- mkdir -p -m 0700 /var/home/anna/Videos
        runuser -u anna -- sh -c 'umask 022; mkdir \"/var/home/anna/Videos/Stalker (1979)\"; head -c 3M /dev/urandom > \"/var/home/anna/Videos/Stalker (1979)/Stalker.1979.mkv\"'"
    open_ports() { answer "ss -Hltn | awk '{print \$4}' | grep -vE '^(127|\\[::1)' | sed 's/.*://' | sort -nu | tr '\n' ' '"; }
    before="$(open_ports)"
    vm "PKEXEC_UID=\$(id -u anna) /usr/libexec/kinolune/kinolune-server-switch on --video /var/home/anna/Videos" || die "the server does not turn on"
    served() { # the media server reads the film in the home of a person, Samba shows the folder
        vm "curl -s -c /tmp/jar -H 'Origin: http://localhost' -H 'Content-Type: application/json' \
                -d '{\"username\":\"anna\",\"password\":\"${PASSWORD}\"}' http://localhost/api/v1/session >/dev/null
            curl -s -b /tmp/jar 'http://localhost/api/v1/media/items?limit=5' | grep -q Stalker && ss -Hltn | grep -q ':445 '"
    }
    wait_for 90 "a film of a person in the library" served
    reboot_vm
    wait_for 120 "the server after a restart" served
    [[ "$(running)" == desktop ]] || { select_session desktop && wait_for 60 "the desktop" in_desktop; }
    wait_for 30 "a picture" lit
    us "systemd-run --user --collect -q /usr/bin/kinolune-server-setup" || die "the window of the server does not open"
    sleep 8
    shot 14-server-on
    denied="$(vm "journalctl --no-pager _TRANSPORT=audit | grep -E 'avc: +denied' | grep 'permissive=0' | grep -E 'alpha|kinolune-serv|smbd|samba|nmbd|wsdd'" || true)"
    [[ -z "${denied}" ]] || die "SELinux denied something to the server: ${denied}"
    log "MEMORY with the server on: $(answer "free -m | awk 'NR==2 {print \$3}'") MB used"
    vm "PKEXEC_UID=\$(id -u anna) /usr/libexec/kinolune/kinolune-server-switch off" || die "the server does not turn off"
    after="$(open_ports)"
    [[ "${after}" == "${before}" ]] || { vm "ss -Hltnp" >&2; die "ports stay open without the server: ${after}, before it: ${before}"; }
    vm "userdel -r anna; rm -f /tmp/jar" 2>/dev/null || true
    select_session tv
    wait_for 60 "TV mode" in_tv
    log "OK a server on this computer: on, after a restart, off; SELinux denies nothing"
fi

# --- 6b. a program of Flathub (DIST-060) --------------------------------------------------------
# Only when named in ONLY: it downloads about 1 GB from the internet.
if [[ " ${ONLY:-} " == *" store "* ]]; then
    office=org.libreoffice.LibreOffice
    vm "flatpak install --system --noninteractive flathub ${office}" || die "${office} does not install from Flathub"
    opens="$(us "xdg-mime query default application/vnd.openxmlformats-officedocument.wordprocessingml.document")"
    [[ "${opens}" == ${office}* ]] || die "a document of Word opens with: ${opens:-nothing}"
    [[ "$(running)" == desktop ]] || { select_session desktop && wait_for 60 "the desktop" in_desktop; }
    wait_for 30 "a picture" lit
    vm "rm -rf ~${TV_USER}/.var/app/${office}" # the first start again, also with the disk of an earlier run
    us "systemd-run --user --collect -q flatpak run ${office} --writer" || die "LibreOffice does not start"
    sleep 40
    shot 15-program-of-flathub
    # Its window of the first start is open: the program does not let the session end.
    select_session tv
    sleep 20
    shot 16-program-holds-the-session
    # Plasma names the program and asks; without an answer it goes on after two minutes.
    wait_for 170 "TV mode" in_tv
    log "OK LibreOffice from Flathub is installed and opens documents of Word"
fi

# --- 7. update and rollback from the session ---------------------------------------------------
api() { # api METHOD PATH [BODY]: HTTP code, then the answer
    us "curl -s -w '\\n%{http_code}' --unix-socket /run/alpha-updated/session.sock -X $1 \
        -H 'Content-Type:application/json' ${3:+--data '$3'} http://alpha-updated$2"
}
state_is() { api GET /v1/status | head -1 | python3 -c 'import json,sys; sys.exit(json.load(sys.stdin)["update"]["state"] != sys.argv[1])' "$1"; }
settings() { # settings JSON: as the administrator, the session may not
    vm "curl -sf --unix-socket /run/alpha-updated/api.sock -X PUT -H 'Content-Type:application/json' \
        --data '$1' http://alpha-updated/v1/settings" >/dev/null
}
code() { api "$@" | tail -1; }
# 409: the agent is busy, it also checks and downloads by itself. Ask again.
allowed() {
    local c
    c="$(code "$@")"
    # "Busy" is worth waiting for, a refusal is not.
    [[ "${c}" != 403 ]] || die "$1 $2: the session may not update" 2>&3
    [[ "${c}" == 202 ]] || { echo "$1 $2: ${c}" >&2; return 1; }
}
downloaded() {
    state_is downloaded && return 0
    if state_is available; then allowed POST /v1/update/download; else allowed POST /v1/update/check; fi
    return 1
}
if step update; then
    [[ "$(version)" == "${V1}" ]] || die "booted $(version), expected ${V1}"
    wait_for 180 "TV mode" in_tv
    auto="$(api GET /v1/status | head -1 | python3 -c 'import json,sys; print(json.load(sys.stdin)["settings"]["auto"])')"
    [[ "${auto}" == download ]] || die "a new machine updates itself: auto=${auto}"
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

# --- at night: the machine does not restart under a person ---------------------------------------
if step night; then
    [[ "$(version)" == "${V1}" ]] || die "booted $(version), expected ${V1}"
    push v2-night
    old="$(boot_id)"
    select_session desktop
    wait_for 60 "the desktop" in_desktop
    # The night is now, and the machine may install by itself.
    settings "{\"auto\":\"install\",\"window\":\"$(vm "date -d '-5 min' +%H:%M")-$(vm "date -d '+4 hours' +%H:%M")\"}"
    wait_for 900 "the update is downloaded" downloaded
    wait_for 300 "the update waits for the desktop" journal_has "-u alpha-updated" "the desktop is open"
    # Silence, but the card works: what a quiet scene looks like.
    vm "systemd-run --quiet --user --machine=${TV_USER}@.host --unit=test-sound \
        sh -c 'head -c 400000000 /dev/zero | pacat --raw --rate=48000 --channels=2 --format=s16le'"
    select_session tv
    wait_for 60 "TV mode" in_tv
    vm "systemctl restart alpha-updated" # it repeats its reason only every 15 minutes
    wait_for 400 "the update waits for the sound" journal_has "-u alpha-updated" "sound is playing"
    sleep 70
    [[ "$(boot_id)" == "${old}" ]] || die "the machine restarted while it was in use"
    us systemctl --user stop test-sound
    wait_restart "${old}"
    [[ "$(version)" == "${V2}" ]] || die "after the night booted $(version), expected ${V2}"
    wait_for 180 "TV mode of ${V2}" in_tv
    settings '{"auto":"download"}'
    log "OK told to install by itself, the machine waited for the desktop and for sound, then updated"
fi

# --- 8. no screen --------------------------------------------------------------------------------
if step noscreen; then
    vm "rpm-ostree kargs --append=video=Virtual-1:d" >/dev/null
    reboot_vm
    absent "the screen is still connected" "grep -qsx connected /sys/class/drm/*/status"
    wait_for 240 "health checks without a screen" healthy
    journal_has "" "no screen is connected: the session was not checked" || die "the health check did not notice that there is no screen"
    vm systemctl is-active --quiet plasmalogin.service || die "the login manager gave up without a screen"
    vm "rpm-ostree kargs --delete=video=Virtual-1:d" >/dev/null
    reboot_vm
    wait_for 180 "TV mode with the screen again" in_tv
    log "OK no screen connected: health checks pass"
fi

# --- 9. the recovery mode with a real keyboard and screen (BUG-381) --------------------------------
if step rescue; then
    vm "useradd -m -G wheel anna && echo anna:${PASSWORD} | chpasswd && rm -f /var/lib/rescued"
    vm "rpm-ostree kargs --append=systemd.unit=rescue.target" >/dev/null
    old="$(boot_id)"
    vm systemctl reboot || true
    sleep 40 # no SSH in this mode: only the screen tells
    for _ in $(seq 1 60); do written && break; sleep 2; done
    sleep 15
    shot "09-rescue-screen" # also when nothing is there: the picture tells more than the error
    written || die "nothing on the screen of the recovery mode"
    shot "09-rescue-sign-in"
    scr key a n n a ret
    sleep 2
    # shellcheck disable=SC2046 # one key per letter
    scr key $(typed) ret
    sleep 5
    scr key ret # «Press Enter for maintenance»
    sleep 2
    # id > /var/lib/rescued, then exit: the usual start goes on
    scr key i d spc shift+dot spc slash v a r slash l i b slash r e s c u e d ret
    sleep 2
    shot "09-rescue-shell"
    scr key e x i t ret
    wait_restart "${old}"
    [[ "$(vm cat /var/lib/rescued)" == "uid=0(root)"* ]] || die "no root shell in the recovery mode"
    wait_for 240 "TV mode after the recovery mode" in_tv
    vm "journalctl -b -t kinolune-rescue -o cat --no-pager | grep -qx 'anna opened the rescue shell'" || die "the journal does not say who signed in"
    denied="$(vm "journalctl -b --no-pager _TRANSPORT=audit | grep -E 'avc: +denied' | grep -E 'rescue|sulogin|comm=\"(su|runuser)\"'" || true)"
    [[ -z "${denied}" ]] || die "SELinux denied something in the recovery mode: ${denied}"
    vm "rpm-ostree kargs --delete=systemd.unit=rescue.target; userdel -r anna; rm -f /var/lib/rescued" >/dev/null
    reboot_vm
    wait_for 180 "TV mode again" in_tv
    log "OK an administrator signs in to the recovery mode at the keyboard; exit goes on with the start"
fi

# --- 10. a broken update rolls back by itself --------------------------------------------------------
if step rollback; then
    # Only this step decides what is installed and when.
    settings '{"auto":"off"}'
    for kind in "${BROKEN[@]}"; do
        good="$(version)"
        bad="${V3}-${kind}"
        push "v3-${kind}"
        vm bootc upgrade --quiet >/dev/null
        vm systemctl reboot || true
        log "Waiting for the failed boots of ${bad} and the way back to ${good}"
        start="$(date +%s)"
        wait_for 300 "${bad} booted" on_version "${bad}"
        back() { on_version "${good}" && healthy; }
        wait_for 1800 "back on ${good}" back
        wait_for 180 "TV mode of ${good}" in_tv
        vm "grep -qx '${bad}' /var/lib/alpha/failed-updates/*/version" || die "no diagnostics about ${bad}"
        vm "test -s \$(ls -d /var/lib/alpha/failed-updates/* | tail -1)/plasmalogin.log" || die "no log of the login manager in the diagnostics"
        shot "10-automatic-rollback-${kind}"
        log "OK ${bad} failed its health checks, ${good} is back by itself after $(($(date +%s) - start)) s"
    done
    reboot_vm
    on_version "${good}" || die "after another restart booted $(version): the bad update came back"
    wait_for 240 "health checks after another restart" healthy
    log "OK ${good} stays after another restart"
fi
log "PASS: Kinolune OS Desktop${ONLY:+ (only: ${ONLY})}"
