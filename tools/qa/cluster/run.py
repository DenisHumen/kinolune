#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""SYNC-019: a cluster of real servers in Docker, with clocks that jump.

    tools/qa/cluster/run.py <new alpha-media> <previous alpha-media>

Each server is a container of its own. All read their time from one file
(libfaketime), so the stand moves the whole house two days ahead while one
server is off. The binaries must run on the base image (Ubuntu 26.04, see
Dockerfile). Changes are made and read over the HTTP API; what the servers
store is read from their `sync.sqlite3`.

 1. three servers converge and compact their journals;
 2. a fourth joins from the compacted journals;
 3. a server is off for two days: the deletion made meanwhile is kept for
    it, it comes back and catches up, then the deletion goes everywhere;
 4. a server is off for 31 days: the others stop waiting for it, it comes
    back and goes on from the compacted journals, deletions included;
 5. a server is taken off the list and comes back when it connects;
 6. a server of the previous build joins, writes and reads.

Only the throwaway `pa-test-cluster-*` containers, network and image of
this run are created and removed.
"""

import json
import secrets
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path

PREFIX = "pa-test-cluster"
IMAGE = f"{PREFIX}:run"
NET = f"{PREFIX}-net"
PORT = 8487
DAY = 24 * 60 * 60
PASSWORD = secrets.token_hex(16)
FAMILY_KEY = secrets.token_hex(32)


def docker(*args, check=True):
    done = subprocess.run(["docker", *args], capture_output=True, text=True)
    if check and done.returncode:
        raise SystemExit(f"docker {args[0]}: {done.stderr.strip()}")
    return done.stdout.strip()


def film(n):
    return f"tmdb:movie:{n}"


class Clock:
    """The time of all servers: the real one plus some days."""

    def __init__(self, work):
        self.dir = work / "clock"
        self.dir.mkdir()
        self.days = 0
        self.move(0)

    def move(self, days):
        self.days += days
        new = self.dir / "next"
        new.write_text(f"+{self.days * DAY}s\n")
        new.replace(self.dir / "now")

    def now_ms(self):
        return int((time.time() + self.days * DAY) * 1000)


class Server:
    def __init__(self, work, clock, name, peers=(), build="new"):
        self.name = name
        self.build = build
        self.container = f"{PREFIX}-{name}"
        self.data = work / name
        self.data.mkdir()
        sync = "compact_secs = 2\nexchange_secs = 1\n" if build == "new" else ""
        config = self.data / "config.toml"
        config.write_text(
            f'[tls]\nenabled = false\n[discovery]\nenabled = false\nname = "{name}"\n'
            f"[metadata]\nenabled = false\n[sync]\n{sync}"
            f'[family]\nkey = "{FAMILY_KEY}"\ndiscover = false\n'
            f"peers = {json.dumps([f'http://{p.container}:{PORT}' for p in peers])}\n"
        )
        docker(
            "create", "--name", self.container, "--network", NET,
            "--user", f"{self.data.stat().st_uid}:{self.data.stat().st_gid}",
            "-p", f"127.0.0.1::{PORT}",
            "-v", f"{self.data}:/data", "-v", f"{clock.dir}:/clock:ro",
            "-e", "LD_PRELOAD=/usr/local/lib/libfaketime.so.1",
            "-e", "FAKETIME_TIMESTAMP_FILE=/clock/now",
            "-e", "FAKETIME_NO_CACHE=1",
            "-e", "FAKETIME_DONT_FAKE_MONOTONIC=1",
            "-e", "ALPHA_MEDIA_DATA_DIR=/data",
            "-e", "ALPHA_MEDIA_LISTEN=0.0.0.0:8487", "-e", "NO_COLOR=1",
            "-e", "ALPHA_MEDIA_LOG=info,pa_server::http=warn,pa_server::auth=warn",
            IMAGE, f"alpha-media-{build}", "--config", "/data/config.toml",
        )  # fmt: skip
        self.start()

    def start(self):
        docker("start", self.container)
        port = docker("port", self.container, str(PORT)).splitlines()[0]
        self.url = f"http://{port}"
        wait(f"{self.name} answers", lambda: self.call("GET", "/health") is not None)

    def stop(self):
        docker("stop", "-t", "20", self.container)

    def call(self, method, path, body=None, token=None):
        request = urllib.request.Request(self.url + path, method=method)
        if body is not None:
            request.data = json.dumps(body).encode()
            request.add_header("Content-Type", "application/json")
        if token:
            request.add_header("Authorization", f"Bearer {token}")
        with urllib.request.urlopen(request, timeout=10) as answer:
            text = answer.read()
        try:
            return json.loads(text) if text else {}
        except ValueError:
            return {}

    def setup(self):
        code = self.data / "setup-code.txt"
        wait("the setup code", code.exists)
        body = {"name": "Owner", "password": PASSWORD}
        body["setup_code"] = code.read_text().strip()
        self.call("POST", "/api/v1/auth/setup", body)

    def owner(self, method, path, body=None):
        """As the owner, signed in now: sessions do not live for days."""
        login = {"name": "Owner", "password": PASSWORD}
        answer = self.call("POST", "/api/v1/auth/login", login)
        token = answer.get("access_token") or answer["tokens"]["access_token"]
        return self.call(method, path, body, token)

    def set(self, n, **change):
        self.owner("PUT", f"/api/v1/progress/{film(n)}", change)

    def get(self, n):
        try:
            p = self.owner("GET", f"/api/v1/progress/{film(n)}")
        except urllib.error.HTTPError as e:
            if e.code == 404:
                return (None, False)
            raise
        return (p["position_ms"], p["watched"])

    def id(self):
        return self.owner("GET", "/api/v1/family")["server_id"]

    def member(self, server_id):
        for m in self.owner("GET", "/api/v1/family")["members"]:
            if m["server_id"] == server_id:
                return m
        return None

    def rows(self, sql):
        db = sqlite3.connect(f"file:{self.data}/sync.sqlite3?mode=ro", uri=True)
        try:
            return db.execute(sql).fetchone()[0]
        finally:
            db.close()

    def log(self):
        return self.rows("SELECT count(*) FROM node_log")

    def kept(self):
        return self.rows("SELECT count(*) FROM node_kept")

    def deletions(self):
        return self.rows("SELECT count(*) FROM journal WHERE body LIKE '%unwatch%'")


def wait(what, check, seconds=60):
    until = time.monotonic() + seconds
    last = None
    while time.monotonic() < until:
        try:
            if check():
                return
        except (OSError, sqlite3.Error, KeyError) as e:
            last = e
        time.sleep(0.5)
    raise SystemExit(f"FAILED: {what} ({last})")


def same(servers, films):
    want = [servers[0].get(n) for n in films]
    return all([s.get(n) for n in films] == want for s in servers[1:])


def ok(text):
    print(f"ok: {text}", flush=True)


def scenario(work):
    clock = Clock(work)
    a = Server(work, clock, "a")
    a.setup()
    b = Server(work, clock, "b", [a])
    # C knows only B: what it holds reaches A through B.
    c = Server(work, clock, "c", [b])
    for s in (b, c):
        wait(f"the owner's account on {s.name}", lambda s=s: s.id())

    for ms in range(1_000, 11_000, 1_000):
        a.set(1, position_ms=ms)
        c.set(2, position_ms=ms)
    for n in (1, 2, 3):
        b.set(n, watched=True)
    wait("three servers converge", lambda: same([a, b, c], [1, 2, 3]))
    assert a.get(1) == (10_000, True), a.get(1)
    for s in (a, b, c):
        wait(f"{s.name} compacts", lambda s=s: s.log() == 0)
        assert s.rows("SELECT count(*) FROM journal") == s.kept(), s.name
    ok(f"three servers converge, {a.kept()} entries kept of 23")

    d = Server(work, clock, "d", [a])
    wait("the fourth has it all", lambda: same([a, d], [1, 2, 3]))
    wait("the fourth has the base", lambda: d.kept() == a.kept() and d.log() == 0)
    for s in (b, c, d):
        wait(f"{s.name} lists all", lambda s=s: all(
            x is s or s.member(x.id()) for x in (a, b, c, d)))  # fmt: skip
    ok("a fourth server joins from the compacted journals")

    c.stop()
    a.set(1, watched=False)
    a.set(4, position_ms=4_000)
    wait("the others have it", lambda: same([a, b, d], [1, 4]))
    clock.move(2)
    time.sleep(12)
    assert all(s.deletions() == 1 for s in (a, b, d)), "kept for the one away"
    c_id = id_of(c)
    assert a.member(c_id)["lag_ops"] >= 2, a.member(c_id)
    c.start()
    wait("it catches up", lambda: same([a, c], [1, 2, 3, 4]))
    assert c.get(1)[1] is False
    wait("nothing is left to send", lambda: a.member(c_id)["lag_ops"] == 0)
    for s in (a, b, c, d):
        wait(f"the deletion goes from {s.name}", lambda s=s: s.deletions() == 0)
        assert s.get(1)[1] is False
    ok("two days off: the deletion waited, the server caught up, it went")

    c.stop()
    a.set(2, watched=False)
    clock.move(31)
    wait("the others stop waiting", lambda: a.member(c_id)["silent_since_ms"])
    for s in (a, b, d):
        wait(f"the deletion goes from {s.name}", lambda s=s: s.deletions() == 0)
    c.start()
    wait("it goes on from the base", lambda: c.get(2)[1] is False)
    wait("it is back", lambda: a.member(c_id)["silent_since_ms"] is None)
    wait("all the same", lambda: same([a, b, c, d], [1, 2, 3, 4]))
    ok("31 days off: left out, came back without the deleted mark")

    d_id = d.id()
    try:
        a.owner("DELETE", f"/api/v1/family/members/{d_id}")
        raise SystemExit("FAILED: a connected server was taken off the list")
    except urllib.error.HTTPError as e:
        assert e.code == 409, e.code
    d.stop()
    a.set(5, position_ms=5_000)
    wait("the others have it", lambda: same([a, b, c], [5]))
    time.sleep(6)
    assert a.log() > 0, "kept for the one away"
    a.owner("DELETE", f"/api/v1/family/members/{d_id}")
    for s in (a, b, c):
        wait(f"{s.name} forgets it", lambda s=s: s.member(d_id) is None)
        wait(f"{s.name} compacts", lambda s=s: s.log() == 0)
    d.start()
    wait("it is back", lambda: a.member(d_id) and d.get(5) == (5_000, False))
    ok("a server is taken off the list and comes back when it connects")

    old = Server(work, clock, "old", [a], build="old")
    wait("the previous build has it all", lambda: same([a, old], [1, 2, 3, 4, 5]))
    old.set(6, position_ms=6_000)
    a.set(6, watched=True)
    wait("both ways", lambda: same([a, b, c, d, old], [6]))
    assert a.get(6)[1] is True
    old_id = old.id()
    wait("its vector is known", lambda: a.member(old_id)["lag_ops"] is not None)
    old.stop()
    a.set(7, position_ms=7_000)
    old.start()
    wait("it catches up", lambda: same([a, old], [1, 2, 3, 4, 5, 6, 7]))
    for s in (a, b, c, d):
        wait("all the same", lambda s=s: same([a, s], [1, 2, 3, 4, 5, 6, 7]))
    ok("a server of the previous build reads and writes with the rest")


def id_of(server):
    """The id of a server that is off."""
    return server.rows("SELECT value FROM hub_meta WHERE key = 'hub_id'")


def clean():
    names = docker("ps", "-aq", "--filter", f"name=^{PREFIX}-").split()
    if names:
        docker("rm", "-f", *names)
    docker("network", "rm", NET, check=False)
    docker("image", "rm", IMAGE, check=False)


def main():
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    here = Path(__file__).resolve().parent
    work = Path(tempfile.mkdtemp(prefix="cluster-"))
    clean()
    try:
        context = work / "image"
        context.mkdir()
        for name, binary in zip(("new", "old"), sys.argv[1:], strict=True):
            shutil.copy(binary, context / name)
        docker("build", "-q", "-t", IMAGE, "-f", str(here / "Dockerfile"), str(context))
        docker("network", "create", NET)
        scenario(work)
        print("PASSED")
    except BaseException:
        for name in docker("ps", "-a", "--filter", f"name=^{PREFIX}-",
                           "--format", "{{.Names}}").split():  # fmt: skip
            print(f"--- {name}", flush=True)
            subprocess.run(["docker", "logs", "--tail", "15", name], check=False)
        raise
    finally:
        clean()
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    main()
