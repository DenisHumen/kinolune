#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# DIST-045: this version of the system passed the health check, so its next
# starts may have the start sound (kinolune-start-sound-play).
set -uo pipefail
state="${KL_ROOT:-}/var/lib/kinolune-start-sound"
[[ -f "${state}/last" ]] && cp "${state}/last" "${state}/healthy.new" && mv -f "${state}/healthy.new" "${state}/healthy"
exit 0
