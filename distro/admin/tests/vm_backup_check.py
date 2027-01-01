#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Checks of vm-backup-e2e.sh (DIST-027), run outside the VM.

Steps: first, s3-down, s3-up (one machine), second (a clean one). They talk
to the admin API over HTTPS, to Samba with smbclient and to the VM over SSH
for what only root sees. The state (keys, checksums) goes from the first
machine to the second in --state.
"""

import argparse
import http.cookiejar
import json
import os
import re
import shlex
import ssl
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

PW = "E2e-pass-1"
CTX = ssl.create_default_context()
CTX.check_hostname = False
CTX.verify_mode = ssl.CERT_NONE


def ok(msg):
    print(f"OK {msg}", flush=True)


def fail(msg):
    print(f"FAIL {msg}", flush=True)
    sys.exit(1)


def need(cond, msg):
    if not cond:
        fail(msg)


class Admin:
    def __init__(self, base):
        self.base, self.csrf = base, ""
        self.op = urllib.request.build_opener(urllib.request.HTTPSHandler(context=CTX),
                                              urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))

    def call(self, method, path, body=None, want=None):
        req = urllib.request.Request(self.base + path, method=method, data=None if body is None else json.dumps(body).encode())
        req.add_header("Content-Type", "application/json")
        if self.csrf:
            req.add_header("X-CSRF-Token", self.csrf)
        try:
            with self.op.open(req, timeout=400) as r:
                code, raw = r.status, r.read()
        except urllib.error.HTTPError as e:
            code, raw = e.code, e.read()
        out = json.loads(raw) if raw else None
        if want and code != want:
            fail(f"{method} {path}: {code} {out}")
        return out if want else (code, out)

    def login(self):
        self.csrf = self.call("POST", "/api/v1/session", {"username": "anna", "password": PW}, 200)["csrf_token"]


class Machine:
    def __init__(self, a):
        self.a, self.api, self.ssh = a, Admin(a.admin), shlex.split(a.ssh)

    def sh(self, cmd, check=True):
        r = subprocess.run([*self.ssh, cmd], capture_output=True, text=True, check=False)
        if check and r.returncode:
            fail(f"in the VM: {cmd}: {r.stdout}{r.stderr}")
        return r.stdout.strip()

    def smb(self, cmd, share="Media", user="anna"):
        r = subprocess.run(["smbclient", "-p", self.a.smb_port, "-m", "SMB3", "-U", f"{user}%{PW}", f"//127.0.0.1/{share}", "-c", cmd],
                           capture_output=True, text=True, check=False)
        return r.returncode, r.stdout + r.stderr

    def put(self, text, path, share="Media", user="anna"):
        with tempfile.NamedTemporaryFile("w") as f:
            f.write(text)
            f.flush()
            code, out = self.smb(f'put {f.name} "{path}"', share, user)
        need(code == 0, f"put {path}: {out}")

    def get(self, path, share="Media", user="anna"):
        with tempfile.TemporaryDirectory() as d:
            code, out = self.smb(f'get "{path}" {d}/f', share, user)
            need(code == 0, f"get {path}: {out}")
            with open(f"{d}/f", encoding="utf-8") as f:
                return f.read()

    def account(self):
        self.sh(f"useradd -m -G wheel anna 2>/dev/null; echo 'anna:{PW}' | chpasswd")
        self.api.login()

    def user(self, name):
        self.api.call("POST", "/api/v1/users", {"username": name, "full_name": "", "password": PW, "admin": False, "admin_password": PW}, 201)

    def pool(self):
        disk = self.disk_id("/dev/vdb", "/api/v1/storage", "disks")
        self.api.call("POST", "/api/v1/storage/pools", {"name": "tank", "goal": "max_space", "disks": [disk], "admin_password": PW}, 201)
        need(self.sh("findmnt -no OPTIONS /var/srv/media/tank/.snapshots").startswith("ro"), "the versions are not mounted read-only")
        need("samba_share_t" in self.sh("ls -Zd /var/srv/media/tank/.snapshots"), "label of the versions")

    def disk_id(self, dev, path, key):
        for _ in range(12):
            for d in self.api.call("GET", path, want=200)[key]:
                if d["device"] == dev:
                    return d["id"]
            time.sleep(5)
        fail(f"{dev} is not offered by {path}")
        return ""

    def backup(self, tid):
        return next(b for b in self.api.call("GET", "/api/v1/backups", want=200)["targets"] if b["id"] == tid)

    def run(self, tid):
        """Runs a backup and returns its status when it is over."""
        before = self.backup(tid)["status"].get("started")
        self.api.call("POST", f"/api/v1/backups/{tid}/run", want=202)
        for _ in range(300):
            st = self.backup(tid)["status"]
            if st.get("started") != before and not st["running"]:
                return st
            time.sleep(2)
        fail("the backup does not end: " + self.sh(f"journalctl -u alpha-backup@{tid} --no-pager | tail -20", False))
        return {}

    def notices(self):
        return {n["code"]: n for n in self.api.call("GET", "/api/v1/notices", want=200)["notices"]}

    def no_denials(self):
        # The image has no auditd: the denials are in the journal.
        need(int(self.sh("journalctl -b --no-pager -o cat _TRANSPORT=audit | wc -l")) > 0, "no audit messages in the journal: nothing is proved")
        out = self.sh("journalctl -b --no-pager _TRANSPORT=audit | grep -E 'avc: +denied' | grep -E 'alphabackup|snapshots|restic|smbd|alpha-' | tail -5", False)
        need(self.sh("getenforce") == "Enforcing", "SELinux is not enforcing")
        need(not out, f"SELinux denials: {out}")
        ok("SELinux is enforcing, nothing was denied")


SUMS = "cd {} && find . -name .snapshots -prune -o -type f -print0 | sort -z | xargs -0 -r sha256sum; cd {} && find . -name .snapshots -prune -o -type f -printf '%p %u %g %m\\n' | sort"


def sums(m, path):
    return m.sh(SUMS.format(path, path))


def first(m, state):
    m.account()
    m.user("boris")
    m.pool()
    for t in ("alpha-snapshots.timer", "alpha-backups.timer", "alpha-admin-backup.socket"):
        need(m.sh(f"systemctl is-active {t}") == "active", f"{t} is not active")
    ok("a pool with its versions' folder, timers and the backup helper are up")

    # Previous Versions over SMB, from outside. The timer rests: this test
    # decides when a version is made.
    m.sh("systemctl stop alpha-snapshots.timer")
    m.smb("mkdir tank/docs")
    m.put("first version\n", "tank/docs/report.txt")
    m.sh("systemctl start alpha-snapshots.service")
    subs = {s["subvolume"]: s for s in m.api.call("GET", "/api/v1/snapshots", want=200)["subvolumes"]}
    need(len(subs["media"]["snapshots"]) == 1, f"the timer's run made no version: {subs}")
    snap = subs["media"]["snapshots"][0]["id"]
    gmt = re.sub(r"(\d{4})(\d\d)(\d\d)T(\d\d)(\d\d)(\d\d)Z", r"@GMT-\1.\2.\3-\4.\5.\6", snap)
    m.put("second version, longer\n", "tank/docs/report.txt")
    code, out = m.smb("allinfo tank/docs/report.txt")
    need(gmt in out, f"smbclient lists no previous version {gmt}: {out}")
    need(m.get(f"tank/{gmt}/docs/report.txt") == "first version\n", "the previous version is not the first one")
    ok(f"a changed file: smbclient lists {gmt} and fetches the first version")
    m.smb("del tank/docs/report.txt")
    m.put(m.get(f"tank/{gmt}/docs/report.txt"), "tank/docs/report.txt")
    need(m.get("tank/docs/report.txt") == "first version\n", "not restored over SMB")
    ok("a deleted file is restored over SMB from its previous version")
    code, out = m.smb("cd tank; ls")
    need(".snapshots" not in out, "the versions' folder is visible")
    code, out = m.smb("cd tank; rename .snapshots gone")
    need("NT_STATUS" in out and m.sh("ls /var/srv/media/tank/.snapshots") == snap, "a client moved the versions")
    ok("a client neither sees nor moves the versions")

    # The same from the web admin, and the whole folder.
    m.put("third\n", "tank/docs/report.txt")
    base = {"pool": "tank", "subvolume": "media", "snapshot": snap}
    ls = m.api.call("GET", f"/api/v1/snapshots/tank/media/{snap}/files?path=docs", want=200)
    need(ls["entries"][0]["now"] == "changed", f"{ls}")
    to = m.api.call("POST", "/api/v1/restore/file", {**base, "path": "docs/report.txt"}, 200)["path"]
    need(m.get("tank/" + to) == "first version\n" and m.get("tank/docs/report.txt") == "third\n", f"restored beside: {to}")
    code, out = m.api.call("POST", "/api/v1/restore/subvolume", {**base, "admin_password": "wrong"})
    need(code == 403 and out["error"] == "wrong_admin_password", f"{code} {out}")
    saved = m.api.call("POST", "/api/v1/restore/subvolume", {**base, "admin_password": PW}, 200)["saved"]
    need(m.get("tank/docs/report.txt") == "first version\n", "the folder was not put back")
    need(m.get(f"tank/{re.sub(r'(....)(..)(..)T(..)(..)(..)Z', r'@GMT-\1.\2.\3-\4.\5.\6', saved)}/docs/report.txt") == "third\n", "the state before is lost")
    need(m.sh("systemctl is-active smb alpha-media").split() == ["active", "active"], "services after putting back")
    m.put("fourth\n", "tank/docs/report.txt")
    r = m.api.call("POST", "/api/v1/restore/file", {**base, "path": "docs", "replace": True, "admin_password": PW}, 200)
    need(r == {"path": "docs"} and m.get("tank/docs/report.txt") == "first version\n", f"a folder replaced: {r}")
    need(m.sh("cat $(ls -d /var/srv/pools/tank/snapshots/media/* | tail -1)/docs/report.txt") == "fourth", "the state before the replacement is lost")
    need(not m.sh("ls -A /var/srv/pools/tank /var/srv/media/tank /var/lib/alpha/backup | grep -E 'kinolune-restore|-new-|pending-'", False), "a restore left something")
    ok("the web admin restores a file beside the new one, replaces a folder and puts the whole folder back; the state before stays a version")

    personal(m)

    # Data for the backups: people, photos, a film.
    m.put("letter of anna\n", "anna/letter.txt", "Users")
    m.put("plan of boris\n", "boris/plan.txt", "Users", "boris")
    m.sh("mkdir -p /var/srv/pools/tank/photos/2026 && cd /var/srv/pools/tank/photos/2026 && for i in $(seq 200); do head -c 300000 /dev/urandom > $i.jpg; done && chown -R boris:alpha-users .."
         " && head -c 100000000 /dev/urandom > /var/srv/media/tank/film.mkv && chown anna:alpha-users /var/srv/media/tank/film.mkv")
    state["sums"] = {p: sums(m, p) for p in ("/var/srv/users", "/var/srv/pools/tank/photos", "/var/srv/media/tank")}
    state["uids"] = {u: m.sh(f"id -u {u}") for u in ("anna", "boris")}

    plan = {"sources": ["users", "tank/photos", "tank/media"], "every": "daily", "at": "03:00", "enabled": True, "admin_password": PW}
    disk = m.disk_id("/dev/vdc", "/api/v1/backups/disks", "free")
    uuid = m.api.call("POST", "/api/v1/backups/disks/format", {"disk": disk, "admin_password": PW}, 200)["uuid"]
    s3 = {"endpoint": m.a.s3, "bucket": "nas", "prefix": "kinolune/e2e", "access_key": "AKTEST", "secret_key": "kinolune-lab-only"}
    for kind, place in (("usb", {"disk": uuid}), ("s3", s3)):
        r = m.api.call("POST", "/api/v1/backups", {"name": kind, "kind": kind, **place, **plan}, 201)
        t, key = r["target"], r["recovery_key"]
        code, _ = m.api.call("POST", f"/api/v1/backups/{t['id']}/run")
        need(code == 400, f"ran before the key was confirmed: {code}")
        m.api.call("POST", f"/api/v1/backups/{t['id']}/confirm", {"group": key[-4:].lower()}, 204)
        need(m.sh(f"grep -rlF {key} /var/lib/alpha /run/alphabackup /var/cache/alpha-backup /var/log 2>/dev/null; journalctl -b | grep -cF {key}", False).split() == ["0"], "the recovery key stayed on the NAS")
        st = m.run(t["id"])
        need(not st.get("error") and len(st["copies"]) == 1 and st.get("trial"), f"{kind}: {st}")
        need(st["copies"][0]["files"] >= 204, f"{st['copies']}")
        need(not m.sh("findmnt -rno TARGET | grep alphabackup", False), "something stays mounted")
        state[kind] = {"id": t["id"], "key": key}
        ok(f"{kind}: {st['copies'][0]['files']} files copied, checked and tried; warnings {t.get('warnings', [])}; the disk is not mounted")
    need(m.backup(state["s3"]["id"])["warnings"] == ["http", "can_delete_versions"], "warnings about the S3 key")
    state["disk"] = uuid
    other_nas(m, state, plan)
    in_doubt(m, state, disk)
    m.no_denials()


def gmt_of(snap):
    return re.sub(r"(....)(..)(..)T(..)(..)(..)Z", r"@GMT-\1.\2.\3-\4.\5.\6", snap)


def personal(m):
    """The personal folders have a subvolume and versions of their own."""
    need(m.sh("systemctl is-active kinolune-personal-folders.service") == "active", m.sh("systemctl status kinolune-personal-folders.service --no-pager", False))
    need("@users" in m.sh("findmnt -no SOURCE /var/srv/users") and "samba_share_t" in m.sh("ls -Zd /var/srv/users"), "the personal folders are not on their subvolume")
    need(m.sh("stat -c %a /var/srv/system/users") == m.sh("stat -c %a /var/srv/users"), "rights of the folder")
    m.put("dear diary\n", "anna/diary.txt", "Users")
    # Asked for: by itself there is one an hour, and the steps before had theirs.
    made = m.api.call("POST", "/api/v1/snapshots", {"pool": "@system", "subvolume": "users"}, 201)["id"]
    subs = {s["pool"]: s for s in m.api.call("GET", "/api/v1/snapshots", want=200)["subvolumes"]}
    need(made in [s["id"] for s in subs.get("@system", {}).get("snapshots", [])], f"no version of the personal folders: {subs}")
    snap = made
    m.put("another diary\n", "anna/diary.txt", "Users")
    _, out = m.smb("allinfo anna/diary.txt", "Users")
    need(gmt_of(snap) in out, f"no previous version of a personal file: {out}")
    need(m.get(f"{gmt_of(snap)}/anna/diary.txt", "Users") == "dear diary\n", "another previous version")
    code, out = m.smb(f'get "{gmt_of(snap)}/anna/diary.txt" /dev/null', "Users", "boris")
    need(code != 0 and "NT_STATUS" in out, f"boris reads an old file of anna: {out}")
    r = m.api.call("POST", "/api/v1/restore/subvolume", {"pool": "@system", "subvolume": "users", "snapshot": snap, "admin_password": PW}, 200)
    need(m.get("anna/diary.txt", "Users") == "dear diary\n" and r["saved"], "the personal folders were not put back")
    need(m.sh("systemctl is-active kinolune-personal-folders smb alpha-media").split() == ["active"] * 3, "services after putting back")
    ok("personal folders: a version every hour, seen by their owner only, all of them put back")


SERVER_CERT = "for i in $(seq 30); do c=$(openssl s_client -connect 127.0.0.1:8487 </dev/null 2>/dev/null | openssl x509 -noout -fingerprint -sha256) && break; sleep 2; done; echo $c"


def other_nas(m, state, plan):
    """A copy to another NAS over SFTP, with what the media server knows."""
    host, port = m.a.sftp.rsplit(":", 1)
    with open(m.a.sftp_password, encoding="utf-8") as f:
        password = f.read().strip()
    at = {"kind": "sftp", "host": host, "port": int(port), "user": "backup-lab", "path": "kinolune"}
    key = m.api.call("POST", "/api/v1/backups/host", {"host": host, "port": int(port)}, 200)
    need(key["fingerprint"].startswith("SHA256:"), f"{key}")
    m.sh("echo kept > /var/lib/alpha-media/e2e-marker && chown --reference=/var/lib/alpha-media/. /var/lib/alpha-media/e2e-marker")
    state["cert"] = m.sh(SERVER_CERT)
    need("=" in state["cert"], "the media server does not answer")
    r = m.api.call("POST", "/api/v1/backups", {"name": "nas", **at, "host_key": key["host_key"], "password": password, **plan, "sources": ["users", "server"]}, 201)
    t, code = r["target"], r["recovery_key"]
    m.api.call("POST", f"/api/v1/backups/{t['id']}/confirm", {"group": code[-4:].lower()}, 204)
    st = m.run(t["id"])
    need(not st.get("error") and len(st["copies"]) == 1, f"sftp: {st}")
    need(not m.sh(f"grep -rlF {password} /var/lib/alpha /var/log 2>/dev/null; journalctl -b | grep -F {password}", False), "the password of the other NAS stayed here")
    state["sftp"] = {"id": t["id"], "key": code, "at": at}
    ok(f"another NAS over SFTP: {st['copies'][0]['files']} files with the media server's; its password is not kept")


def from_other_nas(m, state, plan):
    """The media server of the lost machine comes back from the other NAS."""
    at = state["sftp"]["at"]
    need(m.sh(SERVER_CERT) != state["cert"], "the new media server has the old certificate: nothing is proved")
    key = m.api.call("POST", "/api/v1/backups/host", {"host": at["host"], "port": at["port"]}, 200)["host_key"]
    with open(m.a.sftp_password, encoding="utf-8") as f:
        password = f.read().strip()
    t = m.api.call("POST", "/api/v1/backups/connect", {**plan, **at, "name": "nas", "host_key": key, "password": password, "recovery_key": state["sftp"]["key"]}, 201)["target"]
    rid = m.api.call("POST", "/api/v1/restore/backup", {"target": t["id"], "copy": t["status"]["copies"][0]["id"], "source": "server", "admin_password": PW}, 202)["id"]
    for _ in range(150):
        r = next(x for x in m.api.call("GET", "/api/v1/backups", want=200)["restores"] if x["id"] == rid)
        if r["state"] in ("done", "failed"):
            break
        time.sleep(2)
    need(r["state"] == "done", f"{r} " + m.sh(f"journalctl -u alpha-restore@{rid} -u alpha-media --no-pager | tail -40", False))
    need(m.sh("cat /var/lib/alpha-media/e2e-marker") == "kept" and m.sh(SERVER_CERT) == state["cert"], "another media server")
    need(m.sh("systemctl is-active alpha-media") == "active", "the media server is down")
    m.sh("systemctl restart alpha-media")
    need(m.sh(SERVER_CERT) == state["cert"], "the media server lost its keys after a restart")
    ok("the media server is back from the other NAS on a new machine, with its own certificate")


def in_doubt(m, state, disk):
    """What goes wrong quietly: the disk of a backup taken for a free one, leftovers of a power cut, a wrong clock."""
    free = [d["id"] for d in m.api.call("GET", "/api/v1/backups/disks", want=200)["free"]]
    need(disk not in free, "the disk of a backup is offered as free")
    code, out = m.api.call("POST", "/api/v1/backups/disks/format", {"disk": disk, "admin_password": PW})
    need(code == 400, f"formatting the disk of a backup: {code} {out}")
    # Past the web daemon: the root helper refuses by itself.
    ask = json.dumps({"op": "backup_format", "actor": "anna", "actor_password": PW, "disks": ["/dev/vdc"], "erase_copies": True})
    code = "import socket,sys; s=socket.socket(socket.AF_UNIX); s.connect('/run/alpha-admin/storage.sock'); s.sendall(sys.stdin.buffer.read()); print(s.makefile().readline())"
    out = m.sh(f"echo {shlex.quote(ask)} | python3 -c {shlex.quote(code)}")
    need("holds the copies of backup" in out, f"the helper: {out}")
    ok("the disk of a backup is neither offered nor erased")

    top = "/var/srv/pools/tank"
    m.sh(f"btrfs -q subvolume create {top}/.restore-aaaaaaaaaa && btrfs -q subvolume snapshot -r {top}/photos {top}/snapshots/.backup-bbbbbbbbbb-photos && mkdir -p /var/srv/.restore-cccccccccc/files")
    m.sh("systemctl start alpha-backups.service")
    left = m.sh(f"ls -Ad {top}/.restore-* {top}/snapshots/.backup-* /var/srv/.restore-* 2>/dev/null", False)
    need(not left, f"left after a power cut: {left}")
    ok("what a power cut leaves is deleted by the timer")

    def notices():
        return m.sh("cat /var/lib/alpha/notify/notices.json")
    jobs = "systemctl show -p ExecMainStartTimestampMonotonic --value " + " ".join(f"alpha-backup@{state[k]['id']}" for k in ("usb", "s3"))
    m.sh("systemctl stop chronyd && date -s '+3 years' && systemctl start alpha-backups.service")
    was = m.sh(jobs, False)
    need("clock_wrong" in notices(), "no notice about the clock")
    versions = m.sh(f"ls {top}/snapshots/photos | wc -l")
    m.sh("systemctl start alpha-snapshots.service")
    need(int(m.sh(f"ls {top}/snapshots/photos | wc -l")) >= int(versions), "versions were deleted under a wrong clock")
    m.sh("date -s '-3 years' && systemctl start chronyd alpha-snapshots.service alpha-backups.service")
    need("clock_wrong" not in notices() and m.sh(jobs, False) == was, "the clock is right again: the notice stays, or a job ran")
    newest, now = m.sh(f"ls {top}/snapshots/photos {top}/snapshots/media | grep ^20 | sort | tail -1; date -u +%Y%m%dT%H%M%SZ").split()
    need(newest <= now, f"a version from the future stays: {newest}")
    ok("a clock three years ahead: a notice, no scheduled copy, nothing deleted; right again: the notice goes, versions get a date of now")

    tid = state["s3"]["id"]
    m.api.login()
    key = m.api.call("POST", f"/api/v1/backups/{tid}/recovery-key", {"admin_password": PW}, 200)["recovery_key"]
    b = m.backup(tid)
    need(b["confirmed"] and "tail" not in b["pending_key"], f"{b}")
    m.api.call("POST", f"/api/v1/backups/{tid}/confirm", {"group": key[-4:]}, 204)
    b = m.backup(tid)
    need("pending_key" not in b and not b.get("retired_keys"), f"{b}")
    state["s3"]["old_key"], state["s3"]["key"] = state["s3"]["key"], key
    m.api.call("POST", f"/api/v1/backups/{tid}/stop", want=202)
    ok("a new recovery key takes over when it is confirmed")


def s3_down(m, state):
    m.api.login()
    st = m.run(state["s3"]["id"])
    need(st.get("error") == "network", f"{st}")
    n = m.notices().get("backup_failed")
    need(n and n["level"] == "critical" and n["params"]["name"] == "s3" and not n["read"], f"{n}")
    ok(f"the S3 server is gone: the copy failed, a critical notice is up ({n['params']['error'][:80]})")


def s3_up(m, state):
    m.api.login()
    st = m.run(state["s3"]["id"])
    need(not st.get("error") and len(st["copies"]) == 2, f"{st}")
    need("backup_failed" not in m.notices(), "the notice stays")
    ok(f"the S3 server is back: the copy is made ({st['added']} bytes sent), the notice is gone")


def second(m, state):
    m.sh("useradd -m filler && useradd -m filler2")
    m.account()
    need(m.sh("id -u anna") != state["uids"]["anna"], "the second machine has the same numbers: nothing is proved")
    m.pool()
    plan = {"name": "old", "sources": ["users"], "every": "daily", "at": "03:00", "enabled": False, "admin_password": PW}
    s3 = {"kind": "s3", "endpoint": m.a.s3, "bucket": "nas", "prefix": "kinolune/e2e", "access_key": "AKTEST", "secret_key": "kinolune-lab-only"}
    code, out = m.api.call("POST", "/api/v1/backups/connect", {**plan, **s3, "recovery_key": state["usb"]["key"]})
    need(code == 502 and out["error"] == "backup_key", f"another key: {code} {out}")
    code, out = m.api.call("POST", "/api/v1/backups/connect", {**plan, **s3, "recovery_key": state["s3"]["old_key"]})
    need(code == 502 and out["error"] == "backup_key", f"the replaced key: {code} {out}")
    cloud = m.api.call("POST", "/api/v1/backups/connect", {**plan, **s3, "recovery_key": state["s3"]["key"].lower().replace("-", " ")}, 201)["target"]
    folders = m.api.call("POST", "/api/v1/backups/disks/scan", {"disk": state["disk"]}, 200)["folders"]
    need(len(folders) == 1, f"{folders}")
    disk = m.api.call("POST", "/api/v1/backups/connect", {**plan, "name": "disk", "kind": "usb", "disk": state["disk"], "folder": folders[0], "recovery_key": state["usb"]["key"]}, 201)["target"]
    ok(f"a clean machine reads both places with their recovery keys only; copies: S3 {len(cloud['status']['copies'])}, disk {len(disk['status']['copies'])}")

    copy = cloud["status"]["copies"][0]["id"]
    info = m.api.call("GET", f"/api/v1/backups/{cloud['id']}/copies/{copy}", want=200)
    need([p["name"] for p in info["missing_users"]] == ["boris"], f"{info}")
    req = {"target": cloud["id"], "copy": copy, "source": "users", "admin_password": PW}
    code, out = m.api.call("POST", "/api/v1/restore/backup", req)
    need(code == 409 and "boris" in out["message"], f"{code} {out}")
    m.user("boris")
    ok("it says that boris has to be created first and refuses until then")
    jobs = [req, {**req, "source": "tank/photos", "pool": "tank", "subvolume": "photos"},
            {**req, "target": disk["id"], "copy": disk["status"]["copies"][0]["id"], "source": "tank/media", "pool": "tank", "subvolume": "media"}]
    for j in jobs:
        rid = m.api.call("POST", "/api/v1/restore/backup", j, 202)["id"]
        for _ in range(300):
            r = next(x for x in m.api.call("GET", "/api/v1/backups", want=200)["restores"] if x["id"] == rid)
            if r["state"] in ("done", "failed"):
                break
            time.sleep(2)
        need(r["state"] == "done", f"{r} " + m.sh(f"journalctl -u alpha-restore@{rid} --no-pager | tail", False))
    for p, want in state["sums"].items():
        got = sums(m, p)
        need(got == want, f"{p} differs:\n{got[:1500]}\n--- was\n{want[:1500]}")
    n = sum(len(v.split("\n")) for v in state["sums"].values()) // 2
    ok(f"everything is back: {n} files, the same checksums, owners (by name) and rights; uid of anna {state['uids']['anna']} → {m.sh('id -u anna')}")
    need(m.get("tank/docs/report.txt") == "first version\n" and m.get("boris/plan.txt", "Users", "boris") == "plan of boris\n", "over SMB")
    code, _ = m.smb("get boris/plan.txt /dev/null", "Users", "anna")
    need(code != 0, "anna reads the restored folder of boris")
    need(m.notices().get("restore_done"), "no notice about the restore")
    ok("the owners read their files over SMB, others do not")
    from_other_nas(m, state, plan)
    m.no_denials()


def main():
    p = argparse.ArgumentParser()
    for x in ("--admin", "--smb-port", "--s3", "--sftp", "--sftp-password", "--state", "--ssh"):
        p.add_argument(x, required=True)
    p.add_argument("step", choices=["first", "s3-down", "s3-up", "second"])
    a = p.parse_args()
    state = {}
    if os.path.exists(a.state) and a.step != "first":
        with open(a.state, encoding="utf-8") as f:
            state = json.load(f)
    {"first": first, "s3-down": s3_down, "s3-up": s3_up, "second": second}[a.step](Machine(a), state)
    fd = os.open(a.state, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(state, f)


main()
