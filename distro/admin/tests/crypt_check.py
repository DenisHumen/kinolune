#!/usr/bin/python3
# SPDX-License-Identifier: MPL-2.0
"""Encrypted pools (DIST-063), inside pools-container.sh crypt.

Asks alpha-admin-priv over its socket like the web daemon and looks at the disks
themselves: LUKS, crypttab and the keys are real (python3 stdlib only).
"""

import glob
import json
import os
import re
import socket
import subprocess
import sys
import time

STORAGE = "/run/alpha-admin/storage.sock"
ADMIN = {"actor": "anna", "actor_password": "Anna-pass-1"}
DISKS = open("/var/lab/devs", encoding="ascii").read().split()
POOLS = "/var/srv/pools"
MARK = "KinoluneSecretFilm"


def ok(msg):
    print(f"OK {msg}", flush=True)


def fail(msg):
    print(f"FAIL {msg}", flush=True)
    print(sh("journalctl -b --no-pager -n 50 | cut -c1-400; btrfs filesystem show; cat /etc/crypttab; ls -l /dev/mapper; lsblk -f")[1], flush=True)
    sys.exit(1)


def sh(cmd, text=None):
    r = subprocess.run(cmd, shell=True, capture_output=True, text=True, check=False, input=text)
    return r.returncode, (r.stdout + r.stderr).strip()


def run(cmd):
    code, out = sh(cmd)
    if code:
        fail(f"{cmd}: {out}")
    return out


def ask(op, **req):
    s = socket.socket(socket.AF_UNIX)
    s.settimeout(330)
    s.connect(STORAGE)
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


def wait(pool, what, seconds=300):
    end = time.time() + seconds
    while time.time() < end:
        h = health(pool)
        if h.get("state") == "ok":
            ok(what)
            return h
        time.sleep(1)
    return fail(f"{what}: {health(pool)}")


def same(pool, what):
    run("sync; echo 3 > /proc/sys/vm/drop_caches")
    code, out = sh(f"cd {POOLS}/{pool} && sha256sum -c --quiet /var/lab/sums")
    if code:
        fail(f"files after {what}: {out}")
    ok(f"files are the same after {what}")


def opens(disk, key):
    return sh(f"cryptsetup open --test-passphrase --key-file - {disk}", key)[0] == 0


def volumes():
    return sorted(os.path.basename(v) for v in glob.glob("/dev/mapper/kpool_*"))


def listed():
    if not os.path.exists("/etc/crypttab"):
        return []  # before the first encrypted pool
    return sorted(re.findall(r"^(kpool_\S+)", open("/etc/crypttab", encoding="utf-8").read(), re.M))


def keys():
    return glob.glob("/etc/cryptsetup-keys.d/kinolune-pool-*")


def secret(disk, what):
    """Without the key the disk says nothing of what is on it."""
    kind = run(f"blkid -p -s TYPE -o value {disk}")
    if kind != "crypto_LUKS":
        fail(f"{what}: {disk} is {kind}")
    if sh(f"head -c 3G {disk} | grep -qa {MARK}")[0] == 0:
        fail(f"{what}: the files can be read on {disk}")


def units(pool):
    media = f"var-srv-media-{pool}"
    return f"'{media}-.snapshots.mount' {media}.mount var-srv-pools-{pool}.mount"


def power_off(pool):
    """What a computer does when it goes down."""
    sh("systemctl stop smb.service")
    for _ in range(60):
        if not sh(f"systemctl stop {units(pool)} && ! mountpoint -q {POOLS}/{pool}")[0]:
            break
        time.sleep(1)
    else:
        fail("the pool cannot be unmounted")
    for v in volumes():
        run(f"systemctl stop systemd-cryptsetup@{v}.service; [ ! -e /dev/mapper/{v} ] || cryptsetup close {v}")
    if volumes():
        fail(f"still open: {volumes()}")


def power_on(pool):
    """crypttab is read at every start."""
    run("systemctl daemon-reload")
    for v in listed():
        sh(f"systemctl start systemd-cryptsetup@{v}.service")
    time.sleep(1)
    sh("btrfs device scan")
    sh(f"systemctl start {units(pool)}")
    sh("systemctl start smb.service")
    run("/usr/libexec/alpha/alpha-notify mounts")


def main():
    a, b, c, d = DISKS
    if not good("pool_status").get("can_encrypt"):
        fail("the system disk is encrypted, and the pools may not be")
    run("mv /etc/cryptsetup-keys.d/kinolune-root.key /run/root.key")
    refused("key_exposed", "pool_create", pool="films", goal="mirror", disks=[a, b], encrypt=True, **ADMIN)
    if good("pool_status").get("can_encrypt") or volumes() or listed() or keys() or sh(f"blkid -p {a}")[1]:
        fail("something was done on a system that is not encrypted")
    run("mv /run/root.key /etc/cryptsetup-keys.d/kinolune-root.key")
    ok("no keys on a system disk that is open")

    r = good("pool_create", pool="films", goal="mirror", disks=[a, b], encrypt=True, **ADMIN)
    key = r.get("recovery_key", "")
    if not re.fullmatch(r"([cbdefghijklnrtuv]{8}-){7}[cbdefghijklnrtuv]{8}", key):
        fail("no recovery key")
    if len(volumes()) != 2 or listed() != volumes() or len(keys()) != 1:
        fail(f"{volumes()} {listed()} {keys()}")
    if oct(os.stat(keys()[0]).st_mode & 0o777) != "0o600" or not opens(a, key) or not opens(b, key):
        fail("the key")
    if sh(f"journalctl -b --no-pager | grep -F '{key}'")[0] == 0 or sh(f"journalctl -b --no-pager | grep -F '{key[:17]}'")[0] == 0:
        fail("the key is in the journal")
    run(f"cd {POOLS}/films && for i in 1 2 3; do (yes {MARK} | head -c 1M; head -c 300M /dev/urandom) > media/film$i; done; echo old > photos/p; sync; "
        "sha256sum media/film* photos/p > /var/lab/sums")
    for x in (a, b):
        secret(x, "a new pool")
    members = [m["device"] for m in health("films")["members"]]
    if sorted(members) != sorted([a, b]):
        fail(f"people know their disks, not the volumes on them: {members}")
    ok("an encrypted mirror")

    power_off("films")
    power_on("films")
    wait("films", "opens by itself after a restart", 60)
    same("films", "a restart")

    good("pool_change", pool="films", disks=[c], **ADMIN)
    wait("films", "a third disk")
    secret(c, "a third disk")
    if len(volumes()) != 3 or listed() != volumes() or not opens(c, key):
        fail(f"the third disk: {volumes()} {listed()}")
    ids = {m["device"]: m["devid"] for m in health("films")["members"]}
    good("pool_change", pool="films", devids=[ids[a]], **ADMIN)
    wait("films", "a disk is out")
    run("/usr/libexec/alpha/alpha-notify health")
    if len(listed()) != 3:
        fail("crypttab has just been changed, nothing may be closed yet")
    run("touch -d '-20 min' /etc/crypttab; /usr/libexec/alpha/alpha-notify health")
    if len(volumes()) != 2 or listed() != volumes():
        fail(f"the disk that was taken out is still open: {volumes()} {listed()}")
    if opens(a, key) or sh(f"blkid -p {a}")[1]:
        fail("the disk that was taken out still passes for one of the pool")
    same("films", "changes of the disks")

    # One disk dies while the computer is off.
    power_off("films")
    run(f"dd if=/dev/zero of={b} bs=1M count=64 conv=notrunc status=none")
    power_on("films")
    h = health("films")
    if h.get("state") not in ("degraded", "down"):
        fail(f"a disk is gone: {h}")
    good("pool_replace", pool="films", disks=[d], **ADMIN)
    wait("films", "the dead disk is replaced")
    secret(d, "the new disk")
    same("films", "a disk was replaced")
    run("touch -d '-20 min' /etc/crypttab; /usr/libexec/alpha/alpha-notify health")
    if len(volumes()) != 2 or listed() != volumes() or not opens(d, key):
        fail(f"after the replacement: {volumes()} {listed()}")
    power_off("films")
    power_on("films")
    wait("films", "opens by itself with the new disk", 60)

    new = good("pool_key", pool="films", **ADMIN).get("recovery_key", "")
    if not new or new == key or not opens(c, new) or not opens(d, new) or opens(c, key) or opens(d, key):
        fail("another recovery key")
    if open(keys()[0], encoding="ascii").read() != new or len(keys()) != 1:
        fail("the system has another key")
    ok("another recovery key, the old one opens nothing")

    good("pool_detach", pool="films", **ADMIN)
    if volumes() or listed():
        fail(f"still open after it was taken off: {volumes()} {listed()}")
    found = good("pool_found")["found"]
    if len(found) != 1 or not found[0].get("locked") or found[0].get("needs_key") or found[0]["name"] != "films" or len(found[0]["disks"]) != 2:
        fail(f"found: {found}")
    good("pool_attach", uuid=found[0]["uuid"], pool="films", **ADMIN)
    wait("films", "back on its own computer without asking", 60)

    # Another computer: it has no key, and its own system may be open.
    good("pool_detach", pool="films", **ADMIN)
    for k in keys():
        os.remove(k)
    f = good("pool_found")["found"][0]
    if not f.get("needs_key"):
        fail(f"found elsewhere: {f}")
    refused("key_needed", "pool_attach", uuid=f["uuid"], pool="kino", **ADMIN)
    refused("key_wrong", "pool_attach", uuid=f["uuid"], pool="kino", key=key, **ADMIN)
    run("mv /etc/cryptsetup-keys.d/kinolune-root.key /run/root.key")
    refused("key_exposed", "pool_attach", uuid=f["uuid"], pool="kino", key=new, **ADMIN)
    if volumes() or listed() or keys():
        fail(f"traces of a refused pool: {volumes()} {listed()} {keys()}")
    good("pool_attach", uuid=f["uuid"], pool="kino", key=new.upper().replace("-", " "), exposed=True, **ADMIN)
    run("mv /run/root.key /etc/cryptsetup-keys.d/kinolune-root.key")
    wait("kino", "opens on another computer with the recovery key", 60)
    same("kino", "moving to another computer")

    good("pool_erase", pool="kino", **ADMIN)
    if volumes() or listed() or keys() or sh(f"blkid -p {c}")[1] or sh(f"blkid -p {d}")[1] or opens(c, new) or good("pool_found").get("found"):
        fail("after erasing")
    good("pool_create", pool="films", goal="mirror", disks=[c, d], **ADMIN)
    if volumes() or health("films").get("state") != "ok":
        fail("a pool without encryption on the same disks")
    good("pool_erase", pool="films", **ADMIN)
    ok("erased, and its disks can be used again")


main()
