#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# DIST-011: the Kinolune media server answers /health (HTTPS, or plain HTTP
# when its TLS is turned off).
set -euo pipefail
. /usr/libexec/alpha/alpha-health-lib.sh
media_health() {
    curl -fsSk --max-time 5 https://127.0.0.1:8487/health ||
        curl -fsS --max-time 5 http://127.0.0.1:8487/health
}
retry "${HEALTH_WAIT}" media_health ||
    { echo "the media server does not answer /health" >&2; exit 1; }
