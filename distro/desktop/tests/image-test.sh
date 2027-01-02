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
grep -q -- '-default-auto=download' /usr/lib/systemd/system/alpha-updated.service.d/10-desktop.conf || bad "updates install themselves"
grep -rqs 'lock_screen=false' /etc/xdg && bad "locking is off for everybody"
[ "${fail}" = 0 ] && echo "ok: firmware, fonts, app sources, updates, the server is off"
exit "${fail}"
CHECK
log "Desktop image OK"
