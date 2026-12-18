#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# DIST-011: the admin page answers: without it the owner cannot roll back.
set -euo pipefail
. /usr/libexec/alpha/alpha-health-lib.sh
retry "${HEALTH_WAIT}" curl -fsSk --max-time 5 https://127.0.0.1/healthz ||
    { echo "alpha-admin does not answer /healthz" >&2; exit 1; }
