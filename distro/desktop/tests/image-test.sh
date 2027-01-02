#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# DIST-042, DIST-060: what a built Desktop image must have for real machines and people:
# firmware, fonts, programs for everyday files, no dead entries in the menu, the choice
# "console or computer". A minute, no VM, no screen.  distro/desktop/tests/image-test.sh IMAGE
# Then the panel of this image in a running Plasma (DSN-078), two minutes more: needs the network for
# the packages of tests/panel/Containerfile and /dev/udmabuf of the computer; without it it is left out.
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
[ "$(find /etc/flatpak/remotes.d /usr/share/flatpak/remotes.d -type f 2>/dev/null)" = /usr/share/flatpak/remotes.d/flathub.flatpakrepo ] \
    || bad "the preset sources of programs are not Flathub alone"
for p in aplay amixer flock kdialog notify-send cec-ctl cage kwin_wayland startplasma-wayland; do
    command -v "$p" >/dev/null || bad "no program $p"
done
# BUG-932: without it the computer has no swap at all.
grep -qs '^\[zram0\]' /usr/lib/systemd/zram-generator.conf && [ -x /usr/lib/systemd/system-generators/zram-generator ] \
    || bad "no compressed memory for when memory runs out"
# BUG-935: without it the window for printing is in English.
for lang in ru uk; do
    [ -s "/usr/share/qt6/translations/qtbase_${lang}.qm" ] || bad "no texts of Qt in ${lang}"
done
# DIST-061: the welcome program starts, is in the menu and comes at the first login.
[ -n "$(kinolune-welcome --version)" ] || bad "the welcome program does not start"
ldd /usr/bin/kinolune-welcome | grep -q 'not found' && bad "the welcome program misses a library"
for f in /usr/share/applications /etc/xdg/autostart; do
    [ -s "$f/org.kinolune.welcome.desktop" ] || bad "no welcome program in $f"
done
[ -s /usr/share/plymouth/themes/kinolune/2x/moon-30.png ] || bad "no moon for the welcome program"

# DIST-062: the server is in the image, off and closed.
for p in /usr/bin/kinolune-server-setup /usr/libexec/kinolune/kinolune-server-switch /usr/libexec/alpha/alpha-media /usr/libexec/alpha/alpha-admin; do
    { [ -x "$p" ] && ! ldd "$p" | grep -q 'not found'; } || bad "no $p, or it misses a library"
done
for u in kinolune-server.target alpha-media.service alpha-admin.service alpha-admin-auth.socket smb.service nmb.service wsdd.service alpha-notify.service; do
    [ "$(systemctl is-enabled "$u" 2>/dev/null)" != enabled ] || bad "$u starts although the server is off"
done
for s in http https samba ws-discovery; do
    firewall-offline-cmd --query-service="$s" >/dev/null 2>&1 && bad "the firewall is open for $s"
done
# What the files shared with Server call is here too (shared-files.txt).
for p in $(cat /etc/samba/smb.conf.d/*.conf /usr/lib/systemd/system/*.service | grep -v '^ *#' | grep -oE '/usr/libexec/(alpha|kinolune)/[A-Za-z0-9._-]+' | sort -u); do
    [ -x "$p" ] || bad "$p is named by a file of the image and is not in it"
done
[ -n "$(find /usr/share/licenses/kinolune-server-setup -type f ! -name SPDX 2>/dev/null)" ] || bad "no licences of the server setup"
[ "$(systemctl is-enabled kinolune-start-sound.service)" = enabled ] || bad "the start sound is not enabled"
[ -s /usr/share/kinolune-os/start-sound.wav ] || bad "no start sound"
# --- everyday programs (DIST-060) -----------------------------------------------
apps=/usr/share/applications
key() { sed -n "s/^$2=//p" "$1" | head -1; }
# What opens what: only programs of the image, one line per type.
[ ! -e "${apps}/kde-mimeapps.list" ] || bad "the list of Plasma is back: it names programs that are not here"
n=0
while IFS='=' read -r type app; do
    case "${type}" in ''|'#'*|'['*) continue ;; esac
    n=$((n + 1))
    [ -f "${apps}/${app}" ] || { bad "${type} is opened by ${app}, which is not here"; continue; }
    command -v "$(key "${apps}/${app}" Exec | cut -d' ' -f1)" >/dev/null || bad "${app} starts nothing"
    case "${type}" in x-scheme-handler/*|inode/*) continue ;; esac
    [ -f "/usr/share/mime/${type}.xml" ] || bad "no such type of files: ${type}"
done < "${apps}/mimeapps.list"
[ "${n}" -gt 100 ] || bad "only ${n} types of files have a program"
twice="$(grep -v '^#' "${apps}/mimeapps.list" | cut -d= -f1 | sort | uniq -d)"
[ -z "${twice}" ] || bad "types named twice: ${twice}"
# Real files by their names and first bytes, asked in the way the desktop does.
T="$(mktemp -d)"
opens() { # opens FILE PROGRAM
    local type got
    type="$(gio info -a standard::content-type "$1" | sed -n 's/^ *standard::content-type: //p')"
    got="$(XDG_CURRENT_DESKTOP=KDE xdg-mime query default "${type}" 2>/dev/null)"
    [ "${got}" = "$2.desktop" ] || bad "${1##*/} (${type:-no type}) is opened by '${got}', not $2"
}
printf '\xff\xd8\xff\xe0\0\x10JFIF\0' > "$T/photo.jpg"
printf '\x89PNG\r\n\x1a\n' > "$T/picture.png"
printf '%%PDF-1.7\n' > "$T/paper.pdf"
echo text > "$T/note.txt"
echo '# text' > "$T/note.md"
echo '<!DOCTYPE html><p>' > "$T/page.html"
(cd "$T" && 7z a box.zip note.txt >/dev/null && tar -czf box.tar.gz note.txt && 7z a box.7z note.txt >/dev/null) || bad "no way to pack files"
printf '\x1a\x45\xdf\xa3\x42\x82\x88matroska' > "$T/film.mkv"
printf '\0\0\0\x18ftypmp42\0\0\0\0mp42isom' > "$T/film.mp4"
printf 'ID3\x04\0\0\0\0\0\0' > "$T/song.mp3"
printf 'fLaC' > "$T/song.flac"
opens "$T/photo.jpg" org.kde.gwenview
opens "$T/picture.png" org.kde.gwenview
opens "$T/paper.pdf" org.kde.okular
opens "$T/note.txt" org.kde.kwrite
opens "$T/note.md" org.kde.kwrite
opens "$T/page.html" org.mozilla.firefox
for f in box.zip box.tar.gz box.7z; do opens "$T/$f" org.kde.ark; done
for f in film.mkv film.mp4 song.mp3 song.flac; do opens "$T/$f" app.kinolune; done
opens "$T" org.kde.dolphin
# The menu: each entry starts a program that is here and has a picture.
shown=""
for f in "${apps}"/*.desktop /usr/share/plasma/systemsettings/externalmodules/*.desktop; do
    grep -qE '^(NoDisplay|Hidden)=true' "$f" && continue
    grep -qE '^NotShowIn=.*KDE' "$f" && continue
    only="$(key "$f" OnlyShowIn)"
    case ";${only}" in ';'|*';KDE;'*|*';KDE') ;; *) continue ;; esac
    name="${f##*/}"
    shown="${shown} ${name%.desktop}"
    command -v "$(key "$f" Exec | cut -d' ' -f1)" >/dev/null || bad "dead entry in the menu: ${name}"
    icon="$(key "$f" Icon)"
    [ -n "$(find /usr/share/icons/breeze-dark /usr/share/icons/breeze /usr/share/icons/hicolor /usr/share/pixmaps \
        \( -name "${icon}.svg" -o -name "${icon}.png" \) -print -quit)" ] || bad "no picture ${icon} of ${name}"
done
echo "menu:${shown}"
# DSN-078: programs are told apart by their pictures, so no two of them have the same one. An entry
# of System Settings that starts the same program may.
twins="$(for f in "${apps}"/*.desktop /usr/share/plasma/systemsettings/externalmodules/*.desktop; do
    grep -qE '^(NoDisplay|Hidden)=true' "$f" || echo "$(key "$f" Icon) $(key "$f" Exec | cut -d' ' -f1 | xargs -r basename)"
done | sort -u | cut -d' ' -f1 | uniq -d)"
[ -z "${twins}" ] || bad "two programs have the same picture: ${twins}"
[ "$(key /etc/xdg/autostart/org.kinolune.welcome.desktop Icon)" = "$(key "${apps}/org.kinolune.welcome.desktop" Icon)" ] \
    || bad "the welcome program has another picture at the first login"
# The panel and the desktop name programs that exist.
layout=/usr/share/plasma/look-and-feel/org.kinolune.onyx.desktop/contents/layouts/org.kde.plasma.desktop-layout.js
for a in $(grep -o 'applications:[^"]*' "${layout}" | cut -d: -f2) \
        $(cat /usr/share/kinolune-os/desktop-icons.d/* | grep -v '^#') \
        $(sed -n 's|.*<default>\(app.kinolune.desktop,.*\)</default>.*|\1|p' /usr/share/plasma/plasmoids/org.kinolune.launcher/contents/config/main.xml | tr , ' '); do
    [ -f "${apps}/${a}" ] || bad "${a} on the panel, in the menu or on the desktop is not here"
done
# The applets of the panel (DSN-078): every one that the layout may take is here, ours and stock.
# Whether they load is asked by tests/panel-test.sh, there is no session bus here.
grep -q '^panel.height = 56;' "${layout}" || bad "the panel has another height: the plate, the cells and the tray are made for 56"
for a in $(grep -v '^ *//' "${layout}" | grep -oE '"org\.(kde\.plasma|kinolune)\.[a-z]+"' | tr -d '"' | sort -u); do
    [ -e "/usr/lib64/qt6/plugins/plasma/applets/${a}.so" ] || [ -s "/usr/share/plasma/plasmoids/${a}/metadata.json" ] \
        || bad "the panel wants ${a}, which is not here"
done
parts=/usr/lib64/qt6/qml/org/kinolune/panel
sed -n 's/.* \([A-Za-z]*\.qml\)$/\1/p' "${parts}/qmldir" | while read -r f; do [ -s "${parts}/${f}" ] || echo "${f}"; done | grep . \
    && bad "parts of the panel are missing"
for d in /usr/share/plasma/plasmoids/org.kinolune.*; do
    a="${d##*/}"
    python3 -c 'import json, sys; m = json.load(open(sys.argv[1]))["KPlugin"]; sys.exit(m["Id"] != sys.argv[2] or not all(m.get(f"{k}[{l}]") for k in ("Name", "Description") for l in ("ru", "uk")))' \
        "${d}/metadata.json" "${a}" || bad "${a}: another name in metadata.json, or no Russian or Ukrainian text"
done
for u in cups.socket cups.path ModemManager.service power-profiles-daemon.service switcheroo-control.service \
        thermald.service systemd-oomd.service fwupd-refresh.timer kinolune-app-source.service; do
    [ "$(systemctl is-enabled "$u" 2>&1)" = enabled ] || bad "$u is not enabled"
done
for u in xdg-user-dirs.service kinolune-desktop-icons.service; do
    [ "$(systemctl --global is-enabled "$u" 2>&1)" = enabled ] || bad "$u is not enabled"
done
[ "$(systemctl is-enabled cups.service)" = disabled ] || bad "the print server runs without a printer"
for p in firefox gwenview okular kwrite kcalc ark unar 7z skanpage partitionmanager plasma-camera plasma-discover \
        lpstat fwupdmgr toolbox podman mkfs.exfat mkfs.vfat mkntfs smartctl kinolune-start-mode; do
    command -v "$p" >/dev/null || bad "no program $p"
done
grep -rqi 'start\.fedoraproject' /etc/firefox && bad "the start page of the browser is of Fedora"
grep -q 'about:home' /etc/firefox/defaults/pref/kinolune.js || bad "the start page of the browser is not set"
# A computer that gets a program with an update has no folder of it in /var yet.
for d in /var/spool/cups /var/lib/fprint /var/lib/openvpn /var/lib/power-profiles-daemon; do
    grep -qs "^d ${d} " /usr/lib/tmpfiles.d/*.conf || bad "${d} is missing after an update"
done
# Our icons, for a person with a Russian desktop: once, and a removed one stays away.
export HOME="$T/home" XDG_CONFIG_HOME="$T/home/.config" XDG_STATE_HOME="$T/home/.state"
mkdir -p "${XDG_CONFIG_HOME}"
LC_ALL=ru_RU.UTF-8 xdg-user-dirs-update
desk="$(xdg-user-dir DESKTOP)"
[ "${desk}" = "$T/home/Рабочий стол" ] || bad "the folders of a person are not in Russian: ${desk}"
/usr/libexec/kinolune/kinolune-desktop-icons
icon="${desk}/org.kinolune.tv-mode.desktop"
{ [ -x "${icon}" ] && cmp -s "${icon}" "${apps}/org.kinolune.tv-mode.desktop"; } || bad "no icon of TV mode on the desktop"
rm -f "${icon}"
/usr/libexec/kinolune/kinolune-desktop-icons
[ ! -e "${icon}" ] || bad "a removed icon came back"
# "Console or computer", with a person who answers at once.
mkdir -p "$T/bin" "$T/run"
cat > "$T/bin/kdialog" <<'STUB'
#!/bin/bash
echo "$*" >> "$T/asked"
case "$*" in *--yesnocancel*) exit "${ANSWER}" ;; *) exit 1 ;; esac
STUB
chmod +x "$T/bin/kdialog"
mode() { T="$T" ANSWER="$1" PATH="$T/bin:$PATH" XDG_RUNTIME_DIR="$T/run" LC_ALL=ru_RU.UTF-8 kinolune-start-mode; }
boots() { [ "$(XDG_RUNTIME_DIR="$T/run" kinolune-start-mode --status)" = "$1" ] || bad "$2"; }
boots tv "a new computer is not a console"
mode 1 && boots desktop "the choice of a computer is not kept"
mode 2 && boots desktop "Cancel changed the choice"
mode 0 && boots tv "the choice of a console is not kept"
grep -q 'Для чего этот компьютер' "$T/asked" || bad "the question is not in Russian"
# The source of programs is Flathub (README, "Программы").
mkdir -p /var/lib/flatpak
$(sed -n 's/^ExecStart=//p' /usr/lib/systemd/system/kinolune-app-source.service) | grep -q '^flathub' \
    || bad "Flathub is not connected"
rm -rf "$T"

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
# DSN-079: the C++ parts of the panel, built against the KWin and Qt of this very image.
for so in /usr/lib64/qt6/qml/org/kinolune/glass/libkinolune_panel_module.so \
        /usr/lib64/qt6/qml/org/kinolune/programs/libkinolune_programs_module.so /usr/lib64/qt6/plugins/kwin/effects/plugins/kinolune_glass.so; do
    { [ -s "${so}" ] && ! ldd "${so}" | grep -q "not found"; } || bad "no ${so}, or it misses a library"
done
kwin="$(rpm -q --qf '%{VERSION}' kwin)"
grep -qaF "org.kde.kwin.EffectPluginFactory${kwin}" /usr/lib64/qt6/plugins/kwin/effects/plugins/kinolune_glass.so || bad "our glass was not built for KWin ${kwin}"
for v in panel islands; do
    for f in View.qml metadata.json; do [ -s "/usr/share/kinolune-os/panel-views/${v}/${f}" ] || bad "no ${f} of the view ${v}"; done
done
# The list of programs, made in TV mode and used on the desktop, has to be the one of Plasma.
grep -qx 'XDG_MENU_PREFIX=plasma-' /usr/lib/environment.d/50-kinolune-menu.conf || bad "TV mode makes the menu of another desktop"
XDG_MENU_PREFIX=plasma- HOME=/tmp kbuildsycoca6 --menutest 2>/dev/null > /tmp/menutest
[ -s /usr/lib64/qt6/plugins/plasma/kcms/systemsettings/kcm_kinolune_look.so ] || bad "no page Kinolune Look in System Settings"
for a in systemsettings org.kinolune.server-setup; do grep -q "${a}.desktop" /tmp/menutest || bad "${a} is not in the menu of programs"; done
# DSN-078: how many people watch; no server runs here, so it has nothing to say.
[ -x /usr/libexec/kinolune/kinolune-server-watching ] && command -v curl > /dev/null || bad "the panel cannot ask the server of this computer"
[ -z "$(/usr/libexec/kinolune/kinolune-server-watching 2>/dev/null)" ] || bad "the panel sees people watching from a server that is off"
[ -x /usr/libexec/kinolune/kinolune-panel-guard ] || bad "no guard of the panel"
[ -s /usr/share/plasma/plasmoids/org.kinolune.panel/contents/ui/main.qml ] || bad "no panel of ours"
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


[ "${fail}" = 0 ] && echo "ok: firmware, fonts, programs, menu, app sources, updates, the look, the server is off"
exit "${fail}"
CHECK

panel() { # panel NAME OPTIONS... : what the desktop of this image says about its panel
    local name="$1"
    shift
    said="$("${DISTRO_DIR}/desktop/tests/panel-shots.sh" --as-built --out "${T}/${name}" --services off --lang en "$@" \
        "sh cp /tree/distro/desktop/tests/panel/order.js /tmp/work/" "script /tmp/work/order.js" "names" \
        "sh kreadconfig6 --file kdeglobals --group KDE --key LookAndFeelPackage" 2>&1)" || { echo "${said}"; die "${name}: Plasma does not do what it is asked"; }
    ! grep -v '^applets:' <<< "${said}" | grep 'org.kinolune\.[a-z]*\|org/kinolune' | grep -iE 'error|warn|unable|cannot|undefined|not a type' \
        || die "${name}: our blocks complain"
}
order() { grep -qxF "applets: $1" <<< "${said}" || die "$2: $(grep '^applets:' <<< "${said}"), not '$1'"; }
if [[ ! -e /dev/udmabuf ]]; then
    log "No /dev/udmabuf here (modprobe udmabuf): the panel was NOT looked at in a running Plasma"
else
    T="$(mktemp -d)"
    export PANEL_IMAGE="localhost/pa-test-panel-built:$$"
    trap 'rm -rf "${T}"; "${ENGINE}" rmi -f "${PANEL_IMAGE}" >/dev/null 2>&1' EXIT
    "${ENGINE}" build -q -t "${PANEL_IMAGE}" --target shots --build-arg "DESKTOP=$1" - < "${DISTRO_DIR}/desktop/tests/panel/Containerfile" >/dev/null
    ours="org.kinolune.panel 56 launcher film | tasks | status systemtray clock tvmode"
    log "The panel of a new person"
    panel new
    order "${ours}" "the panel of a new person"
    for name in 'Menu |' 'Add films |' 'Kinolune |' 'State |' '[0-9:]*, ' 'TV mode |'; do
        grep -q "button: ${name}" <<< "${said}" || die "a block did not load: ${name}"
    done
    # The tray of Plasma stays behind our block, unseen; nothing else of the stock panel is left.
    ! grep -E 'button: (Application Launcher|Show hidden icons|Notifications|Digital Clock)' <<< "${said}" || die "a part of the stock panel stands in ours"
    log "The way back to Breeze"
    panel breeze --theme breeze
    order "${ours}" "the panel after the change to Breeze"
    grep -qx org.kde.breeze.desktop <<< "${said}" || die "the look does not go back to Breeze"
    log "The stock panel where ours is broken"
    panel stock --without org.kinolune.panel,org.kinolune.launcher,org.kinolune.film,org.kinolune.tasks,org.kinolune.status,org.kinolune.clock,org.kinolune.tvmode
    order "org.kde.panel 56 kickoff | icontasks | systemtray digitalclock" "the spare panel"
fi
log "Desktop image OK"
