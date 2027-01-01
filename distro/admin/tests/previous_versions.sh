#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# "Previous Versions" (DIST-027): our smb.conf over a real pool, its versions
# seen and fetched by smbclient as Windows does it (inside
# backup-container.sh; needs root, btrfs-progs, samba, samba-client).
#   tests/previous_versions.sh ROOTFS
set -euo pipefail
rootfs="$1"
top=/var/srv/pools/tank
media=/var/srv/media/tank
img="${TMPDIR:-/var/tmp}/versions.img"
die() { echo "FAIL $*" >&2; exit 1; }
cleanup() { pkill -x smbd || true; umount -R "${media}" "${top}" 2>/dev/null || true; rm -f "${img}"; }
trap cleanup EXIT

truncate -s 1G "${img}"
mkfs.btrfs -q -f "${img}"
mkdir -p "${top}" "${media}"
mount -o loop,noatime "${img}" "${top}"
btrfs -q subvolume create "${top}/media"
mkdir -p "${top}/snapshots/media"
dev="$(findmnt -no SOURCE "${top}" | head -1)"
mount -o subvol=media,noatime "${dev}" "${media}"
groupadd -f alpha-users
groupadd -f alpha-admin
id anna >/dev/null 2>&1 || useradd -m -G alpha-users,wheel anna
chgrp alpha-users "${media}" /var/srv/media
chmod 2775 "${media}" /var/srv/media
mkdir -p "${media}/.snapshots"
mount -o bind,ro "${top}/snapshots/media" "${media}/.snapshots"

install -D -m 0644 "${rootfs}/etc/samba/smb.conf" /etc/samba/smb.conf
install -D -m 0644 "${rootfs}/etc/samba/smb.conf.d/kinolune.conf" /etc/samba/smb.conf.d/kinolune.conf
mkdir -p /var/lib/samba/private /run/samba /var/log/samba /var/srv/users /var/srv/timemachine
printf 'pw\npw\n' | smbpasswd -a -s anna >/dev/null
testparm -s --suppress-prompt >/dev/null 2>&1 || die "testparm refuses the configuration"
smbd -D
smb() { smbclient -m SMB3 -U anna%pw //127.0.0.1/Media -c "$1" 2>&1; }
for _ in $(seq 30); do smb quit >/dev/null && break; sleep 0.5; done

cd "$(mktemp -d)"
echo "first version" > v1
echo "second, longer version" > v2
smb 'mkdir tank/docs; put v1 tank/docs/report.txt' >/dev/null
sync
btrfs -q subvolume snapshot -r "${top}/media" "${top}/snapshots/media/20261220T100000Z"
smb 'put v2 tank/docs/report.txt' >/dev/null
sync
btrfs -q subvolume snapshot -r "${top}/media" "${top}/snapshots/media/20261221T100000Z"
smb 'del tank/docs/report.txt' >/dev/null

out="$(smb 'allinfo tank/docs')"
for v in 2026.12.20 2026.12.21; do
    grep -q "@GMT-${v}-10.00.00" <<< "${out}" || die "no version of ${v}: ${out}"
done
smb 'get tank/@GMT-2026.12.20-10.00.00/docs/report.txt back1' >/dev/null
smb 'get tank/@GMT-2026.12.21-10.00.00/docs/report.txt back2' >/dev/null
[[ "$(cat back1)" == "$(cat v1)" ]] || die "the first version came back different"
[[ "$(cat back2)" == "$(cat v2)" ]] || die "the second version came back different"
smb 'put back1 tank/docs/report.txt' >/dev/null
[[ "$(cat "${media}/docs/report.txt")" == "first version" ]] || die "not restored"
echo "OK a deleted file came back from its previous version"

refused() { # what it would mean, then the client's command
    local out
    out="$(smb "$2" || true)"
    [[ "${out}" == *NT_STATUS* ]] || die "$1: ${out}"
}
[[ "$(smb 'cd tank; ls')" != *.snapshots* ]] || die ".snapshots is visible"
refused ".snapshots was renamed" 'cd tank; rename .snapshots gone'
refused ".snapshots was removed" 'cd tank; rmdir .snapshots'
refused "wrote into a version" 'put v1 tank/@GMT-2026.12.20-10.00.00/docs/evil.txt'
[[ -d "${media}/.snapshots/20261220T100000Z" ]] || die "the versions are gone"
echo "OK a client can neither see, rename, remove nor write the versions' folder"

# The personal folders: everybody sees the versions of their own only.
id boris >/dev/null 2>&1 || useradd -m -G alpha-users boris
printf 'pw\npw\n' | smbpasswd -a -s boris >/dev/null
home=/var/srv/users
versions=/var/srv/system/snapshots/users
install -d -m 0700 -o anna -g anna "${home}/anna"
mkdir -p "${versions}"
mine() { smbclient -m SMB3 -U "$1%pw" //127.0.0.1/Users -c "$2" 2>&1; }
mine anna 'put v1 anna/diary.txt' >/dev/null
cp -a "${home}" "${versions}/20261222T100000Z"
mine anna 'put v2 anna/diary.txt' >/dev/null
[[ "$(mine anna 'allinfo anna/diary.txt')" == *@GMT-2026.12.22-10.00.00* ]] || die "no version of a personal file: $(mine anna 'allinfo anna/diary.txt')"
mine anna 'get anna/@GMT-2026.12.22-10.00.00/diary.txt back3' >/dev/null || true
mine anna 'get @GMT-2026.12.22-10.00.00/anna/diary.txt back3' >/dev/null || true
[[ "$(cat back3)" == "$(cat v1)" ]] || die "the personal version came back different"
out="$(mine boris 'get @GMT-2026.12.22-10.00.00/anna/diary.txt stolen' || true)"
[[ ! -s stolen && "${out}" == *NT_STATUS* ]] || die "boris reads the old diary of anna: ${out}"
echo "OK personal folders have versions, each person only their own"
