#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# The panel of Desktop (DSN-078) in a running Plasma: every applet of ours loads, the order of the
# layout, the stock applets in place of ours, one row in the tray, the corners of the screen, the
# keyboard, the names for a screen reader, the panel of a person who already has one, Breeze.
# About two minutes, no VM. Needs the image of panel-shots.sh.  distro/desktop/tests/panel-test.sh
# Env: ENGINE, PANEL_IMAGE, OUT (a directory that keeps the pictures and logs).
set -euo pipefail
source "$(dirname "$0")/../../scripts/lib.sh"
SHOTS="${DISTRO_DIR}/desktop/tests/panel-shots.sh"
LAYOUT="${DISTRO_DIR}/desktop/rootfs/usr/share/plasma/look-and-feel/org.kinolune.onyx.desktop/contents/layouts/org.kde.plasma.desktop-layout.js"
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
    cp "${T}/order.js" "${OUT}/${name}/"
    said="$("${SHOTS}" --out "${OUT}/${name}" "$@" 2>&1)" || bad "${name}: the desktop did not do what was asked"
    printf '%s\n' "${said}" > "${OUT}/${name}.txt"
    ! grep -q 'org.kinolune\|org/kinolune' <<< "${said//applets:*/}" || bad "${name}: complaints about our files: $(grep kinolune <<< "${said//applets:*/}")"
}
cat > "${T}/order.js" <<'JS'
var names = { "org.kde.plasma.panelspacer": "|" };
print("applets: " + panels().map(p => p.height + " " + p.widgetIds.map(id => p.widgetById(id).type).map(t => names[t] || t.split(".").pop()).join(" ")).join("; ") + "\n");
JS

# What is finished stands in the panel, the rest is stock.
want="56"
for part in launcher:kickoff film: '|' tasks:icontasks '|' status:systemtray clock:digitalclock tvmode:; do
    if [[ "${part}" == '|' ]]; then want+=" |"; continue; fi
    if grep -q "^ *\"org.kinolune.${part%%:*}\"" "${LAYOUT}"; then want+=" ${part%%:*}"; elif [[ -n "${part#*:}" ]]; then want+=" ${part#*:}"; fi
done
log "A new person"
run new --lang ru "script /out/order.js" "names" "click -1,-1" "sleep 1" "click 1,-1" "sleep 1" "shot corner" "key Escape" \
    "key Meta+Alt+p" "key Tab Tab" "shot focus panel"
grep -qxF "applets: ${want}" <<< "${said}" || bad "the order is not '${want}': $(grep applets <<< "${said}")"
[[ "$(cat "${OUT}/new/session-select.log" 2>/dev/null)" == tv ]] || bad "a press in the lower right corner does not open TV mode"
grep -q 'button: Кинорежим | Закрыть рабочий стол' <<< "${said}" || bad "a screen reader has no Russian name for TV mode"

log "Without our applets"
run stock --lang en --without org.kinolune.tvmode,org.kinolune.launcher,org.kinolune.film,org.kinolune.tasks,org.kinolune.status,org.kinolune.clock \
    "script /out/order.js" "shot panel panel"
grep -qxF "applets: 56 kickoff | icontasks | systemtray digitalclock" <<< "${said}" || bad "no stock applets in place of ours: $(grep applets <<< "${said}")"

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
run before --home "${T}/home" --layout "${T}/old.js" "script /out/order.js" "sleep 2"
run after --home "${T}/home" "script /out/order.js"
grep -qxF "applets: 50 kickoff" <<< "${said}" || bad "the panel of a person was changed: $(grep applets <<< "${said}")"
"${ENGINE}" run --rm --entrypoint rm -v "${T}:/t" "${PANEL_IMAGE:-pa-test-panel:base}" -rf /t/home
[[ "${fail}" == 0 ]] && log "The panel is right"
exit "${fail}"
