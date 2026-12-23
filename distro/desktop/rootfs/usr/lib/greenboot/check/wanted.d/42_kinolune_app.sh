#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# DIST-042: TV mode was not given up after crashes (for the log only: the
# desktop opened instead, and the person can roll back from there).
set -euo pipefail
boot="$(cat /proc/sys/kernel/random/boot_id)"
if grep -qsx "${boot} 2" /var/home/*/.local/state/kinolune-session/level; then
    echo "TV mode kept failing, the desktop is open instead" >&2
    exit 1
fi
