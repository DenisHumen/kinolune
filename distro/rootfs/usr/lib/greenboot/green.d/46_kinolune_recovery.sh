#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# DIST-039: for the recovery screen (kinolune-recovery), which sees nothing but the boot
# partition: the language of the system, and that this start went well, so the next trouble
# may go back to the previous version by itself again.
set -uo pipefail
env_file="${KINOLUNE_GRUBENV:-/boot/grub2/grubenv}"
[[ -s "${env_file}" ]] || exit 0
now="$(grub2-editenv "${env_file}" list)" || exit 0
lang="$(sed -n 's/^LANG=//p' "${KINOLUNE_LOCALE:-/etc/locale.conf}" 2>/dev/null | tr -cd 'a-zA-Z' | cut -c1-2)"
if [[ -n "${lang}" ]] && ! grep -qx "kinolune_lang=${lang}" <<< "${now}"; then
    grub2-editenv "${env_file}" set "kinolune_lang=${lang}"
fi
if grep -q '^kinolune_recovered=' <<< "${now}"; then
    grub2-editenv "${env_file}" unset kinolune_recovered
fi
exit 0
