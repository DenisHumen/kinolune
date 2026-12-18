#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# DIST-011: a GPU the media server could use is there (for the log only).
set -euo pipefail
if ls /dev/dri/renderD* >/dev/null 2>&1; then
    echo "render nodes: $(echo /dev/dri/renderD*)"
else
    echo "no GPU render node: the media server converts video on the CPU" >&2
    exit 1
fi
