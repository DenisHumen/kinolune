#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Kinolune OS health checks for greenboot (DIST-011): shared helpers.

# retry SECONDS CMD...: runs CMD every 3 s until it succeeds or SECONDS pass.
# Services start in parallel with greenboot, so a check waits for them.
retry() {
    local limit="$1" start
    shift
    start=$(date +%s)
    until "$@" >/dev/null 2>&1; do
        if (($(date +%s) - start >= limit)); then
            return 1
        fi
        sleep 3
    done
}

# How long a required check waits for its service (ALPHA_HEALTH_WAIT, seconds).
export HEALTH_WAIT="${ALPHA_HEALTH_WAIT:-180}"
if [[ -r /etc/alpha/health.conf ]]; then
    # shellcheck source=/dev/null
    . /etc/alpha/health.conf
fi
