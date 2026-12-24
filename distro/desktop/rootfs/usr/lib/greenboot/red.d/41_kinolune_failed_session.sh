#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# DIST-042: next to the diagnostics of 40_kinolune_failed_update.sh, what the
# login manager and the session said.
set -uo pipefail
dir="$(find /var/lib/alpha/failed-updates -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort | tail -1)"
[[ -n "${dir}" ]] || exit 0
journalctl -b -u plasmalogin -n 200 --no-pager -o short-iso > "${dir}/plasmalogin.log" 2>&1
journalctl -b -t kinolune-session -n 200 --no-pager -o short-iso > "${dir}/session.log" 2>&1
exit 0
