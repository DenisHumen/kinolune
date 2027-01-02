#!/usr/bin/bash
# SPDX-License-Identifier: MPL-2.0
# The recovery screen of Kinolune OS in the initramfs (DIST-039): it opens where dracut
# would offer its shell, which nobody can enter because root is locked. And the language of
# the question about the disk key (BUG-967).

check() {
    return 255 # only when asked for (alpha-boot-splash)
}

depends() {
    echo bash i18n
}

# shellcheck disable=SC2154 # initdir, moddir and the like are set by dracut
install() {
    inst_multiple /usr/libexec/alpha/kinolune-recovery /usr/libexec/alpha/kinolune-font dirname sleep
    inst_multiple grub2-editenv journalctl systemctl stty mount umount setfont sync sed
    inst_multiple /usr/lib/kbd/consolefonts/ter-v{16,24,32}n.psf.gz
    inst_hook emergency 50 "${moddir}/kinolune-recovery.sh"
    inst_simple "${moddir}/kinolune-disk-question.service" "${systemdsystemunitdir}/kinolune-disk-question.service"
    inst_simple "${moddir}/kinolune-disk-question" /usr/libexec/alpha/kinolune-disk-question
    inst_multiple head
    # Without the tables of UTF-8 the start screen draws a box for every Cyrillic letter. And
    # plymouthd looks at the language only where it finds this translation of its own.
    mkdir -p "${initdir}/usr/share/locale/nl/LC_MESSAGES"
    : > "${initdir}/usr/share/locale/nl/LC_MESSAGES/plymouth.mo"
    inst_multiple /usr/lib/locale/C.utf8/LC_* /usr/lib/locale/C.utf8/LC_MESSAGES/SYS_LC_MESSAGES
    mkdir -p "${initdir}${systemdsystemunitdir}/plymouth-start.service.d"
    printf '[Service]\nEnvironment=LANG=C.UTF-8\n' > "${initdir}${systemdsystemunitdir}/plymouth-start.service.d/50-kinolune.conf"
    ${SYSTEMCTL} -q --root "${initdir}" add-wants sysinit.target kinolune-disk-question.service
}

installkernel() {
    hostonly='' instmods ext4
}
