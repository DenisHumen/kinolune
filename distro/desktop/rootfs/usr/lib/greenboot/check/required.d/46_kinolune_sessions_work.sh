#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# DIST-042: neither TV mode nor the desktop was given up in this boot. Runs
# after 45_kinolune_session.sh, when the fallbacks have settled. The desktop in
# place of a broken app keeps the screen alive, but there is no button there to
# go back to the previous version: so the update goes back by itself. Outside
# an update a failed check changes nothing, it is only in the journal.
set -euo pipefail
boot="$(cat /proc/sys/kernel/random/boot_id)"
for f in "${KL_HOMES:-/var/home}"/*/.local/state/kinolune-session/{,desktop-}level; do
    if grep -qsx "${boot} 2" "${f}"; then
        echo "given up after crashes: ${f}" >&2
        exit 1
    fi
done
