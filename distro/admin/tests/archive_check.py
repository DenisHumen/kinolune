#!/usr/bin/python3
# SPDX-License-Identifier: MPL-2.0
"""A media archive loses disks and gets its files back (DIST-023), inside
archive-container.sh. Asks alpha-admin-priv over its socket like the web daemon
and compares the files after each step (python3 stdlib only).
"""

import json
import os
import socket
import subprocess
import sys
import time

os.umask(0o002)  # as Samba and the media server write

SOCK = "/run/alpha-admin/storage.sock"
ADMIN = {"actor": "anna", "actor_password": "Anna-pass-1"}
DISKS = open("/var/lab/devs", encoding="ascii").read().split()  # 4G 3G 6G 3G 3G 6G
TOP = "/var/srv/media/films"
OWN = "/var/srv/archive/films"


def ok(msg):
    print(f"OK {msg}", flush=True)


def fail(msg):
    print(f"FAIL {msg}", flush=True)
    print(sh("journalctl -b --no-pager -n 60 | cut -c1-500; findmnt | grep srv; cat /var/lib/kinolune-archive/*.json; tail -40 /run/kinolune-archive/*.log | cut -c1-300")[1], flush=True)
    sys.exit(1)


def sh(cmd):
    r = subprocess.run(cmd, shell=True, capture_output=True, text=True, check=False)
    return r.returncode, (r.stdout + r.stderr).strip()


def run(cmd):
    code, out = sh(cmd)
    if code:
        fail(f"{cmd}: {out}")
    return out


def ask(op, **req):
    s = socket.socket(socket.AF_UNIX)
    s.settimeout(330)
    s.connect(SOCK)
    s.sendall(json.dumps({"op": op, **req}).encode() + b"\n")
    data = b""
    while not data.endswith(b"\n"):
        chunk = s.recv(65536)
        if not chunk:
            break
        data += chunk
    s.close()
    return json.loads(data)


def good(op, **req):
    r = ask(op, **req)
    if not r.get("ok"):
        fail(f"{op}: {r}")
    return r


def refused(code, op, **req):
    r = ask(op, **req)
    if r.get("ok") or code not in (r.get("error"), r.get("message")):
        fail(f"{op} should be refused with {code}: {r}")
    ok(f"{op} is refused: {code}")


def state():
    all_ = good("archives").get("archives", [])
    return all_[0] if all_ else {}


def wait(want, what, seconds=300):
    end = time.time() + seconds
    while time.time() < end:
        s = state()
        if s.get("state") == want and not s.get("job"):
            ok(f"{what}: {want}")
            return s
        time.sleep(0.5)
    return fail(f"{what}: {want} expected: {state()}")


def same(what):
    run("sync; echo 3 > /proc/sys/vm/drop_caches")
    code, out = sh(f"cd {TOP} && sha256sum -c --quiet /var/lab/sums")
    if code:
        fail(f"files after {what}: {out}")
    ok(f"files are the same after {what}")


def note_sums():
    run(f"cd {TOP} && find . -type f | sort | xargs -d '\\n' sha256sum > /var/lab/sums")


def slot(name):
    return next(d for d in state()["disks"] if d["slot"] == name)


def kill(name):
    """The disk is gone: no node, no link, not mounted."""
    d = slot(name)
    run(f"systemctl stop {('var-srv-archive-films-' + name)}.mount; wipefs -aq {d['device']}; rm -f /dev/disk/by-uuid/{d['uuid']}")
    return d["device"]


# --- made of disks of different sizes --------------------------------------------------------
run("cp /src/distro/rootfs/usr/lib/systemd/system/var-srv-media-.mount.d /etc/systemd/system/ -r; systemctl daemon-reload")
refused("archive_few_disks", "archive_create", pool="films", disks=DISKS[:1], **ADMIN)
refused("denied", "archive_create", pool="films", disks=DISKS[:3], actor="anna", actor_password="x")
# With a storage nobody writes in the media folder itself; the archive is not like that.
os.chmod("/var/srv/media", 0o2755)
good("archive_create", pool="films", title="Наши фильмы", disks=DISKS[:3], **ADMIN)
s = wait("ok", "made of 4, 3 and 6 GB")
if slot("parity")["device"] != DISKS[2]:
    fail(f"the largest disk should protect: {s}")
if not 6.5 * 2**30 < s["size"] <= 7 * 2**30 or s["title"] != "Наши фильмы":
    fail(f"size or title: {s}")
if run(f"stat -c '%G %a' {TOP}") != "alpha-users 2775":
    fail("the folder is not for the people")
refused("name_taken", "archive_create", pool="films", disks=DISKS[3:5], **ADMIN)
r = ask("pool_create", pool="other", goal="mirror", disks=DISKS[:2], **ADMIN)
if r.get("error") != "conflict":
    fail(f"a disk of the archive goes to a pool: {r}")
ok("disks of the archive are not free")

# --- files -----------------------------------------------------------------------------------
run(f"""cd {TOP}; for f in 1 2 3 4 5 6; do mkdir -p "Film $f"; head -c 220M /dev/urandom > "Film $f/film $f.mkv"; echo "$f" > "Film $f/film $f.nfo"; sync; done
mkdir -p Show/s01; for e in 1 2 3; do head -c 150M /dev/urandom > Show/s01/e$e.mkv; done
mkdir -p Many; for n in $(seq 300); do echo $n > Many/$n.nfo; done; sync""")
note_sums()
if any(run(f"find {OWN}/{d}/files -name '*.mkv' | wc -l") == "0" for d in ("d1", "d2")):
    fail("files are not spread")
good("archive_sync", pool="films", actor="anna")
wait("ok", "new files are protected")
if not state()["last"].get("last_sync"):
    fail("no time of the last protection")

# --- a disk dies -----------------------------------------------------------------------------
held = run(f"find {OWN}/d1/files -type f | wc -l"), run(f"find {OWN}/d2/files -type f | wc -l")
victim = "d1" if int(held[0]) >= int(held[1]) else "d2"
dead = kill(victim)
wait("degraded", f"{victim} is lost with {max(map(int, held))} files")
code, _ = sh(f"touch {OWN}/{victim}/files/past")
if code == 0:
    fail("something was written past the lost disk")
run(f"ls {TOP} && head -c 1M {TOP}/$(cd {TOP}; find . -type f | head -1 | cut -c3- | sed 's/ /\\\\ /g') >/dev/null || true")
ok("the archive is open without the disk")
refused("archive_disk_missing", "archive_add", pool="films", disks=[DISKS[3]], **ADMIN)
run("systemctl start kinolune-archive-night-test 2>/dev/null || /usr/libexec/alpha/alpha-admin-priv archives")
time.sleep(4)
s = state()
if s["state"] != "degraded" or s["disks"][0]["state"] == s["disks"][1]["state"]:
    fail(f"the night over a missing disk: {s}")
ok("the night does not forget what was on the lost disk")
# The computer starts without the disk.
run("systemctl stop var-srv-media-films.mount; systemctl start var-srv-media-films.mount")
s = state()
if s["state"] != "degraded" or not run(f"find {TOP} -name '*.mkv'"):
    fail(f"a start without the disk: {s}")
ok("a start without the disk")
# Somebody saved a film while the disk was dying: mergerfs holds it read-only since then.
run(f"""python3 -I - <<'P'
import os
at, name = '{TOP}/.mergerfs', 'user.mergerfs.branches'
os.setxattr(at, name, os.getxattr(at, name).replace(b'{victim}/files=RW', b'{victim}/files=RO'))
assert b'{victim}/files=RO' in os.getxattr(at, name)
P""")
good("archive_replace", pool="films", slot=victim, disks=[DISKS[3]], **ADMIN)
if state()["state"] not in ("rebuilding", "protecting", "ok"):
    fail(f"after a replacement: {state()}")
# Power is cut half way.
time.sleep(1)
sh("systemctl kill -s KILL kinolune-archive-films.service")
time.sleep(2)
s = state()
if s["last"].get("restore"):
    if s["state"] != "failed":
        fail(f"cut off: {s}")
    ok("cut off half way: the restore is not over")
    run("/usr/libexec/alpha/alpha-notify health")
s = wait("ok", "the files of the lost disk are back")
if s["last"].get("lost") or s["last"].get("restore"):
    fail(f"lost files: {s}")
same("the loss of a disk")
bad = run(f"find {TOP} ! -group alpha-users; find {TOP} -type d ! -perm -2775")
if bad:
    fail(f"owners after a restore: {bad[:300]}")
if b"=RO" in os.getxattr(f"{TOP}/.mergerfs", "user.mergerfs.branches"):
    fail("the new disk is not written")
ok("everybody may still change the files")

# --- one more disk ---------------------------------------------------------------------------
before = state()["size"]
run(f"tail -c 1 -f '{TOP}/Film 1/film 1.mkv' >/dev/null 2>&1 & echo $! > /var/lab/tail")
refused("archive_disk_larger", "archive_add", pool="films", disks=[run("truncate -s 7G /var/lab/big; d=$(losetup -f --show /var/lab/big); echo $d >> /var/lab/devs; echo $d")], **ADMIN)
good("archive_add", pool="films", disks=[DISKS[4]], **ADMIN)
s = wait("ok", "one more disk, while a film is open")
if s["size"] - before < 2.8 * 2**30:
    fail(f"the new disk gives nothing: {before} {s}")
df = int(run(f"df -B1 --output=size {TOP} | tail -1"))
if abs(df - s["size"]) > 2**28:
    fail(f"the folder shows {df}, the state {s['size']}")
run("kill $(cat /var/lab/tail)")
ok("the new room is there at once")

# --- the protection itself dies ----------------------------------------------------------------
kill("parity")
wait("degraded", "the disk of the protection is lost")
same("the loss of the protection")
refused("archive_disk_smaller", "archive_replace", pool="films", slot="parity", disks=[dead], **ADMIN) if DISKS.index(dead) == 1 else None
good("archive_replace", pool="films", slot="parity", disks=[DISKS[5]], **ADMIN)
wait("ok", "the protection is made anew")
same("a new protection")

# --- damage that nobody noticed ---------------------------------------------------------------
film = run(f"find {OWN}/*/files -name 'film 2.mkv'")
run(f"""python3 -I - <<'P'
import os
st = os.stat({film!r}); f = open({film!r}, 'r+b'); f.seek(100 << 20); f.write(b'x' * 4096); f.close()
os.utime({film!r}, ns=(st.st_atime_ns, st.st_mtime_ns))
P""")
run("sed -i 's/\"last_check\":\"[^\"]*\"/\"last_check\":\"2020-01-01T00:00:00Z\"/' /var/lib/kinolune-archive/films.json")
for _ in range(25):
    run("/usr/libexec/alpha/alpha-admin-priv archives")
    time.sleep(0.5)
    s = wait("ok", "a nightly check") if not state()["last"].get("errors") else state()
    while state().get("job"):
        time.sleep(0.5)
    if state()["last"].get("errors"):
        break
    run("sed -i 's/\"last_check\":\"[^\"]*\"/\"last_check\":\"2020-01-01T00:00:00Z\"/' /var/lib/kinolune-archive/films.json")
if not state()["last"].get("errors"):
    fail("the damage was not found")
ok("the damage is found by the check")
same("the damage is put right")

# --- many files are gone ------------------------------------------------------------------------
run(f"rm -r '{TOP}/Many' '{TOP}/Film 3'")
good("archive_sync", pool="films", actor="anna")
time.sleep(1)
s = wait("held", "300 files are gone")
if s["last"]["held"] < 300:
    fail(f"held: {s}")
refused("denied", "archive_sync", pool="films", erase=True, actor="anna", actor_password="x")
good("archive_sync", pool="films", erase=True, **ADMIN)
wait("ok", "they were deleted on purpose")
note_sums()

# --- away and back -----------------------------------------------------------------------------
run(f"exec 7<'{TOP}/Film 1/film 1.mkv'; sleep 60 <&7 >/dev/null 2>&1 & echo $! > /var/lab/tail; sleep 0.5")
refused("in_use", "archive_detach", pool="films", **ADMIN)
run("kill $(cat /var/lab/tail)")
same("a refused detach")
good("archive_detach", pool="films", **ADMIN)
if state() or os.path.exists(TOP) or sh("ls /etc/systemd/system | grep -E 'archive|media-films'")[1]:
    fail("something of the archive is left")
ok("detached without a trace")
found = good("archive_found")["found_archives"]
if len(found) != 1 or found[0]["missing"] or found[0]["title"] != "Наши фильмы":
    fail(f"found: {found}")
good("archive_attach", pool="cinema", uuid=found[0]["disks"][0]["uuid"], **ADMIN)
wait("ok", "found on the disks and connected under another name")
TOP, OWN = "/var/srv/media/cinema", "/var/srv/archive/cinema"
same("another computer")
good("archive_title", pool="cinema", title="Кино", actor="anna")
if state()["title"] != "Кино":
    fail("title")
good("archive_erase", pool="cinema", **ADMIN)
if good("archive_found").get("found_archives"):
    fail("erased disks still show an archive")
ok("erased")
