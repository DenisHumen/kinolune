#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# DIST-011: the network stack is up. Not "online": a NAS with its cable out
# after an update is not a broken update, and must not roll back.
set -euo pipefail
. /usr/libexec/alpha/alpha-health-lib.sh
retry "${HEALTH_WAIT}" systemctl is-active --quiet NetworkManager.service ||
    { echo "NetworkManager is not running" >&2; exit 1; }
