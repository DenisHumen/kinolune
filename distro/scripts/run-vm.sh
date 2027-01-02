#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Boot a raw disk in QEMU/KVM (headless, serial console to a log file).
#   distro/scripts/run-vm.sh [DISK]
# SSH: ssh -i distro/.work/vm_key -p $VM_SSH_PORT root@127.0.0.1
# Set VM_UEFI=1 to boot with OVMF instead of SeaBIOS (the generic image supports both).
# VM_EXTRA_DISKS="a.raw b.raw" attaches more virtio disks (vdb, vdc, ...).
# VM_DISK_NAMES=1 gives them serial numbers and device ids, both the name of the file: with the
#   monitor "device_del NAME" pulls a disk out of a running machine (DIST-070).
# VM_SMB_PORT=N also forwards 127.0.0.1:N to SMB (445) in the VM.
# VM_ADMIN_PORT=N also forwards 127.0.0.1:N to alpha-admin (443) in the VM.
# VM_EXTRA_FWD="hostfwd=tcp:127.0.0.1:N-10.0.2.50:22,..." adds more forwards (DIST-039: another address of the VM).
# VM_MONITOR=path puts the QEMU monitor on a unix socket (sendkey, DIST-039).
# VM_SCREEN=1920x1080 attaches a display (still no window), a sound card, a USB keyboard
#   and a tablet; tests/vm_screen.py takes pictures and sends keys through the QMP
#   socket ${WORK_DIR}/qmp.sock (DIST-042).
# VM_HEADLESS=1 is a computer without a video card: no screen at all, only the serial line (DIST-043).
# VM_SOUND=file.wav records what the sound card plays (DIST-045); without it nobody hears it.
# VM_DISC=disc.iso puts a disc into a DVD drive (/dev/sr0); the monitor takes it out
#   ("eject -f disc0") and puts it in again ("change disc0 FILE") (PLAY-020).
# VM_UPS=path is a second serial line (/dev/ttyS1) on a unix socket: a made-up UPS sits there (DIST-076).
# QEMU_EXEC="docker exec <container>" runs QEMU through a helper container that has
# qemu and /dev/kvm (the paths must be the same inside it).
set -euo pipefail
source "$(dirname "$0")/lib.sh"

DISK="${1:-${WORK_DIR}/disk.raw}"
[[ -f "${DISK}" ]] || die "disk not found: ${DISK}"
if [[ -z "${QEMU_EXEC:-}" ]]; then
    [[ -w /dev/kvm ]] || die "/dev/kvm is not writable (add the user to the kvm group)"
fi
read -r -a qemu_exec <<< "${QEMU_EXEC:-}"

PIDFILE="${WORK_DIR}/qemu.pid"
SERIAL="${WORK_DIR}/serial.log"

firmware=()
if [[ "${VM_UEFI:-0}" == 1 ]]; then
    code="${OVMF_CODE:-/usr/share/OVMF/OVMF_CODE_4M.fd}"
    vars_src="${OVMF_VARS:-/usr/share/OVMF/OVMF_VARS_4M.fd}"
    "${qemu_exec[@]}" cp -n "${vars_src}" "${WORK_DIR}/OVMF_VARS.fd"
    firmware=(-drive "if=pflash,format=raw,readonly=on,file=${code}"
              -drive "if=pflash,format=raw,file=${WORK_DIR}/OVMF_VARS.fd")
fi

fwd="hostfwd=tcp:127.0.0.1:${VM_SSH_PORT}-:22"
if [[ -n "${VM_SMB_PORT:-}" ]]; then
    fwd+=",hostfwd=tcp:127.0.0.1:${VM_SMB_PORT}-:445"
fi
if [[ -n "${VM_ADMIN_PORT:-}" ]]; then
    fwd+=",hostfwd=tcp:127.0.0.1:${VM_ADMIN_PORT}-:443"
fi

if [[ -n "${VM_EXTRA_FWD:-}" ]]; then
    fwd+=",${VM_EXTRA_FWD}"
fi

system=(-drive "file=${DISK},format=raw,if=virtio,cache=unsafe")
if [[ "${VM_DISK_NAMES:-0}" == 1 ]]; then # the named ones come first, and it would start from them
    # shellcheck disable=SC2054 # the commas belong to QEMU
    system=(-drive "file=${DISK},format=raw,if=none,id=f-system,cache=unsafe" -device virtio-blk-pci,drive=f-system,bootindex=0)
fi
extra=()
for d in ${VM_EXTRA_DISKS:-}; do
    if [[ "${VM_DISK_NAMES:-0}" == 1 ]]; then
        n="$(basename "${d}" .raw)"
        extra+=(-drive "file=${d},format=raw,if=none,id=f-${n},cache=unsafe" -device "pcie-root-port,id=p-${n},chassis=$((${#extra[@]} + 1))"
                -device "virtio-blk-pci,drive=f-${n},id=${n},serial=${n},bus=p-${n}") # only a port lets go of a disk
    else
        extra+=(-drive "file=${d},format=raw,if=virtio,cache=unsafe")
    fi
done

disc=()
if [[ -n "${VM_DISC:-}" ]]; then
    # shellcheck disable=SC2054 # the commas belong to QEMU
    disc=(-drive "if=none,id=disc0,media=cdrom,readonly=on,format=raw,file=${VM_DISC}"
          -device ide-cd,drive=disc0,bus=ide.1)
fi

monitor=()
if [[ -n "${VM_MONITOR:-}" ]]; then
    monitor=(-monitor "unix:${VM_MONITOR},server=on,wait=off")
fi

ups=()
if [[ -n "${VM_UPS:-}" ]]; then
    ups=(-chardev "socket,id=ups,path=${VM_UPS},server=on,wait=off" -serial chardev:ups)
fi

screen=()
sound=none,id=a0
if [[ -n "${VM_SOUND:-}" ]]; then
    sound="wav,id=a0,path=${VM_SOUND},out.frequency=48000,out.channels=2,out.format=s16"
fi
if [[ -n "${VM_SCREEN:-}" ]]; then
    # shellcheck disable=SC2054 # the commas belong to QEMU
    screen=(-vga none -device "virtio-vga,xres=${VM_SCREEN%x*},yres=${VM_SCREEN#*x}"
            -device qemu-xhci -device usb-kbd -device usb-tablet
            -audiodev "${sound}" -device intel-hda -device hda-output,audiodev=a0
            -qmp "unix:${WORK_DIR}/qmp.sock,server=on,wait=off")
fi

if [[ "${VM_HEADLESS:-0}" == 1 ]]; then
    screen=(-vga none)
fi

log "Starting VM (${VM_CPUS} vCPU, ${VM_MEM_MB} MiB), ssh on 127.0.0.1:${VM_SSH_PORT}"
"${qemu_exec[@]}" nice -n 10 qemu-system-x86_64 \
    -enable-kvm -machine q35 -cpu host \
    -smp "${VM_CPUS}" -m "${VM_MEM_MB}" \
    "${firmware[@]}" \
    "${system[@]}" \
    "${extra[@]}" "${disc[@]}" \
    -netdev "user,id=n0,${fwd}" \
    -device virtio-net-pci,netdev=n0 \
    -display none -serial "file:${SERIAL}" "${ups[@]}" \
    "${monitor[@]}" "${screen[@]}" \
    -daemonize -pidfile "${PIDFILE}"
log "VM pid $("${qemu_exec[@]}" cat "${PIDFILE}"), serial log: ${SERIAL}"
