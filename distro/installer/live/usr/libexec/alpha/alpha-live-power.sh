# SPDX-License-Identifier: MPL-2.0
# Reboot or power off the live installer system without its medium (BUG-032).
# Sourced, never executed: the function is in the shell's memory before the user
# pulls the USB stick, and it needs nothing from it — bash builtins and the kernel's
# sysrq. `systemctl reboot` instead started a shutdown that read the squashfs of the
# removed stick ("SQUASHFS error: Failed to read block … -5") and hung.
# Nothing of the live system needs saving: the installer has already unmounted and
# synced the disk it wrote.
#   live_power reboot|poweroff
live_power() {
    local key=b
    [[ "${1:-reboot}" == poweroff ]] && key=o
    # Sync and remount read-only whatever is still mounted, then go.
    echo s > /proc/sysrq-trigger 2>/dev/null
    echo u > /proc/sysrq-trigger 2>/dev/null
    echo "${key}" > /proc/sysrq-trigger
}
