#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# DIST-011: /var (users, Samba, the media server's library) is mounted and writable.
set -euo pipefail
probe="/var/lib/alpha/.greenboot-probe"
mkdir -p /var/lib/alpha
if ! echo ok > "${probe}"; then
    echo "/var is not writable" >&2
    exit 1
fi
rm -f "${probe}"
findmnt -no OPTIONS /var | grep -qw rw || { echo "/var is not mounted read-write" >&2; exit 1; }
