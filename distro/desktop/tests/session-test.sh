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
export KL_APP="${T}/bin/app" KL_PLASMA="${T}/bin/plasma" KL_KEYRING=true KL_BACKOFF=0
export PATH="${T}/bin:${PATH}" LOG="${T}/log"

# shellcheck disable=SC2016 # the stand-ins expand their own variables
stub() { printf '#!/usr/bin/env bash\n%s\n' "$2" > "${T}/bin/$1"; chmod +x "${T}/bin/$1"; }
stub logger 'exit 0'
stub dbus-update-activation-environment 'exit 0'
# The stand-ins must not touch programs of the machine that runs the test.
stub pkill 'exit 0'
stub systemctl 'exit 0'
stub plasma 'echo plasma >> "${LOG}"'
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
echo "PASS: launcher session"
