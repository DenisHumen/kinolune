#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# DIST-061: the real window on a real Wayland compositor without a screen, and what a screen
# reader gets from it over AT-SPI. Needs sway, grim, wtype, at-spi2-core, python3-pyatspi.
#   tests/wayland-test.sh PROGRAM [PICTURE_FOLDER]
set -euo pipefail
program="$(realpath "${1:?program required}")"
pictures="$(realpath "${2:-$(mktemp -d)}")"
here="$(cd "$(dirname "$0")" && pwd)"
if [ -z "${WELCOME_BUS:-}" ]; then
    XDG_RUNTIME_DIR="$(mktemp -d)" HOME="$(mktemp -d)" WELCOME_BUS=1 \
        exec dbus-run-session -- "$0" "${program}" "${pictures}"
fi
export WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 LIBGL_ALWAYS_SOFTWARE=1
export LC_ALL=ru_RU.UTF-8 NO_AT_BRIDGE=0
printf 'output HEADLESS-1 resolution 1280x800\ndefault_border none\nfor_window [app_id=".*"] floating enable\n' > "${HOME}/sway"
# A copy has no file capabilities, which a container would not allow.
cp "$(command -v sway)" "${HOME}/sway-copy"
"${HOME}/sway-copy" --config "${HOME}/sway" > "${HOME}/sway.log" 2>&1 &
trap 'kill $(jobs -p) 2> /dev/null || true' EXIT
for _ in $(seq 50); do
    socket="$(find "${XDG_RUNTIME_DIR}" -name 'wayland-?' -print -quit)"
    [ -z "${socket}" ] || break
    sleep 0.1
done
WAYLAND_DISPLAY="$(basename "${socket:?sway did not start, see ${HOME}/sway.log}")"
export WAYLAND_DISPLAY
# As if a screen reader were running: toolkits build their tree only then.
busctl --user set-property org.a11y.Bus /org/a11y/bus org.a11y.Status IsEnabled b true 2> /dev/null

"${program}" --demo &
app=$!
sleep 4
grim "${pictures}/wayland-1.png"
python3 "${here}/atspi.py" "Спасибо, что поставили Kinolune OS" "Продолжить" "Не сейчас"
# The keyboard is there only while wtype runs, and without one no window has the focus.
wtype -s 500 -k Return -s 4000 &
typing=$!
sleep 2
python3 "${here}/atspi.py" "FOCUS Для чего этот компьютер?" "Домашний компьютер. Почта, документы, фото"
wait "${typing}"
wtype -s 300 -k Tab -s 100 -k space -s 4000 &
typing=$!
sleep 2
python3 "${here}/atspi.py" "FOCUS Домашний компьютер. Почта, документы, фото"
grim "${pictures}/wayland-2.png"
wait "${typing}"
kill -0 "${app}"
grep '^VmRSS\|^Threads' "/proc/${app}/status"
before="$(awk '{ print $14 + $15 }' "/proc/${app}/stat")"
sleep 5
echo "processor time in 5 s of rest: $(($(awk '{ print $14 + $15 }' "/proc/${app}/stat") - before))0 ms"
echo "ok: window, keyboard, screen reader"
