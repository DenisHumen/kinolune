# SPDX-License-Identifier: MPL-2.0
"""Checks of vm-disks-e2e.sh: a big upload that is cut off, bays, the spare disk (DIST-049, DIST-070),
a key of SSH (DIST-067) and a folder that moves (DIST-072)."""

import argparse
import hashlib
import http.cookiejar
import json
import os
import shlex
import socket
import ssl
import subprocess
import sys
import time
import urllib.error
import urllib.request
from urllib.parse import quote, urlencode, urlparse

PW = "correct horse battery"
SIZE, PART, MB = 20 << 30, 64 << 20, 1 << 20
NAME, WHEN = "Великий фільм.mkv", 1767225600000
TLS = ssl._create_unverified_context()


def ok(msg):
    print(f"OK {msg}", flush=True)


def need(cond, msg):
    if not cond:
        print(f"FAIL {msg}", flush=True)
        sys.exit(1)


def part(at):
    """The file from `at` to the end of that part: a megabyte nobody can guess, then zeros."""
    i = at // PART
    size = min(PART, SIZE - i * PART)
    seed = hashlib.sha256(f"part {i}".encode()).digest()
    return (hashlib.shake_256(seed).digest(MB) + bytes(size - MB))[at - i * PART:]


class VM:
    def __init__(self, a):
        self.base, self.ssh, self.csrf = a.admin, shlex.split(a.ssh), ""
        self.key = self.ssh[self.ssh.index("-i") + 1]
        self.jar = http.cookiejar.CookieJar()
        self.op = urllib.request.build_opener(urllib.request.HTTPSHandler(context=TLS), urllib.request.HTTPCookieProcessor(self.jar))

    def sh(self, cmd, check=True):
        r = subprocess.run([*self.ssh, cmd], capture_output=True, text=True, check=False)
        need(not check or r.returncode == 0, f"in the VM: {cmd}: {r.stdout}{r.stderr}")
        return r.stdout.strip()

    def call(self, method, path, body=None, want=(200, 201, 202, 204)):
        raw = body if body is None or isinstance(body, bytes) else json.dumps(body).encode()
        req = urllib.request.Request(self.base + path, method=method, data=raw)
        req.add_header("Content-Type", "application/octet-stream" if isinstance(body, bytes) else "application/json")
        if self.csrf:
            req.add_header("X-CSRF-Token", self.csrf)
        try:
            with self.op.open(req, timeout=400) as r:
                code, data = r.status, r.read()
        except urllib.error.HTTPError as e:
            code, data = e.code, e.read()
        need(code in want, f"{method} {path}: {code} {data[:300]!r}")
        return json.loads(data) if data else {}

    def login(self):
        self.csrf = self.call("POST", "/api/v1/session", {"username": "anna", "password": PW})["csrf_token"]

    def drive(self, serial):
        drives = []
        for _ in range(12):
            drives = self.call("GET", "/api/v1/disks")["drives"]
            for d in drives:
                if d.get("serial") == serial:
                    return {**d, "device": d["blocks"][0]["device"]}
            time.sleep(5)
        need(False, f"no disk {serial}: {drives}")
        return {}

    def pool(self):
        return next(p for p in self.call("GET", "/api/v1/storage")["pools"] if p["name"] == "tank")


def device(d):
    return quote(d["device"].removeprefix("/dev/"), safe="")


def query(**more):
    return urlencode({"path": "tank/" + NAME, "size": SIZE, "time": WHEN, **more})


def upload(v, have, until):
    """Goes on from `have` as the page does."""
    while have < until:
        r = v.call("PUT", f"/api/v1/files/media/upload?{query(offset=have)}", part(have))
        need(r["have"] > have or r["done"], f"stands still at {have}")
        have = r["have"]
        if r.get("done"):
            return have, r["path"]
    return have, ""


def first(v, state):
    v.sh(f"useradd -m -G wheel anna; echo 'anna:{PW}' | chpasswd")
    need("zram0" in v.sh("swapon --show"), "no compressed swap in memory")
    ok("memory that nobody uses is compressed")
    v.login()
    one, two, spare = (v.drive(s) for s in ("one", "two", "spare"))
    offered = {d["device"]: d["id"] for d in v.call("GET", "/api/v1/storage")["disks"]}
    v.call("POST", "/api/v1/storage/pools", {"name": "tank", "goal": "mirror", "disks": [offered[one["device"]], offered[two["device"]]], "admin_password": PW})
    ok("a mirror of two disks")
    v.call("PUT", "/api/v1/disks/bays", {"bays": {one["id"]: 1, two["id"]: 2, spare["id"]: 7}})
    v.call("POST", f"/api/v1/disks/{device(one)}/erase", {"id": one["id"], "admin_password": PW}, want=(409,))
    v.call("PUT", f"/api/v1/disks/{device(spare)}/spare", {"id": spare["id"], "on": True, "admin_password": PW})
    need(v.drive("spare").get("spare"), "the disk is not a spare one")
    ok("a disk in use is not erased, a free one waits")

    # The connection dies without a word in the middle of a part.
    u = urlparse(v.base)
    s = TLS.wrap_socket(socket.create_connection((u.hostname, u.port)))
    cookies = "; ".join(f"{c.name}={c.value}" for c in v.jar)
    s.sendall((f"PUT /api/v1/files/media/upload?{query(offset=0)} HTTP/1.1\r\nHost: {u.netloc}\r\nContent-Length: {PART}\r\n"
               f"Content-Type: application/octet-stream\r\nCookie: {cookies}\r\nX-CSRF-Token: {v.csrf}\r\n\r\n").encode())
    s.sendall(part(0)[:40 * MB])
    s.close()
    time.sleep(3)
    have = v.call("GET", f"/api/v1/files/media/upload?{query()}")["have"]
    need(0 < have <= 40 * MB, f"after the cut {have} bytes are here")
    have, _ = upload(v, have, SIZE // 2)
    need(NAME not in v.sh("ls /var/srv/media/tank"), "half a film is seen")
    state["have"] = have
    ok(f"the connection was cut, the upload went on to {have >> 30} GB, nobody sees half a film")


def second(v, state):
    v.login()
    bays = {s: v.drive(s).get("bay") for s in ("one", "two", "spare")}
    need(bays == {"one": 1, "two": 2, "spare": 7}, f"bays after a restart: {bays}")
    need(v.drive("spare").get("spare"), "no spare disk after a restart")
    have = v.call("GET", f"/api/v1/files/media/upload?{query()}")["have"]
    # What the disk had not written when the power went is sent again.
    need(0 < have <= state["have"], f"after the power cut {have}, before {state['have']}")
    print(f"  {(state['have'] - have) >> 20} MB are sent again", flush=True)
    have, path = upload(v, have, SIZE)
    need(have == SIZE and path.endswith(NAME), f"the end: {have} {path}")
    whole = hashlib.sha256()
    for at in range(0, SIZE, PART):
        whole.update(part(at))
    state["sum"] = whole.hexdigest()
    film(v, state)
    ok("20 GB are whole after a cut and a power cut")


def film(v, state):
    v.sh("echo 3 > /proc/sys/vm/drop_caches")
    got = v.sh(f"sha256sum '/var/srv/media/tank/{NAME}' | cut -d' ' -f1")
    need(got == state["sum"], f"the film is another one: {got}")


def lost(v, state):
    v.login()
    for _ in range(60):
        if v.pool()["health"]["state"] == "degraded":
            break
        time.sleep(5)
    need(v.pool()["health"]["state"] == "degraded", f"the pool does not see the loss: {v.pool()['health']}")
    film(v, state)
    ok("a disk is gone, the film is there")
    mark = "/run/alpha-storage/broken-tank"
    for _ in range(70):
        if v.sh(f"ls {mark}", False):
            break
        time.sleep(5)
    need(v.sh(f"ls {mark}", False), "nobody has noticed in five minutes")
    need(v.drive("spare").get("spare"), "the spare disk was taken at once")
    v.sh(f"touch -d '-11 minutes' {mark}")  # a disk that is only late has ten
    for _ in range(140):
        if v.pool()["health"]["state"] == "ok":
            break
        time.sleep(5)
    need(v.pool()["health"]["state"] == "ok", f"the spare disk has not come: {v.pool()['health']}")
    codes = [n["code"] for n in v.call("GET", "/api/v1/notices")["notices"]]
    need("spare_used" in codes, f"nobody is told: {codes}")
    out = v.sh("btrfs scrub start -B /var/srv/pools/tank; btrfs filesystem df /var/srv/pools/tank")
    need("no errors found" in out, out)
    need(all(", RAID1: " in x or "GlobalReserve" in x or "total=0.00B" in x for x in out.splitlines() if "total=" in x), f"one copy: {out}")
    film(v, state)
    ok("the spare disk took its place, both copies are there, people are told")


def people(v, _state):
    """Keys of SSH (DIST-067) and a folder that goes to another storage with its versions (DIST-072)."""
    v.login()
    with open(os.path.join(os.path.dirname(v.key), "anna.pub"), encoding="ascii") as f:
        key = f.read().strip()
    enter = [*(x if x != v.key else v.key.replace("vm_key", "anna") for x in v.ssh[:-1]), "-o", "IdentitiesOnly=yes", "anna@127.0.0.1", "id -un"]
    enters = lambda: subprocess.run(enter, capture_output=True, text=True, check=False).stdout.strip() == "anna"
    need(not enters(), "anna comes in without a key")
    v.call("POST", "/api/v1/ssh/keys", {"key": key, "admin_password": PW})
    need(enters(), "the key does not open the command line")
    mine = subprocess.run(["ssh-keygen", "-l", "-f", v.key.replace("vm_key", "anna.pub")], capture_output=True, text=True, check=True).stdout.split()[1]
    v.call("DELETE", "/api/v1/ssh/keys", {"id": mine, "admin_password": PW})
    need(not enters(), "a removed key still opens it")
    ok("a key of SSH lets in, a removed one does not")

    disk = v.drive("other")
    offered = {d["device"]: d["id"] for d in v.call("GET", "/api/v1/storage")["disks"]}
    v.call("POST", "/api/v1/storage/pools", {"name": "second", "goal": "max_space", "disks": [offered[disk["device"]]], "admin_password": PW})
    v.call("POST", "/api/v1/sharing/folders", {"name": "Документи", "everyone": "write", "pool": "tank", "trash": True, "versions": True})
    place = lambda: next(p for p in v.call("GET", "/api/v1/files")["places"] if "Документи" in (p.get("name"), p.get("title")))
    for n, text in ((1, b"first"), (2, b"second")):
        q = urlencode({"path": f"{n}.txt", "size": len(text), "time": WHEN, "offset": 0})
        v.call("PUT", f"/api/v1/files/{place()['id']}/upload?{q}", text)
    v.call("POST", "/api/v1/snapshots", {"pool": "tank", "subvolume": "shares"})
    folder = lambda: next(x["folder"] for x in v.call("GET", "/api/v1/sharing")["shares"] if x["name"] == "Документи")
    at = lambda: f"/var/srv/pools/{folder()['pool']}/shares/{folder()['dir']}"
    v.sh(f"echo changed > '{at()}/1.txt'")
    versions = lambda: v.call("GET", f"/api/v1/files/{place()['id']}/versions?{urlencode({'path': '1.txt'})}")["versions"]
    had = versions()
    need(had, "no version before the move")
    v.call("POST", f"/api/v1/sharing/folders/{folder()['id']}/move", {"pool": "second"})
    for _ in range(60):
        f = folder()
        if f["pool"] == "second" and not f.get("move_to") and not f.get("carry"):
            break
        time.sleep(2)
    need(f["pool"] == "second" and not f.get("carry") and not f.get("move_error"), f"the folder has not moved: {f}")
    need(v.sh(f"cat '{at()}/1.txt' '{at()}/2.txt'") == "changed\nsecond", "other files after the move")
    now = versions()
    need([x["size"] for x in now] == [x["size"] for x in had], f"versions before {had}, after {now}")
    labels = v.sh(f"ls -Zd '{at()}' '{at()}/1.txt'")
    need(labels.count("samba_share_t") == 2, f"labels: {labels}")
    ok("a folder moved to another storage with its versions")


def degraded(v, state):
    v.login()
    for _ in range(60):
        if v.pool()["health"]["state"] == "degraded":
            break
        time.sleep(5)
    need(v.pool()["health"]["state"] == "degraded", f"the pool does not see the loss: {v.pool()['health']}")
    film(v, state)
    ok("the other disk is gone, the film is there")


def replaced(v, state):
    v.login()
    pool = v.pool()
    got = sorted(m.get("device") or "" for m in pool["health"]["members"])
    want = sorted(v.drive(s)["device"] for s in ("spare", "fresh"))
    need(pool["health"]["state"] == "ok" and got == want, f"{pool['health']}, want {want}")
    out = v.sh("btrfs scrub start -B /var/srv/pools/tank; btrfs filesystem df /var/srv/pools/tank")
    need("no errors found" in out, out)
    need(all(", RAID1: " in x or "GlobalReserve" in x or "total=0.00B" in x for x in out.splitlines() if "total=" in x), f"one copy: {out}")
    film(v, state)
    ok("the disk chosen on the page took its place, both copies are there")


def refused(v, _state):
    need(v.sh("getenforce") == "Enforcing", "SELinux is not enforcing")
    out = v.sh("journalctl --no-pager -o cat _TRANSPORT=audit | grep 'avc: *denied' | grep 'permissive=0' | grep -v '{ mac_admin } .*comm=\"chcon\"' | sort -u | head", False)
    need(not out, f"SELinux denials: {out}")
    ok("SELinux refused nothing")


def main():
    p = argparse.ArgumentParser()
    for a in ("--admin", "--state", "--ssh"):
        p.add_argument(a, required=True)
    p.add_argument("step", choices=("first", "second", "lost", "people", "degraded", "replaced", "refused"))
    a = p.parse_args()
    state = {}
    if a.step != "first":
        with open(a.state, encoding="utf-8") as f:
            state = json.load(f)
    {"first": first, "second": second, "lost": lost, "people": people, "degraded": degraded, "replaced": replaced, "refused": refused}[a.step](VM(a), state)
    with open(a.state, "w", encoding="utf-8") as f:
        json.dump(state, f)


if __name__ == "__main__":
    main()
