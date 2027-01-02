#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# DIST-003: Kinolune OS branding of a built image.
#   distro/tests/branding.sh IMAGE [CAPTURE_DIR]
#
# 1. the brand copies in distro/rootfs match design/brand (sync-assets.sh --check);
# 2. inside IMAGE: os-release fields, no "fedora" (case-insensitive) in the branding places
#    except the attribution "based on Fedora Linux" and technical identifiers (ID_LIKE),
#    no fedora-logos, our icon, dnf still sees the Fedora release, and `fastfetch --pipe`
#    (as root and as an unprivileged user) prints "Kinolune OS" and our logo.
# 3. LEGAL-010: every package comes from Fedora or from us, none that we may not pass on.
# With CAPTURE_DIR the plain and the coloured fastfetch output (machine-neutral modules
# only) are saved there.
# The edition is read from the image: Server (nas) also has the address of the control panel
# and Samba; Desktop (DIST-042) also has Plasma without the Fedora theme and wallpaper.
# Needs: ENGINE (docker or podman), python3.
set -euo pipefail
source "$(dirname "$0")/../scripts/lib.sh"

IMAGE="${1:?OS image required, e.g. localhost/alpha-os:dev}"
CAPTURE="${2:-}"

log "Brand assets in distro/rootfs are in sync with design/brand"
"${DISTRO_DIR}/branding/sync-assets.sh" --check

log "Branding checks inside ${IMAGE}"
out="$("${ENGINE}" run --rm -i --network none --hostname kinolune "${IMAGE}" bash -s <<'CHECK'
set -uo pipefail
fail=0
bad() { echo "FAIL: $*"; fail=1; }
ok() { echo "ok: $*"; }

# --- os-release ---------------------------------------------------------------
[ "$(readlink -f /etc/os-release)" = /usr/lib/os-release ] || bad "/etc/os-release is not the image file"
. /usr/lib/os-release
[ "${NAME:-}" = "Kinolune OS" ] && ok "NAME=${NAME}" || bad "NAME='${NAME:-}'"
[ "${ID:-}" = kinolune-os ] && ok "ID=${ID}" || bad "ID='${ID:-}'"
case " ${ID_LIKE:-} " in *" fedora "*) ok "ID_LIKE=${ID_LIKE}" ;; *) bad "ID_LIKE='${ID_LIKE:-}' lacks fedora" ;; esac
case "${VERSION_ID:-}" in ''|*[!0-9]*) bad "VERSION_ID='${VERSION_ID:-}' is not the Fedora release" ;; *) ok "VERSION_ID=${VERSION_ID}" ;; esac
case "${PRETTY_NAME:-}" in "Kinolune OS "?*) ok "PRETTY_NAME=${PRETTY_NAME}" ;; *) bad "PRETTY_NAME='${PRETTY_NAME:-}'" ;; esac
# <version>+<build>, or one word for both (BUG-428).
full="$(sed -n 's/^ALPHA_OS_VERSION=//p' /usr/share/alpha/version)"
[ -n "${VERSION:-}" ] && [ "${VERSION}" = "${full%%+*}" ] && ok "VERSION=${VERSION}" || bad "VERSION='${VERSION:-}' is not the version of '${full}'"
[ "${IMAGE_VERSION:-}" = "${full#*+}" ] && ok "IMAGE_VERSION=${IMAGE_VERSION}" || bad "IMAGE_VERSION='${IMAGE_VERSION:-}' is not the build of '${full}'"
[ "${PRETTY_NAME:-}" = "Kinolune OS ${full}" ] || bad "PRETTY_NAME='${PRETTY_NAME:-}' lacks '${full}': the boot menu cannot tell two builds apart"
[ "$(cat /usr/lib/bootc/kargs.d/30-kinolune-build.toml 2>&1)" = "kargs = [\"kinolune.build=${full}\"]" ] \
    && ok "the build is a kernel argument" || bad "no kinolune.build=${full} in kargs.d: the boot menu keeps old names"
case "${VARIANT_ID:-}" in nas|desktop) ok "edition ${VARIANT_ID}" ;; *) bad "VARIANT_ID='${VARIANT_ID:-}'" ;; esac
[ "${LOGO:-}" = kinolune-logo-icon ] || bad "LOGO='${LOGO:-}'"
# Two editions in one home must not fight for kinolune.local.
case "${VARIANT_ID:-}" in desktop) host=kinolune-tv ;; *) host=kinolune ;; esac
[ "${DEFAULT_HOSTNAME:-}" = "${host}" ] || bad "DEFAULT_HOSTNAME='${DEFAULT_HOSTNAME:-}'"
[ -n "${ANSI_COLOR:-}" ] || bad "ANSI_COLOR is empty"
for v in HOME_URL SUPPORT_URL BUG_REPORT_URL DOCUMENTATION_URL; do
    case "${!v:-}" in https://github.com/DenisHumen/kinolune*) ;; *) bad "${v}='${!v:-}'" ;; esac
done

# --- no Fedora brand in the branding places -----------------------------------
# Allowed: the attribution and technical identifiers.
allow='based on Fedora Linux|^[0-9]+:ID_LIKE=|/EFI/fedora|\bfedora-release\b'
places="/usr/lib/os-release /etc/system-release /usr/lib/kinolune-release
/etc/issue /etc/issue.net /usr/lib/issue /usr/lib/issue.net /etc/motd /etc/hostname
/etc/default/grub /etc/plymouth/plymouthd.conf /etc/xdg/fastfetch/config.jsonc
/etc/fastfetch/config.jsonc /usr/share/kinolune-os/fastfetch-logo.txt"
for d in /etc/issue.d /etc/motd.d /usr/lib/motd.d /run/motd.d /usr/lib/bootupd/grub2-static \
        /usr/share/plymouth/themes/default.plymouth; do
    [ -e "$d" ] && places="${places} $(find -L "$d" -type f 2>/dev/null | tr '\n' ' ')"
done
checked=0
for f in ${places}; do
    [ -f "$f" ] || continue
    checked=$((checked + 1))
    hits="$(grep -i -n fedora "$f" | grep -v -i -E "${allow}")"
    [ -z "${hits}" ] || bad "Fedora brand in ${f}: ${hits}"
done
ok "${checked} branding files checked for the Fedora brand"
grep -q -i "based on Fedora Linux" /usr/lib/motd.d/10-kinolune-os || bad "motd lacks the attribution"
case "$(cat /etc/system-release)" in "Kinolune OS release "*) ok "system-release: $(cat /etc/system-release)" ;; *) bad "system-release: $(cat /etc/system-release)" ;; esac
# --- what may be in an image at all (LEGAL-010, docs/legal/distro.md) ----------
# Built by Fedora (not RPM Fusion or anyone else) or by us, with a licence, no NVIDIA driver.
others="$(rpm -qa --qf '%{VENDOR}\t%{NAME}\n' | grep -v -E '^Fedora Project\s|\s(gpg-pubkey|kinolune[a-z-]*)$')"
[ -z "${others}" ] && ok "every package is Fedora's or ours" || bad "packages of others, see docs/legal/distro.md: ${others}"
nolicence="$(rpm -qa --qf '%{NAME}\t%{LICENSE}\n' | grep -E '\s(\(none\))?$' | grep -v ^gpg-pubkey)"
[ -z "${nolicence}" ] || bad "packages without a licence: ${nolicence}"
closed="$(rpm -qa --qf '%{NAME}\n' | grep -i -E 'nvidia|cuda|openh264|freeworld|rpmfusion' | grep -v -x -e nvidia-gpu-firmware -e noopenh264)"
[ -z "${closed}" ] && ok "no NVIDIA driver, OpenH264 or RPM Fusion" || bad "not allowed in an image: ${closed}"
grep -q "https://fedoraproject.org/" /usr/share/kinolune-os/sources/README.md || bad "README of the sources lacks the notice about Fedora"

# Tools that probe the family by file keep working.
[ -e /etc/fedora-release ] && [ -e /etc/redhat-release ] || bad "fedora-release/redhat-release links are gone"

# --- the admin UI, not Cockpit, at the console and after login (BUG-034) -------
# tmpfiles runs at boot; here it is run by hand for the motd and issue paths.
systemd-tmpfiles --create --prefix=/run/motd.d --prefix=/etc/motd.d --prefix=/etc/issue.d \
    >/dev/null 2>&1 || true
banners="/etc/issue /usr/lib/issue /etc/motd"
for d in /etc/issue.d /etc/motd.d /usr/lib/motd.d /run/motd.d; do
    [ -e "$d" ] && banners="${banners} $(find -L "$d" -type f 2>/dev/null | tr '\n' ' ')"
done
for f in ${banners}; do
    [ -f "$f" ] || continue
    grep -q -i cockpit "$f" && bad "Cockpit banner in ${f}: $(grep -i cockpit "$f" | head -1)"
done
[ -e /etc/motd.d/cockpit ] || [ -e /etc/issue.d/cockpit.issue ] && bad "Cockpit banner links are back"
if [ "${VARIANT_ID:-}" = nas ]; then
grep -q -F 'Control panel: https://\n.local' /usr/lib/issue && ok "issue shows the panel address" \
    || bad "issue lacks the panel address"
grep -q -x '  Control panel: https://kinolune.local' /run/motd.d/20-kinolune-panel 2>/dev/null \
    && ok "motd shows the panel address" || bad "motd lacks https://kinolune.local: $(cat /run/motd.d/20-kinolune-panel 2>&1)"
# The network sees Kinolune OS, not an old name (testparm expands nothing in %h).
srv="$(testparm -s --parameter-name='server string' 2>/dev/null)"
case "${srv}" in "Kinolune OS"*) ok "Samba server string: ${srv}" ;; *) bad "Samba server string '${srv}'" ;; esac
elif grep -q -i 'control panel' /usr/lib/issue /run/motd.d/* 2>/dev/null; then
    bad "Desktop has no control panel, but the console names one"
fi

# --- Plasma without the Fedora brand (DIST-042) --------------------------------
if [ "${VARIANT_ID:-}" = desktop ]; then
    for p in kde-settings kde-settings-plasma plasma-lookandfeel-fedora plasma-setup; do
        name="$(rpm -q --whatprovides --qf '%{name}\n' "$p" 2>/dev/null)" || continue
        case "${name}" in kinolune-desktop-settings) ;; *) bad "${name} brings the Fedora look (${p})" ;; esac
    done
    for d in /usr/share/wallpapers /usr/share/backgrounds /usr/share/plasma/look-and-feel \
            /usr/share/color-schemes /usr/share/plasma/desktoptheme /usr/share/pixmaps /usr/share/icons; do
        [ -d "$d" ] || continue
        hits="$(find "$d" -iname '*fedora*' | head -5)"
        [ -z "${hits}" ] || bad "Fedora files: ${hits}"
    done
    grep -q '^LookAndFeelPackage=org.kinolune.onyx.desktop$' /etc/xdg/kdeglobals || bad "the default look is not ours"
    [ -s /usr/share/wallpapers/Kinolune/contents/images_dark/3840x2160.svg ] || bad "no wallpaper of ours"
    [ "$(ls /usr/share/wayland-sessions)" = kinolune.desktop ] || bad "sessions: $(ls /usr/share/wayland-sessions)"
    [ "$(systemctl is-enabled flatpak-add-fedora-repos.service 2>/dev/null)" = masked ] || bad "Discover gets the Fedora Flatpaks source"
    [ -x /opt/kinolune/kinolune ] || bad "the app is not in the image"
    ok "Plasma has our look, one session, the app $(rpm -q --qf '%{version}' kinolune)"
fi

# --- no counting, sources of the programs, firmware ----------------------------
# BUG-389: nothing tells Fedora that this machine exists.
for u in rpm-ostree-countme.timer rpm-ostree-countme.service; do
    [ "$(systemctl is-enabled "$u" 2>/dev/null)" = masked ] || bad "$u is not masked: installations are counted"
done
hits="$(grep -l '^countme[[:space:]]*=[[:space:]]*1' /etc/yum.repos.d/*.repo /usr/share/dnf5/repos.d/*.repo 2>/dev/null)"
[ -z "${hits}" ] && ok "no counting of installations" || bad "countme=1 in ${hits}"
# BUG-388: what the image is made of and where its source code is.
src=/usr/share/kinolune-os/sources
[ -s "$src/README.md" ] || bad "no notice about the source code"
missing="$(rpm -qa --qf '%{SOURCERPM}\t%{NAME}\n' | grep -v '^(none)' | while IFS="$(printf '\t')" read -r s p; do
    grep -q -F "$(printf '%s\t%s\t' "$s" "$p")" "$src/packages.tsv" 2>/dev/null || echo "$p"; done | head -5)"
[ -z "${missing}" ] && ok "$(($(wc -l < "$src/packages.tsv") - 1)) packages in the list of sources" \
    || bad "not in the list of sources: ${missing}"
# BUG-311: Intel Wi-Fi; the base has the firmware of the other makers only.
for f in iwlwifi-9000 iwlwifi-ty iwlwifi-so iwlwifi-bz; do
    [ -n "$(find /usr/lib/firmware -name "${f}*" -print -quit)" ] || bad "no firmware ${f}* for Intel Wi-Fi"
done

# --- updates and recovery: what the build has to leave in the image -----------
# BUG-310: this automount of systemd can lose an update at shutdown.
[ "$(systemctl is-enabled boot.automount 2>/dev/null)" = masked ] && ok "no automount over /boot" \
    || bad "boot.automount is not masked: an update can get lost at shutdown"
# BUG-381: root is locked, so an administrator signs in to the recovery mode.
case "$(getent shadow root | cut -d: -f2)" in [\!*]*) ;; *) bad "root is not locked in the image" ;; esac
[ -x /usr/libexec/alpha/alpha-rescue-login ] || bad "no alpha-rescue-login"
# A part of the system that did not start shows the recovery screen first (DIST-039), the
# sign-in is behind it.
for m in "rescue alpha-rescue-login" "emergency kinolune-recovery"; do
    grep -qx "ExecStart=-/usr/libexec/alpha/${m#* } ${m%% *}" "/usr/lib/systemd/system/${m%% *}.service.d/50-kinolune.conf" \
        && ok "${m%% *}: an administrator signs in" || bad "nobody can sign in to the ${m%% *} mode"
done
grep -q "exec /usr/libexec/alpha/alpha-rescue-login emergency" /usr/libexec/alpha/kinolune-recovery \
    || bad "no way from the recovery screen to the sign-in"
semodule -l | grep -qx kinolune-rescue && ok "SELinux rules for the recovery login" || bad "no SELinux module kinolune-rescue: the recovery login gets no shell"
[ -n "$(find /usr/lib/kbd/consolefonts -name 'ter-v16n*' -print -quit)" ] || bad "no Cyrillic font for the recovery mode"
for f in kinolune-language kinolune-font; do # BUG-963, BUG-964
    [ -x "/usr/libexec/alpha/${f}" ] || bad "no ${f}: the screen is in English and without Cyrillic letters"
done
if [ "${VARIANT_ID:-}" = nas ]; then
    # BUG-382: chpasswd of the admin helper runs in the domain made for it.
    semodule -l | grep -qx kinolune-passwd && ok "SELinux rule for chpasswd" || bad "no SELinux module kinolune-passwd"
fi

# --- logos --------------------------------------------------------------------
if rpm -q fedora-logos >/dev/null 2>&1; then bad "fedora-logos is installed"; else ok "no fedora-logos"; fi
for f in /usr/share/icons/hicolor/scalable/apps/kinolune-logo-icon.svg \
        /usr/share/icons/hicolor/256x256/apps/kinolune-logo-icon.png; do
    [ -s "$f" ] || bad "missing ${f}"
done
if rpm -q plymouth >/dev/null 2>&1; then
    theme="$(plymouth-set-default-theme 2>/dev/null)"
    case "${theme}" in *fedora*|*Fedora*) bad "plymouth theme ${theme}" ;; esac
fi

# --- dnf / rpm still see the Fedora release -----------------------------------
rel="$(rpm -E %fedora)"
[ "${rel}" = "${VERSION_ID:-}" ] && ok "rpm %fedora=${rel}" || bad "rpm %fedora='${rel}' VERSION_ID='${VERSION_ID:-}'"
dnfrel="$(dnf --dump-variables 2>/dev/null | sed -n 's/^releasever = //p')"
[ "${dnfrel}" = "${VERSION_ID:-}" ] && ok "dnf releasever=${dnfrel}" || bad "dnf releasever='${dnfrel}'"

# --- fastfetch ----------------------------------------------------------------
logo_line="$(sed -n '3p' /usr/share/kinolune-os/fastfetch-logo.txt | sed 's/\$[0-9]//g; s/ *$//')"
check_ff() { # check_ff WHO OUTPUT
    printf '%s\n' "$2" | grep -q "OS: Kinolune OS " || bad "fastfetch ($1) does not show 'OS: Kinolune OS'"
    printf '%s\n' "$2" | grep -q -F "${logo_line}" || bad "fastfetch ($1) does not show the Kinolune logo"
    printf '%s\n' "$2" | grep -q -i fedora && bad "fastfetch ($1) mentions Fedora"
    return 0
}
ff_root="$(HOME=/root fastfetch --pipe 2>&1)"
check_ff root "${ff_root}"
ff_user="$(cd /tmp && runuser -u nobody -- env HOME=/tmp/ffhome fastfetch --pipe 2>&1)"
check_ff nobody "${ff_user}"
[ "${fail}" = 0 ] && ok "fastfetch shows Kinolune OS and the logo"
# Captures for docs: only modules that do not describe the machine running the test.
cap="Title:Separator:OS:Packages:Shell:Locale:Break:Colors"
echo "----- fastfetch --pipe -----"
HOME=/root fastfetch --pipe -s "${cap}" 2>&1
echo "----- fastfetch (colour) -----"
HOME=/root fastfetch --pipe false -s "${cap}" 2>&1
echo "----- end -----"
exit "${fail}"
CHECK
)" && rc=0 || rc=$?

printf '%s\n' "${out}" | sed '/^----- fastfetch (colour) -----$/,/^----- end -----$/d'
if [[ -n "${CAPTURE}" ]]; then
    mkdir -p "${CAPTURE}"
    printf '%s\n' "${out}" | sed -n '/^----- fastfetch --pipe -----$/,/^----- fastfetch (colour) -----$/p' \
        | sed '1d;$d' > "${CAPTURE}/fastfetch.txt"
    printf '%s\n' "${out}" | sed -n '/^----- fastfetch (colour) -----$/,/^----- end -----$/p' \
        | sed '1d;$d' > "${CAPTURE}/fastfetch.ansi"
    log "fastfetch output saved to ${CAPTURE}"
fi
[[ "${rc}" == 0 ]] || die "branding checks failed"
log "Branding OK"
