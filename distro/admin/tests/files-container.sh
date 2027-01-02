#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Files in the browser (DIST-049): the real web daemon and its helpers behind their
# sockets with their sandbox, systemd, smbd, PAM and two pools on real btrfs, in a
# container:
#
#   distro/admin/tests/files-container.sh       # ~4 min, 4 GB
#
# tests/files_check.py logs in over HTTPS as three people and compares what each may
# do with what smbclient says: a big upload that is cut off, parts of a film, the
# trash, versions, moves between disks, links that lead out, forged requests.
# SELinux is only in the VM (vm-admin-e2e.sh).
# ENGINE=docker|podman, NAME=container name, KEEP=1 leaves the container.
set -euo pipefail
source "$(dirname "$0")/../../scripts/lib.sh"

NAME="${NAME:-kinolune-files-test}"
"${ENGINE}" rm -fv "${NAME}" >/dev/null 2>&1 || true
# Only the loop devices of this container go: the kernel shares them with the host.
cleanup() {
    "${ENGINE}" exec "${NAME}" sh -c 'systemctl stop smb.service; for p in one two; do dev=$(cat /var/lab/$p.dev) && umount /var/srv/pools/$p; losetup -d "$dev"; done' >/dev/null 2>&1 || true
    "${ENGINE}" rm -fv "${NAME}" >/dev/null 2>&1 || true
}
[[ "${KEEP:-0}" == 1 ]] || trap cleanup EXIT

log "Starting systemd of ${BASE_IMAGE%%@*} in ${NAME}"
"${ENGINE}" run -d --name "${NAME}" --privileged --cgroupns=private --tmpfs /run --tmpfs /tmp:exec -v /var/lab \
    -v "${DISTRO_DIR}:/src/distro:ro" "${BASE_IMAGE}" /sbin/init >/dev/null
"${ENGINE}" exec -i "${NAME}" bash -s <<'EOS'
set -euo pipefail
timeout 60 systemctl is-system-running --wait >/dev/null || true
dnf -y -q install --setopt=install_weak_deps=False golang gcc pam-devel samba samba-client python3 btrfs-progs >/dev/null
export GOTOOLCHAIN=local GOFLAGS="-trimpath -mod=readonly" GOCACHE=/var/lab/gocache GOPATH=/var/lab/gopath
cp -a /src/distro/admin /var/lab/admin
cp -a /src/distro/i18n /var/lab/i18n
mkdir -p /usr/libexec/alpha
(cd /var/lab/admin && CGO_ENABLED=1 go build -tags pam -o /usr/libexec/alpha/ ./cmd/alpha-admin-priv ./cmd/alpha-admin-auth ./cmd/alpha-admin-files ./cmd/alpha-admin)
src=/src/distro/rootfs
install -m 0644 "${src}/etc/pam.d/alpha-admin" /etc/pam.d/alpha-admin
install -D -m 0644 "${src}/etc/samba/smb.conf" /etc/samba/smb.conf
install -d /etc/samba/smb.conf.d
systemd-sysusers "${src}/usr/lib/sysusers.d/alpha.conf" "${src}/usr/lib/sysusers.d/alpha-admin.conf"
cp "${src}/usr/lib/tmpfiles.d/alpha.conf" /usr/lib/tmpfiles.d/alpha.conf
systemd-tmpfiles --create 2>/dev/null || true
useradd -m -G wheel anna
echo 'anna:Anna-pass-1' | chpasswd
cp "${src}"/usr/lib/systemd/system/alpha-admin-{priv,storage,auth,files}{.socket,@.service} "${src}/usr/lib/systemd/system/alpha-admin.service" "${src}/usr/lib/systemd/system/alpha-admin-console.socket" /etc/systemd/system/

for i in $(seq 0 63); do [[ -e "/dev/loop$i" ]] || mknod "/dev/loop$i" b 7 "$i"; done
mount --make-rshared / # as systemd does on a machine
for p in one two; do
    truncate -s 4G "/var/lab/${p}.img"
    mkfs.btrfs -q -f "/var/lab/${p}.img"
    dev="$(losetup -f --show "/var/lab/${p}.img")"
    echo "${dev}" > "/var/lab/${p}.dev"
    printf '[Mount]\nWhat=%s\nWhere=/var/srv/pools/%s\nOptions=subvolid=5,noatime\n' "${dev}" "${p}" > "/etc/systemd/system/var-srv-pools-${p}.mount"
done
systemctl daemon-reload
# By hand, not by the units: on a busy host udev may miss a device, and they would wait for it.
for p in one two; do
    mkdir -p "/var/srv/pools/${p}"
    mount -o subvolid=5,noatime "$(cat "/var/lab/${p}.dev")" "/var/srv/pools/${p}"
done
for p in one two; do # pools as made before DIST-047: no subvolume "shares"
    for sv in media photos; do btrfs -q subvolume create "/var/srv/pools/${p}/${sv}"; done
done
systemctl start alpha-admin-{priv,storage,auth,files}.socket
/usr/libexec/alpha/alpha-admin-priv render-samba
systemctl start smb.service alpha-admin.service
EOS
log "Helpers, Samba and two pools are up; running checks"
"${ENGINE}" exec -i "${NAME}" python3 - < "${DISTRO_DIR}/admin/tests/files_check.py"
log "ALL CHECKS PASSED"
