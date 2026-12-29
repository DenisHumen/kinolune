#!/usr/bin/env bash
# SPDX-License-Identifier: MPL-2.0
#
# The server sees the whole computer and stays a user of its own (SRV-028).
# A computer in a container boots systemd with Docker; anna keeps her home
# folder closed (0700), as Fedora does.
#   1. one command, then what the app asks: the first places, a folder below
#      the closed home, a library, its films;
#   2. her keys, private files and the socket of her agent stay closed, hidden
#      and system folders are neither shown nor taken;
#   3. a disk plugged in later is read and cannot be changed, not even by the
#      programs the server starts, though its rights would allow it;
#   4. the computer restarts without /run/media and without a folder of / that
#      was there at the install: the server is back;
#   5. `chmod 700 ~` later: the server names the folder and the command, and
#      after the command the films are back by themselves;
#   6. an update that fails leaves everything open as it was; --media goes back
#      to one folder and takes the pass away; --uninstall leaves no trace;
#   7. a server from before (0.1.0-alpha.3) is updated: the same data and key,
#      the same folders, nothing opened; a failed --whole-computer closes the
#      home folder again and gives the old server back; then it works;
#   8. rights that somebody had before are not woken up and come back as they
#      were; an account with the number of the server gets nothing; a computer
#      installed by root without setfacl; a disk without lists of rights; a
#      closed folder of somebody else; /home in /var, as Fedora Silverblue;
#   9. the system service: the same as 1-3, 5 and the removal; a
#      group that an earlier installer gave it is taken away.
#
#   packaging/server/test/whole-computer-smoke.sh <debian|ubuntu|fedora> <image> [name-prefix]
#
# OLD_IMAGE (default the published 0.1.0-alpha.3) and OLD_INSTALLER (a file,
# default the installer of that time from git) make the server of step 7.
# ONLY="docker" or "service" runs a half. Needs privileged containers and, to
# build the computer, the internet.
set -euo pipefail

distro=${1:?usage: whole-computer-smoke.sh <debian|ubuntu|fedora> <server image> [name-prefix]}
image=${2:?missing the server image}
prefix=${3:-kinolune-whole}
old_image=${OLD_IMAGE:-ghcr.io/denishumen/kinolune-server:0.1.0-alpha.3}
only=${ONLY:-docker service}
here=$(cd "$(dirname "$0")/.." && pwd)
ctr=$prefix-$distro
work=$(mktemp -d)
cleanup() {
    rm -rf "$work"
    [[ -n ${KEEP:-} ]] && return 0
    docker rm -fv "$ctr" >/dev/null 2>&1 || true
    docker network rm "$prefix-$distro" >/dev/null 2>&1 || true
    docker rmi "$ctr" "$prefix-probe" "$prefix-hang" >/dev/null 2>&1 || true
}
trap cleanup EXIT
fail() { echo "FAIL [$distro]: $*" >&2; exit 1; }
ok() { echo "OK [$distro]: $*"; }

apt='apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends systemd systemd-sysv dbus docker.io iptables udisks2 acl sudo curl ca-certificates iproute2 python3 bsdutils procps >/dev/null && rm -rf /var/lib/apt/lists/*'
case $distro in
debian) base=debian:trixie-slim prep=${apt/docker.io/docker.io docker-cli} disks=/media/anna ;;
ubuntu) base=ubuntu:24.04 prep=$apt disks=/media/anna ;;
fedora) base=fedora:43 disks=/run/media/anna
    prep='dnf install -y -q systemd moby-engine docker-cli udisks2 acl sudo curl iproute python3 util-linux util-linux-script procps-ng findutils >/dev/null && dnf clean all >/dev/null' ;;
*) echo "unknown distro $distro" >&2; exit 2 ;;
esac
# shared.service: on a real computer systemd makes the mounts shared; in a
# container it leaves them, and Docker must find them so when it starts.
cat > "$work/Dockerfile" <<DOCKERFILE
FROM $base
RUN $prep
RUN useradd -m -s /bin/bash anna && useradd -m -s /bin/bash boris && chmod 0700 /home/anna /home/boris \\
 && echo 'anna ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/anna \\
 && (getent group docker >/dev/null || groupadd --system docker) && usermod -aG docker anna \\
 && printf '[Unit]\\nDefaultDependencies=no\\nBefore=docker.service containerd.service\\n[Service]\\nType=oneshot\\nExecStart=/usr/bin/mount --make-rshared /\\n[Install]\\nWantedBy=sysinit.target\\n' > /etc/systemd/system/shared.service \\
 && systemctl enable docker shared && systemctl mask systemd-resolved systemd-networkd
STOPSIGNAL SIGRTMIN+3
CMD ["/usr/lib/systemd/systemd"]
DOCKERFILE
docker build -q -t "$ctr" "$work" >/dev/null || docker build --progress=plain -t "$ctr" "$work"
docker network inspect "$prefix-$distro" >/dev/null 2>&1 || docker network create --internal "$prefix-$distro" >/dev/null
docker rm -fv "$ctr" >/dev/null 2>&1 || true
docker run -d --name "$ctr" --hostname attic --network "$prefix-$distro" --privileged --cgroupns=private \
    --tmpfs /run --tmpfs /run/lock -v /var/lib/docker -v /var/lib/containerd "$ctr" >/dev/null

boot() {
    local state=
    for _ in $(seq 90); do
        state=$(docker exec "$ctr" systemctl is-system-running 2>/dev/null || true)
        [[ $state == running || $state == degraded ]] && return 0
        sleep 1
    done
    fail "systemd did not boot ($state)"
}
root() { docker exec -i "$ctr" "$@"; }
anna() { docker exec -i -u anna -e HOME=/home/anna -e LANG=C.UTF-8 -w /home/anna "$ctr" "$@"; }
# The documented line at a terminal; $1: the answer, the rest: options.
line() {
    local answer=$1; shift
    printf '%s\n' "$answer" | docker exec -i -u "${use_user:-anna}" -e HOME="${use_home:-/home/anna}" -e LANG=C.UTF-8 -e TERM=xterm-256color \
        -e KINOLUNE_IMAGE="${use_image:-good}" -e KINOLUNE_INSTALLER_URL=file:///srv/install.sh \
        -e KINOLUNE_HEALTH_TIMEOUT="${use_timeout:-90}" -w / "$ctr" \
        script -qec "cat /srv/${use_script:-install.sh} | sh -s -- --no-open $*" /dev/null
}
api() { root python3 -I /srv/api.py "$@"; }
wait_health() {
    for _ in $(seq 60); do root curl -fsk --max-time 3 https://127.0.0.1:8487/health 2>/dev/null | grep '"status":"ok"' >/dev/null && return 0; sleep 1; done
    root docker logs --tail 30 kinolune-server >&2 2>/dev/null || root journalctl -u kinolune-server --no-pager -n 30 >&2 || true
    fail "the server does not answer"
}
# The list of rights of a folder names nobody but its owner.
is_plain() { ! root getfacl -cp "$1" 2>/dev/null | grep -Eq '^(user|group):[^:]|^mask' && [[ $(root stat -c %a "$1") == "$2" ]]; }

boot
docker cp -q "$here/install-server.sh" "$ctr:/srv/install.sh"
root sh -c 'cat > /srv/api.py' <<'API'
"""What the app does: api.py <what> [arguments]; the owner is made at first use."""
import json, os, ssl, sys, time, urllib.error, urllib.parse, urllib.request as u
tls = ssl._create_unverified_context()
who = {"name": "Anna", "password": "lab only password"}
def call(method, path, body=None, key=None):
    r = u.Request("https://127.0.0.1:8487" + path, method=method, data=None if body is None else json.dumps(body).encode())
    r.add_header("Content-Type", "application/json")
    if key: r.add_header("Authorization", "Bearer " + key)
    try:
        with u.urlopen(r, context=tls, timeout=60) as a:
            raw = a.read()
            return a.status, json.loads(raw) if raw[:1] in (b"{", b"[") else raw
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode()
code, j = call("POST", "/api/v1/auth/login", who)
if code != 200:
    code, j = call("POST", "/api/v1/auth/setup", who)
    assert code == 201, (code, j)
key = (j.get("tokens") or j)["access_token"]
def folders(path): return call("GET", "/api/v1/folders?path=" + urllib.parse.quote(path), key=key)
def idle():
    for _ in range(120):
        s = call("GET", "/api/v1/libraries/status", key=key)[1]
        if not s["scan"] and not s["queued_scans"]: return s["libraries"]
        time.sleep(0.5)
    sys.exit("the scan does not end")
what, args = sys.argv[1], sys.argv[2:]
if what == "roots":
    r = call("GET", "/api/v1/folders/roots", key=key)[1]
    print("limited" if r["limited"] else "whole", *[f["path"] + ("*" if f["closed"] else "") for f in r["roots"]])
elif what == "folders":
    code, l = folders(args[0])
    print(code, *([f["path"] + ("*" if f["closed"] else "") for f in l["folders"]] if code == 200 else []))
elif what == "add":
    code, l = call("POST", "/api/v1/libraries", {"name": args[0], "path": args[1]}, key)
    if code == 201: idle()
    print(code)
elif what == "status":
    for l in idle():
        print(l["name"], l["files"], l.get("closed_folder") or "-", l.get("open_command") or "-", sep="|")
elif what == "scan":
    call("POST", "/api/v1/libraries/scan", key=key); time.sleep(1); idle()
elif what == "command":  # command <path of a library that is closed>
    print(*[l["open_command"] for l in idle() if l["path"] == args[0]])
elif what == "closed":  # closed <parent> <path>: what the picker shows for it
    print(*["disk" if f["closed_disk"] else f["open_command"] for f in folders(args[0])[1]["folders"] if f["path"] == args[1]])
elif what == "until":  # until <name> <files>: nobody presses anything
    for _ in range(60):
        n = [l["files"] for l in idle() if l["name"] == args[0]]
        if n == [int(args[1])]: sys.exit(print("yes"))
        time.sleep(1)
    print("no", n)
elif what == "delete":  # delete <title> <true: for good>
    i = [m["id"] for m in call("GET", "/api/v1/items?kind=movie&limit=500", key=key)[1]["items"] if m["title"] == args[0]]
    print(call("POST", "/api/v1/deletions", {"items": i, "permanent": args[1] == "true"}, key)[0] if i else "no such film")
elif what == "ffmpeg":  # the server runs its FFmpeg
    print(call("POST", "/api/v1/transcode/hwaccel/test", {}, key)[0])
API

# --- what anna has
root sh -s <<'HOME'
set -e
cd /home/anna
mkdir -p "Videos/Arrival (2016)" "Videos/Dune (2021)" .ssh .config/browser projects
for f in "Videos/Arrival (2016)/Arrival.2016.mkv" "Videos/Dune (2021)/Dune.2021.mkv"; do head -c 200000 /dev/urandom > "$f"; done
echo KEY > .ssh/id_ed25519; echo LOGINS > .config/browser/logins; echo MINE > diary.txt; echo OPEN > projects/notes.txt
echo GROUP > salary.txt; mkdir closed750; echo GROUP > closed750/x
ln -s ../../.ssh/id_ed25519 "Videos/Dune (2021)/Heat.1995.mkv"
chmod 700 .ssh .config; chmod 600 .ssh/id_ed25519 diary.txt
chown -R anna:anna /home/anna; chmod 640 salary.txt; chmod 750 closed750
groupadd backupers; mkdir /backup /usbfilms; echo 'root:hash' > /backup/shadow.txt
chgrp -R backupers /backup; chmod 640 /backup/shadow.txt; chmod 750 /backup
mkdir -p /data/films /var/films && head -c 100000 /dev/urandom > /data/films/Ronin.1998.mkv
head -c 100000 /dev/urandom > /var/films/Alien.1979.mkv
HOME
# Her agent, and a program whose socket is open to her group (umask 0002).
for sock in agent:0o600 program:0o775; do
    root systemd-run -q --unit "${sock%:*}" -p User=anna python3 -c "
import os, socket
at = '/home/anna/${sock%:*}.sock'
s = socket.socket(socket.AF_UNIX); s.bind(at); os.chmod(at, ${sock#*:}); s.listen()
while True: c, _ = s.accept(); c.send(b'signed'); c.close()"
done

# The probe: the good server whose «ffmpeg» tries to change films first.
cat > "$work/ffmpeg" <<'FFMPEG'
#!/bin/sh
for d in /mnt/usb /data/films /home/anna/Videos @DISKS@/DISK; do
    [ ! -d "$d" ] || { echo hacked > "$d/hacked"; } 2>/dev/null
    [ ! -f "$d/film.mkv" ] || { : > "$d/film.mkv"; rm -f "$d/film.mkv"; } 2>/dev/null
done
echo ran >> /tmp/ffmpeg-ran
exec "$0.real" "$@"
FFMPEG
sed -i "s|@DISKS@|$disks|" "$work/ffmpeg"
cat > "$work/Dockerfile.probe" <<DOCKERFILE
FROM $image
USER root
RUN mv /usr/lib/kinolune-server/ffmpeg /usr/lib/kinolune-server/ffmpeg.real
COPY --chmod=0755 ffmpeg /usr/lib/kinolune-server/ffmpeg
USER 0:0
DOCKERFILE
docker build -q -t "$prefix-probe" -f "$work/Dockerfile.probe" "$work" >/dev/null
printf 'FROM %s\nENTRYPOINT ["/bin/sh", "-c", "cd /var/lib/kinolune-server; for f in *.sqlite3 secrets.enc; do echo ruined > $f; done; sleep 600"]\n' "$image" | docker build -q -t "$prefix-hang" - >/dev/null
load() { docker save "$1" | root docker load -q >/dev/null; root docker tag "$1" "$2"; root docker tag "$1" "keep-$2"; }

# $1: a command that runs its arguments as the server.
closed_things() {
    local f
    # The last three: open to a group. The server is in no group of a person.
    for f in /home/anna/.ssh/id_ed25519 /home/anna/.config/browser/logins /home/anna/diary.txt \
        /home/anna/salary.txt /home/anna/closed750/x /backup/shadow.txt; do
        root test -s "$f" || fail "nothing to test: $f"
        $1 cat "$f" >/dev/null 2>&1 && fail "the server reads $f"
    done
    for f in agent program; do
        $1 test -S "/home/anna/$f.sock" || fail "nothing to test: $f.sock"
        $1 test -w "/home/anna/$f.sock" && fail "the server can speak to the $f of anna"
    done
    $1 ls /home/boris >/dev/null 2>&1 && fail "the server looks into the home folder of somebody else"
    $1 cat /home/anna/projects/notes.txt >/dev/null || fail "the pass does not work"
}
# The app: from the first screen to the films.
the_app() {
    local r
    r=$(api roots)
    [[ $r == "whole /home/anna /home/anna/Videos"* && $r == *" /" ]] || fail "the first places: $r"
    r=$(api folders /)
    [[ $r == 200*" /data"* && $r == *" /home"* ]] || fail "the whole computer: $r"
    for bad in /etc /proc /root /usr /var /srv/x; do [[ " $r " != *" $bad "* ]] || fail "$bad is shown"; done
    r=$(api folders /home/anna)
    [[ $r == "200 /home/anna/closed750* /home/anna/projects /home/anna/Videos" ]] || fail "the home folder: $r"
    [[ $(api folders /home) == *"/home/boris*"* && $(api folders /) == *"/backup*"* ]] || fail "a closed folder has no lock"
    for bad in /home/anna/.ssh /home/anna/.config /etc /; do
        [[ $(api add x "$bad") == 403 ]] || fail "$bad became a library"
    done
    [[ $(api folders /home/anna/.ssh) == 403 ]] || fail ".ssh is shown"
    [[ $(api add x /home/boris) == 403 ]] || fail "a closed folder became an empty library in silence"
    [[ $(api add Films /home/anna/Videos) == 201 ]] || fail "no library below the closed home folder"
    r=$(api status)
    [[ $r == "Films|"[23]"|-|-" ]] || fail "the films were not found: $r"
}
plug() { # a disk that anybody may write to
    root sh -c "mkdir -p $1 && mount -t tmpfs -o mode=0777 tmpfs $1 && echo film > $1/film.mkv && chmod 0666 $1/film.mkv"
}
# $1 as above, $2: whether the server ran its FFmpeg.
disk_later() {
    plug /mnt/usb
    plug "$disks/DISK"
    for d in /mnt/usb "$disks/DISK"; do
        for _ in 1 2 3 4 5; do $1 cat "$d/film.mkv" >/dev/null 2>&1 && break; sleep 1; done
        $1 cat "$d/film.mkv" >/dev/null || fail "a disk plugged in later is not seen: $d"
    done
    [[ $(api ffmpeg) == 200 ]] || fail "FFmpeg was not run"
    $2 || fail "the probe did not run"
    for d in /mnt/usb "$disks/DISK" /data/films /home/anna/Videos; do
        root test ! -e "$d/hacked" || fail "a program of the server wrote to $d"
    done
    for d in /mnt/usb "$disks/DISK"; do [[ $(root cat "$d/film.mkv") == film ]] || fail "a program of the server changed $d/film.mkv"; done
}
closed_later() {
    local r command
    root chmod 700 /home/anna
    r=$(api status)
    [[ $r == "Films|"*"|/home/anna|sudo setfacl -m u:$1:rx '/home/anna'" ]] || fail "a folder closed later is not named: $r"
    command=${r##*|}
    anna sh -c "$command"
    r=$(api status)
    [[ $r == "Films|"[23]"|-|-" ]] || fail "the films are not back after the command: $r"
}

# SRV-030: anna deletes her own films from the app, with nothing set up.
the_owner_deletes() {
    root sh -c 'cd /home/anna/Videos && for f in "Alien (1979)/Alien.1979" "Solaris (1972)/Solaris.1972"; do
        mkdir -p "${f%/*}"; head -c 90000 /dev/urandom > "$f.mkv"; echo 1 > "$f.ru.srt"; done; chown -R anna:anna Alien* Solaris*; chmod 700 Alien*'
    root setfacl -R -m "u:$1:rX" "/home/anna/Videos/Alien (1979)"
    api scan
    [[ $(api delete Alien true) == 200 ]] || fail "a film was not deleted for good: $(api delete Alien true)"
    [[ $(api delete Solaris false) == 200 ]] || fail "a film did not go to the trash"
    root test ! -e "/home/anna/Videos/Alien (1979)" || fail "the film is still there"
    root test ! -e "/home/anna/Videos/Solaris (1972)" || fail "the film is still in its place"
    root sh -c 'ls /home/anna/Videos/.kinolune-trash/*/Solaris*/Solaris.1972.mkv' >/dev/null || fail "the film is not in the trash"
    root rm -r /home/anna/Videos/.kinolune-trash
    api scan
}

if [[ $only == *docker* ]]; then
    load "$prefix-probe" good
    load "$prefix-hang" hang

    echo "--- [$distro] 1. one command, then the app"
    line n > "$work/no.log" && fail "went on after «no»"
    is_plain /home/anna 700 || fail "«no», and the home folder was changed"
    line y > "$work/1.log" || { cat "$work/1.log"; fail "the install failed"; }
    grep -q 'your home folder /home/anna is closed' "$work/1.log" || { cat "$work/1.log"; fail "the plan says nothing about the pass"; }
    grep -q 'not allowed to read' "$work/1.log" && { cat "$work/1.log"; fail "it says that something is closed"; }
    wait_health
    the_app
    ok "a library below a closed home folder, films found"

    echo "--- [$distro] 2. what stays closed"
    in_server() { root docker exec -u 10001 kinolune-server "$@"; }
    closed_things in_server
    [[ $(root docker inspect -f '{{.HostConfig.Privileged}} {{.HostConfig.CapDrop}} {{.HostConfig.ReadonlyRootfs}} {{.HostConfig.SecurityOpt}}' kinolune-server) == 'false [ALL] true [no-new-privileges'* ]] && [[ $(root docker exec kinolune-server sed -n -e 's/^Uid:\t*//p' -e 's/^CapEff:\t*//p' /proc/1/status | tr -s '\t\n' ' ') == '10001 10001 10001 10001 0000000000000000 ' ]] || fail "the container has more rights than it needs"
    root docker inspect -f '{{.HostConfig.GroupAdd}}' kinolune-server | grep -qw "$(root getent group docker | cut -d : -f 3)" && fail "the server got the group docker"
    [[ $(in_server id -G | tr ' ' '\n' | grep -vx 10001 | tr '\n' ' ') == '' ]] || fail "the server is in groups: $(in_server id)"
    ok "keys, private files, files and sockets of her group, the backup, the home folder of boris"

    echo "--- [$distro] 3. a disk plugged in later"
    root docker logs kinolune-server 2>&1 | grep 'changes files only in its own folders' >/dev/null || fail "the server kept the right to change files"
    disk_later in_server "in_server grep -q ran /tmp/ffmpeg-ran"
    root docker exec -u 10001 kinolune-server sh -c 'echo x > /mnt/usb/control' 2>/dev/null && echo "    (the mount alone would let it write)" || echo "    (the mount refuses it as well)"
    ok "read, and changed by nobody"

    echo "--- [$distro] 4. restart"
    root rmdir /usbfilms
    docker restart "$ctr" >/dev/null
    boot
    wait_health
    [[ $(api status) == "Films|"[23]"|-|-" ]] || fail "the films are gone after a restart"
    root test -d /run/media || fail "no /run/media"
    plug "$disks/DISK"
    sleep 1
    in_server cat "$disks/DISK/film.mkv" >/dev/null || fail "the pass to the disks did not survive a restart"
    ok "the server is back without /run/media and /usbfilms, disks are seen"

    echo "--- [$distro] 5. closed later"
    closed_later 10001
    the_owner_deletes 10001
    root chmod 700 /home/anna
    line y > "$work/5.log" || { cat "$work/5.log"; fail "the install command does not run again"; }
    grep -q 'not allowed to read' "$work/5.log" && { cat "$work/5.log"; fail "the installer does not open what it opened before"; }
    wait_health
    [[ $(api until Films "$(api status | cut -d '|' -f 2)") == yes ]] && [[ $(api status) == "Films|"[23]"|-|-" ]] || fail "the install command did not open the folder again: $(api status)"
    film="/home/anna/Videos/Arrival (2016)/Arrival.2016.mkv"
    root chmod 600 "$film"
    api scan
    [[ $(api status) == "Films|"[23]"|$film|sudo setfacl -m u:10001:r '$film'" ]] || fail "a closed film is not named: $(api status)"
    anna sh -c "$(api command /home/anna/Videos)"
    [[ $(api status) == "Films|"[23]"|-|-" ]] || fail "the film is still closed: $(api status)"
    root setfacl -b "$film"; root chmod 644 "$film"
    ok "named, with the command; opened by it and by the installer, and the films are back; a closed film too"

    echo "--- [$distro] 6. failed update, --media, uninstall"
    use_image=hang use_timeout=5 line y > "$work/6.log" && fail "a broken update was called a success"
    wait_health
    [[ $(api status) == "Films|"[23]"|-|-" ]] || fail "a failed update closed the home folder"
    line y --media /home/anna/Videos > "$work/6b.log" || { cat "$work/6b.log"; fail "no way back to one folder"; }
    wait_health
    [[ $(api roots) == "limited /home/anna/Videos" ]] || fail "--media shows more: $(api roots)"
    [[ $(api status) == "Films|"[23]"|-|-" ]] || fail "--media does not read the folder below the closed home: $(api status)"
    in_server ls /home/anna/projects >/dev/null 2>&1 && fail "--media shows the rest of the home folder"
    is_plain /home/anna 700 || fail "--media left the pass: $(root getfacl -cp /home/anna)"
    line y --whole-computer --media /var/films > "$work/6c.log" || { cat "$work/6c.log"; fail "no --whole-computer"; }
    wait_health
    [[ $(api roots) == "whole /home/anna"*" /var/films"* ]] || fail "--whole-computer: $(api roots)"
    [[ $(api add Alien /var/films) == 201 ]] || fail "a folder that anna named is refused"
    line y > "$work/6e.log" || { cat "$work/6e.log"; fail "no update"; }
    wait_health
    [[ $(api status) == *"Alien|1|-|-"* ]] || fail "the update forgot the folder that anna named: $(api status)"
    line y --uninstall --purge --yes > "$work/6d.log" || { cat "$work/6d.log"; fail "no removal"; }
    is_plain /home/anna 700 || fail "the pass stayed: $(root getfacl -cp /home/anna)"
    root test ! -e /etc/tmpfiles.d/kinolune-server.conf || fail "tmpfiles.d stayed"
    root sh -c "umount $disks/DISK 2>/dev/null; rmdir $disks/DISK $disks 2>/dev/null; true"
    line y > /dev/null && line y --uninstall --purge --yes > /dev/null || fail "not installed once more"
    root test ! -e "$disks" || fail "the folder of the disks stayed: $disks"
    ok "back to one folder, forth and away without a trace"

    echo "--- [$distro] 7. a server from before"
    if [[ -n ${OLD_INSTALLER:-} ]]; then cp "$OLD_INSTALLER" "$work/old.sh"; else
        old_commit=f0d8b7c553f824139acf01e0377fff22983e9270
        # A checkout of CI has the newest commit only.
        git -C "$here" cat-file -e "$old_commit^{commit}" 2>/dev/null || git -C "$here" fetch -q --depth 1 https://github.com/DenisHumen/kinolune.git "$old_commit"
        git -C "$here" show "$old_commit:packaging/server/install-server.sh" > "$work/old.sh"
    fi
    docker cp -q "$work/old.sh" "$ctr:/srv/old.sh"
    docker image inspect "$old_image" >/dev/null 2>&1 || docker pull -q "$old_image" >/dev/null
    load "$old_image" old
    use_image=old use_script=old.sh line y > "$work/7.log" || { cat "$work/7.log"; fail "the old installer failed"; }
    wait_health
    [[ $(root docker exec -u 10001 kinolune-server ls /home/anna 2>&1 || true) == *denied* ]] || fail "the old server reads the closed home folder: nothing to test"
    [[ $(root python3 -I /srv/api.py add Data /srv 2>/dev/null) == 201 ]] || fail "the old server takes no library"
    identity() { root docker exec kinolune-server sha256sum /var/lib/kinolune-server/tls/server.crt /var/lib/kinolune-keys/secrets.key; }
    was=$(identity)
    folders_were=$(root docker inspect -f '{{index .Config.Labels "app.kinolune.media"}}' kinolune-server)
    # A failed step to the new version.
    use_image=hang use_timeout=5 line y --whole-computer > "$work/7a.log" && fail "a broken update was called a success"
    grep -q 'the old one is back and works' "$work/7a.log" || { cat "$work/7a.log"; fail "the old server did not come back"; }
    [[ $(identity) == "$was" ]] || fail "the old server lost its identity"
    is_plain /home/anna 700 || fail "a failed update left the home folder open"
    # The update without a word about folders.
    line '' > "$work/7b.log" || { cat "$work/7b.log"; fail "the update failed"; }
    grep -q 'Show the server the whole computer?' "$work/7b.log" || { cat "$work/7b.log"; fail "nobody asked"; }
    wait_health
    [[ $(identity) == "$was" ]] || fail "the update lost the identity of the server"
    [[ $(api status) == "Data|"* ]] || fail "the update lost the library: $(api status)"
    [[ $(root docker inspect -f '{{index .Config.Labels "app.kinolune.media"}}' kinolune-server) == "$folders_were" ]] || fail "the update changed the folders"
    [[ $(api roots) == limited* ]] || fail "the update showed more: $(api roots)"
    is_plain /home/anna 700 || fail "the update opened the home folder"
    grep -q 'not allowed to read' "$work/7b.log" || { cat "$work/7b.log"; fail "no word about the closed home folder"; }
    line '' > "$work/7c.log" || fail "the second update failed"
    grep -q 'whole computer?' "$work/7c.log" && fail "it asks again after «no»"
    line y --whole-computer > "$work/7d.log" || { cat "$work/7d.log"; fail "--whole-computer failed"; }
    wait_health
    [[ $(identity) == "$was" ]] || fail "--whole-computer lost the identity"
    [[ $(api add Films /home/anna/Videos) == 201 ]] || fail "no library below the home folder"
    [[ $(api status) == *"Films|"[23]"|-|-"* ]] || fail "no films: $(api status)"
    line y --uninstall --purge --yes >/dev/null
    is_plain /home/anna 700 || fail "the pass stayed"
    ok "the same data and key, nothing opened without a word, back after a failure"

    echo "--- [$distro] 8. other people, other disks"
    gone() { line y --uninstall --purge --yes >/dev/null || fail "no removal"; }
    install() { line y "$@" > "$work/8.log" || { cat "$work/8.log"; fail "the install failed: $*"; }; wait_health; }
    # boris was let in once, then everybody was shut out.
    root sh -c 'setfacl -m u:boris:rwx /home/anna; chmod 700 /home/anna'
    was=$(root getfacl -cpn /home/anna)
    shut_out() { root su boris -c 'ls /home/anna' >/dev/null 2>&1 && fail "boris was let in $1"; true; }
    shut_out "before the test"
    install
    in_server cat /home/anna/projects/notes.txt >/dev/null || fail "no pass beside an old entry"
    shut_out "together with the server"
    [[ $(api add Films /home/anna/Videos) == 201 ]] || fail "no library"
    root chmod 700 /home/anna
    anna sh -c "$(api command /home/anna/Videos)"
    in_server cat /home/anna/projects/notes.txt >/dev/null || fail "the command of the app does not open"
    shut_out "by the command of the app"
    gone
    shut_out "by the removal"
    [[ $(root getfacl -cpn /home/anna) == "$was" ]] || fail "the list of rights is not as it was: $(root getfacl -cpn /home/anna)"
    root sh -c 'setfacl -b /home/anna; chmod 700 /home/anna'

    root useradd -M -u 10001 colleague
    install
    grep -q 'belongs to the account colleague' "$work/8.log" || { cat "$work/8.log"; fail "not a word about the account with the same number"; }
    is_plain /home/anna 700 || fail "another account was let into the home folder"
    [[ $(api closed /home /home/boris) == None ]] || fail "a command that lets in another account"
    gone
    root userdel colleague

    # Without setfacl, and as root: the package is asked for, by name.
    root sh -c 'mkdir -p /srv/away && mv /usr/bin/setfacl /usr/bin/getfacl /srv/away/ && for p in apt-get dnf; do
        printf "#!/bin/sh\ncase \" \$* \" in *\" acl \"*) cp /srv/away/*facl /usr/bin/ ;; esac\n" > /usr/local/bin/$p; chmod 755 /usr/local/bin/$p; done'
    use_user=root use_home=/root install --docker
    root test -x /usr/bin/setfacl || fail "root gets a command that is not there"
    root rm /usr/local/bin/apt-get /usr/local/bin/dnf
    root sh -c "$(api closed /home /home/anna)"
    in_server cat /home/anna/projects/notes.txt >/dev/null || fail "the command shown after an install by root does not work"
    gone
    root sh -c 'setfacl -b /home/anna; chmod 700 /home/anna'

    # A disk for one user only, on a file system without lists of rights.
    root sh -c 'mkdir -p /mnt/fat && mount -t ramfs -o mode=0700 ramfs /mnt/fat && ! setfacl -m u:10001:rx /mnt/fat 2>/dev/null' || fail "ramfs has lists of rights: nothing to test"
    install --media /mnt/fat
    grep -q 'umask=022' "$work/8.log" && ! grep -q setfacl "$work/8.log" || { cat "$work/8.log"; fail "a command that cannot work, or no word"; }
    install --whole-computer
    grep -q 'umask=022' "$work/8.log" || { cat "$work/8.log"; fail "the folder named before is forgotten"; }
    [[ $(api closed /mnt /mnt/fat) == disk ]] || fail "the app offers a command that cannot work"
    gone
    root umount /mnt/fat

    # A closed folder that is not hers: one advice, and it helps.
    root sh -c 'mkdir -p /srv/closed && cp /data/films/*.mkv /srv/closed/ && chown -R boris:boris /srv/closed && chmod 700 /srv/closed'
    install --media /srv/closed
    command=$(sed -n 's/^ *\(sudo setfacl .*\)$/\1/p' "$work/8.log" | tr -d '\r')
    [[ -n $command ]] || { cat "$work/8.log"; fail "no advice for a closed folder"; }
    anna sh -c "$command"
    [[ $(api add Closed /srv/closed) == 201 && $(api status) == "Closed|1|-|-" ]] || fail "the advice does not help: $(api status)"
    gone

    if [[ $distro == fedora ]]; then
        root sh -c 'mv /home /var/home && ln -s var/home /home'
        use_home=/var/home/anna install
        grep -q 'not allowed to read' "$work/8.log" && { cat "$work/8.log"; fail "an open home folder is called closed"; }
        [[ $(api roots) == "whole /home/anna /home/anna/Videos"* ]] || fail "/var/home: $(api roots)"
        [[ $(api add Films /home/anna/Videos) == 201 && $(api status) == "Films|"[23]"|-|-" ]] || fail "/var/home: $(api status)"
        use_home=/var/home/anna gone
        root sh -c 'rm /home && mv /var/home /home'
        is_plain /home/anna 700 || fail "the pass stayed in /var/home"
    fi
    ok "old rights, the same number, root, a disk without rights, a folder of boris"
fi

if [[ $only == *service* ]]; then
    echo "--- [$distro] 9. the system service"
    mkdir -p "$work/pkg/k"
    id=$(docker create "$prefix-probe")
    docker cp -q "$id:/usr/local/bin/alpha-media" "$work/pkg/k/"
    docker cp -q "$id:/usr/lib/kinolune-server" "$work/pkg/k/kinolune-server"
    docker rm "$id" >/dev/null
    cp -r "$here/systemd" "$work/pkg/k/"
    tar -C "$work/pkg" -czf "$work/server.tar.gz" k
    docker cp -q "$work/server.tar.gz" "$ctr:/srv/server.tar.gz"
    root chmod 0644 /srv/server.tar.gz
    root sh -c "umount /mnt/usb $disks/DISK 2>/dev/null; true"
    line y --service --from-file /srv/server.tar.gz > "$work/8.log" || { cat "$work/8.log"; fail "the install failed"; }
    grep -q 'your home folder /home/anna is closed' "$work/8.log" || { cat "$work/8.log"; fail "the plan says nothing about the pass"; }
    grep -q 'not allowed to read' "$work/8.log" && { cat "$work/8.log"; fail "it says that something is closed"; }
    wait_health
    as_service() { root nsenter -t "$(root systemctl show -p MainPID --value kinolune-server)" -m setpriv --reuid kinolune-server --regid kinolune-server --init-groups "$@"; }
    the_app
    closed_things as_service
    root journalctl -u kinolune-server --no-pager | grep 'changes files only in its own folders' >/dev/null || fail "the service kept the right to change files"
    disk_later as_service "as_service grep -q ran /tmp/ffmpeg-ran"
    # By number: this computer is a container itself, and the server sees that.
    closed_later "$(root id -u kinolune-server)"
    the_owner_deletes "$(root id -u kinolune-server)"
    root systemctl -q is-active kinolune-server-keeper || fail "the keeper does not run"
    # As an earlier installer left it.
    root usermod -aG anna kinolune-server
    line y --service --from-file /srv/server.tar.gz > "$work/8b.log" || { cat "$work/8b.log"; fail "the update failed"; }
    grep -q 'whole computer?' "$work/8b.log" && fail "asked about what was chosen"
    wait_health
    [[ $(api status) == "Films|"[23]"|-|-" ]] || fail "the update lost the films: $(api status)"
    closed_things as_service
    root sh -c 'tr "\0" "\n" < /proc/$(systemctl show -p MainPID --value kinolune-server)/status | sed -n "s/^Groups:[[:space:]]*//p"' | grep -qw "$(root id -g anna)" && fail "the service is still in the group of anna"
    line y --service --whole-computer --media /var/films --from-file /srv/server.tar.gz > "$work/8d.log" || { cat "$work/8d.log"; fail "the update failed"; }
    wait_health
    [[ $(api roots) == "whole /home/anna"*" /var/films"* ]] || fail "--whole-computer --media: $(api roots)"
    [[ $(api add Alien /var/films) == 201 && $(api folders /) == *" /data"* ]] || fail "a folder that anna named is refused"
    line y --service --media /home/anna/Videos --from-file /srv/server.tar.gz > "$work/8e.log" || { cat "$work/8e.log"; fail "no way back to one folder"; }
    wait_health
    [[ $(api roots) == "limited /home/anna/Videos" ]] || fail "--media shows more: $(api roots)"
    [[ $(api status) == *"Films|"[23]"|-|-"* ]] || fail "--media does not read the folder below the closed home: $(api status)"
    line y --service --uninstall --purge --yes > "$work/8c.log" || { cat "$work/8c.log"; fail "no removal"; }
    is_plain /home/anna 700 || fail "the pass stayed: $(root getfacl -cp /home/anna)"
    root test ! -e /etc/tmpfiles.d/kinolune-server.conf || fail "tmpfiles.d stayed"
    ok "the service: films below a closed home folder, nothing changed, no trace"
fi
echo "OK [$distro]: the whole computer"
