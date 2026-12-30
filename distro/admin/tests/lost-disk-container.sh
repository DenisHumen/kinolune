#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# A btrfs mirror that starts without one of its disks (BUG-421): its files can be read, not a
# byte of the disk that is left changes, and it is whole again after a new disk or when the
# old one is back. On a real btrfs under a real systemd, ROUNDS times in a row.
#
#   distro/admin/tests/lost-disk-container.sh     # ~3 min after the image is there, 2 GB
#
# There is no udev in the container: vm-install.sh, step 11, starts a machine without the disk.
# ENGINE=docker|podman, NAME, ROUNDS (20), KEEP=1 leaves the container.
set -euo pipefail
source "$(dirname "$0")/../../scripts/lib.sh"

NAME="${NAME:-kinolune-lost-disk-test}"
"${ENGINE}" rm -fv "${NAME}" >/dev/null 2>&1 || true
[[ "${KEEP:-0}" == 1 ]] || trap '"${ENGINE}" rm -fv "${NAME}" >/dev/null 2>&1 || true' EXIT

log "Building the test"
out="$(mktemp -d)"
"${ENGINE}" run --rm -v "${DISTRO_DIR}:/src/distro:ro" -w /src/distro/admin -e CGO_ENABLED=0 \
    docker.io/library/golang:1.27 sh -c 'go test -c -o /tmp/storage.test ./internal/storage >&2 && cat /tmp/storage.test' > "${out}/storage.test"
log "Starting systemd of ${BASE_IMAGE%%@*} in ${NAME}"
"${ENGINE}" run -d --name "${NAME}" --privileged --cgroupns=private --tmpfs /run --tmpfs /tmp -v /var/lab \
    "${BASE_IMAGE}" /sbin/init >/dev/null
"${ENGINE}" exec -i "${NAME}" sh -c 'cat > /var/lab/storage.test && chmod +x /var/lab/storage.test' < "${out}/storage.test"
rm -r "${out}"
"${ENGINE}" exec -i -e ROUNDS="${ROUNDS:-20}" "${NAME}" bash -s <<'EOS'
set -euo pipefail
for _ in $(seq 1 60); do # on a busy machine systemd does not answer at once
    [[ "$(timeout 60 systemctl is-system-running --wait 2>/dev/null || true)" == @(running|degraded) ]] && break
    sleep 1
done
for i in $(seq 0 63); do [[ -e "/dev/loop$i" ]] || mknod "/dev/loop$i" b 7 "$i"; done
mount --make-rshared / # as systemd does on a machine
cd /var/lab
loops=()
trap 'umount media/mirror/.snapshots media/mirror pools/mirror 2>/dev/null || true; for l in "${loops[@]}"; do losetup -d "$l" 2>/dev/null || true; done' EXIT
fail() { echo "FAIL: round ${round:-0}: $*"; cat /tmp/said 2>/dev/null || true; findmnt -o TARGET,SOURCE,OPTIONS | grep mirror || true
    btrfs filesystem show 2>/dev/null || true; dmesg | tail -15; exit 1; }
attach() { local l; l="$(losetup -f --show "$1")"; loops+=("$l"); echo "$l" > "$1.dev"; }
detach() { losetup -d "$(cat "$1.dev")"; }
down() { umount media/mirror/.snapshots media/mirror 2>/dev/null || true; umount pools/mirror; btrfs device scan --forget; }
# What systemd starts after every mount of a pool, tried or done.
keep() { ALPHA_MOUNTS_TEST=/var/lab ./storage.test -test.run '^TestKeepMountedOnRealSystemd$' >/tmp/said 2>&1 || fail "KeepMounted"; }
state() { ALPHA_REPLACE_TEST="/var/lab ${uuid} x" ./storage.test -test.v -test.run '^TestStatusOnRealBtrfs$' 2>&1 | grep -oE '(STATE|READONLY)=.*' | tr '\n' ' '; }
is() { local s; for _ in $(seq 1 60); do s="$(state)"; [[ "$s" == "$1 " ]] && return; sleep 0.5; done; fail "the state is $s, not $1"; }
gen() { btrfs inspect-internal dump-super "$(cat "$1.dev")" | awk '$1 == "generation" {print $2}'; }
files() { (cd media/mirror && sha256sum --quiet -c /var/lab/sums) || fail "the files"; [[ -e media/mirror/.snapshots/old ]] || fail "no previous versions"; }
open_for_reading() {
    for m in pools/mirror media/mirror media/mirror/.snapshots; do mountpoint -q "$m" || fail "$m is not mounted"; done
    files
    for d in pools/mirror media/mirror; do ! touch "$d/new" 2>/dev/null || fail "written into $d"; done
}
open_for_writing() { files; touch media/mirror/new pools/mirror/new || fail "not writable"; rm media/mirror/new pools/mirror/new; }

truncate -s 1G a b; attach a; attach b
mkfs.btrfs -q -f -d raid1 -m raid1 "$(cat a.dev)" "$(cat b.dev)"
uuid="$(blkid -s UUID -o value "$(cat a.dev)")"
mkdir -p pools/mirror media/mirror checks; ln -s /run/systemd/system units
mount "$(cat a.dev)" pools/mirror
btrfs -q subvolume create pools/mirror/media; mkdir -p pools/mirror/media/.snapshots pools/mirror/snapshots/media; touch pools/mirror/snapshots/media/old
head -c 60M /dev/urandom > pools/mirror/media/film; (cd pools/mirror/media && sha256sum film) > sums
umount pools/mirror
unit() { printf '[Unit]\nDescription=%s\n[Mount]\nWhat=%s\nWhere=%s\nOptions=%s\n' "$4" "$2" "$1" "$3" > "/run/systemd/system/$(systemd-escape -p --suffix=mount "$1")"; }
top=/var/lab/pools/mirror med=/var/lab/media/mirror opt=x-systemd.device-bound=false
unit "$top" "/dev/disk/by-uuid/${uuid}" "subvolid=5,compress=zstd:1,noatime,$opt" "Kinolune pool mirror (btrfs raid1/raid1)"
unit "$med" "/dev/disk/by-uuid/${uuid}" "subvol=media,compress=zstd:1,noatime,$opt" "Kinolune pool mirror: media"
unit "$med/.snapshots" "$top/snapshots/media" "bind,ro,$opt" "Kinolune pool mirror: previous versions"
systemctl daemon-reload
keep; open_for_writing; is "STATE=ok INTERRUPTED=false MEMBERS=2 READONLY=false"

left=a lost=b
for round in $(seq 1 "${ROUNDS}"); do
    how=$((round % 3))
    if ((how == 0)); then
        # The power goes right after a file was saved: its log is on the disks. Images of them
        # taken at once are what the next start finds.
        head -c 3M /dev/urandom > media/mirror/saved; (cd media/mirror && sha256sum saved > /tmp/saved; sync saved)
        cp --sparse=always "$left" "$left.cut"; cp --sparse=always "$lost" "$lost.cut"
        down; detach "$left"; detach "$lost"; mv "$left.cut" "$left"; mv "$lost.cut" "$lost"; attach "$left"
        [[ "$(btrfs inspect-internal dump-super "$(cat "$left.dev")" | awk '$1 == "log_root" {print $2}')" != 0 ]] || fail "no log, the test proves nothing"
        grep -v ' saved$' sums > /tmp/sums || true; cat /tmp/sums /tmp/saved > sums
    else
        down; detach "$lost"
    fi
    before="$(gen "$left")"
    keep; open_for_reading; is "STATE=degraded INTERRUPTED=false MEMBERS=2 READONLY=true"
    keep; open_for_reading
    ((how == 0)) || [[ "$(gen "$left")" == "${before}" && ! -e "checks/${uuid}" ]] || fail "something was written to the disk that is left"
    if ((how == 1)); then
        echo "round ${round}: a new disk"
        rm "$lost"; truncate -s 1G "$lost"; attach "$lost"
        ALPHA_REPLACE_TEST="/var/lab ${uuid} $(cat "$lost.dev")" ./storage.test -test.run '^TestReplaceOnRealBtrfs$' >/tmp/said 2>&1 || fail "the replacement"
    else
        echo "round ${round}: the disk is back$( ((how)) || echo ', after a power cut' )"
        exec 7< media/mirror/film
        attach "$lost"; keep; open_for_reading # somebody watches the film
        exec 7<&-
        mount --bind -o ro pools/mirror/snapshots/media media/mirror/.snapshots # systemd mounted it at the same moment
        keep
    fi
    is "STATE=ok INTERRUPTED=false MEMBERS=2 READONLY=false"
    [[ ! -e "checks/${uuid}" ]] || fail "a mark is left: $(cat "checks/${uuid}")"
    open_for_writing
    # The other disk alone has everything as well.
    btrfs scrub start -B pools/mirror | grep -q 'no errors found' || fail "scrub"
    btrfs filesystem df pools/mirror | grep -v '^GlobalReserve' | grep -v ', RAID1: ' | grep -v 'total=0.00B' && fail "one copy"
    head -c 1M /dev/urandom > "media/mirror/after-${round}"; (cd media/mirror && sha256sum "after-${round}") >> sums; sync
    x="$left"; left="$lost"; lost="$x"
done
EOS
log "ALL CHECKS PASSED"
