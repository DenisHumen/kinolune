#!/usr/bin/bash
# SPDX-License-Identifier: MPL-2.0
# The recovery screen of Kinolune OS in the initramfs (DIST-039): it opens where dracut
# would offer its shell, which nobody can enter because root is locked.

check() {
    return 255 # only when asked for (alpha-boot-splash)
}

depends() {
    echo bash i18n
}

install() {
    inst_simple /usr/libexec/alpha/kinolune-recovery
    inst_multiple grub2-editenv journalctl systemctl stty mount umount setfont sync sed
    inst_multiple /usr/lib/kbd/consolefonts/ter-v{16,24,32}n.psf.gz
    # shellcheck disable=SC2154 # set by dracut
    inst_hook emergency 50 "${moddir}/kinolune-recovery.sh"
}

installkernel() {
    hostonly='' instmods ext4
}
