#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Snapshots and backups (DIST-027) on a real btrfs, with the real restic and
# an S3 server, in a throwaway privileged container (loop devices, mounts):
#
#   distro/admin/tests/backup-container.sh
#
# Runs the Go tests of internal/snapshots and internal/backup that are
# skipped elsewhere: versions, restore, rollback, a full pool, a mass change;
# an attack at every hour of the day, a pool full of today's files, a power cut
# at every step of a restore, a clock years ahead; copies to a disk and to S3
# (`rclone serve s3`) and to another NAS over SFTP (a real sshd), a full, damaged, missing and hostile disk, one that
# stops answering in the middle (device mapper), a job that was cut off or
# stopped, and everything back on another machine whose users have other
# numbers. Then Samba shows the versions
# (tests/previous_versions.sh, smbclient). 15 to 40 minutes, mostly waiting for
# disks.
# RUN=regexp runs only those Go tests, SAMBA=1 the Samba part after them too.
# ENGINE=docker|podman, NAME=container name, KEEP=1 leaves the container.
set -euo pipefail
source "$(dirname "$0")/../../scripts/lib.sh"

NAME="${NAME:-alpha-admin-backup-test}"
"${ENGINE}" rm -fv "${NAME}" >/dev/null 2>&1 || true
[[ "${KEEP:-0}" == 1 ]] || trap '"${ENGINE}" rm -fv "${NAME}" >/dev/null 2>&1 || true' EXIT

log "Starting ${BASE_IMAGE%%@*} container ${NAME}"
# btrfs images need a real filesystem under them, not overlayfs.
"${ENGINE}" run -d --name "${NAME}" --privileged -v "${DISTRO_DIR}:/src/distro:ro" -v /var/lab "${BASE_IMAGE}" sleep infinity >/dev/null
"${ENGINE}" exec -i -e "RUN=${RUN:-.}" -e "SAMBA=${SAMBA:-0}" "${NAME}" bash -s <<'EOF'
set -euo pipefail
# The tests take more loop devices than the container saw when it started.
for i in $(seq 0 63); do [[ -e "/dev/loop$i" ]] || mknod "/dev/loop$i" b 7 "$i"; done
dnf -y -q install --setopt=install_weak_deps=False golang gcc pam-devel samba samba-client btrfs-progs e2fsprogs restic rclone openssh-server openssh-clients device-mapper util-linux procps-ng >/dev/null
export GOTOOLCHAIN=local GOFLAGS="-trimpath -mod=readonly -buildvcs=false" GOCACHE=/var/lab/gocache GOPATH=/var/lab/gopath TMPDIR=/var/lab/tmp
mkdir -p "${TMPDIR}" /var/lab/s3/bucket
cp -a /src/distro/admin /var/lab/admin
# go.mod replaces the shared strings module with ../i18n.
cp -a /src/distro/i18n /var/lab/i18n
# The program that hands ssh a password is looked for beside the module.
mkdir -p /var/lab/rootfs/usr/libexec
cp -a /src/distro/rootfs/usr/libexec/alpha /var/lab/rootfs/usr/libexec/
(rclone serve s3 --auth-key AKTEST,kinolune-lab-only --addr 127.0.0.1:8098 /var/lab/s3 >/var/lab/s3.log 2>&1 &)
# Another NAS: a user with a password and a folder on a small disk.
SFTP_PASSWORD="lab-$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
useradd -m backup-lab
echo "backup-lab:${SFTP_PASSWORD}" | chpasswd
mkdir -p /home/backup-lab/small /run/sshd
chown backup-lab: /home/backup-lab
mount -t tmpfs -o size=100m,uid="$(id -u backup-lab)" none /home/backup-lab/small
ssh-keygen -A >/dev/null
/usr/sbin/sshd -p 8022 -o ListenAddress=127.0.0.1 -o PasswordAuthentication=yes
sleep 2
cd /var/lab/admin
ALPHA_BTRFS_TEST=1 ALPHA_S3_TEST="http://127.0.0.1:8098 bucket AKTEST kinolune-lab-only" \
    ALPHA_SFTP_TEST="127.0.0.1 8022 backup-lab ${SFTP_PASSWORD}" \
    go test -run "${RUN}" -timeout 90m -count=1 -v ./internal/snapshots ./internal/backup | grep -E '^(---|ok|FAIL|PASS|\s+\S+_test.go)' | tee /var/lab/go.log
if grep -q -- '^--- SKIP\|FAIL' /var/lab/go.log; then exit 1; fi
# Our key is for files only, and it is there once.
[[ "$(grep -c '^restrict ssh-ed25519 ' /home/backup-lab/.ssh/authorized_keys)" == "$(wc -l </home/backup-lab/.ssh/authorized_keys)" ]]
[[ "${RUN}" == . || "${SAMBA}" == 1 ]] || exit 0
bash tests/previous_versions.sh /src/distro/rootfs
EOF
log "ALL CHECKS PASSED"
