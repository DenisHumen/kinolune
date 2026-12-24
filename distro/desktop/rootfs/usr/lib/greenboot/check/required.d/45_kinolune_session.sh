#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# DIST-042: an update of the Desktop edition is good when the login manager
# runs and the same graphical session stays on the screen for 10 s (a session
# that dies is logged in again and again), with the same app or desktop in it.
# The login screen is an answer only when automatic login is off: otherwise the
# login failed, and the user may have no password to get past it.
# A machine whose TV is off or unplugged shows nothing whatever the update is:
# there only the login manager counts, or every update would roll back.
set -euo pipefail
. /usr/libexec/alpha/alpha-health-lib.sh

screen_connected() { grep -qsx connected /sys/class/drm/*/status; }

autologin_user() {
    cat /usr/lib/plasmalogin/plasmalogin.conf.d/*.conf /etc/plasmalogin.conf.d/*.conf \
        /etc/plasmalogin.conf 2>/dev/null | sed -n 's/^User=//p' | tail -1
}

programs() { pgrep -u "$1" -x 'kinolune|plasmashell' | tr '\n' ' '; }

session_id() { loginctl show-seat seat0 -p ActiveSession --value; }

session_stable() {
    systemctl is-active --quiet display-manager.service || return 1
    systemctl is-active --quiet kinolune-session-user.service || return 1
    screen_connected || return 0
    local s uid before
    s="$(session_id)"
    [[ -n "${s}" ]] || return 1
    [[ "$(loginctl show-session "${s}" -p Type --value)" == wayland ]] || return 1
    if [[ "$(loginctl show-session "${s}" -p Class --value)" == greeter ]]; then
        [[ -z "$(autologin_user)" ]] || return 1
        sleep 10
        [[ "$(session_id)" == "${s}" ]]
        return
    fi
    uid="$(loginctl show-session "${s}" -p User --value)"
    before="$(programs "${uid}")"
    [[ -n "${before}" ]] || return 1
    sleep 10
    [[ "$(session_id)" == "${s}" && "$(programs "${uid}")" == "${before}" ]]
}

retry "${HEALTH_WAIT}" session_stable ||
    { echo "no stable graphical session on seat0" >&2; exit 1; }
screen_connected || echo "no screen is connected: the session was not checked"
