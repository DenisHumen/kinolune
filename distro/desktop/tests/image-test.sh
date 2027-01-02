#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# DIST-042: what a built Desktop image must have for real machines and people.
# A minute, no VM.  distro/desktop/tests/image-test.sh IMAGE
# Env: ENGINE (docker or podman).
set -euo pipefail
source "$(dirname "$0")/../../scripts/lib.sh"
"${ENGINE}" run --rm -i --network none "${1:?image required}" bash -s <<'CHECK' || die "image checks failed"
set -uo pipefail
fail=0
bad() { echo "FAIL: $*"; fail=1; }
fw() { [ -n "$(find /usr/lib/firmware -path "*$1*" -print -quit)" ] || bad "no firmware: $2"; }
fw iwlwifi- "Intel Wi-Fi"
fw iwlwifi-gl "Intel Wi-Fi 7"
fw intel/ibt- "Intel Bluetooth"
fw ath1 "Qualcomm Wi-Fi"
fw rtw8 "Realtek Wi-Fi"
fw mediatek "MediaTek Wi-Fi"
fw brcm "Broadcom Wi-Fi"
fw amdgpu "AMD graphics"
fw i915 "Intel graphics"
fw intel/sof "sound of Intel laptops"
for lang in en ru uk ja zh-cn zh-tw ko ar he th hi el; do
    [ -n "$(fc-list ":lang=${lang}" family)" ] || bad "no font for ${lang}"
done
[ "$(systemctl is-enabled flatpak-add-fedora-repos.service)" = masked ] || bad "the Fedora Flatpaks source is added at the first start"
[ -z "$(find /etc/flatpak/remotes.d /usr/share/flatpak/remotes.d -type f 2>/dev/null)" ] || bad "a preset Flatpak source"
for p in aplay amixer flock kdialog notify-send cec-ctl cage kwin_wayland startplasma-wayland; do
    command -v "$p" >/dev/null || bad "no program $p"
done
[ "$(systemctl is-enabled kinolune-start-sound.service)" = enabled ] || bad "the start sound is not enabled"
[ -s /usr/share/kinolune-os/start-sound.wav ] || bad "no start sound"
grep -q -- '-default-auto=download' /usr/lib/systemd/system/alpha-updated.service.d/10-desktop.conf || bad "updates install themselves"
grep -rqs 'lock_screen=false' /etc/xdg && bad "locking is off for everybody"

# The look (DSN-023): a new user gets ours, and everything it names is in the image.
lnf=/usr/share/plasma/look-and-feel
for id in onyx onyxlight; do
    d="${lnf}/org.kinolune.${id}.desktop/contents/defaults"
    value() { sed -n "/^\[$1\]/,/^\[/s/^$2=//p" "${d}" | head -1; }
    [ -s "${d}" ] || { bad "no global theme ${id}"; continue; }
    [ -s "/usr/share/color-schemes/$(value 'kdeglobals\]\[General' ColorScheme).colors" ] || bad "${id}: no colour scheme"
    [ -s "/usr/share/icons/$(value 'kdeglobals\]\[Icons' Theme)/index.theme" ] || bad "${id}: no icons"
    [ -s "/usr/share/plasma/desktoptheme/$(value 'plasmarc\]\[Theme' name)/metadata.json" ] || bad "${id}: no Plasma style"
    [ -d "/usr/share/icons/$(value 'kcminputrc\]\[Mouse' cursorTheme)/cursors" ] || bad "${id}: no cursors"
    [ -s "/usr/lib64/qt6/plugins/org.kde.kdecoration3/$(value 'kwinrc\]\[org.kde.kdecoration2' library).so" ] || bad "${id}: no window frame"
done
cmp -s "${lnf}"/org.kinolune.{onyx,onyxlight}.desktop/contents/layouts/org.kde.plasma.desktop-layout.js || bad "the panels of the two themes differ"
ldd /usr/lib64/qt6/plugins/org.kde.kdecoration3/org.kinolune.decoration.so | grep "not found" && bad "the window frame misses a library"
for id in org.kde.breeze org.kde.breezedark; do
    [ -d "${lnf}/${id}.desktop" ] || bad "no ${id}: nothing to go back to"
done
grep -q '^Icon=systemsettings$' /usr/share/applications/systemsettings.desktop || bad "System Settings has not our icon"
grep -rqs '^blurEnabled=' /etc/xdg/kwinrc && bad "blur is forced, also where there is no 3D"
# The login, lock and leave screens: the parts Plasma asks for are all in our module.
q=/usr/share/kinolune-os/qml/org/kde/breeze/components
stock=/usr/lib64/qt6/qml/org/kde/breeze/components
for f in "${stock}"/[A-Z]*.qml; do
    grep -q " $(basename "${f}")\$" "${q}/qmldir" || bad "our module has no $(basename "${f}"), Plasma has"
done
sed -n 's/.* \([A-Za-z]*\.qml\)$/\1/p' "${q}/qmldir" | while read -r f; do [ -s "${q}/${f}" ] || echo "${f}"; done | grep . && bad "qmldir names files that are not there"
look() { printf '[KDE]\nLookAndFeelPackage=%s\n' "$1" > /tmp/look/kdeglobals; env -u QML_IMPORT_PATH XDG_CONFIG_HOME=/tmp/look sh -c '. /etc/xdg/plasma-workspace/env/kinolune-look.sh; echo "${QML_IMPORT_PATH:-stock}"'; }
mkdir -p /tmp/look
[ "$(look org.kinolune.onyxlight.desktop)" = /usr/share/kinolune-os/qml ] || bad "our lock screen is not used with our theme"
[ "$(look org.kde.breeze.desktop)" = stock ] || bad "our lock screen stays after a change to Breeze"
# The services of the user keep the variable of the last session, TV mode in between or not.
again() { printf '[KDE]\nLookAndFeelPackage=%s\n' "$1" > /tmp/look/kdeglobals; QML_IMPORT_PATH="$2" XDG_CONFIG_HOME=/tmp/look sh -c '. /etc/xdg/plasma-workspace/env/kinolune-look.sh; env | sed -n s/^QML_IMPORT_PATH=//p'; }
ours=/usr/share/kinolune-os/qml
[ "$(again org.kde.breeze.desktop "${ours}"; echo .)" = "$(echo; echo .)" ] || bad "our lock screen outlives the change to Breeze"
[ "$(again org.kde.breeze.desktop "/a:${ours}:${ours}:/b")" = /a:/b ] || bad "the change to Breeze loses other QML paths"
[ "$(again org.kinolune.onyx.desktop "${ours}:/a")" = "${ours}:/a" ] || bad "our lock screen is named twice"
grep -q QML_IMPORT_PATH /usr/lib/systemd/user/plasma-login.service.d/10-kinolune-look.conf || bad "the login screen is the stock one"
for f in /etc/xdg/kscreenlockerrc /usr/lib/plasmalogin/plasmalogin.conf.d/20-kinolune.conf; do
    p="$(sed -n 's#^Image=file://##p' "${f}")"
    [ -s "${p}" ] || bad "${f}: no picture ${p}"
done

[ "${fail}" = 0 ] && echo "ok: firmware, fonts, app sources, updates, the look"
exit "${fail}"
CHECK
log "Desktop image OK"
