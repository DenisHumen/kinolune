#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# Snapshots and backups (DIST-027) on a real btrfs, with the real restic and
# an S3 server, in a throwaway privileged container (loop devices, mounts):
#
#   distro/admin/tests/backup-container.sh
#
# Runs the Go tests of internal/snapshots and internal/backup that are
# skipped elsewhere: versions, restore, rollback, a full pool, a mass change;
# copies to a disk and to S3 (`rclone serve s3`), a full, damaged, missing and
# hostile disk, a job that was cut off, and everything back on another
# machine whose users have other numbers. Then Samba shows the versions
# (tests/previous_versions.sh, smbclient). About 10 minutes.
# ENGINE=docker|podman, NAME=container name, KEEP=1 leaves the container.
set -euo pipefail
source "$(dirname "$0")/../../scripts/lib.sh"

NAME="${NAME:-alpha-admin-backup-test}"
"${ENGINE}" rm -f "${NAME}" >/dev/null 2>&1 || true
[[ "${KEEP:-0}" == 1 ]] || trap '"${ENGINE}" rm -f "${NAME}" >/dev/null 2>&1 || true' EXIT

log "Starting ${BASE_IMAGE%%@*} container ${NAME}"
# btrfs images need a real filesystem under them, not overlayfs.
"${ENGINE}" run -d --name "${NAME}" --privileged -v "${DISTRO_DIR}:/src/distro:ro" -v /var/lab "${BASE_IMAGE}" sleep infinity >/dev/null
"${ENGINE}" exec -i "${NAME}" bash -s <<'EOF'
set -euo pipefail
dnf -y -q install --setopt=install_weak_deps=False golang gcc pam-devel samba samba-client btrfs-progs e2fsprogs restic rclone util-linux procps-ng >/dev/null
export GOTOOLCHAIN=local GOFLAGS="-trimpath -mod=readonly -buildvcs=false" GOCACHE=/var/lab/gocache GOPATH=/var/lab/gopath TMPDIR=/var/lab/tmp
mkdir -p "${TMPDIR}" /var/lab/s3/bucket
cp -a /src/distro/admin /var/lab/admin
(rclone serve s3 --auth-key AKTEST,SKTEST1234567890 --addr 127.0.0.1:8098 /var/lab/s3 >/var/lab/s3.log 2>&1 &)
sleep 2
cd /var/lab/admin
ALPHA_BTRFS_TEST=1 ALPHA_S3_TEST="http://127.0.0.1:8098 bucket AKTEST SKTEST1234567890" \
    go test -count=1 -v ./internal/snapshots ./internal/backup | grep -E '^(---|ok|FAIL|PASS|\s+\S+_test.go)' | tee /var/lab/go.log
if grep -q -- '^--- SKIP\|FAIL' /var/lab/go.log; then exit 1; fi
bash tests/previous_versions.sh /src/distro/rootfs
EOF
log "ALL CHECKS PASSED"
