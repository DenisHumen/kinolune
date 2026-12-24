#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# CI-006: end the emulator of a GitHub runner for good. android-emulator-runner
# only sends `emu kill`; now and then QEMU stays, and the step hangs until the
# job times out although every test has passed.
#
#   tools/ci/stop-emulator.sh [seconds to wait, default 30]
#
# Kills every emulator process of the machine, so it does nothing outside
# GitHub-hosted runners.
set -uo pipefail

[ "${RUNNER_ENVIRONMENT:-}" = github-hosted ] || exit 0

running() { pgrep -f '(^|/)qemu-system-[^/ ]*( |$)' >/dev/null; }

timeout 10 adb emu kill >/dev/null 2>&1
for _ in $(seq "${1:-30}"); do
  running || break
  sleep 1
done
if running; then
  echo "the emulator did not stop by itself: killing it"
  pkill -KILL -f '(^|/)qemu-system-[^/ ]*( |$)'
fi
# They hold the output of the step open. Names over 15 characters need -f.
pkill -KILL -f '(^|/)crashpad_handler( |$)'
pkill -KILL -f '(^|/)netsimd( |$)'
exit 0
