#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# State, clock and TV mode of the panel (DSN-078) do what they say, in a running Plasma: sound,
# brightness, a new Wi-Fi network with its password, Bluetooth, the power profile, programs in the
# tray, notices, "do not disturb", the people who watch from the server of this computer, and that
# no unsaved document is lost on the way to TV mode. About two minutes, no VM. Needs the image of
# panel-shots.sh.   distro/desktop/tests/panel-state-test.sh
# Env: ENGINE, PANEL_IMAGE, OUT (a directory that keeps the pictures and logs).
set -euo pipefail
source "$(dirname "$0")/../../scripts/lib.sh"
SHOTS="${DISTRO_DIR}/desktop/tests/panel-shots.sh"
T="$(mktemp -d)"
OUT="${OUT:-${T}/out}"
mkdir -p "${OUT}"
trap 'rm -rf "${T}"' EXIT
fail=0
bad() { printf 'FAIL: %s\n' "$*"; fail=1; }
run() { # run NAME ARGS... : the answer of the steps in ${said}
    local name="$1"
    shift
    rm -rf "${OUT:?}/${name}"
    said="$("${SHOTS}" --out "${OUT}/${name}" --lang en "$@" 2>&1)" || bad "${name}: the desktop did not do what was asked: $(tail -3 <<< "${said}")"
    printf '%s\n' "${said}" > "${OUT}/${name}.txt"
}
has() { grep -qE -- "$1" <<< "${said}" || bad "$2"; }

log "State"
run state --services home "sleep 1" "sh pactl set-sink-volume tv 65%" "sleep 1" "names State" \
    "key Meta+a" "sleep 1" "key Tab Tab Tab Right" "key Tab Tab Right" "sleep 1" "shot state" "sh pactl get-sink-volume tv" \
    "press Bluetooth" "sleep 1" "press Headphones" "sleep 1" "key Escape" \
    "press Power: balanced" "sleep 1" "press Power saving" "sleep 1" "key Escape" \
    "press Network" "sleep 1" "press Living room" "sleep 1" "type secret123" "shot password" "key Return" "sleep 1" "key Escape" \
    "press qBittorrent" "sleep 1" "press State" "sleep 1" "press Do not disturb" "sleep 1" "press For an hour" "sleep 1" "names On now" "key Escape Escape" \
    "sh cat ~/.config/plasmanotifyrc" "names notice" "sh cat /tmp/work/home.log" "sh cat /tmp/work/services.log"
has 'State \| Two people are watching, volume 65, wired network' "a screen reader does not hear the state: $(grep State <<< "${said}" | head -3)"
has 'Volume: .* 70%' "the arrows do not change the sound"
has '^brightness display0 8500' "the arrows do not change the brightness"
has '(/dev_11_22_33_44_55_62|Device).*Connect|^[0-9.]+ Connect' "Bluetooth does not connect a device"
has 'ActiveProfile.*power-saver' "the power profile does not change"
has 'AddAndActivateConnection .*"psk": "secret123"' "the password of a new network does not reach NetworkManager"
has '^open qBittorrent' "a program in the tray does not open"
has '^Until=' "\"do not disturb\" is not kept"
has 'On now: until' "\"do not disturb\" does not say until when"

log "Notices"
run notices --services on \
    "sh notify-send -a Discover -i plasmadiscover -h string:desktop-entry:org.kde.discover 'Update is ready' 'With the next start'" \
    "film pop 0.3 -720,-600,720x600" "sleep 8" "names new notice" "key Meta+n" "sleep 1" "names Update" "shot clock" "press Clear" "sleep 1" "names No new" "names battery"
has '1 new notice' "the clock does not count a notice"
has 'button: Discover, .*Update is ready \| With the next start' "the notice is not in the list"
has 'battery 62 %' "no battery in the state"

log "TV mode and unsaved documents"
run tv --services off "click -60,-36" "sleep 1" "sh cat /out/session-select.log; rm /out/session-select.log" \
    "run kwrite 2>/dev/null" "sleep 5" "key Ctrl+n" "sleep 1" "type one" "run kwrite 2>/dev/null" "sleep 4" "key Ctrl+n" "sleep 1" "type two" \
    "key Ctrl+Alt+p" "click -60,-36" "sleep 1" "names program" "key Escape" "sleep 1" "click -60,-36" "sleep 1" "key Return" "sleep 2" \
    "press @kwrite Discard" "sleep 2" "sh echo left: \$(pgrep -c kwrite) \$(cat /out/session-select.log 2>/dev/null)" \
    "press @kwrite Discard" "sleep 2" "sh echo end: \$(cat /out/session-select.log 2>/dev/null)"
has '^tv$' "with no programs open TV mode does not go at once"
has '1 program will close' "TV mode does not say what closes"
has '^left: 1 *$' "TV mode does not wait for the second document: $(grep '^left' <<< "${said}")"
has '^end: tv$' "after both answers TV mode does not open"

log "Without the sound and the network of Plasma"
run without --services on --without qml:org/kde/plasma/private/volume,qml:org/kde/plasma/networkmanagement "names"
has 'button: (Show hidden icons|Networks|Battery|Power)' "the tray of Plasma does not take the place of our state"
! grep -q 'button: State' <<< "${said}" || bad "our state stands there with nothing in it"

[[ "${fail}" == 0 ]] && log "State, clock and TV mode are right"
exit "${fail}"
