#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Inside the container of tests/panel-shots.sh: first as root, then as the person.
set -uo pipefail
here=/tree/distro/desktop/tests/panel

if [[ "$(id -u)" == 0 ]]; then
    # The look of this tree over the one of the image; what the tree no longer has goes away.
    share=/usr/share
    rm -rf ${share}/icons/kinolune* ${share}/plasma/desktoptheme/kinolune* ${share}/plasma/look-and-feel/org.kinolune.* \
        ${share}/plasma/plasmoids/org.kinolune.* /usr/lib64/qt6/qml/org/kinolune /usr/lib64/qt6/plugins/kwin/effects/plugins/kinolune_glass.so ${share}/kinolune-os/panel-views
    cp -a --no-preserve=ownership /tree/distro/desktop/rootfs/. /
    [[ ! -d /tree/distro/.work/panel/out/usr ]] || cp -a --no-preserve=ownership /tree/distro/.work/panel/out/. /
    cp --no-preserve=ownership /tree/distro/welcome/desktop/*.desktop ${share}/applications/
    rm -f ${share}/icons/*/icon-theme.cache
    for id in ${WITHOUT//,/ }; do
        case "${id}" in
            module) rm -rf /usr/lib64/qt6/qml/org/kinolune/glass ;;
            qml) rm -rf /usr/lib64/qt6/qml/org/kinolune ;;
            kicker) rm -rf /usr/lib64/qt6/qml/org/kde/plasma/private/kicker ;;
            glass) rm -f /usr/lib64/qt6/plugins/kwin/effects/plugins/kinolune_glass.so ;;
            qml:*) rm -rf "/usr/lib64/qt6/qml/${id#qml:}" ;;
            *) rm -rf "${share}/plasma/plasmoids/${id}" ;;
        esac
    done
    if [[ "${FILM}" == 1 ]]; then
        cp "${here}/film.qml" ${share}/plasma/plasmoids/org.kinolune.film/contents/ui/main.qml
        sed -i 's|// "org.kinolune.film"|"org.kinolune.film"|' ${share}/plasma/look-and-feel/org.kinolune.*/contents/layouts/*.js
    fi
    if [[ -f /layout.js ]]; then
        for f in "${share}"/plasma/look-and-feel/org.kinolune.*/contents/layouts/org.kde.plasma.desktop-layout.js; do cp /layout.js "$f"; done
    fi
    # TV mode would close this desktop: here it only writes down that it was asked.
    printf '#!/bin/sh\necho "$@" >> /out/session-select.log\n' > /usr/bin/kinolune-session-select
    # No systemd here. The server of home.py counts as the one of this computer.
    if [[ "${SERVICES}" == home ]]; then
        printf '#!/bin/sh\ncase "$*" in *kinolune-server.target*) exit 0 ;; esac\nexec /usr/bin/systemctl "$@"\n' > /usr/local/bin/systemctl
        chmod +x /usr/local/bin/systemctl
    fi
    install -d -o viewer -m 0700 /run/user/1000
    install -d -m 1777 /tmp/.X11-unix /tmp/.ICE-unix
    chown viewer /home/viewer
    chmod 0666 /dev/udmabuf # the node of this container
    dbus-uuidgen --ensure
    install -d -o viewer /tmp/work
    setpriv --reuid=1000 --regid=1000 --init-groups env HOME=/home/viewer USER=viewer LOGNAME=viewer \
        XDG_RUNTIME_DIR=/run/user/1000 bash "$0" "$@"
    code=$?
    chown -R "${OWNER}" /out
    exit ${code}
fi

cd "${HOME}" || exit 1
if [[ -z "${INSIDE:-}" ]]; then
    case "${LANGUAGE_OF}" in ru) LANG=ru_RU.UTF-8 ;; uk) LANG=uk_UA.UTF-8 ;; en) LANG=en_GB.UTF-8 ;; *) LANG="${LANGUAGE_OF}" ;; esac
    export LANG LC_ALL="${LANG}" LANGUAGE="${LANGUAGE_OF}" INSIDE=1 TZ=Europe/Kyiv
    exec dbus-run-session -- bash "$0" "$@" 3>&2 2> /tmp/work/session.log
fi

log=/tmp/work
export XDG_CURRENT_DESKTOP=KDE KDE_FULL_SESSION=true KDE_SESSION_VERSION=6 XDG_SESSION_TYPE=wayland XDG_MENU_PREFIX=plasma- \
    XDG_CONFIG_DIRS="${HOME}/.config/kdedefaults:/etc/xdg" WAYLAND_DISPLAY=wayland-9 QT_QPA_PLATFORM=wayland \
    QT_LINUX_ACCESSIBILITY_ALWAYS_ON=1 QT_ACCESSIBILITY=1 GSK_RENDERER=cairo LIBGL_ALWAYS_SOFTWARE=1 \
    KWIN_WAYLAND_NO_PERMISSION_CHECKS=1 KWIN_SCREENSHOT_NO_PERMISSION_CHECKS=1 QT_FORCE_STDERR_LOGGING=1
mkdir -p "${HOME}/.config"
case "${LOOK}" in dark) id=org.kinolune.onyx.desktop ;; light) id=org.kinolune.onyxlight.desktop ;; breeze) # a person who had our look and went back: our panel stays
    id=org.kinolune.onyx.desktop
    set -- "sh plasma-apply-lookandfeel -a org.kde.breeze.desktop" "sleep 3" "$@" ;;
esac
# KWin keeps blur off where there is no real 3D, as in this container: "on" asks for it.
kwriteconfig6 --file kwinrc --group Plugins --key blurEnabled "$([[ ${BLUR} == on ]] && echo true || echo false)"
# The same for our glass; it is a picture of it only, its speed here says little.
kwriteconfig6 --file kwinrc --group Plugins --key kinolune_glassEnabled "$([[ ${BLUR} == on ]] && echo true || echo false)"
kwriteconfig6 --file kinolunedesktoprc --group Panel --key glass "${GLASS}"
kwriteconfig6 --file kinolunedesktoprc --group Panel --key view "${VIEW}"
kwriteconfig6 --file kwalletrc --group Wallet --key Enabled false
kwriteconfig6 --file kwinrc --group Xwayland --key Scale 1

# What a container has not: sound without a card, and a network, a battery and Bluetooth of python-dbusmock.
if [[ "${SERVICES}" != off ]]; then
    python3 "${here}/services.py" > ${log}/services.log 2>&1 &
    for _ in $(seq 150); do [[ -e /tmp/work/services ]] && break; sleep 0.1; done
    export DBUS_SYSTEM_BUS_ADDRESS=unix:path=/tmp/work/system-bus
    (
        pipewire & sleep 0.5
        wireplumber & pipewire-pulse &
        for _ in $(seq 50); do
            pactl load-module module-null-sink sink_name=tv sink_properties=device.description=TV && pactl set-default-sink tv && break
            sleep 0.2
        done
        pactl set-sink-volume tv 65%
        wait
    ) > ${log}/sound.log 2>&1 &
fi

if [[ "${SERVICES}" == home ]]; then
    kwriteconfig6 --file kxkbrc --group Layout --key Use true
    kwriteconfig6 --file kxkbrc --group Layout --key LayoutList "$([[ ${LANGUAGE_OF} == uk ]] && echo ua,us || { [[ ${LANGUAGE_OF} == ru ]] && echo ru,us || echo us,ua; })"
    python3 "${here}/home.py" > ${log}/home.log 2>&1 &
fi

dbus-update-activation-environment --all >/dev/null 2>&1
kwin_wayland --virtual --width "${SIZE%x*}" --height "${SIZE#*x}" --no-lockscreen \
    --socket wayland-9 > ${log}/kwin.log 2>&1 &
for _ in $(seq 100); do [[ -S "${XDG_RUNTIME_DIR}/wayland-9" ]] && break; sleep 0.1; done
[[ -S "${XDG_RUNTIME_DIR}/wayland-9" ]] || { cat ${log}/kwin.log; echo "KWin does not start"; exit 1; } >&3
[[ "${SERVICES}" != home ]] || /usr/libexec/org_kde_powerdevil > ${log}/power.log 2>&1 &
# KWin chooses the scale of a new screen itself; the option --scale does not reach it.
[[ "${SCALE}" == 1 ]] || kscreen-doctor "output.1.scale.${SCALE}" > ${log}/screen.log 2>&1
/usr/libexec/at-spi-bus-launcher --launch-immediately > /dev/null 2>&1 &
[[ "${SERVICES}" == off ]] || for _ in $(seq 50); do [[ "$(pactl get-default-sink 2>/dev/null)" == tv ]] && break; sleep 0.1; done
# "--env OPENED=1": what is started only writes down its name, before Plasma reads the programs.
[[ "${OPENED:-}" != 1 ]] || bash "${here}/opened.sh"
kbuildsycoca6 > ${log}/sycoca.log 2>&1
# As at a login: the theme puts its colours, icons, style and frame.
plasma-apply-lookandfeel -a "${id}" > ${log}/look.log 2>&1
qdbus-qt6 org.kde.KWin /KWin reconfigure >/dev/null 2>&1
fake=()
[[ -z "${CLOCK}" ]] || fake=(env LD_PRELOAD=/usr/lib64/libfaketime.so.1 "FAKETIME=@${CLOCK}:00" FAKETIME_DONT_FAKE_MONOTONIC=1)
"${fake[@]}" plasmashell --no-respawn > ${log}/plasma.log 2>&1 &
shell=$!
python3 -u "${here}/steps.py" "$@" 2>&3
code=$?
kill -0 ${shell} 2>/dev/null || { echo "plasmashell is gone"; code=1; }
cp ${log}/*.log /out/ 2>/dev/null
# What our own files complain about; the rest is in plasma.log.
grep -E 'kinolune' ${log}/plasma.log | grep -iE 'error|warn|unable|cannot|undefined|not a type|qml' | sort -u | head -40
[[ "${KEEP}" != 1 ]] || { echo "running: ${HOSTNAME}"; sleep infinity; }
exit ${code}
