// SPDX-License-Identifier: MPL-2.0

//! The scripts that change a pool. They run in units of their own, and
//! `alpha-admin` starts the same ones: a test compares them word by word with
//! `distro/admin/internal/storage`.

// Begins every script that changes a pool. It trusts nobody: when the pool is
// not mounted, its folder is a plain one on the disk of the system, and btrfs
// would take that disk for the pool (BUG-396). The script stands inside the
// pool all the time, so nobody can unmount it between the check and the work,
// and names it ".".
//
// systemd must not expand the variables in it: --expand-environment=no.
//
// Arguments: folder, UUID, data and metadata profile ("" keeps them), and for a
// replacement the devid and the new disk; for a check both empty and the mark
// that it takes away. The last one, for a replacement, is the note that the
// pool was without the disk: with the new disk in its place it goes.
macro_rules! guard {
    () => {
        r#"set -u
mnt=$1 uuid=$2 data=${3:-} meta=${4:-} devid=${5:-} disk=${6:-} mark=${7:-} note=${8:-}
refuse() { echo "refused, nothing was changed: $1" >&2; exit 1; }
fsid() { btrfs filesystem show "$1" 2>/dev/null | sed -n 's/.* uuid: //p'; }
[ -n "$uuid" ] || refuse "the filesystem of the pool is unknown"
cd -- "$mnt" || refuse "no folder $mnt"
mountpoint -q -- "$mnt" || refuse "$mnt is not mounted"
[ "$(stat -c %d:%i .)" = "$(stat -c %d:%i -- "$mnt")" ] || refuse "$mnt was mounted anew"
[ "$(fsid .)" = "$uuid" ] || refuse "$mnt is not the pool $uuid"
for system in / /var /sysroot; do
  [ "$(fsid "$system")" != "$uuid" ] || refuse "$uuid is the filesystem of $system"
done
# Every disk of a mirror ends 2 GiB before its end: a room in which nobody can
# write. A dead disk is replaced with it; btrfs refuses without it in a full
# pool. Measured with 8 GiB to 4 TB: 1 GiB is enough, 512 MiB is not (BUG-420).
reserve=2147483648
devices() { btrfs filesystem show --raw . | sed -n 's|^[[:space:]]*devid *\([0-9]*\) size \([0-9]*\) used \([0-9]*\) path \(/dev/[^ ]*\)$|\1 \2 \3 \4|p'; }
release() { devices | while read -r id size used dev; do btrfs filesystem resize --enqueue "$id:max" . || true; done; }
# keep takes the room (again). In a pool that is too full btrfs refuses and
# changes nothing; "now" asks it even when it will most likely say so.
keep() {
  case $data in raid1*) ;; *) return 0 ;; esac
  short=0
  free=$(($(stat -f -c '%a * %S' .)))
  while read -r id size used dev; do
    [ -n "$id" ] && whole=$(blockdev --getsize64 "$dev") || continue
    [ "$whole" -ge $((8 * reserve)) ] || continue
    want=$(((whole - reserve) / 4096 * 4096))
    [ "$size" -ne "$want" ] || continue
    if [ $((size - used)) -lt $((size - want)) ] && [ "$free" -lt $((2 * reserve)) ] && [ "${1:-}" != now ]; then short=1; continue; fi
    btrfs filesystem resize --enqueue "$id:$want" . || short=1
  done <<EOF
$(devices)
EOF
  return "$short"
}
"#
    };
}

/// Takes the room for a replacement in a healthy mirror.
pub const RESERVE: &str = concat!(guard!(), r#"keep || { echo "no room"; exit 28; }"#);

/// The only place that starts a replacement or a balance; the arguments are
/// those of the guard.
pub const POOL: &str = concat!(
    guard!(),
    r#"if [ -n "$mark" ]; then
  # Both copies are compared, and the older one is put right. The mark goes only
  # after a pass that found nothing. A replacement that goes on comes first.
  while btrfs replace status -1 . | grep -q '% done'; do sleep 10; done
  for pass in 1 2 3; do
    said=$(LC_ALL=C btrfs scrub start -B . 2>&1); code=$?
    echo "$said"
    case "$code $said" in "0 "*"no errors found"*) rm -f -- "$mark"; exit 0 ;; esac
  done
  echo failed > "$mark"
  exit 1
fi
if [ -n "$devid" ]; then
  btrfs filesystem show . | grep -Eq "^[[:space:]]*devid[[:space:]]+$devid[[:space:]]" || refuse "the pool has no disk $devid"
  # One that a restart has cut off stands in the way of the next.
  case $(btrfs replace status -1 . 2>/dev/null) in *"suspended on "*) btrfs replace cancel . ;; esac
  # btrfs reserves space while it replaces, and refuses at the very start when
  # there is none ("No space left on device"); nothing has changed then. What is
  # reserved and quite empty is given back, and it is asked again. Nothing more:
  # packing half empty reservations ("usage" above 0) stopped the filesystem of
  # a nearly full pool with an error (BUG-420).
  release
  try=1 pieces= chunk=/sys/fs/btrfs/$uuid/allocation/data/chunk_size
  until said=$(LC_ALL=C btrfs replace start -B -f "$devid" "$disk" . 2>&1); do
    echo "$said" >&2
    case $said in *"No space left on device"*) ;; *) keep now; exit 1 ;; esac
    [ "$try" -lt 3 ] || { [ -z "$pieces" ] || echo "$pieces" > "$chunk"; keep now; exit 28; }
    try=$((try + 1))
    btrfs balance start -dusage=0 -musage=0 . >/dev/null 2>&1 || true
    # When files lie before the metadata on the disk (after earlier replacements, or when the
    # pool grew), btrfs reserves the whole room for files first, a tenth of the disk at once,
    # and has none for the metadata then. So it takes small pieces; if that is not enough,
    # some of the metadata moves into the room beforehand and gets its second copy at the end.
    [ -n "$pieces" ] || pieces=$(cat "$chunk" 2>/dev/null)
    echo 268435456 > "$chunk" || true
    [ "$try" != 3 ] || btrfs balance start --force -mconvert=single,limit=1 -sconvert=single . || true
    btrfs filesystem sync . || true
    sleep 1
  done
  [ -z "$pieces" ] || echo "$pieces" > "$chunk" || true
  # What was reserved goes first, so that the metadata finds its old place free.
  btrfs balance start -dusage=0 . >/dev/null 2>&1 || true
  btrfs filesystem sync . || true
  case $(cat -- "$note" 2>/dev/null) in "alone "*) rm -f -- "$note" ;; esac
  # The pool goes by the name of another disk now (BUG-398).
  [ ! -x /usr/libexec/alpha/alpha-notify ] || /usr/libexec/alpha/alpha-notify mounts || true
fi
said=0
[ -z "$data" ] || release
[ -z "$data" ] || btrfs balance start --force "-dconvert=$data,soft" "-mconvert=$meta,soft" "-sconvert=$meta,soft" . || said=$?
keep now || true
# udev has seen the new disk while it was being filled and called it not ready.
# Whoever starts a mount of the pool later would wait for it in vain.
btrfs filesystem show . | sed -n 's|.* path \(/dev/[^ ]*\)$|\1|p' | xargs -r timeout 30 udevadm trigger --settle --action=change || true
exit "$said""#
);

/// Makes the folder under a mount unwritable: without the pool a write fails
/// instead of landing on the disk of the system. The folder is reached through
/// its parent, bound without what is mounted in it.
pub const LOCK: &str = r#"set -eu
under=$(mktemp -d /run/kinolune-under.XXXXXX)
trap 'umount "$under" 2>/dev/null || true; rmdir "$under"' EXIT
mount --bind "$1" "$under"
[ -d "$under/$2" ] || exit 0
chattr +i "$under/$2""#;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn same_as_alpha_admin() {
        let health = include_str!("../../../admin/internal/storage/health.go");
        let mounts = include_str!("../../../admin/internal/storage/mounts.go");
        for (go, script) in [
            (health, guard!()),
            (health, RESERVE.strip_prefix(guard!()).unwrap()),
            (health, POOL.strip_prefix(guard!()).unwrap()),
            (mounts, LOCK),
        ] {
            assert!(
                go.contains(&format!("`{script}`")),
                "changed in Go:\n{script}"
            );
        }
    }
}
