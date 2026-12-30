#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# A new disk for a btrfs mirror (BUG-396) on a real btrfs under a real systemd: the code of
# the storage helper runs as a unit with the sandbox of alpha-admin-storage@.service, starts
# the replacement and ends. The replacement has to go on without it, and the state has to
# say what is true, also when it is cut off.
#
#   distro/admin/tests/replace-container.sh       # ~2 min after the image is there, 1.5 GB
#
# Kernels before 7.x finish a replacement whose process was killed, so on them the old code
# passes the first part as well; the VM test (distro/tests/vm-install.sh, step 11) has our
# kernel. FULL=1 also fills a mirror to the last byte and replaces a disk of it (BUG-420):
# ~2 min more, 40 GB on the disk for that time. ENGINE=docker|podman, NAME, KEEP=1 leaves the container.
set -euo pipefail
source "$(dirname "$0")/../../scripts/lib.sh"

NAME="${NAME:-kinolune-replace-test}"
"${ENGINE}" rm -fv "${NAME}" >/dev/null 2>&1 || true
[[ "${KEEP:-0}" == 1 ]] || trap '"${ENGINE}" rm -fv "${NAME}" >/dev/null 2>&1 || true' EXIT

log "Building the test"
out="$(mktemp -d)"
"${ENGINE}" run --rm -v "${DISTRO_DIR}:/src/distro:ro" -w /src/distro/admin -e CGO_ENABLED=0 \
    docker.io/library/golang:1.27 sh -c 'go test -c -o /tmp/storage.test ./internal/storage >&2 && cat /tmp/storage.test' > "${out}/storage.test"
log "Starting systemd of ${BASE_IMAGE%%@*} in ${NAME}"
"${ENGINE}" run -d --name "${NAME}" --privileged --cgroupns=private --tmpfs /run --tmpfs /tmp -v /var/lab \
    -v "${DISTRO_DIR}:/src/distro:ro" "${BASE_IMAGE}" /sbin/init >/dev/null
"${ENGINE}" exec -i "${NAME}" sh -c 'cat > /var/lab/storage.test && chmod +x /var/lab/storage.test' < "${out}/storage.test"
rm -r "${out}"
"${ENGINE}" exec -i -e FULL="${FULL:-0}" "${NAME}" bash -s <<'EOS'
set -euo pipefail
for _ in $(seq 1 60); do # on a busy machine systemd does not answer at once
    [[ "$(timeout 60 systemctl is-system-running --wait 2>/dev/null || true)" == @(running|degraded) ]] && break
    sleep 1
done
for i in $(seq 0 63); do [[ -e "/dev/loop$i" ]] || mknod "/dev/loop$i" b 7 "$i"; done
mount --make-rshared / # as systemd does on a machine; in a container mounts would not reach the sandbox
cd /var/lab && mkdir -p pools/mirror media units
loops=()
trap 'umount /var/lab/pools/mirror /var/lab/pools 2>/dev/null || true; for l in "${loops[@]}"; do losetup -d "$l" 2>/dev/null || true; done' EXIT
for i in 1 2 3; do truncate -s 1500M "d$i"; loops+=("$(losetup -f --show "d$i")"); done
mkfs.btrfs -q -f -d raid1 -m raid1 "${loops[0]}" "${loops[1]}"
uuid="$(blkid -s UUID -o value "${loops[0]}")"
mount "${loops[0]}" pools/mirror
head -c 400M /dev/urandom > pools/mirror/film && sync
btrfs -q subvolume create pools/mirror/media; mkdir -p pools/mirror/media/.snapshots pools/mirror/snapshots/media media/mirror; touch pools/mirror/snapshots/media/old
want="$(sha256sum < pools/mirror/film)"
umount pools/mirror
losetup -d "${loops[1]}" # one disk is gone
btrfs device scan --forget
mount -o degraded "${loops[0]}" pools/mirror
head -c 200M /dev/urandom > pools/mirror/later && sync # btrfs keeps one copy of this
late="$(sha256sum < pools/mirror/later)"

# The helper's own unit, with the test instead of the program.
sed -e "s|^ExecStart=.*|ExecStart=/var/lab/storage.test -test.v -test.run ^TestReplaceOnRealBtrfs\$\$|" \
    -e '/^Standard\(Input\|Output\)=socket/d' -e "/^\[Service\]/a Environment=\"ALPHA_REPLACE_TEST=/var/lab ${uuid} ${loops[2]}\"" \
    /src/distro/rootfs/usr/lib/systemd/system/alpha-admin-storage@.service > /run/systemd/system/helper.service
systemctl daemon-reload
state() { ALPHA_REPLACE_TEST="/var/lab ${uuid} ${loops[2]}" /var/lab/storage.test -test.v -test.run '^TestStatusOnRealBtrfs$' | grep -o 'STATE=.*'; }

# Between the replacement and the second copy the state is "degraded" for a moment (one_copy).
whole() { for _ in $(seq 1 120); do s="$(state)"; [[ "$s" == STATE=ok* ]] && return; sleep 0.5; done
    ALPHA_REPLACE_TEST="/var/lab ${uuid} x" ./storage.test -test.v -test.run '^TestStatusOnRealBtrfs$'; }

echo "before: $(state)"
systemctl start --wait helper.service || { journalctl -u helper.service -u kinolune-replace-mirror.service --no-pager | tail -30; echo "FAIL: the helper"; exit 1; }
[[ "$(systemctl show -p Result --value helper.service)" == success ]]
echo "the helper has ended: $(state)"
whole
[[ "$s" == "STATE=ok INTERRUPTED=false MEMBERS=2" ]] || { echo "FAIL: the pool is not whole: $s"; btrfs replace status -1 pools/mirror; exit 1; }
[[ "$(sha256sum < pools/mirror/film)" == "${want}" ]] || { echo "FAIL: the file changed"; exit 1; }
btrfs scrub start -B pools/mirror | grep -q 'no errors found' || { echo "FAIL: scrub"; exit 1; }
echo "OK the replacement went on without the helper, the files are intact"

# Cut off on the way: no word about a rebuild, and it can be started again.
umount -q media/mirror/.snapshots media/mirror || true
umount pools/mirror; losetup -d "${loops[0]}"; btrfs device scan --forget
mount -o degraded,ro "${loops[2]}" pools/mirror || { echo "FAIL: the new disk alone does not hold the pool"; exit 1; }
[[ "$(sha256sum < pools/mirror/film)$(sha256sum < pools/mirror/later)" == "${want}${late}" ]] || { echo "FAIL: files on the new disk alone"; exit 1; }
umount pools/mirror; btrfs device scan --forget
echo "OK the old disk died next: everything is on the new one"
loops[0]="$(losetup -f --show d1)"; wipefs -aq "${loops[0]}"
mount -o degraded "${loops[2]}" pools/mirror
id="$(btrfs filesystem show pools/mirror | awk '/MISSING/ {print $2; exit}')"
btrfs replace start -f "${id}" "${loops[0]}" pools/mirror
cut=
for _ in $(seq 1 200); do btrfs replace cancel pools/mirror 2>/dev/null && { cut=1; break; }; sleep 0.02; done
[[ -n "${cut}" ]] || { echo "FAIL: nothing to cancel, the machine is too fast"; exit 1; }
for _ in $(seq 1 10); do s="$(state)"; [[ "$s" == "STATE=degraded INTERRUPTED=true MEMBERS=2" ]] && break; sleep 0.5; done
[[ "$s" == "STATE=degraded INTERRUPTED=true MEMBERS=2" ]] || { echo "FAIL: after the cut-off: $s"; exit 1; }
echo "OK a cut-off replacement is said to be one"
sed -i "s|${loops[2]}\"|${loops[0]}\"|" /run/systemd/system/helper.service
systemctl daemon-reload; systemctl start --wait helper.service || { journalctl -u helper.service --no-pager | tail -20; echo "FAIL: not started again"; exit 1; }
whole
[[ "$s" == "STATE=ok INTERRUPTED=false MEMBERS=2" && "$(sha256sum < pools/mirror/film)" == "${want}" ]] || { echo "FAIL: second time: $s"; exit 1; }
echo "OK started again, the pool is whole"

# BUG-398: the pool is not mounted, as after a disk that vanished or a start without it. Its
# folder lies on another btrfs then, the system disk of a real machine, smaller than the new
# disk, so that btrfs itself would not refuse. That one must stay as it is.
# The disk that is gone is number 1: the system disk has that number, too.
one="$(btrfs filesystem show pools/mirror | awk '$2 == 1 {print $NF}')"
umount -q media/mirror/.snapshots media/mirror || true
umount pools/mirror; losetup -d "${one}"; btrfs device scan --forget
truncate -s 600M sys; sys="$(losetup -f --show sys)"; loops+=("${sys}")
mkfs.btrfs -q -f "${sys}"; mount "${sys}" pools; mkdir -p pools/mirror
head -c 20M /dev/urandom > pools/system && sync; system="$(sha256sum < pools/system)"
before="$(btrfs filesystem show pools | grep devid)"
truncate -s 1500M d4; new="$(losetup -f --show d4)"; loops+=("${new}")
sed -i "s|${loops[0]}\"|${new}\"|" /run/systemd/system/helper.service
systemctl daemon-reload; systemctl start --wait helper.service || { journalctl -u helper.service -u kinolune-replace-mirror.service --no-pager | tail -20; bad=1; }
whole
[[ "$(btrfs filesystem show pools | grep devid)" == "${before}" && "$(sha256sum < pools/system)" == "${system}" ]] \
    || { echo "FAIL: the disk of the system was replaced:"; echo "${before}"; btrfs filesystem show pools; exit 1; }
[[ -z "${bad:-}" && "$s" == "STATE=ok INTERRUPTED=false MEMBERS=2" ]] || { echo "FAIL: a pool that was not mounted: $s"; exit 1; }
mountpoint -q pools/mirror || { echo "FAIL: the pool is mounted for the helper only"; exit 1; }
mountpoint -q media/mirror && [[ -e media/mirror/.snapshots/old ]] || { echo "FAIL: the media folder or its versions did not come back"; exit 1; }
[[ "$(sha256sum < pools/mirror/film)" == "${want}" ]] || { echo "FAIL: the file after the third time"; exit 1; }
echo "OK a pool that was not mounted: mounted for everybody and whole, the system disk untouched"

# Everything the script of the unit has to refuse.
free="$(losetup -f --show d2)"; loops+=("${free}"); wipefs -aq "${free}"
mkdir -p pools/mirror/folder /sysroot; mount "${sys}" /sysroot
all() { btrfs filesystem show pools/mirror; btrfs filesystem show pools; }
before="$(all | grep devid)"
ALPHA_REFUSE_TEST="/var/lab/pools/mirror ${uuid} /var/lab/pools $(blkid -s UUID -o value "${sys}") ${free}" \
    ./storage.test -test.v -test.run '^TestPoolScriptRefuses$' | tee /tmp/refuse; grep -q '^--- PASS' /tmp/refuse || { echo "FAIL: not refused"; exit 1; }
[[ "$(all | grep devid)" == "${before}" && -z "$(blkid "${free}")" ]] || { echo "FAIL: a refusal changed something"; exit 1; }
umount /sysroot
echo "OK refused: a plain folder, another filesystem, that of the system, a disk the pool has not"

# BUG-398: a pool as earlier versions made it, its previous versions without the option. After a
# replacement btrfs shows it under another disk, and systemd ties the mounts to that one.
umount media/mirror/.snapshots media/mirror pools/mirror pools
a="$(losetup -f --show d1)"; b="$(losetup -f --show d2)"; c="$(losetup -f --show d3)"; loops+=("$a" "$b" "$c")
wipefs -aq "$a" "$b" "$c"; mkfs.btrfs -q -f -d raid1 -m raid1 "$a" "$b"
mkdir -p pools/mirror media/mirror
opt=x-systemd.device-bound=false top=/var/lab/pools/mirror med=/var/lab/media/mirror
mount "$a" pools/mirror; btrfs -q subvolume create pools/mirror/media; mkdir -p pools/mirror/media/.snapshots pools/mirror/snapshots/media; umount pools/mirror
unit() { printf '[Unit]\nDescription=%s\n[Mount]\nWhat=%s\nWhere=%s\nOptions=%s\n' "$4" "$2" "$1" "$3" > "/run/systemd/system/$(systemd-escape -p --suffix=mount "$1")"; }
unit "$top" "$a" "subvolid=5,noatime,$opt" "Kinolune pool mirror (btrfs raid1/raid1)"
unit "$med" "$a" "subvol=media,noatime,$opt" "Kinolune pool mirror: media"
unit "$med/.snapshots" "$top/snapshots/media" bind,ro "Kinolune pool mirror: previous versions"
systemctl daemon-reload
start() { for m in "$top" "$med" "$med/.snapshots"; do systemctl start "$(systemd-escape -p --suffix=mount "$m")"; done; }
tied() { sleep 1; for m in "$top" "$med" "$med/.snapshots"; do systemctl show -p BindsTo -p StopPropagatedFrom --value "$(systemd-escape -p --suffix=mount "$m")"; done | grep -c device || true; }
keep() { ALPHA_MOUNTS_TEST=/var/lab ./storage.test -test.run '^TestKeepMountedOnRealSystemd$' >/tmp/keep 2>&1 || { cat /tmp/keep; echo "FAIL: KeepMounted"; exit 1; }; }
start
id="$(btrfs filesystem show "$top" | awk -v d="$(findmnt -no SOURCE "$top" | sed 's/\[.*//')" '$NF == d {print $2}')"
btrfs replace start -B -f "$id" "$c" "$top" 2>/dev/null
mount -t tmpfs x /mnt 2>/dev/null || { mkdir -p /var/lab/other; mount -t tmpfs x /var/lab/other; } # systemd reads the table anew
n="$(tied)"; [[ "$n" -ge 1 ]] || { echo "FAIL: nothing is tied, the test proves nothing"; exit 1; }
keep; [[ "$(tied)" == 0 ]] || { echo "FAIL: still tied to a disk"; cat /run/mount/utab; exit 1; }
echo "OK after a replacement ${n} mounts were tied to a disk, now none"
touch "$med/written" || { echo "FAIL: the pool itself is not writable"; exit 1; }
systemctl stop "$(systemd-escape -p --suffix=mount "$med/.snapshots")" "$(systemd-escape -p --suffix=mount "$med")" "$(systemd-escape -p --suffix=mount "$top")"
! mountpoint -q "$med" && ! mountpoint -q "$top" || { echo "FAIL: still mounted"; exit 1; }
for d in "$med" "$top"; do
    if touch "$d/past-the-pool" 2>/dev/null || mkdir "$d/x" 2>/dev/null; then echo "FAIL: written past the pool into $d"; exit 1; fi
done
# Real units have the UUID; without udev here, name a disk that is still in the pool.
sed -i "s|^What=${a}\$|What=${c}|" /run/systemd/system/var-lab-*.mount; systemctl daemon-reload
start; [[ -e "$med/written" ]] || { echo "FAIL: not mounted again"; exit 1; }
echo "OK nothing can be written past a pool that is not mounted, and it mounts again"
umount "$med/.snapshots" "$med" "$top"

# BUG-420: a mirror filled to the last byte. It keeps room, so a dead disk can be replaced.
[[ "$FULL" == 1 ]] || exit 0
for before in 3 14; do
rm -f f1 f2 f3; truncate -s 24G f1 f2 f3; rm -f units/*
a="$(losetup -f --show f1)"; b="$(losetup -f --show f2)"; c="$(losetup -f --show f3)"; loops+=("$a" "$b" "$c")
mkfs.btrfs -q -f -d raid1 -m raid1 "$a" "$b"; uuid="$(blkid -s UUID -o value "$a")"; mount "$a" pools/mirror
sizes() { btrfs filesystem show --raw pools/mirror | awk '/devid.*path \/dev/ {print $4}' | sort -u | tr '\n' ' '; }
room() { ALPHA_RESERVE_TEST="/var/lab ${uuid} $1" ./storage.test -test.run '^TestReserveOnRealBtrfs$' || { echo "FAIL: room, expected $1"; btrfs filesystem show pools/mirror; exit 1; }; }
fill() { local n=0 s; for s in 512 64 8 1; do while fallocate -l "${s}M" "pools/mirror/fill-$1-$((n++))" 2>/dev/null; do :; done; done; sync; }
kept="$((22 * 1024 * 1024 * 1024)) "
head -c 300M /dev/urandom > pools/mirror/film; want="$(sha256sum < pools/mirror/film)"
fill a; room full; echo "OK a full mirror of an earlier version: said, and nothing changed"
rm -f pools/mirror/fill-a-[0-9]; sync; room ok
[[ "$(sizes)" == "$kept" ]] || { echo "FAIL: no room after files were deleted: $(sizes)"; exit 1; }
echo "OK files were deleted, the room is there"
# The metadata behind the files, as after a few replacements: btrfs gave the whole room to the
# files then, and had none for the metadata. A chunk of files takes a tenth of the disk.
rm -f pools/mirror/fill-a-*; sync; btrfs balance start -dusage=0 pools/mirror >/dev/null
fallocate -l "${before}G" pools/mirror/first; sync; btrfs balance start -f -m -s pools/mirror >/dev/null
fill b; room ok
umount pools/mirror; losetup -d "$b"; btrfs device scan --forget; mount -o degraded "$a" pools/mirror
sed -i "s|ALPHA_REPLACE_TEST=.*\"|ALPHA_REPLACE_TEST=/var/lab ${uuid} $c\"|" /run/systemd/system/helper.service
began="$(date +%s)"
systemctl daemon-reload; systemctl start --wait helper.service || { journalctl -u helper.service -u kinolune-replace-mirror.service --no-pager | tail -30; echo "FAIL: a full mirror"; exit 1; }
for _ in $(seq 1 600); do systemctl is-active -q kinolune-replace-mirror.service || break; sleep 1; done
s="$(state)"
[[ "$s" == "STATE=ok INTERRUPTED=false MEMBERS=2" && "$(sha256sum < pools/mirror/film)" == "${want}" ]] || { echo "FAIL: a full mirror: $s"; btrfs filesystem usage pools/mirror; exit 1; }
[[ "$(sizes)" == "$kept" ]] || { echo "FAIL: the room did not come back: $(sizes)"; journalctl -u kinolune-replace-mirror.service --no-pager | tail -20; btrfs filesystem usage pools/mirror; exit 1; }
refused="$(journalctl -u kinolune-replace-mirror.service --since "@${began}" --no-pager | grep -c "REPLACE_START.*No space left" || true)"
btrfs scrub start -B pools/mirror | grep -q 'no errors found' || { echo "FAIL: scrub of a full mirror"; exit 1; }
echo "OK the disk of a full mirror was replaced (${before} GB of files before the metadata, btrfs had no room ${refused} times), its files are intact, the room is there again"
umount pools/mirror; losetup -d "$a" "$c"
done
EOS
log "ALL CHECKS PASSED"
