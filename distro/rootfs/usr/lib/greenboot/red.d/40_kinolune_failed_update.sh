#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# DIST-011: a required check failed. Keep what tells why, in
# /var/lib/alpha/failed-updates/<time>/, for the admin page and for a bug
# report; greenboot then restarts and, after its attempts, boots the
# previous deployment.
set -uo pipefail
dir="/var/lib/alpha/failed-updates/$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "${dir}"
chmod 0750 /var/lib/alpha/failed-updates "${dir}" 2>/dev/null
sed -n 's/^ALPHA_OS_VERSION=//p' /usr/share/alpha/version > "${dir}/version" 2>/dev/null
bootc status --format=json > "${dir}/bootc-status.json" 2>&1
systemctl --failed --no-legend --plain > "${dir}/failed-units.txt" 2>&1
journalctl -b -u greenboot-healthcheck --no-pager -o short-iso > "${dir}/greenboot.log" 2>&1
for u in alpha-media alpha-admin smb NetworkManager; do
    journalctl -b -u "${u}" -n 200 --no-pager -o short-iso > "${dir}/${u}.log" 2>&1
done
grub2-editenv list > "${dir}/grubenv.txt" 2>&1
# Keep the last 10.
find /var/lib/alpha/failed-updates -mindepth 1 -maxdepth 1 -type d -print0 | sort -z | head -z -n -10 | xargs -0 -r rm -rf
logger -t kinolune-health -p user.err "update health check failed, details in ${dir}"
exit 0
