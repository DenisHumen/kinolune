#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
# The owner deletes films from Kinolune OS (SRV-030): the real media server and
# its keeper under a real systemd with the units of the image. The Media share
# holds films of the share itself and of a btrfs pool, a disk of its own.
#   - at once and to the trash, from both; the trash is on the disk of the film;
#   - back from the trash, with a folder the people of the share may write to;
#   - films sent from the app (SRV-037) land in the share and in the pool, as
#     files the people of the share may change;
#   - the server itself cannot change a file, whatever the rights say;
#   - the keeper is out of the private shares and hears nobody but the server,
#     also after the server got another account number.
#
#   distro/tests/film-keeper.sh <alpha-media>    # the program, ~1 min
#
# No SELinux here (that is vm-install.sh). ENGINE=docker|podman, NAME, BASE,
# KEEP=1 leaves the container.
set -euo pipefail
source "$(dirname "$0")/../scripts/lib.sh"

BIN="${1:?usage: film-keeper.sh <alpha-media>}"
NAME="${NAME:-kinolune-keeper-test}"
UNITS="${DISTRO_DIR}/rootfs/usr/lib/systemd/system"
cleanup() {
    [[ "${KEEP:-0}" == 1 ]] && return 0
    "${ENGINE}" exec "${NAME}" sh -c 'umount -R /var/srv/media/pool; losetup -d "$(cat /var/lab/loop)"' >/dev/null 2>&1 || true
    "${ENGINE}" rm -fv "${NAME}" >/dev/null 2>&1 || true
    "${ENGINE}" rmi "${NAME}" >/dev/null 2>&1 || true
}
trap cleanup EXIT

log "Building the computer"
"${ENGINE}" rm -fv "${NAME}" >/dev/null 2>&1 || true
"${ENGINE}" build -q -t "${NAME}" - >/dev/null <<EOD
FROM ${BASE:-docker.io/library/fedora:43}
RUN dnf install -y -q systemd btrfs-progs python3 util-linux procps-ng curl >/dev/null && dnf clean all >/dev/null \
 && systemctl mask systemd-resolved systemd-networkd
STOPSIGNAL SIGRTMIN+3
CMD ["/usr/lib/systemd/systemd"]
EOD
"${ENGINE}" run -d --name "${NAME}" --network none --privileged --cgroupns=private --tmpfs /run --tmpfs /tmp -v /var/lab "${NAME}" >/dev/null
"${ENGINE}" exec "${NAME}" mkdir -p /usr/libexec/alpha
"${ENGINE}" exec -i "${NAME}" sh -c 'cat > /usr/libexec/alpha/alpha-media && chmod 0755 /usr/libexec/alpha/alpha-media' < "${BIN}"
for unit in alpha-media.service alpha-media-keeper.service; do
    "${ENGINE}" exec -i "${NAME}" sh -c "cat > /etc/systemd/system/${unit}" < "${UNITS}/${unit}"
done
"${ENGINE}" exec -i "${NAME}" sh -c 'cat > /var/lab/api.py' < "${DISTRO_DIR}/tests/film_api.py"
"${ENGINE}" exec -i "${NAME}" bash -s <<'EOS'
set -euo pipefail
trap 'echo "FAIL: line $LINENO: $BASH_COMMAND"' ERR
fail() { echo "FAIL: $*"; journalctl -u alpha-media -u alpha-media-keeper --no-pager -n 40; exit 1; }
ok() { echo "OK $*"; }
timeout 60 systemctl is-system-running --wait >/dev/null || true
mount --make-rshared /   # as systemd does on a machine
for g in render video alpha-users alpha-admin; do groupadd -r "$g" 2>/dev/null || true; done
useradd -G alpha-users maria
# No Kinolune OS around the server here: it keeps its own accounts (DIST-048
# is one-sign-in.sh).
mkdir -p /etc/alpha-media && printf 'ALPHA_MEDIA_SYSTEM_DOOR=\nALPHA_MEDIA_SYSTEM_PASSWORDS=\n' > /etc/alpha-media/env
cd /var/srv 2>/dev/null || { mkdir -p /var/srv && cd /var/srv; }
install -d -o root -g alpha-users -m 2775 media
install -d users users/maria timemachine
# A pool as the storage page makes it: its media folder is a disk in the
# share, with the versions of the files in it.
for i in $(seq 0 63); do [[ -e "/dev/loop$i" ]] || mknod "/dev/loop$i" b 7 "$i"; done
truncate -s 600M /var/lab/disk; losetup -f --show /var/lab/disk > /var/lab/loop; loop="$(cat /var/lab/loop)"
mkfs.btrfs -q -f "$loop"; mkdir -p /var/lab/pool media/pool
mount "$loop" /var/lab/pool
btrfs -q subvolume create /var/lab/pool/media; btrfs -q subvolume create /var/lab/pool/versions
chgrp alpha-users /var/lab/pool/media; chmod 2775 /var/lab/pool/media; mkdir /var/lab/pool/media/.snapshots
systemctl daemon-reload; systemctl start alpha-media
# After the start: a pool made while the server runs.
mount -o subvol=/media "$loop" media/pool; mount -o subvol=/versions,ro "$loop" media/pool/.snapshots
film() { mkdir -p "$1"; head -c "${3:-90000}" /dev/urandom > "$1/$2.mkv"; echo 1 > "$1/$2.ru.srt"; }
film "media/Alien (1979)" Alien.1979
film "media/Heat (1995)" Heat.1995
film "media/pool/Solaris (1972)" Solaris.1972 200M
film "media/pool/Films/Stalker (1979)" Stalker.1979
film "media/pool/Films/Ikarie (1963)" Ikarie.1963
chmod 700 media/Alien* media/pool/Solaris*; chmod 755 media/Alien* media/pool/Solaris*; chown -R maria media/Heat*
echo mine > "media/Heat (1995)/notes.docx"; echo mine > users/maria/film.mkv

up() { for _ in $(seq 60); do curl -fsk --max-time 3 https://127.0.0.1:8487/health >/dev/null && return; sleep 1; done; fail "the server does not answer"; }
api() { python3 -I /var/lab/api.py "$@"; }
up
[[ "$(api add)" == 201 ]] || fail "no library"
[[ "$(api films)" == "Alien Heat Ikarie Solaris Stalker" ]] || fail "films: $(api films)"
systemctl -q is-active alpha-media-keeper || fail "the keeper does not run"
ok "the library sees the share and the pool"

[[ "$(api delete Alien true)" == 200* ]] || fail "for good, the share: $(api delete Alien true)"
[[ ! -e "media/Alien (1979)" ]] || fail "the film is there"
[[ "$(api delete Solaris false)" == 200* ]] || fail "to the trash, the pool: $(api delete Solaris false)"
ls media/pool/.kinolune-trash/*/Solaris*/Solaris.1972.mkv >/dev/null || fail "not in the trash of the pool"
[[ ! -e media/.kinolune-trash ]] || fail "copied to the disk of the system"
[[ "$(api delete Heat false)" == 200* ]] || fail "to the trash, the share"
[[ -e "media/Heat (1995)/notes.docx" ]] || fail "a document went with the film"
[[ "$(api trash)" == *Heat.1995.mkv*"|pool/Solaris (1972)" ]] || fail "the trash: $(api trash)"
[[ "$(api delete Stalker false)" == 200* ]] || fail "to the trash, a folder of the pool"
[[ -d media/pool ]] || fail "the pool went"
ok "deleted at once and to the trash of the same disk"

[[ "$(api restore "pool/Solaris (1972)")" == 204 && -s "media/pool/Solaris (1972)/Solaris.1972.mkv" ]] || fail "not back"
where="$(api trash | tr '|' '\n' | grep Stalker || true)"
rm -r media/pool/Films
[[ "$(api restore "$where")" == 204 ]] || fail "not back in a folder that is gone"
[[ "$(stat -c '%G %a' media/pool/Films)" == "alpha-users 2775" ]] || fail "people cannot write there: $(stat -c '%U:%G %a' media/pool/Films)"
gone="$(api trash | tr '|' '\n' | grep mkv || true)"
[[ "$(api purge "$gone")" == 204 ]] || fail "not deleted from the trash"
api scan
[[ "$(api films)" == "Solaris Stalker" ]] || fail "films after all: $(api films)"
ok "back from the trash, and out of it for good"

# SRV-037: films from the app, in pieces. The one for the pool grows there.
head -c 3000000 /dev/urandom > /tmp/new.mkv
for to in "Brazil (1985)/Brazil.1985.mkv" "pool/Metropolis (1927)/Metropolis.1927.mkv"; do
    api send "$to" /tmp/new.mkv >/tmp/sent || fail "not sent: $to: $(cat /tmp/sent)"
    cmp /tmp/new.mkv "media/$to" || fail "another file: $to"
    [[ "$(stat -c '%G %a' "media/${to%/*}")" == "alpha-users 2775" ]] || fail "people cannot write there: $(stat -c '%U:%G %a' "media/${to%/*}")"
    setpriv --reuid maria --regid maria --init-groups sh -c 'mv "$1" "$1.x" && mv "$1.x" "$1" && : >> "$1"' - "media/$to" || fail "people cannot change it: $(stat -c '%U:%G %a' "media/$to")"
done
[[ -d media/pool/.kinolune-uploads ]] || fail "grew on the disk of the system"
[[ -z "$(ls media/.kinolune-uploads media/pool/.kinolune-uploads | grep mkv)" ]] || fail "pieces are left"
api send "notes/run.sh" /tmp/new.mkv >/dev/null 2>&1 && fail "took a program"
api scan
[[ "$(api films)" == "Brazil Metropolis Solaris Stalker" ]] || fail "films after sending: $(api films)"
ok "films sent from the app, the share and the pool"

as() { local unit=$1; shift; nsenter -t "$(systemctl show -p MainPID --value "$unit")" -m "$@"; }
journalctl -u alpha-media --no-pager | grep 'changes files only in its own folders' >/dev/null || fail "the server kept the right to change files"
[[ "$(systemctl show -p Result --value alpha-media)" == success ]] || fail "the server fell"
[[ "$(sed -n 's/^CapEff:\t*//p' "/proc/$(systemctl show -p MainPID --value alpha-media-keeper)/status")" == 0000000000000002 ]] || fail "the keeper has more rights than one"
for closed in users/maria/film.mkv ../lib/private/alpha-media; do
    as alpha-media-keeper test ! -r "/var/srv/$closed/." -a ! -s "/var/srv/$closed" || fail "the keeper sees $closed"
done
as alpha-media-keeper touch /var/lib/x 2>/dev/null && fail "the keeper writes outside of the share"
ask='import json,socket,sys
s=socket.socket(socket.AF_UNIX); s.connect("/run/alpha-media-keeper/keeper.sock")
s.sendall(json.dumps({"root":"/var/srv/media","step":"remove_file","path":"/pool/Solaris (1972)/Solaris.1972.mkv"}).encode()+b"\n")
try: print(s.recv(999).decode() or "silence")
except ConnectionError: print("silence")'
[[ "$(setpriv --reuid maria --regid maria --init-groups python3 -c "$ask")" == silence ]] || fail "the keeper heard somebody else"
[[ -s "media/pool/Solaris (1972)/Solaris.1972.mkv" ]] || fail "deleted for somebody else"
ok "only the server is heard, private shares stay closed"

# Another number for the account: the keeper must not remember the old one.
# The number systemd would give is taken, and the state folder is its again.
was="$(stat -c %u /var/lib/private/alpha-media)"
systemctl stop alpha-media; systemctl start alpha-media-keeper
useradd -o -u "$was" squatter; chown -R 0:0 /var/lib/private/alpha-media
systemctl start alpha-media; up
now="$(stat -c %u /var/lib/private/alpha-media)"
[[ "$was" != "$now" ]] || fail "the number is the same, nothing was tested"
[[ "$(api delete Solaris false)" == 200* ]] || fail "after another number ($was, $now): $(api delete Solaris false)"
systemctl stop alpha-media; systemctl -q is-active alpha-media-keeper && fail "the keeper stays without the server"
ok "another account number ($was, now $now)"
echo "ALL CHECKS PASSED"
EOS
