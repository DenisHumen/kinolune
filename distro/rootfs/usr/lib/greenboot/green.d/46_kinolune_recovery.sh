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
change=()
if [[ -n "${lang}" ]] && ! grep -qx "kinolune_lang=${lang}" <<< "${now}"; then change+=("set kinolune_lang=${lang}"); fi
if grep -q '^kinolune_recovered=' <<< "${now}"; then change+=("unset kinolune_recovered"); fi
((${#change[@]})) || exit 0

# greenboot makes /boot writable only for itself, after this script.
at="$(findmnt -nro TARGET -T "${env_file}")"
ro=0
if [[ ",$(findmnt -nro OPTIONS -T "${env_file}")," == *,ro,* ]]; then
    mount -o remount,rw "${at}" || exit 1
    ro=1
fi
for c in "${change[@]}"; do
    # shellcheck disable=SC2086 # the command and its argument
    grub2-editenv "${env_file}" ${c}
done
if ((ro)); then mount -o remount,ro "${at}"; fi
exit 0
