#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# The recovery screen (DIST-039, kinolune-recovery) on a pseudo-terminal in a throwaway
# container of the base image: what it says for every trouble, the keys, the countdown, and
# what it leaves for GRUB. Half a minute. The steps are in recovery_screen.py.
#
#   distro/tests/recovery-screen.sh [--update]    --update rewrites tests/golden/recovery-*.txt
#
# Not seen here: the initramfs and the restart themselves (vm-recovery.sh).
set -euo pipefail
source "$(dirname "$0")/../scripts/lib.sh"
"${ENGINE}" run --rm --name "${NAME:-kinolune-recovery-test}" --network none \
    -v "${DISTRO_DIR}:/src/distro" "${BASE_IMAGE}" python3 -B /src/distro/tests/recovery_screen.py "$@"
