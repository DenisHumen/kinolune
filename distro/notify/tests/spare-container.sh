#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# A disk of a btrfs mirror is lost, and alpha-notify does everything else by itself (DIST-070,
# DIST-081): it keeps the pool mounted, waits ten minutes, puts the spare disk in the place of the
# lost one and says so. The built program with its real paths, on a real btrfs under a real systemd.
#
#   distro/notify/tests/spare-container.sh     # ~1 min after the image is there, 2 GB
#
# ENGINE=docker|podman, NAME, KEEP=1 leaves the container, ALPHA_NOTIFY=the built program.
set -euo pipefail
source "$(dirname "$0")/../../scripts/lib.sh"

NAME="${NAME:-kinolune-notify-spare-test}"
"${ENGINE}" rm -fv "${NAME}" >/dev/null 2>&1 || true
[[ "${KEEP:-0}" == 1 ]] || trap '"${ENGINE}" rm -fv "${NAME}" >/dev/null 2>&1 || true' EXIT

out="$(mktemp -d)"
notify_binary "${out}/usr/libexec/alpha/alpha-notify"
log "Starting systemd of ${BASE_IMAGE%%@*} in ${NAME}"
"${ENGINE}" run -d --name "${NAME}" --privileged --cgroupns=private --tmpfs /run --tmpfs /tmp -v /var/lab \
    "${BASE_IMAGE}" /sbin/init >/dev/null
tar -C "${out}" -c . | "${ENGINE}" exec -i "${NAME}" tar -x --no-same-owner --keep-directory-symlink -C /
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
notify=/usr/libexec/alpha/alpha-notify pool=/var/srv/pools/mirror media=/var/srv/media/mirror
loops=()
trap 'umount "$media" "$pool" 2>/dev/null || true; for l in "${loops[@]}"; do losetup -d "$l" 2>/dev/null || true; done' EXIT
fail() { echo "FAIL: $*"; cat /tmp/said 2>/dev/null || true; btrfs filesystem show 2>/dev/null || true; exit 1; }
attach() { local l; l="$(losetup -f --show "$1")"; loops+=("$l"); echo "$l" > "$1.dev"; }
# Loop devices stand for disks.
cat > /usr/local/bin/lsblk <<'EOF'
#!/bin/bash
/usr/bin/lsblk "$@" | sed 's/"type": *"loop"/"type":"disk"/; s/^loop/disk/'
EOF
chmod 0755 /usr/local/bin/lsblk
export PATH="/usr/local/bin:${PATH}"

truncate -s 1100M a b; truncate -s 1200M c; attach a; attach b; attach c
mkfs.btrfs -q -f -d raid1 -m raid1 "$(cat a.dev)" "$(cat b.dev)"
uuid="$(blkid -s UUID -o value "$(cat a.dev)")"
mkdir -p "$pool" "$media" /dev/disk/by-id /var/lib/alpha/notify
mount "$(cat a.dev)" "$pool"; btrfs -q subvolume create "$pool/media"
head -c 60M /dev/urandom > "$pool/media/film"; (cd "$pool/media" && sha256sum film) > sums
umount "$pool"; btrfs device scan --forget
unit() { printf '[Unit]\nDescription=%s\n[Mount]\nWhat=/dev/disk/by-uuid/%s\nWhere=%s\nType=btrfs\nOptions=%s\n' "$3" "${uuid}" "$1" "$2" > "/etc/systemd/system/$(systemd-escape -p --suffix=mount "$1")"; }
unit "$pool" subvolid=5,compress=zstd:1,noatime "Kinolune pool mirror (btrfs raid1/raid1)"
unit "$media" subvol=media,compress=zstd:1,noatime "Kinolune pool mirror: media"
systemctl daemon-reload
ln -s "$(cat c.dev)" /dev/disk/by-id/wwn-spare
echo '{"bays":{"by-path/pci-1":2},"spares":["by-id/wwn-spare"]}' > /var/lib/alpha/disks.json

losetup -d "$(cat b.dev)"
"$notify" mounts 2>/tmp/said || fail "mounts"
(cd "$media" && sha256sum --quiet -c /var/lab/sums) || fail "the files without a disk"
! touch "$media/new" 2>/dev/null || fail "written without a disk"
echo "OK the pool is there without its disk, for reading only"

"$notify" health 2>/tmp/said || fail "health"
mark=/run/alpha-storage/broken-mirror
[[ -e "$mark" ]] || fail "nothing waits"
grep -q '"raid_degraded"' /var/lib/alpha/notify/notices.json || fail "nobody is told"
"$notify" health 2>/tmp/said || fail "health again"
[[ "$(cat /var/lib/alpha/disks.json)" == *wwn-spare* ]] || fail "the spare disk was taken at once"
touch -d '-11 min' "$mark"
"$notify" health 2>/tmp/said || fail "the spare disk"
[[ "$(cat /var/lib/alpha/disks.json)" == '{"bays":{"by-path/pci-1":2}}' ]] || fail "disks.json: $(cat /var/lib/alpha/disks.json)"
grep -q '"spare_used"' /var/lib/alpha/notify/notices.json || fail "nobody is told about the spare disk"
echo "OK the spare disk is taken after ten minutes, once"
for _ in $(seq 1 120); do
    systemctl is-active -q kinolune-replace-mirror.service || break; sleep 0.5
done
btrfs filesystem show "$pool" | grep -q "$(cat c.dev)" || fail "the spare disk is not in the pool"
! btrfs filesystem show "$pool" | grep -qi missing || fail "a disk is still missing"
"$notify" scrub 2>/tmp/said || fail "scrub"
grep -q '"msg":"scrub","pool":"mirror","errors":0,"corrected":0,"uncorrectable":0,"err":null' /tmp/said || fail "scrub found something"
btrfs filesystem df "$pool" | grep -v '^GlobalReserve' | grep -v ', RAID1: ' | grep -v 'total=0.00B' && fail "one copy"
(cd "$media" && sha256sum --quiet -c /var/lab/sums) || fail "the files"
"$notify" health 2>/tmp/said || fail "health at the end"
! grep -q '"raid_degraded"' /var/lib/alpha/notify/notices.json || fail "still told"
[[ -z "$("$notify" busy)" ]] || fail "still busy"
echo "OK both copies are there, and the notice is gone"

for d in /sys/fs/btrfs/"$uuid"/devinfo/*/scrub_speed_max; do echo 1048576 > "$d"; done # a minute
"$notify" scrub 2>/tmp/said & sleep 3
btrfs scrub status "$pool" | grep -q running || fail "the scrub does not run"
kill -TERM $!; wait $! || fail "a scrub that is stopped is no error"
btrfs scrub status "$pool" | grep -q aborted || fail "the kernel goes on with the scrub"
! grep -q '"scrub_errors"' /var/lib/alpha/notify/notices.json || fail "a stopped scrub is told as a broken pool"
echo "OK a scrub can be stopped"
EOS
log "ALL CHECKS PASSED"
