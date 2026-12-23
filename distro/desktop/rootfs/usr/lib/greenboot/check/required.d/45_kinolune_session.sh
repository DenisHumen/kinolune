#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# DIST-042: an update of the Desktop edition is good when the login manager
# runs and the same graphical session stays on the screen for 10 s (a session
# that dies is logged in again and again), with the app or the desktop in it.
# A machine whose TV is off or unplugged shows nothing whatever the update is:
# there only the login manager counts, or every update would roll back.
set -euo pipefail
. /usr/libexec/alpha/alpha-health-lib.sh

screen_connected() { grep -qsx connected /sys/class/drm/*/status; }

session_id() { loginctl show-seat seat0 -p ActiveSession --value; }

session_stable() {
    systemctl is-active --quiet display-manager.service || return 1
    screen_connected || return 0
    local s uid
    s="$(session_id)"
    [[ -n "${s}" ]] || return 1
    [[ "$(loginctl show-session "${s}" -p Type --value)" == wayland ]] || return 1
    sleep 10
    [[ "$(session_id)" == "${s}" ]] || return 1
    # The login screen is a good answer too: automatic login may be off.
    [[ "$(loginctl show-session "${s}" -p Class --value)" == greeter ]] && return 0
    uid="$(loginctl show-session "${s}" -p User --value)"
    pgrep -u "${uid}" -x kinolune > /dev/null || pgrep -u "${uid}" -x plasmashell > /dev/null
}

retry "${HEALTH_WAIT}" session_stable ||
    { echo "no stable graphical session on seat0" >&2; exit 1; }
screen_connected || echo "no screen is connected: the session was not checked"
