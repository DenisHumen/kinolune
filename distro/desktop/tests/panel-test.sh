#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# The panel of Desktop (DSN-078) in a running Plasma: every applet of ours loads, the order of the
# layout, the stock applets in place of ours, one row in the tray, the corners of the screen, the
# keyboard, the names for a screen reader, the panel of a person who already has one, Breeze, the
# views and the change between them, and that a broken part of ours leaves a working panel (DSN-079).
# About four minutes, no VM. Needs the image of panel-shots.sh.  distro/desktop/tests/panel-test.sh
# Env: ENGINE, PANEL_IMAGE, OUT (a directory that keeps the pictures and logs).
set -euo pipefail
source "$(dirname "$0")/../../scripts/lib.sh"
SHOTS="${DISTRO_DIR}/desktop/tests/panel-shots.sh"
LAYOUT="${DISTRO_DIR}/desktop/rootfs/usr/share/plasma/look-and-feel/org.kinolune.onyx.desktop/contents/layouts/org.kde.plasma.desktop-layout.js"
ORDER=/tree/distro/desktop/tests/panel/order.js
T="$(mktemp -d)"
OUT="${OUT:-${T}/out}"
mkdir -p "${OUT}"
trap 'rm -rf "${T}"' EXIT
fail=0
bad() { printf 'FAIL: %s\n' "$*"; fail=1; }
run() { # run NAME ARGS... : the answer of the steps in ${said}
    local name="$1"
    shift
    rm -rf "${OUT:?}/${name}" # what is left of the last time must not answer
    mkdir -p "${OUT}/${name}"
    said="$("${SHOTS}" --out "${OUT}/${name}" "$@" 2>&1)" || bad "${name}: the desktop did not do what was asked"
    printf '%s\n' "${said}" > "${OUT}/${name}.txt"
    local complaints
    complaints="$(grep -v '^applets:' <<< "${said}" | grep 'org\.kinolune\|org/kinolune')" && bad "${name}: complaints about our files: ${complaints}"
    return 0
}
# What is finished stands in the panel, the rest is stock.
want="org.kinolune.panel 56"
for part in launcher:kickoff film: '|' tasks:icontasks '|' status:systemtray clock:digitalclock tvmode:; do
    if [[ "${part}" == '|' ]]; then want+=" |"; continue; fi
    if grep -q "^ *\"org.kinolune.${part%%:*}\"" "${LAYOUT}"; then
        want+=" ${part%%:*}"
        [[ "${part}" != status:* ]] || want+=" systemtray" # unseen behind ours, it knows the programs of other people
    elif [[ -n "${part#*:}" ]]; then want+=" ${part#*:}"; fi
done
log "A new person"
run new --lang ru "script ${ORDER}" "names" "click -1,-1" "sleep 1" "click 1,-1" "sleep 1" "shot corner" "key Escape" \
    "key Meta+Alt+p" "key Tab Tab" "shot focus panel"
grep -qxF "applets: ${want}" <<< "${said}" || bad "the order is not '${want}': $(grep applets <<< "${said}")"
[[ "$(cat "${OUT}/new/session-select.log" 2>/dev/null)" == tv ]] || bad "a press in the lower right corner does not open TV mode"
grep -q 'button: Кинорежим | Закрыть рабочий стол' <<< "${said}" || bad "a screen reader has no Russian name for TV mode"

log "Programs and the film"
has() { grep -qF "$1" <<< "${said}" || bad "blocks: $2"; }
run blocks --lang ru \
    "sh mkdir -p ~/.local/share/applications; printf '#!/bin/sh\\necho \"\$*\" >> /out/opened\\n' > ~/k; chmod +x ~/k; sed 's|^Exec=.*|Exec=/home/viewer/k %U|; /^TryExec/d' /usr/share/applications/app.kinolune.desktop > ~/.local/share/applications/app.kinolune.desktop; kbuildsycoca6 2>/dev/null" \
    "names" "state title=Sintel part=0.4 minutes=8" "names Sintel" "press Смотреть, Sintel" "sleep 2" \
    "window org.mozilla.firefox 200,100,600x400 title=One" "window org.mozilla.firefox 240,140,600x400 title=Two" "window org.kde.dolphin 300,160,600x400 title=Files" \
    "badge org.mozilla.firefox count=3" "badge org.kde.dolphin progress=0.5" "names окна" "names готово" \
    "key Meta+2" "sleep 0.5" "names One" "key Down Delete" "sleep 1" "key Escape" "names Firefox" \
    "click right 960,-36" "sleep 0.6" "shot menu" "key Escape" \
    "player film length=888 at=400 title=Spring" "names Пауза" "press Пауза" "sleep 0.5" "names Играть" "click 130,-36" "sleep 1" "names Место" "key Escape" \
    "player film stop" "state child" "sleep 1" "shot child panel" "names Sintel"
log "Files over the programs"
films="${said}"
run drag --lang ru "sh echo text > /tmp/work/note.txt" "window org.kde.dolphin 300,160,600x400 file:///tmp/work/note.txt" \
    "window org.kde.kwrite 1000,160,600x400 title=Text" "drag 500,400 1090,-36" "sleep 5" "names KWrite" "close org.kde.kwrite" "sleep 1" \
    "window org.kde.konsole 300,160,600x400 file:///usr/share/applications/org.kde.kcalc.desktop" "drag 500,400 980,-36" "sleep 1" "names KCalc"
has "button: KWrite, 2 окна" "a file dropped on a program does not open in it"
has "button: KCalc" "a program dropped on the list is not pinned"
said="${films}"
has "Добавить фильмы | С диска или из сети" "a new computer is not offered to add films"
has "Sintel | осталось 8 мин" "the unfinished film of the app is not there"
grep -qx 'kinolune://play/film-1' "${OUT}/blocks/opened" || bad "blocks: the ring does not go on with the film in our app"
has "Firefox, 2 окна, 3 уведомления" "windows and messages of a program"
has "Dolphin, готово 50 %" "progress of copying"
has "list item: One" "Meta+2 does not open the list of windows"
grep -q 'button: Firefox, 3 уведомления' <<< "${said}" || bad "blocks: Delete does not close a window of the list"
has "Пауза, Spring, осталось 8 мин" "what plays"
has "Играть, Spring" "the ring does not pause"
has "slider: Место" "the popup of the player"
[[ "$(cat "${OUT}/blocks/player.log" 2>/dev/null)" == "film pause" ]] || bad "blocks: the player was not told to pause"
# The last question about Sintel came after the children's profile: the name stands there once.
[[ "$(grep -c 'button: Sintel |' <<< "${said}")" == 2 ]] || bad "blocks: a children's profile still shows a film"

log "The views"
run views --lang ru "sh QT_QPA_PLATFORM=offscreen qml-qt6 /tree/distro/desktop/tests/panel/places_test.qml -- /usr/share/kinolune-os/panel-views/*/View.qml 2>&1" \
    "script ${ORDER}" "pixel 400,-36" "view islands" "sleep 2" "pixel 400,-36" "pixel 400,-90" "shot islands panel" \
    "view panel" "sleep 0.15" "view islands" "sleep 0.1" "view panel" "sleep 2" "pixel 400,-36" \
    "sh kwriteconfig6 --file kdeglobals --group KDE --key AnimationDurationFactor 0 --notify" "sleep 1" "view islands" "sleep 1" "pixel 400,-36" \
    "sh ! busctl --user --quiet call org.kinolune.Panel /Panel org.kinolune.Panel setView s nothing | grep true" \
    "sh kwriteconfig6 --file kinolunedesktoprc --group Panel --key view panel --notify" "sleep 2" "pixel 400,-36"
grep -q "views are right" <<< "${said}" || bad "the blocks do not stand where they should"
mapfile -t seen < <(sed -n 's/^pixel [^ ]* //p' <<< "${said}")
near() { # near "R G B" "R G B": the same colour but for a step of the wallpaper
    local a b i
    read -ra a <<< "$1"
    read -ra b <<< "$2"
    for i in 0 1 2; do ((a[i] - b[i] < 4 && b[i] - a[i] < 4)) || return 1; done
}
near "${seen[1]}" "${seen[2]}" || bad "the plate lies between the islands: ${seen[1]}, the wall is ${seen[2]}"
! near "${seen[0]}" "${seen[2]}" || bad "no plate in the view of the whole panel: ${seen[0]}"
near "${seen[0]}" "${seen[3]}" || bad "turned back half way the panel is not whole: ${seen[3]}"
near "${seen[1]}" "${seen[4]}" || bad "with less motion the view does not change: ${seen[4]}"
near "${seen[0]}" "${seen[5]}" || bad "the settings file does not change the view: ${seen[5]}"

log "The page of System Settings"
ask="sh busctl --user call org.kinolune.Panel /Panel org.kinolune.Panel"
run page --lang ru "run systemsettings kcm_kinolune_look" "sleep 8" "place systemsettings 460,0,1000x1008" "sleep 1" "press @systemsettings Капсулы" "sleep 1" "${ask} getView" \
    "press @systemsettings Плотное" "sleep 1" "${ask} getMatter" "press @systemsettings Серп" "sleep 1" \
    "sh grep -o 'KinoluneCrescent' ~/.config/plasma-org.kde.plasma.desktop-appletsrc | head -1" \
    "press @systemsettings По времени" "sleep 2" "sh echo auto \$(kreadconfig6 --file kdeglobals --group KDE --key AutomaticLookAndFeel)" \
    "press @systemsettings Светлое" "sleep 6" "sh echo auto \$(kreadconfig6 --file kdeglobals --group KDE --key AutomaticLookAndFeel)" \
    "sh kreadconfig6 --file kdeglobals --group KDE --key LookAndFeelPackage | cut -d. -f3" "script ${ORDER}" "shot page" \
    "close systemsettings" \
    "view panel" "sleep 1" "click right 400,-36" "sleep 1" "shot menu" "key Down Down Down Return" "sleep 1" "sh echo by the menu" "${ask} getView" \
    "click right 400,-36" "sleep 1" "key Down Down Down Down Return" "sleep 6" "press @systemsettings Цельная" "sleep 1" "sh echo by its page" "${ask} getView"
! grep -q 'qrc:/kcm/kcm_kinolune_look' <<< "${said}" || bad "the page complains: $(grep 'qrc:/kcm' <<< "${said}" | head -3)"
for line in 's "islands"' 'i 0' KinoluneCrescent 'auto true' 'auto false' onyxlight "applets: ${want}"; do
    grep -qxF "${line}" <<< "${said}" || bad "the page of the settings: no '${line}'"
done
[[ "$(grep -A1 '^by the menu$' <<< "${said}")" == *islands* ]] || bad "the right button does not change the view"
[[ "$(grep -A1 '^by its page$' <<< "${said}")" == *'"panel"'* ]] || bad "the right button does not open the page"

log "The menu"
films="sh bash /tree/distro/desktop/tests/panel/films.sh ru"
run menu --lang ru --env OPENED=1 "sh QT_QPA_PLATFORM=offscreen qml-qt6 /tree/distro/desktop/tests/panel/search_test.qml 2>&1" \
    "${films} 3" "sleep 3" "key Meta" "sleep 1" "sh echo open" "names" \
    "key Down Return" "sleep 3" "key Meta" "sleep 2" "type kcalc" "key Return" "sleep 5" \
    "key Meta" "sleep 2" "fill Нет такого" "sleep 3" "sh echo typed" "names" "key Return" "sleep 1" "${films} 3 child" "sleep 1" \
    "key Meta" "sleep 1" "sh echo child" "names" "key Escape" "sleep 1" "sh echo closed" "names" "sh cat /out/opened.log"
grep -q "the search is right" <<< "${said}" || bad "the rows of the search: $(grep FAIL <<< "${said}")"
part() { sed -n "/^$1\$/,/^$2\$/p" <<< "${said}"; }
for name in 'text: Фильм, программа, файл или настройка' 'button: Caminandes | С1 · Э2 · осталось 1 мин' 'button: Сериалы' \
    'radio button: Закреплённые' 'list item: Dolphin' 'button: Заблокировать' 'button: Завершение работы'; do
    grep -qF "${name}" <<< "$(part open typed)" || bad "the Super key shows no '${name}'"
done
grep -q 'list item: Искать «Нет такого» в Kinolune' <<< "$(part typed child)" || bad "nothing offers to look in Kinolune"
! grep -q 'Sintel' <<< "$(part child closed)" || bad "a children's profile shows unfinished films"
! grep -q 'Закреплённые' <<< "$(part closed never)" || bad "Escape does not close the menu"
for link in 'kinolune://play/a1' 'org.kde.kcalc' 'kinolune://search?q='; do
    grep -qF "${link}" "${OUT}/menu/opened.log" || bad "the menu does not open ${link}"
done

for part in glass module qml kicker; do
    log "Without our ${part}"
    rm -rf "${OUT:?}/no-${part}"
    said="$("${SHOTS}" --out "${OUT}/no-${part}" --lang en --without "${part}" --layout "${LAYOUT}" "pixel 400,-36" "pixel 400,-90" \
        "click 1,-1" "sleep 1" "names" "shot menu" "key Escape" "shot panel panel" 2>&1)" || bad "no-${part}: the desktop did not do what was asked"
    mapfile -t seen < <(sed -n 's/^pixel [^ ]* //p' <<< "${said}")
    ! near "${seen[0]}" "${seen[1]}" || bad "without our ${part} there is no plate"
    [[ "${part}" != qml ]] || grep -q 'list item: Konsole\|button: Konsole' <<< "${said}" || bad "the spare menu has no programs"
    grep -qi 'text: \(film, program\|programs\|.*search\)' <<< "${said}" || bad "without our ${part} the menu does not open"
done
"${DISTRO_DIR}/desktop/tests/panel-guard-test.sh" || bad "the guard of the panel"

log "Without our applets"
run stock --lang en --without org.kinolune.tvmode,org.kinolune.launcher,org.kinolune.film,org.kinolune.tasks,org.kinolune.status,org.kinolune.clock \
    "script ${ORDER}" "shot panel panel"
grep -qxF "applets: org.kinolune.panel 56 kickoff | icontasks | systemtray digitalclock" <<< "${said}" || bad "no stock applets in place of ours: $(grep applets <<< "${said}")"

log "Every applet of ours at once"
{
    cat "${LAYOUT}"
    for d in "${DISTRO_DIR}"/desktop/rootfs/usr/share/plasma/plasmoids/org.kinolune.*; do echo "panel.addWidget(\"${d##*/}\");"; done
} > "${T}/all.js"
for theme in dark light breeze; do
    run "all-${theme}" --theme "${theme}" --layout "${T}/all.js" "click 30,-36" "sleep 1" "shot menu"
done

log "A person who has a panel already"
printf 'var p = new Panel; p.location = "bottom"; p.height = 50; p.addWidget("org.kde.plasma.kickoff");\n' > "${T}/old.js"
run before --home "${T}/home" --layout "${T}/old.js" "script ${ORDER}" "sleep 2"
run after --home "${T}/home" "script ${ORDER}"
grep -qxF "applets: org.kde.panel 50 kickoff" <<< "${said}" || bad "the panel of a person was changed: $(grep applets <<< "${said}")"
"${ENGINE}" run --rm --entrypoint rm -v "${T}:/t" "${PANEL_IMAGE:-pa-test-panel:base}" -rf /t/home
[[ "${fail}" == 0 ]] && log "The panel is right"
exit "${fail}"
