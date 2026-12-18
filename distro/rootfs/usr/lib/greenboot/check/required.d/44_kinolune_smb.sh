#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# DIST-011: Samba serves the shared folders.
set -euo pipefail
. /usr/libexec/alpha/alpha-health-lib.sh
retry "${HEALTH_WAIT}" systemctl is-active --quiet smb.service ||
    { echo "smb.service is not running" >&2; exit 1; }
