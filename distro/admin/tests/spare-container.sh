#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# A disk of a btrfs mirror is lost, and a spare one takes its place by itself (DIST-070):
# the helper's own code on a real btrfs under a real systemd. Then a whole disk is
# overwritten with zeros.
#
#   distro/admin/tests/spare-container.sh     # ~1 min after the image is there, 2 GB
#
# There is no udev in the container and no disk that can check itself: the check and the lamp
# are tried on a machine. ENGINE=docker|podman, NAME, KEEP=1 leaves the container.
set -euo pipefail
source "$(dirname "$0")/../../scripts/lib.sh"

NAME="${NAME:-kinolune-spare-test}"
"${ENGINE}" rm -fv "${NAME}" >/dev/null 2>&1 || true
[[ "${KEEP:-0}" == 1 ]] || trap '"${ENGINE}" rm -fv "${NAME}" >/dev/null 2>&1 || true' EXIT

log "Building the tests"
out="$(mktemp -d)"
build='go test -c -o "$1/priv.test" ./internal/privhelper && go test -c -o "$1/disks.test" ./internal/disks && go test -c -o "$1/storage.test" ./internal/storage'
if command -v go >/dev/null; then
    (cd "${DISTRO_DIR}/admin" && CGO_ENABLED=0 sh -c "${build}" sh "${out}")
else
    "${ENGINE}" run --rm -v "${DISTRO_DIR}:/src/distro:ro" -v "${out}:/out" -w /src/distro/admin -e CGO_ENABLED=0 \
        docker.io/library/golang:1.27 sh -c "${build}" sh /out
fi
log "Starting systemd of ${BASE_IMAGE%%@*} in ${NAME}"
"${ENGINE}" run -d --name "${NAME}" --privileged --cgroupns=private --tmpfs /run --tmpfs /tmp -v /var/lab \
    "${BASE_IMAGE}" /sbin/init >/dev/null
tar -C "${out}" -c . | "${ENGINE}" exec -i "${NAME}" tar -x --no-same-owner -C /var/lab
rm -r "${out}"
"${ENGINE}" exec -i "${NAME}" bash -s <<'EOS'
set -euo pipefail
for _ in $(seq 1 60); do # on a busy machine systemd does not answer at once
    [[ "$(timeout 60 systemctl is-system-running --wait 2>/dev/null || true)" == @(running|degraded) ]] && break
    sleep 1
done
for i in $(seq 0 63); do [[ -e "/dev/loop$i" ]] || mknod "/dev/loop$i" b 7 "$i"; done
mount --make-rshared / # as systemd does on a machine
cd /var/lab
loops=()
trap 'umount media/mirror pools/mirror 2>/dev/null || true; for l in "${loops[@]}"; do losetup -d "$l" 2>/dev/null || true; done' EXIT
fail() { echo "FAIL: $*"; cat /tmp/said 2>/dev/null || true; btrfs filesystem show 2>/dev/null || true; exit 1; }
attach() { local l; l="$(losetup -f --show "$1")"; loops+=("$l"); echo "$l" > "$1.dev"; }

truncate -s 1100M a b; truncate -s 1200M c; attach a; attach b; attach c
mkfs.btrfs -q -f -d raid1 -m raid1 "$(cat a.dev)" "$(cat b.dev)"
uuid="$(blkid -s UUID -o value "$(cat a.dev)")"
mkdir -p pools/mirror media/mirror checks; ln -s /run/systemd/system units
mount "$(cat a.dev)" pools/mirror; btrfs -q subvolume create pools/mirror/media
head -c 60M /dev/urandom > pools/mirror/media/film; (cd pools/mirror/media && sha256sum film) > sums
umount pools/mirror; btrfs device scan --forget
unit() { printf '[Unit]\nDescription=%s\n[Mount]\nWhat=/dev/disk/by-uuid/%s\nWhere=%s\nType=btrfs\nOptions=%s\n' "$3" "${uuid}" "$1" "$2" > "/run/systemd/system/$(systemd-escape -p --suffix=mount "$1")"; }
unit /var/lab/pools/mirror subvolid=5,compress=zstd:1,noatime "Kinolune pool mirror (btrfs raid1/raid1)"
unit /var/lab/media/mirror subvol=media,compress=zstd:1,noatime "Kinolune pool mirror: media"
systemctl daemon-reload
# What a person had on the spare disk goes when it becomes one.
mkfs.ext4 -q "$(cat c.dev)"

losetup -d "$(cat b.dev)"
ALPHA_MOUNTS_TEST=/var/lab ./storage.test -test.run '^TestKeepMountedOnRealSystemd$' >/tmp/said 2>&1 || fail "KeepMounted"
ALPHA_SPARE_TEST="/var/lab $(cat c.dev)" ./priv.test -test.v -test.run '^TestRepairOnRealBtrfs$' >/tmp/said 2>&1 || fail "the spare disk"
grep -q -- '--- PASS' /tmp/said || fail "the test did not run"
for _ in $(seq 1 120); do
    systemctl is-active -q kinolune-replace-mirror.service || break; sleep 0.5
done
btrfs filesystem show pools/mirror | grep -q "$(cat c.dev)" || fail "the spare disk is not in the pool"
! btrfs filesystem show pools/mirror | grep -qi missing || fail "a disk is still missing"
btrfs scrub start -B pools/mirror | grep -q 'no errors found' || fail "scrub"
btrfs filesystem df pools/mirror | grep -v '^GlobalReserve' | grep -v ', RAID1: ' | grep -v 'total=0.00B' && fail "one copy"
(cd media/mirror && sha256sum --quiet -c /var/lab/sums) || fail "the files"
echo "OK a spare disk took the place of the lost one, both copies are there"

truncate -s 1100M d; head -c 20M /dev/urandom | dd of=d conv=notrunc status=none; attach d
ALPHA_ZERO_TEST="$(cat a.dev)" ./disks.test -test.run '^TestZeroOnRealDisk$' >/tmp/said 2>&1 && fail "a disk in use was overwritten"
(cd media/mirror && sha256sum --quiet -c /var/lab/sums) || fail "the files after that"
ALPHA_ZERO_TEST="$(cat d.dev)" ./disks.test -test.run '^TestZeroOnRealDisk$' >/tmp/said 2>&1 || fail "overwriting"
[[ "$(tr -d '\0' < d | head -c 10 | wc -c)" == 0 ]] || fail "something is left on the disk"
echo "OK a free disk is zeros from end to end, a disk in use is refused"
EOS
log "ALL CHECKS PASSED"
