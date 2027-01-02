#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Inside the container of tests/live-wallpaper-test.sh: first as root, then as the person.
set -uo pipefail
here=/desktop/tests/wallpaper
log=/tmp/work

if [[ "$(id -u)" == 0 ]]; then
    if [[ "${NATIVE:-yes}" == yes ]]; then
        { cmake -S /desktop/live-wallpaper -B /tmp/native -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/usr &&
            cmake --build /tmp/native && cmake --install /tmp/native; } > /tmp/native.log 2>&1 || { cat /tmp/native.log; exit 1; }
    fi
    rm -rf /usr/share/plasma/wallpapers/org.kinolune.livewallpaper /usr/share/kinolune-os/live-wallpaper
    cp -a --no-preserve=ownership /desktop/rootfs/usr/share/plasma/wallpapers/. /usr/share/plasma/wallpapers/
    cp -a --no-preserve=ownership /films /usr/share/kinolune-os/live-wallpaper
    if [[ "${SCENE:-}" =~ ^(faults|large)$ ]]; then # broken films, made of the first good one
        cd /usr/share/kinolune-os/live-wallpaper && good=$(ls | head -1)
        for name in nofile garbage empty cut nostill badbig; do mkdir "90-${name}"; cp "${good}"/* "90-${name}/"; done
        rm 90-nofile/*.mp4 90-nostill/still.webp
        head -c 300000 /dev/urandom | tee 90-garbage/1080.mp4 > 90-badbig/2160.mp4
        : > 90-empty/1080.mp4
        mkdir 90-nobig && cp "${good}/1080.mp4" "${good}/still.webp" 90-nobig/
        [[ -s "${good}/2160.mp4" ]] || cp "${good}/1080.mp4" "${good}/2160.mp4"
        truncate -s $(($(stat -c %s "${good}/1080.mp4") / 3)) 90-cut/1080.mp4
    fi
    [[ -z "${AV1:-}" ]] || sed -i 's/Machine.hardware?.av1/true/' /usr/share/plasma/wallpapers/org.kinolune.livewallpaper/contents/ui/Player.qml
    install -d -o viewer -m 0700 /run/user/1000
    install -d -m 1777 /tmp/.X11-unix /tmp/.ICE-unix
    install -d -o viewer "${log}"
    chmod 0666 /dev/udmabuf /dev/dri/renderD* 2> /dev/null # the nodes of this container
    dbus-uuidgen --ensure
    setpriv --reuid=1000 --regid=1000 --init-groups env HOME=/home/viewer USER=viewer LOGNAME=viewer \
        XDG_RUNTIME_DIR=/run/user/1000 bash "$0"
    code=$?
    chown -R "${OWNER}" /out
    exit ${code}
fi

cd "${HOME}" || exit 1
if [[ -z "${INSIDE:-}" ]]; then
    export LANG=ru_RU.UTF-8 INSIDE=1
    exec dbus-run-session -- bash "$0" 3>&2 2> ${log}/session.log
fi
export LP_NUM_THREADS=4 XDG_CURRENT_DESKTOP=KDE KDE_FULL_SESSION=true KDE_SESSION_VERSION=6 XDG_SESSION_TYPE=wayland XDG_MENU_PREFIX=plasma- \
    WAYLAND_DISPLAY=wayland-9 QT_QPA_PLATFORM=wayland KWIN_WAYLAND_NO_PERMISSION_CHECKS=1 KWIN_SCREENSHOT_NO_PERMISSION_CHECKS=1 \
    QT_FORCE_STDERR_LOGGING=1 QT_LOGGING_RULES="kinolune.livewallpaper.debug=true" QT_MESSAGE_PATTERN="%{time process} %{category}: %{message}"
mkdir -p "${HOME}/.config"
kwriteconfig6 --file kwalletrc --group Wallet --key Enabled false
python3 "${here}/services.py" > ${log}/services.log 2>&1 &
for _ in $(seq 50); do [[ -S ${log}/system-bus ]] && break; sleep 0.1; done
export DBUS_SYSTEM_BUS_ADDRESS=unix:path=${log}/system-bus
dbus-update-activation-environment --all > /dev/null 2>&1
kwin_wayland --virtual --width "${WIDTH:-1920}" --height "${HEIGHT:-1080}" --output-count "${SCREENS:-2}" --socket wayland-9 > ${log}/kwin.log 2>&1 &
for _ in $(seq 100); do [[ -S "${XDG_RUNTIME_DIR}/wayland-9" ]] && break; sleep 0.1; done
kbuildsycoca6 > /dev/null 2>&1
plasma-apply-lookandfeel -a org.kinolune.onyx.desktop > ${log}/look.log 2>&1
plasmashell --no-respawn > ${log}/plasma.log 2>&1 &
shell=$!
PLASMA=${shell} python3 -u "${here}/${SCENE:-check}.py" 2>&3
code=$?
[[ -s ${log}/shell ]] && shell=$(< ${log}/shell) # a scene may start Plasma again
kill -0 "${shell}" 2>/dev/null || { echo "plasmashell is gone"; code=1; }
cp ${log}/*.log /out/ 2>/dev/null
exit ${code}
