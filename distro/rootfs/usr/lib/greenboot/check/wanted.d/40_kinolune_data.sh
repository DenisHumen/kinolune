#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# DIST-011: the data partition of the installation is mounted. Wanted, not
# required: a failing data disk is not a reason to roll the OS back.
set -euo pipefail
# install.json (DIST-005): "data_pool": {"name": …, "mountpoint": "/var/srv/data/<name>", …}
mount="$(tr -d '\n' < /var/lib/alpha/install.json 2>/dev/null |
    sed -n 's/.*"data_pool"[^}]*"mountpoint": *"\([^"]*\)".*/\1/p')"
[[ -z "${mount}" ]] && exit 0
findmnt -n "${mount}" >/dev/null || { echo "data partition ${mount} is not mounted" >&2; exit 1; }
