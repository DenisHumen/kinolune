#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# DIST-043: the start screen in a built image, Server or Desktop. A minute, no VM.
#   distro/tests/boot-splash.sh IMAGE
# The theme is the default one and lies in the initramfs with its pictures, letters and plugins;
# the kernel is quiet, the GRUB menu hidden; the drivers of the graphics cards are not in the
# initramfs (150 MB, UseSimpledrm). Env: ENGINE (docker or podman).
set -euo pipefail
source "$(dirname "$0")/../scripts/lib.sh"
"${ENGINE}" run --rm -i --network none "${1:?image required}" bash -s <<'CHECK' || die "start screen checks failed"
set -uo pipefail
fail=0
bad() { echo "FAIL: $*"; fail=1; }
theme=/usr/share/plymouth/themes/kinolune
[ "$(plymouth-set-default-theme)" = kinolune ] || bad "default theme: $(plymouth-set-default-theme)"
[ ! -s /etc/plymouth/plymouthd.conf ] || ! grep -q '^ *Theme' /etc/plymouth/plymouthd.conf || bad "another theme in /etc"

img="$(echo /usr/lib/modules/*/initramfs.img)"
[ -f "${img}" ] || bad "initramfs: ${img}"
lsinitrd "${img}" > /tmp/list 2>/dev/null
for f in "${theme#/}"/kinolune.{plymouth,script} "${theme#/}"/{1x,2x}/{groove,light,end,field,dot}.png \
        usr/bin/plymouthd usr/lib64/plymouth/{script,details,text,label-freetype}.so usr/lib64/plymouth/renderers/drm.so \
        usr/share/fonts/Plymouth.ttf usr/share/fonts/Plymouth-monospace.ttf usr/lib/ostree/ostree-prepare-root; do
    grep -qF " ${f}" /tmp/list || bad "not in the initramfs: ${f}"
done
keys="$(sed -n 's/^KEYS = \([0-9]*\);$/\1/p' "${theme}/kinolune.script")"
for s in 1x 2x; do
    n="$(grep -c "${theme#/}/${s}/moon-" /tmp/list)"
    [ -n "${keys}" ] && [ "${n}" = "${keys}" ] || bad "${n} pictures of the moon in ${s}, the script wants ${keys}"
done
grep -q "Plymouth.ttf -> .*InterVariable" /tmp/list || bad "the letters are not Inter"
grep -qE 'gpu/drm/(amd|i915|xe|nouveau)/' /tmp/list && bad "drivers of graphics cards in the initramfs"
size=$(($(stat -c %s "${img}") / 1000000))
[ "${size}" -le 130 ] || bad "initramfs ${size} MB (the base has 115, the start screen adds 7)"
release="$(lsinitrd -f usr/lib/initrd-release "${img}" 2>/dev/null)"
grep -q '^PRETTY_NAME="Kinolune OS' <<< "${release}" || bad "os-release of the initramfs: ${release}"

kargs="$(cat /usr/lib/bootc/kargs.d/*.toml)"
for k in panic=30 quiet splash loglevel=3 vt.global_cursor_default=0 vt.default_red=0,170,0,170,0,170,0,170,144,255,85,255,85,255,85,255; do
    grep -qF "\"${k}\"" <<< "${kargs}" || bad "no kernel argument ${k}"
done
grep -q '^set timeout_style=hidden' /usr/lib/bootupd/grub2-static/configs.d/13_kinolune_quiet.cfg || bad "the GRUB menu is not hidden"
[ -s /usr/share/kinolune-os/boot-duration ] || bad "no typical times for the first start"
for u in kinolune-boot-progress kinolune-update-screen; do
    [ "$(systemctl is-enabled "${u}.service")" = enabled ] || bad "${u} is off"
done
[ -x /usr/libexec/alpha/kinolune-update-screen ] || bad "no kinolune-update-screen"
if [ -e /etc/systemd/system/display-manager.service ]; then
    [ "$(systemctl is-enabled kinolune-splash-end.service)" = enabled ] || bad "the moon does not stay until the session"
    grep -qx 'ExecStart=/usr/bin/true' /usr/lib/systemd/system/plymouth-quit.service.d/10-kinolune.conf || bad "plymouth-quit ends the moon too early"
fi
rpm -q --qf 'ok: %{NAME} %{VERSION}, %{LICENSE}\n' plymouth plymouth-plugin-script plymouth-plugin-label || bad "packages"
[ "${fail}" = 0 ] && echo "ok: start screen, initramfs ${size} MB, ${keys} pictures"
exit "${fail}"
CHECK
log "Start screen OK"
