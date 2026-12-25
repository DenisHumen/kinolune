#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# /dev/kvm for the user of a GitHub-hosted runner (CI-020): QEMU and the Android
# emulator need it, and by default only root and the group kvm may open it.
#
# `udevadm trigger` only queues the event and returns: a check right after it
# failed most nights. So: the rule, the trigger, `udevadm settle`, then up to
# KVM_WAIT seconds for write access, and chmod as the last resort.
#
# Usage: tools/ci/enable-kvm.sh
# Env (tests): KVM_DEVICE, KVM_RULES (the rule file), KVM_WAIT (seconds).
set -euo pipefail

device="${KVM_DEVICE:-/dev/kvm}"
rules="${KVM_RULES:-/etc/udev/rules.d/99-kvm4all.rules}"
wait_s="${KVM_WAIT:-15}"

if [ ! -e "$device" ]; then
  echo "::error::this runner has no $device: no hardware virtualization here, start the job again to get another machine" >&2
  grep -cE '\b(vmx|svm)\b' /proc/cpuinfo 2>/dev/null | sed 's/^/processors with vmx or svm: /' >&2 || true
  exit 1
fi

writable() { [ -w "$device" ]; }

if ! writable; then
  echo 'KERNEL=="kvm", GROUP="kvm", MODE="0666", OPTIONS+="static_node=kvm"' | sudo tee "$rules" >/dev/null
  sudo udevadm control --reload-rules
  sudo udevadm trigger --name-match=kvm
  sudo udevadm settle --timeout="$wait_s" || echo "udev is still busy after $wait_s s"
  for ((i = 0; i < wait_s * 2; i++)); do
    writable && break
    sleep 0.5
  done
fi

if ! writable; then
  echo "::warning::udev did not open $device in $wait_s s, chmod instead"
  sudo chmod 0666 "$device"
fi

ls -l "$device"
writable || { echo "::error::$device is there, but $(id -un) may not write to it" >&2; exit 1; }
