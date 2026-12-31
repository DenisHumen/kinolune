#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# QEMU check of the installer (DIST-005): non-interactive install from an answer file
# onto a virtual NVMe with UEFI (OVMF), then boot the installed disk alone.
#
#   distro/tests/vm-install.sh
#
# Scenario:
#   1. build the OS image (unsigned, local registry) and the installer binary;
#   2. "installer VM": our OS on a virtio disk (stands in for the live ISO of DIST-007),
#      plus an empty 40 GB NVMe; the payload is pulled into its containers-storage;
#   3. negative checks: the disk the installer boots from is refused, --yes is required;
#   4. `alpha-installer install --answers … --yes` onto the NVMe (data partition on);
#   5. the NVMe boots alone with the same OVMF NVRAM; over SSH: booted image tracks the
#      registry (not containers-storage), layout, @var, hostname, user (yescrypt, wheel),
#      NetworkManager, install.json, SELinux labels;
#   6. a new image is pushed under the same tag and `bootc upgrade --check` sees it;
#   7. DIST-010: alpha-updated applies it (read-only snapshot of @var first), the new
#      version changes /var, the OS rolls back, and /var is back to the snapshot before
#      it is mounted; the replaced /var is kept;
#   8. BUG-031: the image has no signature policy (no project key yet), so the installer
#      chose the plain registry transport; a device of ISO 0.0.0-ci.7 (ostree-image-signed
#      origin under the stock policy) cannot check for updates; `bootc switch` to the same
#      tag fixes it; then alpha-updated's check, `bootc upgrade --check`, `bootc upgrade`
#      + reboot -> new version, `bootc rollback` + reboot -> old version.
#
# Requirements: docker (or rootful podman) with --privileged, qemu-system-x86_64, OVMF,
# /dev/kvm, ssh, python3, ~10 GB free in distro/.work. Takes ~20 minutes.
# Env: QEMU_EXEC  prefix for qemu and kill, e.g. "docker exec my-qemu" when QEMU lives
#                 in a container sharing the host network and distro/.work;
#      OVMF_CODE, OVMF_VARS  firmware paths as seen by QEMU;
#      CONTAINER_PREFIX      names of the helper containers (default alpha-os-test);
#      KEEP=1                leave the VM and the registry running;
#      VM_SECURE_BOOT=1      OVMF with Secure Boot and Microsoft's keys enrolled (DIST-008),
#                            OVMF_SB_CODE / OVMF_SB_VARS override the firmware paths;
#      OVMF_VARS_OFF         the NVRAM of the same firmware with Secure Boot off (VM_ENCRYPT=1:
#                            it is turned off then; found by itself on Debian and Ubuntu);
#      VM_TPM=1              a TPM 2.0 from swtpm (run through QEMU_EXEC like QEMU);
#      VM_ENCRYPT=1          the system disk is encrypted (DIST-022, needs VM_TPM=1): everything
#                            runs on it, and the TPM is exchanged for an empty one;
#      ONLY_ENCRYPT=1        after the installation only that, without steps 6-11;
#      VM_HDDS=N             N empty SATA disks beside the NVMe (DIST-008: 3), which the
#                            installer must leave alone;
#      ONLY_MIRROR=1         after the installation only step 11, without 6-10 (to repeat it often);
#      MIRROR_ROUNDS=N       replacements in a row in step 11 (5);
#      LOST_STARTS=N         starts without a disk of the mirror in step 11 (1);
#      VM_SMB_PORT, SMB_EXEC also log in to the installed system's Samba share
#                            with the installer's password from outside the VM
#                            (smbclient, e.g. SMB_EXEC="docker exec <c> smbclient").
set -euo pipefail
source "$(dirname "$0")/../scripts/lib.sh"

CONTAINER_PREFIX="${CONTAINER_PREFIX:-alpha-os-test}"
REGISTRY_NAME="${CONTAINER_PREFIX}-registry"
W="${WORK_DIR}/install"
mkdir -p "${W}"
KEY="${W}/vm_key"
[[ -f "${KEY}" ]] || ssh-keygen -q -t ed25519 -N '' -C alpha-os-install-test -f "${KEY}"

LOCAL_REPO="localhost:${REGISTRY_PORT}/alpha-os"
VM_REPO="10.0.2.2:${REGISTRY_PORT}/alpha-os"
NVME_SERIAL="alphatarget"
VM_ENCRYPT="${VM_ENCRYPT:-0}"
[[ "${VM_ENCRYPT}" == 0 || "${VM_TPM:-0}" == 1 ]] || die "VM_ENCRYPT=1 needs VM_TPM=1"
TARGET_SIZE="${TARGET_SIZE:-40G}"
read -r -a QEMU_EXEC_ARR <<< "${QEMU_EXEC:-}"

if [[ -z "${OVMF_CODE:-}" ]]; then
    for c in /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/edk2/ovmf/OVMF_CODE.fd /usr/share/OVMF/OVMF_CODE.fd; do
        if "${QEMU_EXEC_ARR[@]}" test -f "${c}"; then OVMF_CODE="${c}"; break; fi
    done
fi
[[ -n "${OVMF_CODE:-}" ]] || die "OVMF not found, set OVMF_CODE and OVMF_VARS"
OVMF_VARS="${OVMF_VARS:-${OVMF_CODE/CODE/VARS}}"
SB_ARGS=()
if [[ "${VM_SECURE_BOOT:-0}" == 1 ]]; then
    # Fedora: OVMF_*.secboot.fd (Microsoft keys enrolled); Debian/Ubuntu: *_4M.secboot + *_4M.ms.
    if [[ -z "${OVMF_SB_CODE:-}" ]]; then
        for c in /usr/share/edk2/ovmf/OVMF_CODE.secboot.fd:/usr/share/edk2/ovmf/OVMF_VARS.secboot.fd \
                 /usr/share/OVMF/OVMF_CODE_4M.secboot.fd:/usr/share/OVMF/OVMF_VARS_4M.ms.fd; do
            if "${QEMU_EXEC_ARR[@]}" test -f "${c%%:*}" && "${QEMU_EXEC_ARR[@]}" test -f "${c##*:}"; then
                OVMF_SB_CODE="${c%%:*}"; OVMF_SB_VARS="${c##*:}"; break
            fi
        done
    fi
    [[ -n "${OVMF_SB_CODE:-}" ]] || die "Secure Boot OVMF not found, set OVMF_SB_CODE and OVMF_SB_VARS"
    OVMF_CODE="${OVMF_SB_CODE}"; OVMF_VARS="${OVMF_SB_VARS}"
    # The Secure Boot firmware needs SMM and a secure flash.
    # shellcheck disable=SC2054 # commas are QEMU's, inside single arguments
    SB_ARGS=(-machine q35,smm=on -global driver=cfi.pflash01,property=secure,value=on)
fi
# NVRAM without the keys of Secure Boot for the same firmware (VM_ENCRYPT=1).
OVMF_VARS_OFF="${OVMF_VARS_OFF:-}"
if [[ -z "${OVMF_VARS_OFF}" && "${VM_SECURE_BOOT:-0}" == 1 ]] && "${QEMU_EXEC_ARR[@]}" test -f "${OVMF_VARS/.ms.fd/.fd}" \
    && [[ "${OVMF_VARS}" == *.ms.fd ]]; then
    OVMF_VARS_OFF="${OVMF_VARS/.ms.fd/.fd}"
fi
HDDS="${VM_HDDS:-0}"

SSH_OPTS=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR
          -o ConnectTimeout=5 -o BatchMode=yes -i "${KEY}")
vm() { ssh "${SSH_OPTS[@]}" -p "${VM_SSH_PORT}" root@127.0.0.1 "$@"; }
vm_as() { local u="$1"; shift; ssh "${SSH_OPTS[@]}" -p "${VM_SSH_PORT}" "${u}@127.0.0.1" "$@"; }
vm_put() { scp -q "${SSH_OPTS[@]}" -P "${VM_SSH_PORT}" "$1" "root@127.0.0.1:$2"; }

vm_stop() {
    local pid _
    # The pid file belongs to whoever runs QEMU (root in a helper container).
    pid="$("${QEMU_EXEC_ARR[@]}" cat "${W}/qemu.pid" 2>/dev/null)" || return 0
    "${QEMU_EXEC_ARR[@]}" kill "${pid}" 2>/dev/null || true
    for _ in $(seq 1 30); do
        "${QEMU_EXEC_ARR[@]}" kill -0 "${pid}" 2>/dev/null || break
        sleep 1
    done
    "${QEMU_EXEC_ARR[@]}" rm -f "${W}/qemu.pid"
}

cleanup() {
    local rc=$?
    if (( rc != 0 )); then
        # What the serial console does not show: systemd, mdadm, the admin.
        timeout 60 ssh "${SSH_OPTS[@]}" -p "${VM_SSH_PORT}" root@127.0.0.1 \
            journalctl -b --no-pager -o short-precise > "${W}/journal.log" 2>/dev/null || true
    fi
    if [[ "${KEEP:-0}" == 1 ]]; then
        log "KEEP=1: VM and registry left running"
        return
    fi
    vm_stop
    "${ENGINE}" rm -f "${REGISTRY_NAME}" >/dev/null 2>&1 || true
}
trap cleanup EXIT

# vm_start NAME DRIVE_ARGS... : UEFI VM with one NVRAM shared by both boots, as on real hardware.
# shellcheck disable=SC2054 # commas are QEMU's, inside single arguments
vm_start() {
    local name="$1"; shift
    log "Starting ${name} VM (${VM_CPUS} vCPU, ${VM_MEM_MB} MiB), ssh on 127.0.0.1:${VM_SSH_PORT}"
    local extra=()
    if [[ "${VM_TPM:-0}" == 1 ]]; then
        # One TPM state for both boots, as one machine has one TPM.
        "${QEMU_EXEC_ARR[@]}" mkdir -p "${W}/tpm"
        "${QEMU_EXEC_ARR[@]}" swtpm socket --tpm2 --tpmstate "dir=${W}/tpm" \
            --ctrl "type=unixio,path=${W}/swtpm.sock" --terminate --daemon
        local _
        for _ in $(seq 1 20); do
            "${QEMU_EXEC_ARR[@]}" test -S "${W}/swtpm.sock" && break
            sleep 0.5
        done
        extra+=(-chardev "socket,id=chrtpm,path=${W}/swtpm.sock"
                -tpmdev emulator,id=tpm0,chardev=chrtpm -device tpm-tis,tpmdev=tpm0)
    fi
    if (( HDDS > 0 )); then
        # Six ports per AHCI controller: a second one past six disks.
        local i ctl
        for i in $(seq 1 "${HDDS}"); do
            ctl="sata$(( (i - 1) / 6 ))"
            if (( (i - 1) % 6 == 0 )); then
                extra+=(-device "ahci,id=${ctl}")
            fi
            [[ "${i}" != "${WITHOUT_HDD:-}" ]] || continue # taken out while the machine was off
            extra+=(-drive "file=${W}/hdd${i}.raw,format=raw,if=none,id=hdd${i},cache=unsafe"
                    -device "ide-hd,drive=hdd${i},bus=${ctl}.$(( (i - 1) % 6 )),serial=kinolunehdd${i}")
        done
    fi
    nice -n 10 "${QEMU_EXEC_ARR[@]}" qemu-system-x86_64 \
        -enable-kvm -machine q35 "${SB_ARGS[@]}" -cpu host -smp "${VM_CPUS}" -m "${VM_MEM_MB}" \
        -drive "if=pflash,format=raw,readonly=on,file=${OVMF_CODE}" \
        -drive "if=pflash,format=raw,file=${W}/OVMF_VARS.fd" \
        "$@" "${extra[@]}" \
        -netdev "user,id=n0,hostfwd=tcp:127.0.0.1:${VM_SSH_PORT}-:22${VM_SMB_PORT:+,hostfwd=tcp:127.0.0.1:${VM_SMB_PORT}-:445}" \
        -device virtio-net-pci,netdev=n0 \
        -display none \
        -chardev "socket,id=ser0,path=${W}/serial.sock,server=on,wait=off,logfile=${W}/serial-${name}.log" \
        -serial chardev:ser0 \
        -daemonize -pidfile "${W}/qemu.pid"
}

wait_ssh() {
    local _
    for _ in $(seq 1 90); do
        if vm true 2>/dev/null; then return 0; fi
        sleep 5
    done
    die "VM did not come up over SSH (see ${W}/serial-*.log)"
}

check() { # check DESCRIPTION COMMAND... (runs on the host)
    local what="$1"; shift
    if "$@"; then log "OK ${what}"; else die "FAILED: ${what}"; fi
}

# --- 1. images and the installer binary ---------------------------------------------------
log "Building the installer binary"
if command -v go >/dev/null 2>&1; then
    (cd "${DISTRO_DIR}/installer" && CGO_ENABLED=0 go build -trimpath -o "${W}/alpha-installer" ./cmd/alpha-installer)
else
    "${ENGINE}" run --rm --name "${CONTAINER_PREFIX}-go" -v "${DISTRO_DIR}:/src:ro" -v "${W}:/out" \
        -w /src/installer -e CGO_ENABLED=0 -e GOFLAGS=-buildvcs=false -e GOCACHE=/tmp/gocache \
        "${GO_IMAGE:-docker.io/library/golang:1.24}" go build -trimpath -o /out/alpha-installer ./cmd/alpha-installer
fi

log "Starting local registry on 127.0.0.1:${REGISTRY_PORT}"
"${ENGINE}" rm -f "${REGISTRY_NAME}" >/dev/null 2>&1 || true
"${ENGINE}" run -d --name "${REGISTRY_NAME}" -p "127.0.0.1:${REGISTRY_PORT}:5000" \
    docker.io/library/registry:2 >/dev/null

# Unsigned test images: the stock policy (tests/signature-policy.sh covers the real one).
export ALPHA_SIGNATURE_POLICY=off
"${DISTRO_DIR}/scripts/build-image.sh" "${LOCAL_REPO}:v1" "0.0.1-install.1"
"${ENGINE}" tag "${LOCAL_REPO}:v1" "${LOCAL_REPO}:dev"
"${ENGINE}" push -q "${LOCAL_REPO}:dev" >/dev/null

# --- 2. installer VM -----------------------------------------------------------------------
VM_DISK_SIZE="${INSTALLER_DISK_SIZE:-20G}" MAKE_DISK_CONTAINER="${CONTAINER_PREFIX}-make-disk" \
    "${DISTRO_DIR}/scripts/make-disk.sh" \
        "docker://${LOCAL_REPO}:dev" "${VM_REPO}:dev" "${W}/installer.raw" "${KEY}.pub"
rm -f "${W}/target.raw" "${W}"/hdd*.raw
truncate -s "${TARGET_SIZE}" "${W}/target.raw"
# The disks of the mirror (step 11) are larger than the system disk: btrfs would not refuse
# by their size to replace that one (BUG-396).
for i in $(seq 1 "${HDDS}"); do truncate -s "$( ((i < 5)) && echo 8G || echo 30G)" "${W}/hdd${i}.raw"; done
"${QEMU_EXEC_ARR[@]}" rm -rf "${W}/tpm" "${W}/swtpm.sock"
"${QEMU_EXEC_ARR[@]}" cp "${OVMF_VARS}" "${W}/OVMF_VARS.fd"

VM_MEM_MB="${VM_MEM_MB_INSTALL:-4096}"
vm_start installer \
    -drive "file=${W}/installer.raw,format=raw,if=virtio,cache=unsafe" \
    -drive "file=${W}/target.raw,format=raw,if=none,id=nvm,cache=unsafe" \
    -device "nvme,serial=${NVME_SERIAL},drive=nvm"
wait_ssh

vm "printf '[[registry]]\nlocation = \"10.0.2.2:${REGISTRY_PORT}\"\ninsecure = true\n' \
    > /etc/containers/registries.conf.d/50-alpha-local.conf"
log "Pulling the payload into the installer's containers-storage"
vm podman pull -q "${VM_REPO}:dev" >/dev/null
# /usr is read-only on a bootc system; the live ISO (DIST-007) will ship the binary in the image.
vm_put "${W}/alpha-installer" /root/alpha-installer
vm chmod 0755 /root/alpha-installer

TARGET_BY_ID="/dev/disk/by-id/nvme-QEMU_NVMe_Ctrl_${NVME_SERIAL}"
vm test -e "${TARGET_BY_ID}" || die "${TARGET_BY_ID} not found in the installer VM"
PUB="$(cat "${KEY}.pub")"
python3 - "${W}/answers.json" "${TARGET_BY_ID}" "${VM_REPO}:dev" "${PUB}" "${VM_ENCRYPT}" <<'EOF'
import json, sys
path, disk, ref, pub, encrypt = sys.argv[1:]
a = {
    "version": 1,
    "disk": {"path": disk, "data_partition": True, "root_size_gib": 20, "data_pool": "media"},
    "hostname": "kinolune-test",
    "user": {"name": "admin", "full_name": "Test admin", "password": "kinolune-test-pw",
             "ssh_authorized_keys": [pub]},
    # QEMU user networking, set statically: SSH works only if the connection is applied.
    "network": {"mode": "static", "address": "10.0.2.15/24", "gateway": "10.0.2.2",
                "dns": ["10.0.2.3"]},
    # enforce_signature_policy unset: the installer follows the payload (BUG-031).
    "image": {"source": "containers-storage:" + ref, "target": ref},
    "root_ssh_authorized_keys": [pub],
    "kernel_args": ["console=ttyS0,115200"],
    "language": "uk",
}
if encrypt == "1":
    a["disk"]["encrypt"] = True
json.dump(a, open(path, "w"), indent=2)
EOF
vm_put "${W}/answers.json" /root/answers.json
sed "s|${TARGET_BY_ID}|/dev/vda|" "${W}/answers.json" > "${W}/answers-boot-disk.json"
vm_put "${W}/answers-boot-disk.json" /root/answers-boot-disk.json

# --- 3. safety checks ----------------------------------------------------------------------
out="$(vm /root/alpha-installer install --answers /root/answers-boot-disk.json --yes 2>&1 || true)"
check "the installer's own disk is refused" grep -q "boots from this disk" <<< "${out}"
out="$(vm /root/alpha-installer install --answers /root/answers.json < /dev/null 2>&1 || true)"
check "--yes is required without a terminal" grep -q "add --yes" <<< "${out}"
vm /root/alpha-installer install --answers /root/answers.json --dry-run | tee "${W}/plan.txt"
check "dry run prints the plan" grep -q "Dry run: nothing was written" "${W}/plan.txt"
check "dry run left the NVMe empty" test -z "$(vm "lsblk -no PTTYPE,FSTYPE /dev/nvme0n1 | tr -d ' \n'")"
if (( HDDS > 0 )); then
    check "the installer sees the ${HDDS} SATA disks" \
        test "$(vm "/root/alpha-installer disks --all" | grep -c 'kinolunehdd\|/dev/sd')" -ge "${HDDS}"
fi

# --- 4. install ----------------------------------------------------------------------------
log "Installing onto ${TARGET_BY_ID}"
vm /root/alpha-installer install --answers /root/answers.json --yes 2>&1 | tee "${W}/install.log"
vm "lsblk -o NAME,SIZE,FSTYPE,LABEL,PARTLABEL /dev/nvme0n1 /dev/vda" | tee "${W}/lsblk-installer.txt"
if [[ "${VM_ENCRYPT}" == 1 ]]; then
    RECOVERY_KEY="$(grep -oE '([cbdefghijklnrtuv]{8}-){7}[cbdefghijklnrtuv]{8}' "${W}/install.log" || true)"
    check "the installer shows the recovery key once" test "$(wc -l <<< "${RECOVERY_KEY}")$(wc -c <<< "${RECOVERY_KEY}")" = 172
    check "the volumes are closed after the installation" vm "! ls /dev/mapper/kinolune-*"
fi
check "the installer's disk is untouched" grep -q "vda.*xfs\|vda[0-9].*xfs" "${W}/lsblk-installer.txt"
vm systemctl poweroff || true
vm_stop

# --- 5. boot the installed NVMe alone ------------------------------------------------------
VM_MEM_MB=3072
vm_start installed \
    -drive "file=${W}/target.raw,format=raw,if=none,id=nvm,cache=unsafe" \
    -device "nvme,serial=${NVME_SERIAL},drive=nvm"
wait_ssh
vm systemctl is-system-running --wait >/dev/null || true

status="$(vm bootc status --format=json | tee "${W}/status-installed.json")"
img="$(python3 -c 'import json,sys; i=json.load(sys.stdin)["status"]["booted"]["image"]["image"]; print(i["transport"], i["image"])' <<< "${status}")"
check "booted image tracks the registry (${img})" test "${img}" = "registry ${VM_REPO}:dev"
# shellcheck disable=SC2016 # expanded in the VM
origin() { vm 'cat "$(ostree admin --print-current-dir).origin"' | sed -n 's/^container-image-reference=//p'; }
check "unsigned payload: plain registry transport, not ostree-image-signed (BUG-031)" \
    test "$(origin)" = "ostree-unverified-registry:${VM_REPO}:dev"
check "hostname" test "$(vm hostname)" = kinolune-test
check "/ is btrfs" test "$(vm findmnt -no FSTYPE /sysroot)" = btrfs
check "/var is the @var subvolume" grep -q "subvol=/@var" <<< "$(vm findmnt -no OPTIONS /var)"
check "data partition mounted" test "$(vm findmnt -no FSTYPE /var/srv/data/media)" = btrfs
check "/boot is ext4" test "$(vm findmnt -no FSTYPE /boot)" = ext4
# BUG-310: with an automount over it, /boot can go away before the update is written.
check "no automount over /boot" test "$(vm 'systemctl is-enabled boot.automount; systemctl is-active boot.automount' | tr '\n' ' ')" = "masked inactive "
check "ESP is vfat" test "$(vm findmnt -no FSTYPE /boot/efi 2>/dev/null || vm "blkid -s TYPE -o value /dev/nvme0n1p1")" = vfat
check "partition labels" test "$(vm "lsblk -no PARTLABEL /dev/nvme0n1 | grep -v '^$' | tr '\n' ' '")" = "EFI-SYSTEM boot root kinolune-data "
check "admin is in wheel" grep -qw wheel <<< "$(vm id -nG admin)"
# shellcheck disable=SC2016 # a literal "$y$" prefix
check "admin password is yescrypt" grep -q '^admin:\$y\$' <<< "$(vm getent shadow admin)"
check "admin's ~/.ssh labeled ssh_home_t" grep -q ssh_home_t <<< "$(vm ls -dZ /var/home/admin/.ssh)"
check "admin logs in with the SSH key" test "$(vm_as admin whoami)" = admin
check "admin home is owned by admin" test "$(vm stat -c %U /var/home/admin)" = admin
check "NetworkManager connection active" grep -q '^kinolune-lan:' <<< "$(vm nmcli -t -f NAME,DEVICE connection show --active)"
check "install.json" python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["hostname"]=="kinolune-test" and d["data_pool"]["name"]=="media" and d["first_boot"], d' \
    <<< "$(vm cat /var/lib/alpha/install.json)"
check "SELinux enforcing" test "$(vm getenforce)" = Enforcing
check "/etc/hostname labeled" grep -q hostname_etc_t <<< "$(vm ls -Z /etc/hostname)"
check "no failed units" test -z "$(vm systemctl --failed --no-legend --plain | grep -v '^$' || true)"
# DIST-018: the installer's clear-text password also opens the shares; keys were given, so SSH is on.
check "installer's Samba password imported at first boot" grep -q '^admin:' <<< "$(vm pdbedit -L)"
check "Samba import file removed" test "$(vm 'test -e /var/lib/alpha/samba/import.smbpasswd && echo left || echo gone')" = gone
check "admin's share folders" test "$(vm stat -c '%U:%a' /var/srv/users/admin)" = admin:700
check "SSH on (keys were given), keys only" test "$(vm systemctl is-enabled sshd.service)" = enabled
# DIST-008: services answer on their health endpoints.
check "media server answers (/health)" vm "curl -fsSk https://127.0.0.1:8487/health"
# UI-086: the name given to the installer is the one the apps show.
check "the media server has the name of the installer" python3 -c 'import json,sys; assert json.load(sys.stdin)["name"]=="kinolune-test"' \
    <<< "$(vm "curl -fsSk https://127.0.0.1:8487/api/v1/web/info")"
check "admin answers (/healthz)" vm "curl -fsSk https://127.0.0.1/healthz"
if [[ "${VM_SECURE_BOOT:-0}" == 1 ]]; then
    # SecureBoot EFI variable: 4 attribute bytes, then 1 = on.
    check "booted with Secure Boot on" test "$(vm "od -An -tu1 /sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c" | awk '{print $NF}')" = 1
fi
if [[ "${VM_TPM:-0}" == 1 ]]; then
    check "TPM 2.0 present" vm "test -c /dev/tpmrm0"
fi
if (( HDDS > 0 )); then
    check "the ${HDDS} SATA disks are seen and left empty" \
        test "$(vm "lsblk -dno NAME,PTTYPE,FSTYPE -I 8 | awk 'NF==1' | wc -l")" = "${HDDS}"
fi
if [[ -n "${VM_SMB_PORT:-}" ]]; then
    read -r -a smb_exec <<< "${SMB_EXEC:-smbclient}"
    check "smbclient with the installer's password (Media, Users/admin)" \
        "${smb_exec[@]}" -p "${VM_SMB_PORT}" -m SMB3 -U 'admin%kinolune-test-pw' //127.0.0.1/Users -c 'put /etc/hostname admin/from-install-test.txt'
    if "${smb_exec[@]}" -p "${VM_SMB_PORT}" -m SMB3 -N //127.0.0.1/Media -c ls >/dev/null 2>&1; then
        die "FAILED: anonymous access to Media"
    fi
    log "OK anonymous access to Media refused"
fi

# --- the encrypted disk (DIST-022) ------------------------------------------------------------
if [[ "${VM_ENCRYPT}" == 1 ]]; then
    # It came up over SSH without anybody at the console: the TPM opened the disk.
    source_of() { vm "findmnt -no SOURCE $1" | sed 's/\[.*//'; }
    check "the system is on the encrypted volume" test "$(source_of /sysroot) $(source_of /var)" = "/dev/mapper/kinolune-root /dev/mapper/kinolune-root"
    check "the data partition is encrypted too" test "$(source_of /var/srv/data/media)" = /dev/mapper/kinolune-data
    check "both partitions are LUKS" test "$(vm "blkid -s TYPE -o value /dev/nvme0n1p3 /dev/nvme0n1p4" | tr '\n' ' ')" = "crypto_LUKS crypto_LUKS "
    check "TRIM goes through to the disk" vm "dmsetup table kinolune-root | grep -q allow_discards"
    check "the key files are for root alone" test "$(vm "stat -c '%a %U' /etc/cryptsetup-keys.d /etc/cryptsetup-keys.d/*" | tr '\n' ' ')" = "700 root 600 root 600 root "
    check "install.json says it" vm "grep -q '\"encrypted\": true' /var/lib/alpha/install.json"
    check "kinolune-disk-key: the TPM opens the disk" grep -q "opens it at the start" <<< "$(vm /usr/libexec/alpha/kinolune-disk-key status)"
    # Without the tokens: cryptsetup asks the TPM first, and it would open the disk with any key.
    opens() { vm "printf %s '$1' | cryptsetup open --test-passphrase --disable-external-tokens --key-file - $2" 2>/dev/null; }
    # The firmware must measure, or the TPM would open the disk whatever the state of Secure Boot
    # (OVMF without the TPM drivers, as Fedora's 2 MB files, does not).
    pcr7() { vm cat /sys/class/tpm/tpm0/pcr-sha256/7; }
    pcr7_installed="$(pcr7)"
    check "the firmware measures Secure Boot into PCR 7" grep -qv '^0*$' <<< "${pcr7_installed}"
    # The machine is started again after a change; it asks for the recovery key once, and the
    # start waits for it, however long that takes.
    asks_once() { # NAME SECONDS CHANGE...
        local name="$1" seconds="$2"; shift 2
        vm systemctl poweroff || true
        for _ in $(seq 1 60); do "${QEMU_EXEC_ARR[@]}" sh -c "kill -0 \$(cat '${W}/qemu.pid') 2>/dev/null" || break; sleep 2; done
        vm_stop
        "${QEMU_EXEC_ARR[@]}" "$@"
        vm_start "${name}" \
            -drive "file=${W}/target.raw,format=raw,if=none,id=nvm,cache=unsafe" \
            -device "nvme,serial=${NVME_SERIAL},drive=nvm"
        python3 "${DISTRO_DIR}/tests/serial_answer.py" "${W}/serial.sock" 300 "${seconds}" \
            '(?i)(passphrase|password|recovery key)[^\n]*(kinolune-root|root)[^\n]*:' "${RECOVERY_KEY}" || die "FAILED: ${name}: no question for the recovery key"
        wait_ssh
        vm systemctl is-system-running --wait >/dev/null || true
    }
    after_key() {
        check "$1: started with the recovery key" test "$(source_of /sysroot)" = /dev/mapper/kinolune-root
        check "$1: the data partition is there too" test "$(source_of /var/srv/data/media)" = /dev/mapper/kinolune-data
        check "$1: the TPM has got its key again" grep -q "opens it at the start" <<< "$(vm /usr/libexec/alpha/kinolune-disk-key status)"
        vm systemctl reboot || true
        sleep 20
        wait_ssh
        check "$1: the next start asked nothing" test "$(source_of /sysroot)" = /dev/mapper/kinolune-root
    }
    log "The TPM is another one, as after a change of the board; two minutes at the question"
    asks_once another-tpm 120 rm -rf "${W}/tpm"
    after_key "another TPM"
    if [[ -n "${OVMF_VARS_OFF}" ]]; then
        log "Secure Boot is turned off in the firmware"
        asks_once secure-boot-off 1 cp "${OVMF_VARS_OFF}" "${W}/OVMF_VARS.fd"
        check "PCR 7 is another one" test "$(pcr7)" != "${pcr7_installed}"
        after_key "Secure Boot off"
    fi
    NEW_KEY="$(vm /usr/libexec/alpha/kinolune-disk-key recovery | grep -oE '([a-z]{8}-){7}[a-z]{8}')"
    for p in 3 4; do
        check "partition ${p}: the new recovery key opens it" opens "${NEW_KEY}" "/dev/nvme0n1p${p}"
        if opens "${RECOVERY_KEY}" "/dev/nvme0n1p${p}"; then die "FAILED: partition ${p}: the old recovery key still works"; fi
    done
    log "OK the old recovery key does not work any more"
    check "the recovery key is nowhere on the disk" vm "! grep -rqsF '${NEW_KEY}' /etc /var/lib /var/log && ! journalctl --no-pager | grep -qF '${NEW_KEY}'"
    check "SELinux denied nothing around the disk" test -z \
        "$(vm "journalctl --no-pager _TRANSPORT=audit | grep -E 'avc: +denied' | grep -E 'crypt|tpm|disk-key'" || true)"
    if [[ "${ONLY_ENCRYPT:-0}" == 1 ]]; then
        log "ALL CHECKS OF THE ENCRYPTED DISK PASSED"
        exit 0
    fi
fi

# --- calls to the admin API -----------------------------------------------------------------
# admin.sh METHOD PATH [JSON]: one call to the admin API as admin; prints the
# body, fails on an HTTP error.
cat > "${W}/admin.sh" <<'ADMIN'
#!/bin/bash
set -euo pipefail
A=https://127.0.0.1
c=(curl -sSk -b /root/admin.cookie -c /root/admin.cookie -H 'Content-Type: application/json' -H "Origin: ${A}")
# The session of the last call if it is still there: a log-in per call would
# run into the admin's limit on log-ins (10 a minute).
csrf="$("${c[@]}" "${A}/api/v1/session" | grep -o '"csrf_token":"[^"]*"' | cut -d'"' -f4 || true)"
if [[ -z "${csrf}" ]]; then
    csrf="$("${c[@]}" --data '{"username":"admin","password":"kinolune-test-pw"}' "${A}/api/v1/session" |
        grep -o '"csrf_token":"[^"]*"' | cut -d'"' -f4)"
fi
args=(-X "$1")
[[ -n "${3:-}" ]] && args+=(-H "X-CSRF-Token: ${csrf}" --data "$3")
code="$("${c[@]}" -o /root/admin-out.json -w '%{http_code}' --max-time 340 "${args[@]}" "${A}$2")"
cat /root/admin-out.json
echo
[[ "${code}" =~ ^2 ]] || { echo "HTTP ${code}" >&2; exit 1; }
ADMIN
# admin METHOD PATH [JSON]: admin.sh on the VM, the JSON quoted for its shell
# (ssh joins the arguments into one command line).
admin() { vm "bash /root/admin.sh $1 $2 $(printf '%q' "${3:-}")"; }
# pool_state NAME: the pool's health state from the admin API.
pool_state() {
    admin GET /api/v1/storage | python3 -c '
import json, sys
d = json.load(sys.stdin)
p = [x for x in d["pools"] if x["name"] == sys.argv[1]]
print((p[0].get("health") or {}).get("state", "none") if p else "none")' "$1"
}
wait_pool() { # wait_pool NAME STATE SECONDS
    local start s=""
    start=$(date +%s)
    while (( $(date +%s) - start < $3 )); do
        s="$(pool_state "$1" 2>/dev/null || true)"
        [[ "${s}" == "$2" ]] && return 0
        sleep 5
    done
    die "pool $1 is '${s}', expected '$2' (see ${W}/admin.log)"
}
# notices FILE: the notices of the admin, saved in FILE.
notices() { admin GET /api/v1/notices > "$1" 2>/dev/null; }
# notice_time FILE CODE: when the notice with this code came last, "" when there is none.
notice_time() {
    python3 -c '
import json, sys
try:
    listed = json.load(open(sys.argv[1]))["notices"] or []
except ValueError:
    listed = []
print(max((n["last"] for n in listed if n["code"] == sys.argv[2]), default=""))' "$1" "$2"
}

# --- 5b. a data pool through the admin API (DIST-015) ---------------------------------------
# RAID 5 from the three empty SATA disks ("balanced"), built by the storage
# helper; it survives a restart, and the media server's library sees it.
if (( HDDS >= 3 )); then
    cat > "${W}/pool.sh" <<'POOL'
#!/bin/bash
set -euo pipefail
A=https://127.0.0.1
c=(curl -sSk -b /root/admin.cookie -c /root/admin.cookie -H 'Content-Type: application/json' -H "Origin: ${A}")
csrf="$("${c[@]}" --data '{"username":"admin","password":"kinolune-test-pw"}' "${A}/api/v1/session" |
    grep -o '"csrf_token":"[^"]*"' | cut -d'"' -f4)"
[[ -n "${csrf}" ]] || { echo "no admin session" >&2; exit 1; }
info="$("${c[@]}" "${A}/api/v1/storage")"
ids="$(grep -o '"disks":\[.*' <<< "${info}" | grep -oE '"id":"[^"]*kinolunehdd[123]"' | cut -d'"' -f4 | sed 's/.*/"&"/' | paste -sd, -)"
echo "candidates: ${ids}"
[[ "$(tr -cd , <<< "${ids}" | wc -c)" == 2 ]] || { echo "expected 3 candidate disks: ${info}" >&2; exit 1; }
"${c[@]}" -H "X-CSRF-Token: ${csrf}" --data "{\"goal\":\"balanced\",\"disks\":[${ids}]}" "${A}/api/v1/storage/plan"
echo
code="$("${c[@]}" -o /root/pool-create.json -w '%{http_code}' -H "X-CSRF-Token: ${csrf}" --max-time 340 \
    --data "{\"name\":\"media\",\"goal\":\"balanced\",\"disks\":[${ids}],\"admin_password\":\"kinolune-test-pw\"}" \
    "${A}/api/v1/storage/pools")"
cat /root/pool-create.json
echo
if [[ "${code}" != 201 ]]; then
    echo "create: HTTP ${code}" >&2
    journalctl -u 'alpha-admin-storage@*' -u alpha-admin --no-pager -n 40 -o cat >&2
    exit 1
fi
"${c[@]}" "${A}/api/v1/storage"
POOL
    vm_put "${W}/admin.sh" /root/admin.sh
    vm_put "${W}/pool.sh" /root/pool.sh
    vm bash /root/pool.sh | tee "${W}/pool.txt" || die "FAILED: pool through the admin API (see ${W}/pool.txt)"
    check "the pool reports RAID 5" grep -q 'mdadm raid5' "${W}/pool.txt"
    check "md array: RAID 5 on 3 disks" test "$(vm "mdadm --detail /dev/md/media | sed -n 's/ *Raid Level : //p;s/ *Raid Devices : //p' | tr '\n' ' '")" = "raid5 3 "
    check "pool mounted" test "$(vm findmnt -no FSTYPE /var/srv/pools/media)" = btrfs
    check "pool subvolumes" test "$(vm "btrfs subvolume list /var/srv/pools/media | awk '{print \$NF}' | sort | tr '\n' ' '")" = "backups media photos "
    check "media subvolume in the media folder" grep -q 'subvol=/media' <<< "$(vm findmnt -no OPTIONS /var/srv/media/media)"
    vm "echo pool-ok > /var/srv/media/media/from-the-pool.txt"
    vm systemctl reboot || true
    sleep 15
    wait_ssh
    vm systemctl is-system-running --wait >/dev/null || true
    check "pool mounted after a restart" test "$(vm findmnt -no FSTYPE /var/srv/media/media)" = btrfs
    check "file kept on the pool" test "$(vm cat /var/srv/media/media/from-the-pool.txt)" = pool-ok
    # The media server runs as a dynamic user in alpha-users: the same here.
    check "the media server's user reads the pool" test "$(vm "systemd-run -q --wait --pipe -p DynamicUser=yes -p SupplementaryGroups=alpha-users cat /var/srv/media/media/from-the-pool.txt")" = pool-ok
    # SRV-030: the owner deletes a film of the pool from the app; under SELinux here,
    # everything else about it is film-keeper.sh.
    vm "mkdir -p '/var/srv/media/media/Solaris (1972)' && head -c 90000 /dev/urandom > '/var/srv/media/media/Solaris (1972)/Solaris.1972.mkv'"
    vm "cat > /root/film_api.py" < "${DISTRO_DIR}/tests/film_api.py"
    vm "python3 -I /root/film_api.py add" > "${W}/film.txt" || true
    check "a film of the pool goes to the trash of the pool" \
        vm "python3 -I /root/film_api.py delete Solaris false | grep ^200 && ls /var/srv/media/media/.kinolune-trash/*/Solaris*/Solaris.1972.mkv && test ! -e /var/srv/media/.kinolune-trash"
    check "the keeper of films runs, the server cannot change them" \
        vm "systemctl is-active alpha-media-keeper && journalctl -b -u alpha-media | grep 'changes files only in its own folders'"
    vm "rm -rf /var/srv/media/media/.kinolune-trash"
    # The first sync goes on over the restart: when it ends, nothing may be left to say
    # about the pool (the steps below restart the machine three more times).
    vm "mdadm --wait /dev/md/media" || true
    for _ in $(seq 1 30); do
        notices "${W}/notices-synced.json" && ! grep -q '"key":"raid:media"' "${W}/notices-synced.json" && break
        sleep 5
    done
    check "no failure notice after the first sync" sh -c "! grep -q '\"key\":\"raid:media\"' '${W}/notices-synced.json'"
    check "no failed units with the pool" test -z "$(vm systemctl --failed --no-legend --plain | grep -v '^$' || true)"
fi

if [[ "${ONLY_MIRROR:-0}" != 1 ]]; then # steps 6-10, not indented
# --- 6. the installed system follows the registry -----------------------------------------
vm "printf '[[registry]]\nlocation = \"10.0.2.2:${REGISTRY_PORT}\"\ninsecure = true\n' \
    > /etc/containers/registries.conf.d/50-alpha-local.conf"
"${DISTRO_DIR}/scripts/build-image.sh" "${LOCAL_REPO}:v2" "0.0.1-install.2"
"${ENGINE}" tag "${LOCAL_REPO}:v2" "${LOCAL_REPO}:dev"
"${ENGINE}" push -q "${LOCAL_REPO}:dev" >/dev/null
vm bootc upgrade --check 2>&1 | tee "${W}/upgrade-check.txt"
vm bootc status --format=json > "${W}/status-after-check.json"
# cachedUpdate is what `upgrade --check` found under the tracked tag; it must differ from the booted image.
read -r booted_digest cached < <(python3 -c 'import json,sys; s=json.load(sys.stdin)["status"]["booted"]; print(s["image"]["imageDigest"], (s.get("cachedUpdate") or {}).get("imageDigest", "-"))' \
    < "${W}/status-after-check.json")
check "bootc upgrade --check found a new image in the registry (${cached})" test "${cached}" != - -a "${cached}" != "${booted_digest}"


# --- 7. /var snapshot before the update and restore after an OS rollback (DIST-010) --------
# The media server is a stub in this image, so its "database" is a file the test writes:
# schema 1 under v1, "migrated" to schema 2 while v2 runs. The rollback is what greenboot
# does after failed health checks (bootc rollback + reboot, before boot-complete is
# confirmed); greenboot itself is DIST-011.
TOP_DEV="$(vm findmnt -no SOURCE /sysroot | sed 's/\[.*//')"
top() { vm "mkdir -p /run/t && mount -o subvolid=5 ${TOP_DEV} /run/t && { $*; }; r=\$?; umount /run/t; exit \$r"; }
api() { vm curl -fsS --unix-socket /run/alpha-updated/api.sock "$@"; }
boot_id() { vm cat /proc/sys/kernel/random/boot_id 2>/dev/null || true; }
# wait_reboot OLD_BOOT_ID: the agent pulls and stages before it reboots, so wait for a new boot.
wait_reboot() {
    local _ id
    for _ in $(seq 1 120); do
        id="$(boot_id)"
        if [[ -n "${id}" && "${id}" != "$1" ]]; then
            vm systemctl is-system-running --wait >/dev/null || true
            return 0
        fi
        sleep 5
    done
    api http://localhost/v1/status > "${W}/agent-status.json" 2>&1 || true
    vm journalctl -b -u alpha-updated --no-pager -o cat > "${W}/agent-journal.txt" 2>&1 || true
    die "no reboot within 10 minutes (see ${W}/agent-status.json, agent-journal.txt)"
}
version() { vm sed -n 's/^ALPHA_OS_VERSION=//p' /usr/share/alpha/version; }
DB=/var/lib/alpha-media-test/library.db
vm "mkdir -p ${DB%/*} && echo schema=1 > ${DB}"
check "alpha-var-restore ran on the installed system" \
    grep -q "action=nothing" <<< "$(vm journalctl -b -u alpha-var-restore.service --no-pager)"
log "Step 7: apply v2 through alpha-updated (snapshot of @var, then reboot)"
BOOT="$(boot_id)"
# ssh joins its arguments into one remote shell line: quote the JSON body for that shell.
applied=
for _ in $(seq 1 30); do
    if api -X POST -H "'Content-Type: application/json'" -d "'{\"when\":\"now\"}'" \
        http://localhost/v1/update/apply > "${W}/apply.json" 2>&1; then applied=1; break; fi
    sleep 10   # 409 while the scheduler's own check or download runs
done
[[ -n "${applied}" ]] || die "alpha-updated refused the apply: $(cat "${W}/apply.json")"
wait_reboot "${BOOT}"
check "v2 booted after the agent's apply" test "$(version)" = 0.0.1-install.2
# The agent confirms a healthy update at its first scheduler step (after ~2 min):
# stop it now, as if greenboot's required checks had not passed.
vm systemctl stop alpha-updated.service
top "cat /run/t/@var-snapshots/pending.json" | tee "${W}/var-pending.json"
check "pending marker: v2 booted, snapshot recorded" python3 -c \
    'import json,sys; p=json.load(sys.stdin); assert p["to_booted"] and p["to_version"]=="0.0.1-install.2" and p["snapshot"], p' \
    < "${W}/var-pending.json"
SNAP="$(python3 -c 'import json,sys; print(json.load(sys.stdin)["snapshot"])' < "${W}/var-pending.json")"
check "snapshot ${SNAP} is read-only" grep -q true <<< "$(top "btrfs property get -ts /run/t/@var-snapshots/${SNAP} ro")"
check "snapshot holds schema 1" test "$(top "cat /run/t/@var-snapshots/${SNAP}${DB#/var}")" = schema=1
vm "echo schema=2 > ${DB}"   # the new media server migrated its database
log "Step 7: the update fails its checks, the OS goes back to v1"
vm bootc rollback
BOOT="$(boot_id)"
vm systemctl reboot || true
wait_reboot "${BOOT}"
check "v1 booted after the rollback" test "$(version)" = 0.0.1-install.1
vm journalctl -b -u alpha-var-restore.service --no-pager | tee "${W}/var-restore.log"
check "alpha-var-restore restored /var" grep -q "action=restored" "${W}/var-restore.log"
check "database is back to schema 1" test "$(vm cat "${DB}")" = schema=1
check "/var is still the @var subvolume" grep -q "subvol=/@var" <<< "$(vm findmnt -no OPTIONS /var)"
check "/var is writable" vm "touch /var/.rw-test && rm /var/.rw-test"
top "cat /run/t/@var-snapshots/last-restore.json" | tee "${W}/var-last-restore.json"
REPL="$(python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["snapshot"]==sys.argv[1], d; print(d["replaced"])' "${SNAP}" \
    < "${W}/var-last-restore.json")"
check "replaced /var kept with schema 2" test "$(top "cat /run/t/@var-snapshots/${REPL}${DB#/var}")" = schema=2
check "no pending marker left" test -z "$(top "ls /run/t/@var-snapshots/pending.json 2>/dev/null || true")"
check "SELinux labels survived the restore" vm "ls -Zd /var/lib | grep -q var_lib_t"
check "media server (old version) answers" vm "curl -fsSk https://127.0.0.1:8487/health"
check "agent status shows the restore" python3 -c \
    'import json,sys; v=json.load(sys.stdin)["var_snapshots"]; assert v["last_restore"]["version"]=="0.0.1-install.2", v' \
    <<< "$(api http://localhost/v1/status)"
check "no failed units after the restore" test -z "$(vm systemctl --failed --no-legend --plain | grep -v '^$' || true)"

# --- 8. BUG-031: updates of a device installed from ISO 0.0.0-ci.7 ----------------------
# That ISO always passed --enforce-container-sigpolicy, so the origin says
# ostree-image-signed while the image keeps the stock policy (no project key yet).
log "Step 8: a device tracking :stable with the ostree-image-signed transport (ISO ci.7)"
"${ENGINE}" tag "${LOCAL_REPO}:v1" "${LOCAL_REPO}:stable"
"${ENGINE}" push -q "${LOCAL_REPO}:stable" >/dev/null
vm systemctl stop alpha-updated.service
# shellcheck disable=SC2016 # $o and $(…) are expanded in the VM
vm 'mount -o remount,rw /sysroot && o="$(ostree admin --print-current-dir).origin" &&
    sed -i "s|^container-image-reference=.*|container-image-reference=ostree-image-signed:docker://'"${VM_REPO}"':stable|" "$o"; r=$?;
    mount -o remount,ro /sysroot 2>/dev/null; exit $r'
check "origin as on ISO ci.7" test "$(origin)" = "ostree-image-signed:docker://${VM_REPO}:stable"
out="$(vm bootc upgrade --check 2>&1 || true)"
check "bug reproduced: bootc refuses the signed transport under the stock policy" \
    grep -q insecureAcceptAnything <<< "${out}"
log "Step 8: the fix for such devices: bootc switch to the same tag"
vm bootc switch "${VM_REPO}:stable"
BOOT="$(boot_id)"; vm systemctl reboot || true; wait_reboot "${BOOT}"
check "after the switch: v1, plain registry transport, :stable" \
    test "$(version) $(origin)" = "0.0.1-install.1 ostree-unverified-registry:${VM_REPO}:stable"

log "Step 8: publish v2 as :stable; alpha-updated (admin API) sees it"
"${ENGINE}" tag "${LOCAL_REPO}:v2" "${LOCAL_REPO}:stable"
"${ENGINE}" push -q "${LOCAL_REPO}:stable" >/dev/null
checked=
for _ in $(seq 1 30); do
    if api -X POST http://localhost/v1/update/check > "${W}/api-check.json" 2>&1; then checked=1; break; fi
    sleep 10   # 409 while the scheduler's own check runs
done
[[ -n "${checked}" ]] || die "alpha-updated refused the check: $(cat "${W}/api-check.json")"
for _ in $(seq 1 60); do
    api http://localhost/v1/update > "${W}/api-update.json"
    python3 -c 'import json,sys; u=json.load(open(sys.argv[1])); sys.exit(0 if u.get("available") and not u.get("operation") else 1)' \
        "${W}/api-update.json" && break
    sleep 5
done
check "alpha-updated reports an available update" python3 -c \
    'import json,sys; u=json.load(open(sys.argv[1])); assert u.get("available") and not u.get("last_error"), u' "${W}/api-update.json"
vm systemctl stop alpha-updated.service   # bootc is driven by hand below

log "Step 8: bootc upgrade --check, upgrade, reboot"
vm bootc upgrade --check 2>&1 | tee "${W}/upgrade-check-stable.txt"
vm bootc upgrade 2>&1 | tail -5
BOOT="$(boot_id)"; vm systemctl reboot || true; wait_reboot "${BOOT}"
check "bootc upgrade: v2 booted, still tracking :stable" \
    test "$(version) $(origin)" = "0.0.1-install.2 ostree-unverified-registry:${VM_REPO}:stable"
log "Step 8: bootc rollback, reboot"
vm systemctl stop alpha-updated.service
vm bootc rollback
BOOT="$(boot_id)"; vm systemctl reboot || true; wait_reboot "${BOOT}"
check "bootc rollback: v1 booted again" test "$(version)" = 0.0.1-install.1
# --- 9. a disk of the pool goes away: a notice within 5 minutes (DIST-016) ------------------
if (( HDDS >= 3 )); then
    victim="$(vm "lsblk -dno NAME,SERIAL | awk '/kinolunehdd2/ {print \$1}'")"
    [[ -n "${victim}" ]] || die "the second SATA disk is not there"
    log "Step 9: removing ${victim} from the pool (as if its cable were pulled)"
    # Three restarts of a healthy pool since its first sync (BUG-360: each of
    # them called it degraded, and that notice passed for the one below).
    notices "${W}/notices-healthy.json" || die "no notices from the admin"
    check "no failure notice about the healthy pool" sh -c "! grep -q '\"key\":\"raid:media\"' '${W}/notices-healthy.json'"
    vm "echo 1 > /sys/block/${victim}/device/delete"
    start=$(date +%s)
    got=""
    while (( $(date +%s) - start < 300 )); do
        if notices "${W}/notices.json" && [[ -n "$(notice_time "${W}/notices.json" raid_disk_failed)" ]]; then
            got=$(( $(date +%s) - start ))
            break
        fi
        sleep 5
    done
    check "a notice about the failed disk within 5 minutes (${got:-none} s)" test -n "${got}"
    check "the notice is critical" grep -q '"level":"critical"' "${W}/notices.json"
    check "the pool still mounted, degraded" test "$(vm findmnt -no FSTYPE /var/srv/pools/media)" = btrfs
fi

# --- 10, 11. replacing a disk through the admin (DIST-017) ----------------------------------
if (( HDDS >= 7 )); then
    whole_before="$(notice_time "${W}/notices.json" raid_rebuilt)"
    log "Step 10: RAID 5 — the fourth disk takes the place of the removed one"
    wait_pool media degraded 120   # the kernel settles the array a moment after the disk goes
    log "OK the admin sees the RAID 5 pool degraded"
    admin POST /api/v1/storage/pools/media/replace \
        '{"disk":"QEMU-HARDDISK-kinolunehdd4","admin_password":"kinolune-test-pw"}' | tee -a "${W}/admin.log" \
        || die "FAILED: replace in RAID 5 (see ${W}/admin.log)"
    wait_pool media ok 600
    check "md array whole again: 3 working disks" test "$(vm "mdadm --detail /dev/md/media | sed -n 's/ *Working Devices : //p'")" = 3
    check "the file survived the rebuild" test "$(vm cat /var/srv/media/media/from-the-pool.txt)" = pool-ok
    # The first sync of the pool left a "whole again" notice too: wait for a
    # newer one, and for the failure notice to go.
    noticed() {
        notices "${W}/notices-after.json" || return 1
        [[ "$(notice_time "${W}/notices-after.json" raid_rebuilt)" > "${whole_before}" ]] &&
            ! grep -q '"key":"raid:media"' "${W}/notices-after.json"
    }
    for _ in $(seq 1 30); do
        noticed && break
        sleep 5
    done
    check "the rebuild noticed, the failure notice gone" noticed

fi
fi # ONLY_MIRROR

if (( HDDS >= 7 )); then
    log "Step 11: RAID 1 (btrfs) — a mirror loses a disk, the seventh takes its place"
    admin POST /api/v1/storage/pools \
        '{"name":"mirror","goal":"mirror","disks":["QEMU-HARDDISK-kinolunehdd5","QEMU-HARDDISK-kinolunehdd6"],"admin_password":"kinolune-test-pw"}' \
        | tee -a "${W}/admin.log" || die "FAILED: mirror pool (see ${W}/admin.log)"
    wait_pool mirror ok 60
    admin GET /api/v1/storage > "${W}/storage-mirror.json"
    check "mirror is btrfs raid1" grep -q 'btrfs raid1/raid1' "${W}/storage-mirror.json"
    check "the mirror's disks are not offered for a new pool" sh -c "! grep -q 'kinolunehdd6' '${W}/storage-mirror.json'"
    vm "head -c 300M /dev/urandom > /var/srv/media/mirror/big.bin && sync && cd /var/srv/media/mirror && sha256sum big.bin > /root/mirror.sha"
    # BUG-396: five times in a row, each time files are written while a disk is missing. The
    # disk that is taken out comes back empty and is the new one two rounds later.
    # Round 2: the pool is not mounted. Round 3: nor does udev call its disk ready, as after a
    # start without the other one. The system disk stays what it is in every round.
    system_disk="$(vm "btrfs filesystem show /var | grep -E 'uuid|devid.*path'  | sed 's/ FS bytes.*//; s/used .* path/path/'")"
    present=(5 6) spare=7
    # BUG-398: systemd must not have tied a mount of the pool to one of its disks.
    # systemd reads the mount table a few times a second at most: up to 3 s to see what is there.
    tied() {
        vm "for n in \$(seq 1 10); do t=\$(for u in var-srv-pools-mirror var-srv-media-mirror var-srv-media-mirror-.snapshots \
            var-srv-pools-media var-srv-media-media var-srv-media-media-.snapshots; do
            systemctl show -p BindsTo -p StopPropagatedFrom --value \$u.mount; done | grep '\.device'); [ -z \"\$t\" ] && exit; sleep 0.3; done; echo \"\$t\""
    }
    # The versions of a pool are mounted anew: once more under whatever name.
    check "not tied to a disk after the pool was made" test -z "$(tied)"
    vm "systemctl restart var-srv-media-mirror-.snapshots.mount && systemctl start kinolune-pool-mounts.service"
    check "not tied to a disk after a mount by hand" test -z "$(tied)"
    in_place() { vm "for d in pools/mirror media/mirror media/mirror/.snapshots; do mountpoint -q /var/srv/\$d || exit 1; done"; }
    for round in $(seq 1 "${MIRROR_ROUNDS:-5}"); do
        out="${present[0]}"
        victim="$(vm "lsblk -dno NAME,SERIAL | awk '/kinolunehdd${out}/ {print \$1}'")"
        # What systemd does with the mounts then, and why, goes into the journal (BUG-398).
        vm "systemctl log-level debug; echo 1 > /sys/block/${victim}/device/delete; udevadm settle; sleep 3; systemctl log-level info"
        wait_pool mirror degraded 120
        if ! in_place; then
            vm "journalctl -b --since=-40s --no-pager -o short-precise" > "${W}/bug398-round${round}.log" || true
            die "FAILED: round ${round}: systemd took the pool down with its disk (see ${W}/bug398-round${round}.log)"
        fi
        check "round ${round}: not tied to a disk after one was lost" test -z "$(tied)"
        vm "cd /var/srv/media/mirror && head -c 60M /dev/urandom > without-${round}.bin && sync && sha256sum without-${round}.bin >> /root/mirror.sha"
        if ((round == 2 || round == 3)); then
            vm "systemctl stop var-srv-media-mirror.mount var-srv-pools-mirror.mount && ! mountpoint -q /var/srv/pools/mirror"
            check "round ${round}: nothing can be written past the pool" \
                vm "! touch /var/srv/media/mirror/past 2>/dev/null && ! touch /var/srv/pools/mirror/past 2>/dev/null"
            ((round == 2)) || vm "btrfs device scan --forget; udevadm trigger --settle --action=change --subsystem-match=block; ! mountpoint -q /var/srv/pools/mirror"
        fi
        admin POST /api/v1/storage/pools/mirror/replace \
            "{\"disk\":\"QEMU-HARDDISK-kinolunehdd${spare}\",\"admin_password\":\"kinolune-test-pw\"}" | tee -a "${W}/admin.log" \
            || die "FAILED: replace in RAID 1, round ${round} (see ${W}/admin.log)"
        wait_pool mirror ok 600
        check "round ${round}: the system disk was not touched" test "${system_disk}" = \
            "$(vm "btrfs filesystem show /var | grep -E 'uuid|devid.*path'  | sed 's/ FS bytes.*//; s/used .* path/path/'")"
        check "round ${round}: the pool is mounted for everybody, with the media folder and its versions" in_place
        check "round ${round}: not tied to a disk after the replacement" test -z "$(tied)"
        check "round ${round}: the media folder can be mounted anew at once, as a restore of versions does" \
            vm "timeout 20 systemctl restart var-srv-media-mirror.mount && timeout 20 systemctl start var-srv-media-mirror-.snapshots.mount kinolune-pool-mounts.service"
        check "round ${round}: everything is in place after that" in_place
        check "round ${round}: btrfs lists two present devices" test "$(vm "btrfs filesystem show /var/srv/pools/mirror | grep -c 'devid .* path /dev/'")" = 2
        check "round ${round}: everything has its second copy" test -z \
            "$(vm "btrfs filesystem df /var/srv/pools/mirror 2>/dev/null | grep -v '^GlobalReserve' | grep -v ', RAID1: ' | grep -v 'total=0.00B' || true")"
        check "round ${round}: the files on the mirror are intact" vm "cd /var/srv/media/mirror && sha256sum --quiet -c /root/mirror.sha"
        # btrfs reserves space for every replacement and gives it back later, by itself. Nobody
        # replaces a disk every few seconds; doing so uses the disk up with reservations (BUG-420).
        ((round == ${MIRROR_ROUNDS:-5})) || { vm sync; sleep 40; }
        # The old disk is plugged in again; what is left on it must not come back to life.
        vm "for h in /sys/class/scsi_host/host*/scan; do echo '- - -' > \$h; done; udevadm settle; \
            d=\$(lsblk -dno NAME,SERIAL | awk '/kinolunehdd${out}/ {print \$1}'); test -n \"\$d\" && wipefs -aq /dev/\$d"
        present=("${present[1]}" "${spare}") spare="${out}"
    done

    for start in $(seq 1 "${LOST_STARTS:-1}"); do
    log "Step 11, start ${start} of ${LOST_STARTS:-1}: the machine is switched off, starts without one disk of the mirror, gets a new one"
    out="${present[0]}"
    vm systemctl poweroff || true
    for _ in $(seq 1 60); do "${QEMU_EXEC_ARR[@]}" sh -c "kill -0 \$(cat '${W}/qemu.pid') 2>/dev/null" || break; sleep 2; done
    vm_stop
    # The disk taken out the last time comes back empty.
    [[ -z "${WITHOUT_HDD:-}" ]] || "${QEMU_EXEC_ARR[@]}" sh -c "truncate -s 0 '${W}/hdd${WITHOUT_HDD}.raw' && truncate -s 30G '${W}/hdd${WITHOUT_HDD}.raw'"
    WITHOUT_HDD="${out}"
    vm_start without-a-disk \
        -drive "file=${W}/target.raw,format=raw,if=none,id=nvm,cache=unsafe" \
        -device "nvme,serial=${NVME_SERIAL},drive=nvm"
    wait_ssh
    vm systemctl is-system-running --wait >/dev/null || true
    check "the disk is really not there" vm "! lsblk -dno SERIAL | grep -q kinolunehdd${out}"
    check "started without a disk: the other pool is not tied to a disk after the start" test -z "$(tied)"
    check "started without a disk: nothing can be written past the pool" vm "mountpoint -q /var/srv/media/mirror || ! touch /var/srv/media/mirror/past 2>/dev/null"
    log "NOTE after the start without the disk: pool $(vm "mountpoint -q /var/srv/pools/mirror && echo mounted || echo not mounted"), system $(vm systemctl is-system-running || true)"
    wait_pool mirror degraded 180
    admin POST /api/v1/storage/pools/mirror/replace \
        "{\"disk\":\"QEMU-HARDDISK-kinolunehdd${spare}\",\"admin_password\":\"kinolune-test-pw\"}" | tee -a "${W}/admin.log" \
        || die "FAILED: replace after a start without the disk (see ${W}/admin.log)"
    wait_pool mirror ok 600
    check "started without a disk: the system disk was not touched" test "${system_disk}" = \
        "$(vm "btrfs filesystem show /var | grep -E 'uuid|devid.*path'  | sed 's/ FS bytes.*//; s/used .* path/path/'")"
    check "started without a disk: the pool is mounted for everybody, with the media folder and its versions" in_place
    check "started without a disk: not tied to a disk" test -z "$(tied)"
    check "started without a disk: btrfs lists two present devices" test "$(vm "btrfs filesystem show /var/srv/pools/mirror | grep -c 'devid .* path /dev/'")" = 2
    check "started without a disk: the files on the mirror are intact" vm "cd /var/srv/media/mirror && sha256sum --quiet -c /root/mirror.sha"
    present=("${present[1]}" "${spare}") spare="${out}"
    done
fi

# --- the recovery mode (BUG-381), last: it makes users and passwords of its own -----------
log "Last step: an administrator signs in to the rescue and emergency modes"
# The emergency mode stops everything that needs sysinit.target, SSH too, until "exit" goes on
# with the usual start: the test is a service that stays, and its answer is read afterwards.
vm_put "${DISTRO_DIR}/tests/rescue_login.py" /root/rescue_login.py
vm "printf '%s\n' '[Unit]' 'DefaultDependencies=no' 'IgnoreOnIsolate=yes' '[Service]' 'Type=exec' 'RemainAfterExit=yes' \
    'StandardOutput=file:/run/rescue-login.log' 'StandardError=inherit' \
    'ExecStart=/usr/bin/python3 -B /root/rescue_login.py' > /run/systemd/system/rescue-login-test.service && \
    systemctl daemon-reload && systemctl start --no-block rescue-login-test.service"
state=""
for _ in $(seq 1 120); do
    sleep 5
    state="$(vm systemctl show -p SubState --value rescue-login-test.service 2>/dev/null || true)"
    [[ "${state}" == exited || "${state}" == failed ]] && break
done
vm cat /run/rescue-login.log | tee "${W}/rescue-login.log" >&2 || true
[[ "${state}" == exited ]] || die "FAILED: recovery mode (${state:-no answer})"
# sulogin gives its terminal a label of its own. It may do that to a screen, not to the terminal
# this test imitates one with: only that denial is left out. vm-desktop.sh has a real screen.
check "SELinux denied nothing in the recovery mode" test -z \
    "$(vm "journalctl -b --no-pager _TRANSPORT=audit | grep -E 'avc: +denied' | grep -E 'rescue|sulogin|comm=\"(su|runuser)\"' | \
        grep -vE 'denied +\{ relabelfrom \} .*comm=\"sulogin\" .*dev=\"devpts\" .*:sulogin_t:s0 tcontext=[^ ]*:user_devpts_t:s0 tclass=chr_file'" || true)"

log "ALL CHECKS PASSED"
