#!/usr/bin/python3
# SPDX-License-Identifier: MPL-2.0
"""Changing, detaching and erasing a pool (DIST-046), inside pools-container.sh.

Asks alpha-admin-priv over its socket like the web daemon and checks each effect
on the disks (python3 stdlib only).
"""

import json
import os
import re
import socket
import subprocess
import sys
import time

STORAGE, PRIV = "/run/alpha-admin/storage.sock", "/run/alpha-admin/priv.sock"
ADMIN = {"actor": "anna", "actor_password": "Anna-pass-1"}
DISKS = open("/var/lab/devs", encoding="ascii").read().split()
POOLS = "/var/srv/pools"


def ok(msg):
    print(f"OK {msg}", flush=True)


def fail(msg):
    print(f"FAIL {msg}", flush=True)
    print(sh("journalctl -b --no-pager -n 60 | cut -c1-400; btrfs filesystem show; cat /var/lib/kinolune-pools/*")[1], flush=True)
    sys.exit(1)


def sh(cmd):
    r = subprocess.run(cmd, shell=True, capture_output=True, text=True, check=False)
    return r.returncode, (r.stdout + r.stderr).strip()


def run(cmd):
    code, out = sh(cmd)
    if code:
        fail(f"{cmd}: {out}")
    return out


def ask(op, sock=STORAGE, **req):
    s = socket.socket(socket.AF_UNIX)
    s.settimeout(330)
    s.connect(sock)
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


def health(pool):
    return good("pool_status")["health"].get(pool, {})


def wait(pool, what, seconds=420):
    end = time.time() + seconds
    while time.time() < end:
        h = health(pool)
        if h.get("state") == "ok":
            ok(what)
            return h
        if h.get("change", {}).get("error"):
            fail(f"{what}: stopped: {h}")
        time.sleep(1)
    return fail(f"{what}: {health(pool)}")


def same(pool, what):
    """All files, read from the disks and not from memory."""
    run("sync; echo 3 > /proc/sys/vm/drop_caches")
    code, out = sh(f"cd {POOLS}/{pool} && sha256sum -c --quiet /var/lab/sums")
    if code:
        fail(f"files after {what}: {out}")
    out = run(f"btrfs scrub start -B {POOLS}/{pool}")
    if "no errors found" not in out:
        fail(f"scrub after {what}: {out}")
    ok(f"files are the same after {what}")


def profiles(pool):
    return sorted(set(re.findall(r"^(?:Data|Metadata), (\w+)", run(f"btrfs filesystem df {POOLS}/{pool}"), re.M)))


def devids(pool):
    return {dev: int(i) for i, dev in re.findall(r"devid\s+(\d+) .* path (\S+)", run(f"btrfs filesystem show {POOLS}/{pool}"))}


def cut(pool, phase):
    """The job dies in this phase, the pool is mounted anew, the timer goes on."""
    for _ in range(400):
        h = health(pool)
        if h.get("change", {}).get("phase") == phase:
            break
        if h.get("state") == "ok":
            fail(f"the change was over before it could be cut off in {phase}")
        time.sleep(0.1)
    else:
        fail(f"no phase {phase}: {health(pool)}")
    time.sleep(1)
    run(f"systemctl kill -s KILL kinolune-change-{pool}.service")
    media = f"var-srv-media-{pool}"
    sh("systemctl stop smb.service")
    for _ in range(60):
        if not sh(f"systemctl stop '{media}-.snapshots.mount' {media}.mount var-srv-pools-{pool}.mount && ! mountpoint -q {POOLS}/{pool}")[0]:
            break
        time.sleep(1)
    else:
        fail("the pool cannot be unmounted after the cut")
    run(f"systemctl start var-srv-pools-{pool}.mount {media}.mount '{media}-.snapshots.mount' smb.service")
    h = health(pool)
    if h.get("state") != "changing":
        fail(f"after the cut in {phase}: {h}")
    run("/usr/libexec/alpha/alpha-notify health")
    run(f"systemctl is-active kinolune-change-{pool}.service")
    ok(f"cut off in the phase {phase}: goes on after the pool is mounted")


def main():
    a, b, c, d = DISKS
    good("pool_create", pool="films", goal="max_space", disks=[a], **ADMIN)
    media = f"{POOLS}/films/media"
    run(f"cd {POOLS}/films && for i in 1 2 3 4 5 6; do head -c 500M /dev/urandom > media/film$i; done; echo old > photos/p; sync; "
        "sha256sum media/film* photos/p > /var/lab/sums")
    r = good("folder_create", folder={"name": "Сімейні", "pool": "films", "everyone": "none", "people": {"anna": "write"}, "trash": True, "versions": True})
    folder = r["settings"]["folders"][0]
    with open(f"{POOLS}/films/shares/{folder['dir']}/letter", "w", encoding="utf-8") as f:
        f.write("hello")
    os.makedirs("/var/lib/alpha/backup/targets", exist_ok=True)
    target = "/var/lib/alpha/backup/targets/0123456789.json"
    with open(target, "w", encoding="utf-8") as f:
        json.dump({"id": "0123456789", "name": "USB", "kind": "usb", "disk": "11111111-2222-3333-4444-555555555555", "folder": "nas-1",
                   "sources": ["users", "films/media"], "every": "daily", "at": "03:00", "enabled": True, "confirmed": True,
                   "created": "2026-12-01T00:00:00Z"}, f)

    good("pool_title", pool="films", title="Наші фільми")
    if "X-KinoluneTitle=Наші фільми" not in run("cat /etc/systemd/system/var-srv-pools-films.mount"):
        fail("the title")
    refused("title", "pool_title", pool="films", title="a\nWhat=/x")
    ok("title")

    # What is not possible is said, and nothing is changed.
    plan = good("pool_plan", pool="films", goal="mirror")["change_plan"]
    if plan.get("refuse") != "too_few":
        fail(f"mirror on one disk: {plan}")
    if good("pool_plan", pool="films", goal="balanced", disks=[b, c])["change_plan"].get("refuse") != "needs_new_pool":
        fail("RAID 5 in place")
    refused("denied", "pool_change", pool="films", goal="mirror", disks=[b], actor="anna", actor_password="wrong")
    refused("nothing", "pool_change", pool="films", **ADMIN)

    # One disk becomes a mirror of two, cut off on the way.
    plan = good("pool_plan", pool="films", goal="mirror", disks=[b])["change_plan"]
    if plan.get("refuse") or plan["then"]["tolerates"] != 1 or not 7 << 30 < plan["then"]["capacity"] <= 8 << 30 or plan["used"] < 3000 << 20:
        fail(f"plan of a mirror: {plan}")
    good("pool_change", pool="films", goal="mirror", disks=[b], **ADMIN)
    refused("busy", "pool_change", pool="films", goal="max_space", **ADMIN)
    refused("busy", "pool_detach", pool="films", **ADMIN)
    cut("films", "convert")
    wait("films", "a mirror")
    if profiles("films") != ["RAID1"] or len(devids("films")) != 2:
        fail(f"not a mirror: {profiles('films')}")
    same("films", "the mirror was made")

    # A third disk: a full mirror of two has to be able to use it.
    run(f"cd {media} && for i in 7 8 9 10 11 12 13; do head -c 500M /dev/urandom > film$i; done; sync; cd ../ && sha256sum media/film* photos/p > /var/lab/sums")
    good("pool_change", pool="films", disks=[c], **ADMIN)
    wait("films", "a third disk")
    free = os.statvfs(f"{POOLS}/films")
    if free.f_bavail * free.f_bsize < 3 << 30:
        fail(f"the space of the third disk is of no use: {free.f_bavail * free.f_bsize >> 20} MiB free")
    same("films", "a third disk")

    # Too much for what would be left.
    ids = devids("films")
    plan = good("pool_plan", pool="films", devids=[ids[a], ids[b]])["change_plan"]
    if plan.get("refuse") != "too_few":
        fail(f"a mirror of one disk: {plan}")
    plan = good("pool_plan", pool="films", devids=[ids[a]])["change_plan"]
    if plan.get("refuse") != "no_room":
        fail(f"6.5 GB do not leave room on a mirror of 8 GB: {plan}")
    refused("no_room", "pool_change", pool="films", devids=[ids[a]], **ADMIN)
    run(f"cd {media} && rm film7 film8 film9 film10 film11 film12 film13; cd .. && sha256sum media/film* photos/p > /var/lab/sums; sync")
    for s in good("snapshots")["snapshots"]:
        for x in s["snapshots"]:
            good("snapshot_delete", pool=s["pool"], subvolume=s["subvolume"], snapshot=x["id"])
    run(f"btrfs subvolume sync {POOLS}/films; btrfs filesystem sync {POOLS}/films")

    # The first disk leaves; cut off while it is emptied.
    good("pool_change", pool="films", devids=[ids[a]], **ADMIN)
    cut("films", "remove")
    wait("films", "the first disk is out")
    if a in devids("films") or sh(f"blkid -p {a}")[1]:
        fail("the disk that was taken out is not empty")
    same("films", "a disk was taken out")

    # Three copies, and taken back on the way: the disk that came leaves again.
    good("pool_change", pool="films", goal="safe", disks=[a], **ADMIN)
    h = health("films")
    if h["state"] != "changing" or not h["change"]["can_cancel"]:
        fail(f"cannot be taken back: {h}")
    time.sleep(2)
    good("pool_change_cancel", pool="films", **ADMIN)
    wait("films", "a change taken back")
    if profiles("films") != ["RAID1"] or a in devids("films"):
        fail(f"after taking back: {profiles('films')} {devids('films')}")
    same("films", "a change was taken back")
    good("pool_change", pool="films", goal="safe", disks=[a], **ADMIN)
    wait("films", "three copies")
    if profiles("films") != ["RAID1C3"]:
        fail(f"three copies: {profiles('films')}")
    same("films", "three copies were made")

    # From three disks to one, without a copy, and another disk in the same step.
    ids = devids("films")
    good("pool_change", pool="films", goal="max_space", devids=[ids[a], ids[b] if b in ids else 0, ids[c]], disks=[d], **ADMIN)
    wait("films", "everything on one new disk")
    if list(devids("films")) != [d]:
        fail(f"disks: {devids('films')}")
    same("films", "moving to one new disk")

    # What would go with it.
    x = good("pool_contents", pool="films")["contents"]
    if x["folders"] != ["Сімейні"] or x["media"]["files"] != 6 or x["copies"] != ["USB"] or x["shares"]["files"] != 1:
        fail(f"contents: {x}")
    ok("what is on the pool")

    # Off, while a program has a file open: nothing happens.
    holder = subprocess.Popen(["sleep", "600"], cwd=media)
    refused("in_use", "pool_detach", pool="films", **ADMIN)
    holder.kill()
    holder.wait()
    if health("films").get("state") != "ok" or health("films").get("folder_away") or json.load(open(target))["sources"] != ["users", "films/media"]:
        fail(f"after a refused detach: {health('films')} {open(target).read()}")
    if len(good("sharing_get", sock=PRIV)["settings"].get("folders") or []) != 1:
        fail("the shared folder is lost")
    run("systemctl is-active smb.service")
    ok("in use: stays as it was")

    good("pool_detach", pool="films", **ADMIN)
    if sh("ls /etc/systemd/system | grep films")[1] or os.path.exists(f"{POOLS}/films") or os.path.exists("/var/srv/media/films"):
        fail("traces of the pool: " + sh(f"ls /etc/systemd/system {POOLS} /var/srv/media")[1])
    if good("sharing_get", sock=PRIV)["settings"].get("folders") or json.load(open(target))["sources"] != ["users"]:
        fail("the shares or the copies still name the pool")
    ok("taken off")

    found = good("pool_found")["found"]
    if len(found) != 1 or found[0]["name"] != "films" or found[0].get("problem"):
        fail(f"found: {found}")
    good("pool_attach", uuid=found[0]["uuid"], pool="kino", **ADMIN)
    f = good("sharing_get", sock=PRIV)["settings"]["folders"]
    if len(f) != 1 or f[0]["pool"] != "kino" or f[0].get("people") != {"anna": "write"}:
        fail(f"folders after coming back: {f}")
    if json.load(open(target))["sources"] != ["users", "kino/media"] or "Наші фільми" not in run("cat /etc/systemd/system/var-srv-pools-kino.mount"):
        fail("the copies or the title after coming back")
    wait("kino", "back under another name", 60)
    same("kino", "coming back")

    # Another computer: nobody gets in before the administrator says who.
    good("pool_detach", pool="kino", **ADMIN)
    run("cp /etc/machine-id /run/mid; echo 0123456789abcdef0123456789abcdef > /run/mid2; mount --bind /run/mid2 /etc/machine-id")
    good("pool_attach", uuid=good("pool_found")["found"][0]["uuid"], pool="films", **ADMIN)
    run("umount /etc/machine-id")
    f = good("sharing_get", sock=PRIV)["settings"]["folders"]
    if len(f) != 1 or f[0]["everyone"] != "none" or f[0].get("people"):
        fail(f"folders on another computer: {f}")
    ok("on another computer the folders are closed")

    refused("denied", "pool_erase", pool="films", actor="anna", actor_password="wrong")
    good("pool_erase", pool="films", **ADMIN)
    left = [x for x in DISKS if sh(f"blkid -p {x}")[1]]
    if left or good("pool_status").get("health") or good("pool_found").get("found") or sh("ls /etc/systemd/system | grep films; ls /var/lib/kinolune-pools")[1]:
        fail(f"after erasing: {left}")
    good("pool_create", pool="films", goal="mirror", disks=[a, b], **ADMIN)
    ok("erased, and its disks can be used again")
    good("pool_erase", pool="films", **ADMIN)


main()
