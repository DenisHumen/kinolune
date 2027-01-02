#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# A media archive of disks of different sizes (DIST-023) loses a disk and gets its files back:
# the real helper behind its socket, systemd, mergerfs, SnapRAID and btrfs on loop devices, in
# a container:
#
#   distro/admin/tests/archive-container.sh       # ~5 min, 10 GB
#
# tests/archive_check.py asks the helper as the web daemon does and compares the files after
# every step. SELinux, Samba and the image itself are only in the VM (distro/tests/vm-install.sh).
# ENGINE=docker|podman, NAME=container name, KEEP=1 leaves the container.
set -euo pipefail
source "$(dirname "$0")/../../scripts/lib.sh"

NAME="${NAME:-kinolune-archive-test}"
"${ENGINE}" rm -fv "${NAME}" >/dev/null 2>&1 || true
# Only the loop devices of this container go: the kernel shares them with the host.
cleanup() {
    "${ENGINE}" exec "${NAME}" sh -c 'systemctl stop "kinolune-*"; for m in $(findmnt -rno TARGET | grep -E "^/var/srv/(media|pools|archive)/" | sort -r); do umount -l "$m"; done; for d in $(cat /var/lab/devs); do losetup -d "$d"; done' >/dev/null 2>&1 || true
    "${ENGINE}" rm -fv "${NAME}" >/dev/null 2>&1 || true
}
[[ "${KEEP:-0}" == 1 ]] || trap cleanup EXIT

log "Starting systemd of ${BASE_IMAGE%%@*} in ${NAME}"
"${ENGINE}" run -d --name "${NAME}" --privileged --cgroupns=private --tmpfs /run --tmpfs /tmp:exec -v /var/lab \
    -v "${DISTRO_DIR}:/src/distro:ro" "${BASE_IMAGE}" /sbin/init >/dev/null
notify="$(mktemp -d)"
notify_binary "${notify}/usr/libexec/alpha/alpha-notify"
tar -C "${notify}" -c usr | "${ENGINE}" exec -i "${NAME}" tar -x --no-same-owner --keep-directory-symlink -C /
rm -r "${notify}"
"${ENGINE}" exec -i "${NAME}" bash -s <<'EOS'
set -euo pipefail
timeout 60 systemctl is-system-running --wait >/dev/null || true
dnf -y -q install --setopt=install_weak_deps=False golang gcc gcc-c++ make tar gzip pam-devel python3 btrfs-progs snapraid >/dev/null
JOBS=8 TMPDIR=/var/lab bash /src/distro/scripts/build-mergerfs.sh /
export GOTOOLCHAIN=local GOFLAGS="-trimpath -mod=readonly" GOCACHE=/var/lab/gocache GOPATH=/var/lab/gopath
cp -a /src/distro/admin /var/lab/admin
cp -a /src/distro/i18n /var/lab/i18n
mkdir -p /usr/libexec/alpha /var/lib/alpha/backup
cd /var/lab/admin
# Scripts of this test find /usr/local/bin first, as programs under systemd do: see chcon, lsblk.
sed -i 's|"PATH=/usr/sbin:|"PATH=/usr/local/bin:/usr/sbin:|' internal/privhelper/privhelper.go
grep -q 'PATH=/usr/local/bin:' internal/privhelper/privhelper.go
CGO_ENABLED=1 go build -tags pam -o /usr/libexec/alpha/alpha-admin-priv ./cmd/alpha-admin-priv
src=/src/distro/rootfs
install -m 0644 "${src}/etc/pam.d/alpha-admin" /etc/pam.d/alpha-admin
install -D -m 0644 "${src}/etc/samba/smb.conf" /etc/samba/smb.conf
install -d /etc/samba/smb.conf.d
systemd-sysusers "${src}/usr/lib/sysusers.d/alpha.conf" "${src}/usr/lib/sysusers.d/alpha-admin.conf"
cp "${src}/usr/lib/tmpfiles.d/alpha.conf" /usr/lib/tmpfiles.d/alpha.conf
systemd-tmpfiles --create 2>/dev/null || true
useradd -m -G wheel anna
echo 'anna:Anna-pass-1' | chpasswd
cp "${src}"/usr/lib/systemd/system/alpha-admin-{priv,storage}{.socket,@.service} /etc/systemd/system/
mkdir -p /usr/local/bin
# No SELinux here: chcon has nothing to label.
printf '#!/bin/sh\nexit 0\n' > /usr/local/bin/chcon; chmod 0755 /usr/local/bin/chcon

for i in $(seq 0 63); do [[ -e "/dev/loop$i" ]] || mknod "/dev/loop$i" b 7 "$i"; done
mount --make-rshared / # as systemd does on a machine
: > /var/lab/devs
n=0
for size in 4G 3G 6G 3G 3G 6G; do
    n=$((n+1))
    truncate -s "${size}" "/var/lab/d$n"
    losetup -f --show "/var/lab/d$n" >> /var/lab/devs
done
# Loop devices stand for disks, and nobody makes the links of udev here. Other loop
# devices of the host are not ours to look at.
cat > /usr/local/bin/lsblk <<'EOF'
#!/bin/bash
[[ "${!#}" == /dev/* ]] || set -- "$@" $(cat /var/lab/devs)
/usr/bin/lsblk "$@" | sed 's/"type": *"loop"/"type":"disk"/'
EOF
chmod 0755 /usr/local/bin/lsblk
mkdir -p /dev/disk/by-uuid
cat > /var/lab/links <<'EOF'
#!/bin/bash
while sleep 0.3; do
    for d in $(cat /var/lab/devs); do
        u="$(blkid -p -s UUID -o value "$d" 2>/dev/null)" && [[ -n "$u" ]] && ln -sfn "$d" "/dev/disk/by-uuid/$u"
    done
done
EOF
chmod 0755 /var/lab/links
systemd-run -q --unit=links /var/lab/links
systemctl daemon-reload
systemctl start alpha-admin-priv.socket alpha-admin-storage.socket
EOS
log "The helper and six disks are up; running checks"
"${ENGINE}" exec -i "${NAME}" python3 - < "${DISTRO_DIR}/admin/tests/archive_check.py"
log "ALL CHECKS PASSED"
