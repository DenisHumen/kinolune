#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""SYNC-020: random failures of a server cluster (ADR-0157 §7).

    tools/qa/cluster/chaos.py <alpha-media> [--runs 20] [--seed N]
        [--workers 2] [--minutes M] [--out DIR]

Every scenario is made from one number, its seed: 3-5 servers, who links to
whom, who writes what and what breaks when. `--seed N --runs 1` plays the
scenario N again: the same plan, though not the same microseconds.

What breaks: the network splits (both ways, one way, one pair), packets are
lost, doubled and late, a server is killed with -9 while it writes, its disk
is full, its clock jumps (also back), it restarts without its cache.

People write through the HTTP API of any server. Then everything is mended
and nothing is restarted by hand; within `HEAL` seconds:

 1. all servers show the same, and nobody has anything left to send;
 2. no confirmed change is lost: what a film ends with is the last change
    of one of the servers, never an earlier one;
 3. a film marked watched and never unmarked is watched;
 4. it stays so after the journals are compacted;
 5. the databases are whole.

A broken promise prints the seed, the plan and what was written, and keeps
the databases and logs in `--out`. Only the throwaway `pa-test-chaos-*`
containers, networks and the image of this run are made and removed.
"""

import argparse
import concurrent.futures
import json
import random
import secrets
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request
from pathlib import Path

PREFIX = f"pa-test-chaos-{secrets.token_hex(3)}"
IMAGE = f"{PREFIX}:run"
PORT = 8487
PASSWORD = secrets.token_hex(16)
DAY = 24 * 60 * 60
MOST = 5
FILMS = 6
HEAL = 90
STEP = 0.7


class Broken(Exception):
    """A promise of the cluster is broken."""


def docker(*args, check=True):
    done = subprocess.run(["docker", *args], capture_output=True, text=True)
    if check and done.returncode:
        raise RuntimeError(f"docker {args[0]}: {done.stderr.strip()}")
    return done.stdout.strip()


# ------------------------------------------------------------------ the plan


def plan(seed):
    """The scenario of `seed`: only the seed decides."""
    r = random.Random(seed)
    n = r.randint(3, MOST)
    # Each server links to one started before it, some to one more.
    links = [[] for _ in range(n)]
    for i in range(1, n):
        links[i] = sorted(r.sample(range(i), min(i, r.choice([1, 1, 2]))))
    steps, value = [], 0
    down, full = set(), set()
    for _ in range(r.randint(8, 16)):
        step = {"faults": [], "writes": [[] for _ in range(n)]}
        for _ in range(r.choice([0, 1, 1, 2])):
            fault = one_fault(r, n, down, full)
            if fault:
                step["faults"].append(fault)
        for _ in range(r.randint(1, 6)):
            value += 1
            film = r.randrange(FILMS)
            roll = r.random()
            if roll < 0.70:
                change = {"position_ms": value * 1000}
            else:
                change = {"watched": roll < 0.90}
            step["writes"][r.randrange(n)].append([film, change])
        steps.append(step)
    return {"seed": seed, "servers": n, "links": links, "steps": steps}


def one_fault(r, n, down, full):
    who = r.randrange(n)
    other = r.choice([i for i in range(n) if i != who])
    kind = r.choice(
        ["split", "oneway", "pair", "noise", "kill", "kill", "disk", "clock",
         "clock", "cache", "mend", "mend"]
    )  # fmt: skip
    if kind == "split":
        side = r.sample(range(n), r.randint(1, n - 1))
        return {"do": "split", "side": sorted(side)}
    if kind in ("oneway", "pair"):
        return {"do": kind, "who": who, "from": other}
    if kind == "noise":
        return {
            "do": "noise", "who": who, "loss": r.randint(2, 30),
            "duplicate": r.randint(0, 25), "delay_ms": r.randint(1, 120),
        }  # fmt: skip
    if kind == "kill":
        if who in down:
            down.discard(who)
            return {"do": "start", "who": who}
        down.add(who)
        return {"do": "kill", "who": who, "after_ms": r.randint(0, 80)}
    if kind == "disk":
        if who in full:
            full.discard(who)
            return {"do": "free", "who": who}
        full.add(who)
        return {"do": "fill", "who": who}
    if kind == "clock":
        reach = r.choice([600, DAY, 2 * DAY, 400 * DAY])
        return {"do": "clock", "who": who, "seconds": r.randint(-reach, reach)}
    if kind == "cache":
        if who in down:
            return None
        return {"do": "cache", "who": who}
    return {"do": "mend"}


# --------------------------------------------------------------- the servers


class Server:
    """One container for the whole run; `alpha-media` in it comes and goes."""

    def __init__(self, world, index):
        self.name = f"{world}-{index}"
        self.token = None
        docker(
            "run", "-d", "--init", "--name", self.name, "--network", PREFIX,
            "--cap-add", "NET_ADMIN", "--memory", "512m",
            "--tmpfs", "/data:size=32m,mode=0777", "--tmpfs", "/clock:mode=0777",
            "--tmpfs", "/logs:size=16m,mode=0777", IMAGE, "sleep", "infinity",
        )  # fmt: skip
        self.ip = docker(
            "inspect", "-f", "{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}",
            self.name,
        )  # fmt: skip
        self.shell = subprocess.Popen(
            ["docker", "exec", "-i", self.name, "bash"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT, text=True,
        )  # fmt: skip
        self.lock = threading.Lock()

    def sh(self, command, check=True):
        with self.lock:
            self.shell.stdin.write(f"{command}\necho __END__ $?\n")
            self.shell.stdin.flush()
            out = []
            for line in self.shell.stdout:
                if line.startswith("__END__"):
                    code = int(line.split()[1])
                    break
                out.append(line)
            else:
                raise RuntimeError(f"{self.name}: the shell is gone")
        text = "".join(out)
        if check and code:
            raise RuntimeError(f"{self.name}: {command}: {text}")
        return text

    def fresh(self, peers, key):
        """Nothing is left of the scenario before."""
        self.kill()
        self.token = None
        self.sh("rm -rf /data/* /data/.[!.]* /logs/*; true")
        self.quiet()
        self.clock(0)
        config = (
            f'[tls]\nenabled = false\n[discovery]\nenabled = false\nname = "{self.name}"\n'
            "[metadata]\nenabled = false\n[sync]\ncompact_secs = 2\nexchange_secs = 1\n"
            f'[family]\nkey = "{key}"\ndiscover = false\n'
            f"peers = {json.dumps([f'http://{p.ip}:{PORT}' for p in peers])}\n"
        )
        self.sh(f"cat > /data/config.toml <<'END'\n{config}END")
        self.start()

    def start(self):
        if self.running():
            return
        self.sh(
            "chown -R 1000:1000 /data; "
            "setsid setpriv --reuid 1000 --regid 1000 --clear-groups "
            # Only the server itself loads libfaketime: loaded as root first,
            # it leaves shared memory that the server may not open.
            "env LD_PRELOAD=/usr/local/lib/libfaketime.so.1 FAKETIME_NO_CACHE=1 "
            "FAKETIME_TIMESTAMP_FILE=/clock/now FAKETIME_DONT_FAKE_MONOTONIC=1 "
            "ALPHA_MEDIA_DATA_DIR=/data ALPHA_MEDIA_LISTEN=0.0.0.0:8487 NO_COLOR=1 "
            "ALPHA_MEDIA_LOG=info,pa_server::http=warn,pa_server::auth=warn "
            "alpha-media-new --config /data/config.toml "
            "</dev/null >>/logs/server.log 2>&1 &"
        )

    def running(self):
        return bool(self.sh("pgrep -x alpha-media-new", check=False).strip())

    def kill(self, signal="KILL"):
        self.sh(
            f"pkill -{signal} -x alpha-media-new; "
            "for i in $(seq 200); do pgrep -x alpha-media-new >/dev/null || break; "
            "sleep 0.05; done; true"
        )

    def clock(self, seconds):
        self.sh(f"echo '{seconds:+d}s' > /clock/next && mv /clock/next /clock/now")

    def fill(self):
        self.sh("dd if=/dev/zero of=/data/ballast bs=4k 2>/dev/null; true")

    def free(self):
        self.sh("rm -f /data/ballast")

    def deaf_to(self, ips):
        for ip in ips:
            self.sh(f"iptables -w -A INPUT -s {ip} -j DROP")

    def noise(self, ips, loss, duplicate, delay_ms):
        """Only between servers: the people see their answers."""
        self.sh("tc qdisc del dev eth0 root 2>/dev/null; true")
        self.sh(
            "tc qdisc add dev eth0 root handle 1: prio bands 4 "
            "priomap 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 && "
            "tc qdisc add dev eth0 parent 1:4 netem "
            f"loss {loss}% duplicate {duplicate}% delay {delay_ms}ms {delay_ms // 2}ms"
        )
        for ip in ips:
            self.sh(
                "tc filter add dev eth0 parent 1: protocol ip prio 1 u32 "
                f"match ip dst {ip}/32 flowid 1:4"
            )

    def quiet(self):
        self.sh("iptables -w -F INPUT; tc qdisc del dev eth0 root 2>/dev/null; true")

    # the HTTP API

    def call(self, method, path, body=None, token=None, timeout=5):
        request = urllib.request.Request(f"http://{self.ip}:{PORT}{path}", method=method)
        if body is not None:
            request.data = json.dumps(body).encode()
            request.add_header("Content-Type", "application/json")
        if token:
            request.add_header("Authorization", f"Bearer {token}")
        with urllib.request.urlopen(request, timeout=timeout) as answer:
            text = answer.read()
        try:
            return json.loads(text) if text else {}
        except ValueError:
            return {}

    def login(self):
        body = {"name": "Owner", "password": PASSWORD}
        answer = self.call("POST", "/api/v1/auth/login", body)
        self.token = answer.get("access_token") or answer["tokens"]["access_token"]

    def owner(self, method, path, body=None):
        for _ in range(2):
            if not self.token:
                self.login()
            try:
                return self.call(method, path, body, self.token)
            except urllib.error.HTTPError as e:
                # A jump of the clock ends the session.
                if e.code != 401:
                    raise
                self.token = None
        raise OSError("not signed in")

    def setup(self):
        until(30, "the setup code", lambda: self.sh("cat /data/setup-code.txt 2>/dev/null; true"))
        code = self.sh("cat /data/setup-code.txt").strip()
        body = {"name": "Owner", "password": PASSWORD, "setup_code": code}
        until(30, "it is set up", lambda: self.call("POST", "/api/v1/auth/setup", body) or True)

    def film(self, n):
        try:
            p = self.owner("GET", f"/api/v1/progress/tmdb:movie:{n + 1}")
        except urllib.error.HTTPError as e:
            if e.code == 404:
                return [None, False]
            raise
        return [p["position_ms"], p["watched"]]

    def films(self):
        return [self.film(n) for n in range(FILMS)]

    def behind(self):
        """Members that lack something of this server, as it knows."""
        family = self.owner("GET", "/api/v1/family")
        others = [m for m in family["members"] if m["server_id"] != family["server_id"]]
        return len(others), [m["server_id"] for m in others if m.get("lag_ops") != 0]


def until(seconds, what, check):
    end = time.monotonic() + seconds
    last = None
    while time.monotonic() < end:
        try:
            if check():
                return
        except (OSError, KeyError) as e:
            last = e
        time.sleep(0.25)
    raise Broken(f"{what}: not in {seconds} s ({last})")


# -------------------------------------------------------------- the scenario


class World:
    def __init__(self, index, out):
        self.name = f"{PREFIX}-{index}"
        self.out = out
        self.servers = [Server(self.name, i) for i in range(MOST)]

    def play(self, seed):
        self.plan = plan(seed)
        self.written = []
        n = self.plan["servers"]
        key = secrets.token_hex(32)
        self.up = self.servers[:n]
        for s in self.servers[n:]:
            s.kill()
        for s, links in zip(self.up, self.plan["links"], strict=True):
            s.fresh([self.up[i] for i in links], key)
        self.up[0].setup()
        for s in self.up:
            until(60, f"the owner's account on {s.name}", lambda s=s: s.login() or True)
        self.down = set()
        for number, step in enumerate(self.plan["steps"]):
            self.step(number, step)
        self.mend(everything=True)
        self.promises()

    def step(self, number, step):
        began = time.monotonic()
        kills = [f for f in step["faults"] if f["do"] == "kill"]
        for fault in step["faults"]:
            if fault not in kills:
                self.fault(fault)
        with concurrent.futures.ThreadPoolExecutor(MOST + len(kills)) as pool:
            jobs = [
                pool.submit(self.write, number, i, writes)
                for i, writes in enumerate(step["writes"])
            ]
            jobs += [pool.submit(self.fault, f) for f in kills]
            for job in jobs:
                job.result()
        time.sleep(max(0, STEP - (time.monotonic() - began)))

    def write(self, number, index, writes):
        server = self.up[index]
        for film, change in writes:
            entry = {"step": number, "server": index, "film": film, **change}
            try:
                server.owner("PUT", f"/api/v1/progress/tmdb:movie:{film + 1}", change)
                entry["answer"] = "ok"
            except urllib.error.HTTPError as e:
                entry["answer"] = e.code
            except (OSError, KeyError) as e:
                entry["answer"] = str(e) or type(e).__name__
            self.written.append(entry)

    def others(self, index):
        return [s.ip for i, s in enumerate(self.up) if i != index]

    def fault(self, f):
        do = f["do"]
        if do == "split":
            side = set(f["side"])
            for i, s in enumerate(self.up):
                s.deaf_to(
                    o.ip for j, o in enumerate(self.up) if (i in side) != (j in side)
                )
        elif do == "oneway":
            self.up[f["who"]].deaf_to([self.up[f["from"]].ip])
        elif do == "pair":
            self.up[f["who"]].deaf_to([self.up[f["from"]].ip])
            self.up[f["from"]].deaf_to([self.up[f["who"]].ip])
        elif do == "noise":
            self.up[f["who"]].noise(
                self.others(f["who"]), f["loss"], f["duplicate"], f["delay_ms"]
            )
        elif do == "kill":
            time.sleep(f["after_ms"] / 1000)
            self.up[f["who"]].kill()
        elif do == "start":
            self.up[f["who"]].start()
        elif do == "fill":
            self.up[f["who"]].fill()
        elif do == "free":
            self.up[f["who"]].free()
        elif do == "clock":
            self.up[f["who"]].clock(f["seconds"])
        elif do == "cache":
            self.up[f["who"]].kill("TERM")
            self.up[f["who"]].sh("rm -rf /data/cache")
            self.up[f["who"]].start()
        elif do == "mend":
            self.mend(everything=False)

    def mend(self, everything):
        for s in self.up:
            s.quiet()
            if everything:
                s.free()
                s.clock(0)
        if everything:
            for s in self.up:
                s.start()

    def same(self):
        seen = [s.films() for s in self.up]
        return all(films == seen[0] for films in seen)

    def settled(self):
        for s in self.up:
            known, behind = s.behind()
            if known != len(self.up) - 1 or behind:
                return False
        return self.same()

    def promises(self):
        until(HEAL, "all servers have the same", self.settled)
        self.confirmed(self.up[0].films())
        time.sleep(6)
        until(30, "all servers have the same after compaction", self.settled)
        self.confirmed(self.up[0].films())
        for s in self.up:
            for db in s.sh("find /data -name '*.sqlite3' -o -name '*.db'").split():
                answer = s.sh(f"sqlite3 {db} 'PRAGMA integrity_check'").strip()
                if answer != "ok":
                    raise Broken(f"{s.name}: {db}: {answer}")

    def confirmed(self, films):
        for film, (position, watched) in enumerate(films):
            for field, value in (("position_ms", position), ("watched", watched)):
                allowed, must = self.allowed(film, field)
                if value in allowed or (not must and value in (None, 0, False)):
                    continue
                raise Broken(
                    f"film {film}: {field} is {value}, may be {sorted(allowed)}"
                )

    def allowed(self, film, field):
        """What `film` may end with: of each server its last confirmed change
        or one after it that got no answer."""
        allowed, must = set(), False
        for server in range(len(self.up)):
            mine = [
                w for w in self.written
                if w["server"] == server and w["film"] == film and field in w
            ]  # fmt: skip
            last = max((i for i, w in enumerate(mine) if w["answer"] == "ok"), default=0)
            allowed |= {w[field] for w in mine[last:]}
            must = must or any(w["answer"] == "ok" for w in mine)
        # Unmarking takes the position back.
        unmarked = any(w["film"] == film and w.get("watched") is False for w in self.written)
        if field == "position_ms" and unmarked:
            must = False
        return allowed, must

    def keep(self, seed, why):
        where = self.out / f"seed-{seed}"
        shutil.rmtree(where, ignore_errors=True)
        where.mkdir(parents=True)
        report = {
            "why": why, "plan": self.plan, "written": self.written, "servers": {},
        }  # fmt: skip
        for s in self.up:
            try:
                report["servers"][s.name] = {"films": s.films(), "behind": s.behind()}
            except (OSError, KeyError) as e:
                report["servers"][s.name] = str(e)
            for kind, folder in (("data", "/data"), ("logs", "/logs")):
                with open(where / f"{s.name}-{kind}.tar", "wb") as file:
                    subprocess.run(
                        ["docker", "exec", s.name, "tar", "cf", "-", "-C", folder, "."],
                        stdout=file, stderr=subprocess.DEVNULL, check=False,
                    )  # fmt: skip
        (where / "report.json").write_text(json.dumps(report, indent=1))
        return where


def clean():
    names = docker("ps", "-aq", "--filter", f"name=^{PREFIX}-").split()
    if names:
        docker("rm", "-f", *names)
    docker("network", "rm", PREFIX, check=False)
    docker("image", "rm", IMAGE, check=False)


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n", 1)[0])
    parser.add_argument("binary")
    parser.add_argument("--runs", type=int, default=20)
    parser.add_argument("--seed", type=int, help="the first seed; the next follow")
    parser.add_argument("--workers", type=int, default=2)
    parser.add_argument("--minutes", type=float, help="start nothing new after this")
    parser.add_argument("--out", type=Path, default=Path("chaos-failures"))
    parser.add_argument("--plan", action="store_true", help="only print the plan")
    args = parser.parse_args()
    first = args.seed if args.seed is not None else secrets.randbelow(10**9)
    if args.plan:
        print(json.dumps(plan(first), indent=1))
        return 0
    here = Path(__file__).resolve().parent
    seeds = iter(range(first, first + args.runs))
    lock = threading.Lock()
    began = time.monotonic()
    done, failed = [], []

    def worker(index):
        world = World(index, args.out)
        while True:
            late = args.minutes and time.monotonic() - began > args.minutes * 60
            with lock:
                seed = None if late else next(seeds, None)
            if seed is None:
                return
            start = time.monotonic()
            try:
                world.play(seed)
                line = "ok"
            except (Broken, RuntimeError) as e:
                line = f"FAILED: {e} (kept in {world.keep(seed, str(e))})"
                failed.append(seed)
            done.append(seed)
            took = time.monotonic() - start
            print(f"[{len(done)}/{args.runs}] seed {seed}: {line} ({took:.0f} s)", flush=True)

    with tempfile.TemporaryDirectory(prefix="chaos-") as context:
        for name in ("new", "old"):
            shutil.copy(args.binary, Path(context) / name)
        docker("build", "-q", "-t", IMAGE, "-f", str(here / "Dockerfile"), context)
    try:
        # One for all: a scenario has its own family key, and Docker has
        # room for some thirty networks only.
        docker("network", "create", PREFIX)
        with concurrent.futures.ThreadPoolExecutor(args.workers) as pool:
            for job in [pool.submit(worker, i) for i in range(args.workers)]:
                job.result()
    finally:
        clean()
    print(f"{len(done)} scenarios, {len(failed)} failed: {sorted(failed)}")
    for seed in sorted(failed):
        print(f"again: tools/qa/cluster/chaos.py <alpha-media> --runs 1 --seed {seed}")
    return 1 if failed or not done else 0


if __name__ == "__main__":
    sys.exit(main())
