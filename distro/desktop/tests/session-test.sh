#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# DIST-042: the rules of the launcher session with stand-ins for the
# compositors, the app and Plasma: what opens, what a crash and a broken
# compositor lead to, what survives a restart. A few seconds, no root, no VM.
#   distro/desktop/tests/session-test.sh
# Needs bash, coreutils and pgrep/pkill (procps).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../rootfs" && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "${T}"' EXIT
mkdir -p "${T}/bin" "${T}/home"

export HOME="${T}/home" KL_STATE="${T}/state" KL_RUN="${T}/run"
export KL_LIB="${ROOT}/usr/libexec/kinolune/session-lib.sh"
export KL_APP_RUNNER="${ROOT}/usr/libexec/kinolune/kinolune-tv-app"
export KL_BOOT_ID_FILE="${T}/boot_id" KL_UPTIME_FILE="${T}/uptime"
export KL_APP="${T}/bin/app" KL_PLASMA="${T}/bin/plasma" KL_BACKOFF=0 KL_NOLOCK="${T}/nolock" KL_LOGIN_CONF="${T}/login.conf"
unset XDG_CONFIG_HOME XDG_CACHE_HOME
export PATH="${T}/bin:${PATH}" LOG="${T}/log"

# shellcheck disable=SC2016 # the stand-ins expand their own variables
stub() { printf '#!/usr/bin/env bash\n%s\n' "$2" > "${T}/bin/$1"; chmod +x "${T}/bin/$1"; }
stub logger 'exit 0'
stub dbus-update-activation-environment 'exit 0'
# The stand-ins must not touch programs of the machine that runs the test.
stub pkill 'exit 0'
stub systemctl 'exit 0'
stub busctl 'exit 1'
stub notify-send 'exit 0'
# A desktop that a person used for a while.
good_plasma() { stub plasma 'echo plasma >> "${LOG}"; read -r up _ < "${KL_UPTIME_FILE}"; echo "$((${up%%.*} + 100)).00 1.0" > "${KL_UPTIME_FILE}"'; }
good_compositors() {
    stub kwin_wayland 'echo kwin >> "${LOG}"; "${@: -1}"; exit 0'
    stub cage 'echo cage >> "${LOG}"; "${@: -1}"; exit 0'
}
app_exits() { stub app "echo app >> \"\${LOG}\"; exit $1"; }

fresh() { # a new machine
    rm -rf "${KL_STATE}" "${KL_RUN}"
    : > "${LOG}"
    echo boot-1 > "${T}/boot_id"
    echo "100.00 1.0" > "${T}/uptime"
    good_compositors
    good_plasma
    app_exits 0
}
restart() { echo "boot-$1" > "${T}/boot_id"; }
at() { echo "$1.00 1.0" > "${T}/uptime"; }
session() { : > "${LOG}"; "${ROOT}/usr/libexec/kinolune/kinolune-session"; }
expect() { # expect WHAT "lines of the log"
    local got
    got="$(tr '\n' ' ' < "${LOG}")"
    if [[ "${got% }" != "$2" ]]; then
        echo "FAIL: $1: got '${got% }', expected '$2'" >&2
        exit 1
    fi
    echo "ok: $1"
}
choose() { KL_RUN="${T}/other" "${ROOT}/usr/bin/kinolune-session-select" "$@"; }

fresh
session
expect "the first start opens TV mode" "kwin app"
session
expect "closing the app opens the desktop" "plasma"
restart 2
session
expect "after a restart TV mode is back" "kwin app"

fresh
choose desktop
session
expect "the choice opens the desktop" "plasma"
session
expect "the choice holds until the restart" "plasma"
choose tv
session
expect "and back to TV mode" "kwin app"

fresh
choose --boot desktop
session
expect "the setting opens the desktop at every start" "plasma"
restart 2
session
expect "also after a restart" "plasma"
choose --boot tv

fresh
app_exits 139
session
expect "three crashes of the app end the session" "kwin app app app"
session
expect "then the fallback compositor gets three tries" "cage app app app"
session
expect "then the desktop opens" "plasma"
choose tv
app_exits 0
session
expect "TV mode asked for by hand starts afresh" "kwin app"

fresh
stub kwin_wayland 'echo kwin >> "${LOG}"; exit 1'
session
session
session
expect "a compositor that does not start" "kwin"
session
expect "is replaced after three tries" "cage app"

fresh
stub kwin_wayland 'echo kwin >> "${LOG}"; exit 1'
for t in 100 200 300 400; do
    at "${t}"
    session
done
expect "rare failures do not change the compositor" "kwin"

fresh
mkdir -p "${KL_STATE}"
: > "${KL_STATE}/now"
echo garbage > "${KL_STATE}/boot"
echo "boot-1 9" > "${KL_STATE}/level"
session
expect "damaged state files mean the defaults" "kwin app"
# --- a desktop that does not start ---
fresh
choose --boot desktop
stub plasma 'echo "plasma${XDG_CONFIG_HOME:+-clean}" >> "${LOG}"; [ -n "${XDG_CONFIG_HOME:-}" ] || exit 1; echo 900.00 1 > "${KL_UPTIME_FILE}"'
session
session
session
expect "a desktop that does not start is tried three times" "plasma"
session
expect "then with a clean profile" "plasma-clean"
restart 2
session
expect "after a restart with the settings of the user again" "plasma"

fresh
choose --boot desktop
stub plasma 'echo "plasma${XDG_CONFIG_HOME:+-clean}" >> "${LOG}"; exit 1'
for _ in 1 2 3 4 5 6; do session; done
expect "a desktop that never starts gets three clean tries" "plasma-clean"
session
expect "then TV mode opens" "kwin app"
choose desktop
session
expect "the desktop asked for by hand starts afresh" "plasma"

fresh
app_exits 139
stub plasma 'echo "plasma${XDG_CONFIG_HOME:+-clean}" >> "${LOG}"; exit 1'
for _ in 1 2 3 4 5 6 7 8; do session; done
expect "with a broken app too the desktop is tried to the end" "plasma-clean"
session
expect "and then everything starts over" "kwin app app app"

# --- automatic login off: one login for all sessions ---
fresh
echo 'User=' > "${T}/login.conf"
session
expect "closing the app opens the desktop in the same login" "kwin app plasma"
session
expect "logging out of the desktop ends the login" "plasma"
rm "${T}/login.conf"

# --- the user of the machine ---
stub getent '[ "$1" = passwd ] && f=passwd || f=shadow; if [ -n "${2:-}" ]; then grep "^$2:" "${T}/${f}"; else cat "${T}/${f}"; fi'
stub id 'sed -n "s/^$2://p" "${T}/groups"'
stub useradd 'echo "useradd ${*: -1}" >> "${LOG}"; echo "viewer:x:1001:1001::/home/viewer:/bin/bash" >> "${T}/passwd"; echo "viewer:!:1::::::" >> "${T}/shadow"'
stub usermod 'echo "usermod ${*: -1}" >> "${LOG}"'
export T KL_ETC="${T}/etc" KL_RUNDIR="${T}/vrun"
mkdir -p "${KL_ETC}/kinolune"
people() { # people "name groups shadow"...
    local uid=1000 name groups shadow
    echo "root:x:0:0::/root:/bin/bash" > "${T}/passwd"
    : > "${T}/shadow"
    : > "${T}/groups"
    : > "${LOG}"
    echo "KINOLUNE_AUTOLOGIN=${autologin:-yes}" > "${KL_ETC}/kinolune/session.conf"
    for p in "$@"; do
        read -r name groups shadow <<< "${p}"
        echo "${name}:x:${uid}:${uid}::/home/${name}:/bin/bash" >> "${T}/passwd"
        echo "${name}:${shadow}:1::::::" >> "${T}/shadow"
        echo "${name}:${name} ${groups//,/ }" >> "${T}/groups"
        uid=$((uid + 1))
    done
    "${ROOT}/usr/libexec/kinolune/kinolune-session-user" 2>> "${T}/err"
    sed -n 's/^User=/user=/p' "${KL_ETC}/plasmalogin.conf.d/50-kinolune-user.conf" >> "${LOG}"
    for d in "${KL_RUNDIR}"/kinolune/nolock/*/; do [[ ! -d "${d}" ]] || echo "nolock $(basename "${d}")" >> "${LOG}"; done
}
people
expect "a new machine gets viewer, who cannot lock the screen" "useradd viewer user=viewer nolock 1001"
people 'anna wheel,kinolune $y$x'
expect "the person of the installer logs in and may lock" "user=anna"
people 'viewer users !'
expect "a viewer outside the group joins it" "usermod viewer user=viewer nolock 1000"
autologin=no people 'viewer kinolune !'
expect "without a password automatic login stays on" "user=viewer nolock 1000"
grep -q "is ignored: no user has a password" "${T}/err"
autologin=no people 'viewer kinolune $y$x'
expect "with a password the login screen opens" "user="

# --- the health check ---
health() { KL_HOMES="${T}/homes" bash "${ROOT}/usr/lib/greenboot/check/required.d/46_kinolune_sessions_work.sh" 2>/dev/null; }
if [[ -r /proc/sys/kernel/random/boot_id ]]; then
    state="${T}/homes/viewer/.local/state/kinolune-session"
    mkdir -p "${state}"
    boot="$(cat /proc/sys/kernel/random/boot_id)"
    health || { echo "FAIL: healthy without crashes" >&2; exit 1; }
    echo "${boot} 1" > "${state}/level"
    echo "old-boot 2" > "${state}/desktop-level"
    health || { echo "FAIL: a fallback that works is healthy" >&2; exit 1; }
    echo "${boot} 2" > "${state}/desktop-level"
    ! health || { echo "FAIL: a given up desktop is not healthy" >&2; exit 1; }
    echo "ok: the health check fails only when a session was given up in this boot"
fi
# --- from the start screen to the session (DIST-043) ---
export KL_SESSIONS="${T}/sessions" KL_PLYMOUTH="${T}/bin/plymouth" KL_SPLASH_FREE="${T}/splash/free" KL_SPLASH_UNDER=0
stub plymouth 'echo "plymouth $*" >> "${LOG}"'
end_splash() { : > "${LOG}"; KL_SPLASH_WAIT="${1:-20}" bash "${ROOT}/usr/libexec/kinolune/kinolune-splash-end"; }
rm -rf "${KL_SESSIONS}"; mkdir -p "${KL_SESSIONS}"
printf 'UID=0\nTYPE=tty\nREMOTE=1\n' > "${KL_SESSIONS}/1"
end_splash 2
expect "no session in time: the text console comes back" "plymouth quit"
: > "${LOG}"
end_splash 100 &
sleep 0.3
[[ ! -s "${LOG}" ]] || { echo "FAIL: the moon ended before the session" >&2; exit 1; }
printf 'UID=1000\nSEAT=seat0\nTYPE=wayland\n' > "${KL_SESSIONS}/2"
wait $!
expect "the session is there: the card is free, the last picture stays" "plymouth pause-progress plymouth deactivate plymouth quit --retain-splash"
fresh
KL_SPLASH="${T}/plymouth.pid" # still running, the card is free: nothing to wait for
export KL_SPLASH
: > "${KL_SPLASH}"
session
expect "the compositor starts under the last picture" "kwin app"
rm "${KL_SPLASH_FREE}"
fresh
(sleep 0.5; echo free >> "${LOG}"; : > "${KL_SPLASH_FREE}") &
session
expect "the compositor waits for the card" "free kwin app"

echo "PASS: launcher session"
