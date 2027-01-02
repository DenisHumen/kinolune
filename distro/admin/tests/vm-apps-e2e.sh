#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Apps in containers (DIST-050) in a QEMU VM booted from our image:
#
#   distro/admin/tests/vm-apps-e2e.sh            # ~25 min, 12 GB
#   KNOWN=1 distro/admin/tests/vm-apps-e2e.sh    # and ten known Compose files (DIST-054), ~20 min more
#
# The checks of apps-container.sh, now with SELinux, firewalld and the limits of the
# real system, then a true restart of the computer. ONLY="jellyfin paperless" picks
# known files. Requirements as distro/tests/vm-switch-rollback.sh.
set -euo pipefail
source "$(dirname "$0")/../../scripts/lib.sh"

mkdir -p "${WORK_DIR}"
KEY="${WORK_DIR}/vm_key"
[[ -f "${KEY}" ]] || ssh-keygen -q -t ed25519 -N '' -C alpha-os-vm-test -f "${KEY}"
read -r -a qemu_exec <<< "${QEMU_EXEC:-}"
LOCAL_REPO="localhost:${REGISTRY_PORT}/alpha-os"
VM_REPO="10.0.2.2:${REGISTRY_PORT}/alpha-os"
TAG=apps-e2e
export VM_DISK_SIZE="${VM_DISK_SIZE:-30G}" VM_MEM_MB="${VM_MEM_MB:-6144}" VM_CPUS="${VM_CPUS:-4}"
SSH=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5 -o BatchMode=yes -i "${KEY}")
vm() { ssh "${SSH[@]}" -p "${VM_SSH_PORT}" root@127.0.0.1 "$@"; }

cleanup() {
    if [[ "${KEEP:-0}" == 1 ]]; then log "KEEP=1: VM and registry left running"; return; fi
    if [[ -f "${WORK_DIR}/qemu.pid" ]]; then
        "${qemu_exec[@]}" sh -c "kill \$(cat ${WORK_DIR}/qemu.pid)" 2>/dev/null || true
        rm -f "${WORK_DIR}/qemu.pid"
    fi
    "${ENGINE}" rm -fv "${REGISTRY_NAME}" >/dev/null 2>&1 || true
}
trap cleanup EXIT

up() { # up [OLD BOOT ID]
    local new
    for _ in $(seq 1 72); do
        if new="$(vm cat /proc/sys/kernel/random/boot_id 2>/dev/null)" && [[ "${new}" != "${1:-}" ]]; then
            vm "timeout 120 systemctl is-system-running --wait" >/dev/null || true
            return 0
        fi
        sleep 5
    done
    die "the VM did not come up over SSH (see ${WORK_DIR}/serial.log)"
}

"${ENGINE}" rm -fv "${REGISTRY_NAME}" >/dev/null 2>&1 || true
"${ENGINE}" run -d --name "${REGISTRY_NAME}" -p "127.0.0.1:${REGISTRY_PORT}:5000" docker.io/library/registry:3 >/dev/null
ALPHA_SIGNATURE_POLICY=off "${DISTRO_DIR}/scripts/build-image.sh" "${LOCAL_REPO}:${TAG}" 0.0.1-apps-e2e.1
"${ENGINE}" push -q "${LOCAL_REPO}:${TAG}" >/dev/null
"${ENGINE}" run --rm -v "${DISTRO_DIR}:/src:ro" -v "${WORK_DIR}:/out" "${BASE_IMAGE}" sh -ec '
    dnf -y -q install --setopt=install_weak_deps=False golang >/dev/null
    cp -a /src/admin /src/i18n /tmp/ && cd /tmp/admin
    HOME=/tmp GOTOOLCHAIN=local CGO_ENABLED=0 go build -o /out/make-app tests/make_app.go'
"${DISTRO_DIR}/scripts/make-disk.sh" "docker://${LOCAL_REPO}:${TAG}" "${VM_REPO}:${TAG}" "${WORK_DIR}/disk.raw" "${KEY}.pub"
for p in one two; do
    rm -f "${WORK_DIR}/${p}.raw"
    truncate -s 20G "${WORK_DIR}/${p}.raw"
done
VM_EXTRA_DISKS="${WORK_DIR}/one.raw ${WORK_DIR}/two.raw" "${DISTRO_DIR}/scripts/run-vm.sh" "${WORK_DIR}/disk.raw"
up
[[ "$(vm getenforce)" == Enforcing ]] || die "SELinux is not enforcing"
vm systemctl is-active --quiet firewalld || die "firewalld does not run"

vm bash -s <<'EOF2'
set -euo pipefail
useradd -m -G wheel anna
echo 'anna:Anna-pass-1' | chpasswd
useradd -M -s /usr/sbin/nologin -G alpha-users petro
# Pools as the admin leaves them: the whole disk mounted by a unit, subvolumes, labels.
for x in one:vdb two:vdc; do
    p="${x%:*}"
    mkfs.btrfs -q -f "/dev/${x#*:}"
    printf '[Unit]\nRequiresMountsFor=/var/srv/pools\n[Mount]\nWhat=UUID=%s\nWhere=/var/srv/pools/%s\nType=btrfs\nOptions=subvolid=5,noatime,nosuid,nodev\n[Install]\nWantedBy=local-fs.target\n' \
        "$(blkid -s UUID -o value "/dev/${x#*:}")" "${p}" > "/etc/systemd/system/var-srv-pools-${p}.mount"
    mkdir -p "/var/srv/pools/${p}"
done
systemctl daemon-reload
systemctl enable -q --now var-srv-pools-one.mount var-srv-pools-two.mount
for p in one two; do
    for sv in media photos shares; do
        btrfs -q subvolume create "/var/srv/pools/${p}/${sv}"
        chgrp alpha-users "/var/srv/pools/${p}/${sv}"; chmod 2775 "/var/srv/pools/${p}/${sv}"
    done
    chcon -R -t samba_share_t "/var/srv/pools/${p}"
done
mkdir -p /var/lab
EOF2
scp -q "${SSH[@]}" -P "${VM_SSH_PORT}" "${WORK_DIR}/make-app" "${DISTRO_DIR}"/admin/tests/apps_*.py root@127.0.0.1:/var/lab/
denied() { # what SELinux refused since the last question, for this test only
    vm "journalctl -b -t audit -o cat --no-pager 2>/dev/null | grep 'avc: *denied' | grep -v 'permissive=1' | sort | uniq -c | head -20" || true
}

log "Running the checks"
vm python3 -B /var/lab/apps_check.py
log "Restarting the computer"
old="$(vm cat /proc/sys/kernel/random/boot_id)"
before="$(denied)"
vm systemctl reboot || true
up "${old}"
for _ in $(seq 1 60); do
    page="$(vm curl -s -m 4 http://127.0.0.1:8099/ || true)"
    [[ "${page}" != "it's 42 100%" ]] || break
    sleep 3
done
[[ "${page}" == "it's 42 100%" ]] || { vm "systemctl list-units --no-pager 'kinolune-app*'; journalctl -b --no-pager -o cat | grep -i 'kinolune-app' | tail -40"; die "the app did not come back with the computer: ${page}"; }
log "OK the app is there after a restart of the computer"
known=0
if [[ "${KNOWN:-0}" == 1 ]]; then
    vm ONLY="'${ONLY:-}'" python3 -B /var/lab/apps_known.py || known=1
fi
refused="${before}$(denied)"
[[ -z "${refused}" ]] || printf 'SELinux refused:\n%s\n' "${refused}"
((known == 0)) || die "known Compose files failed"
log "ALL CHECKS PASSED"
