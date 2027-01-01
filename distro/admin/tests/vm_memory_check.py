# SPDX-License-Identifier: MPL-2.0
"""Measures of vm-memory.sh: what the system and its parts hold at rest and at work (BUG-772)."""

import argparse
import os
import time

from vm_disks_check import PW, VM, need, ok

FILES = int(os.environ.get("FILES", "20000"))
ROOT = "/var/srv/media/tank/Домашні"
# Every second: what is free, what lies in the compressed swap, what the media server holds itself.
WATCH = r"""while :; do a=$(awk '/^MemAvailable/{print $2}' /proc/meminfo)
s=$(awk 'NR>1{u+=$4}END{print u+0}' /proc/swaps); m=$(awk '/^anon /{print int($2/1024)}' /sys/fs/cgroup/system.slice/alpha-media.service/memory.stat)
echo "$a $s ${m:-0}"; sleep 1; done > /run/watch"""


class Watch:
    """The worst second of a piece of work."""

    def __init__(self, v, name):
        self.v, self.name = v, name

    def __enter__(self):
        self.v.sh("systemctl stop watch-memory 2>/dev/null; rm -f /run/watch", False)
        self.v.sh("cat > /run/watch.sh <<'E'\n" + WATCH + "\nE\nsystemd-run -q --unit watch-memory bash /run/watch.sh")
        self.start = time.time()

    def __exit__(self, *exc):
        if exc[0]:
            return
        rows = [[int(x) // 1024 for x in r.split()] for r in self.v.sh("cat /run/watch").splitlines() if len(r.split()) == 3]
        total = int(self.v.sh("awk '/^MemTotal/{print $2}' /proc/meminfo")) // 1024
        print(f"| {self.name} | {total - min(r[0] for r in rows)} of {total} MB | {max(r[1] for r in rows)} MB | {max(r[2] for r in rows)} MB | {time.time() - self.start:.0f} s |", flush=True)


def killed(v):
    n = int(v.sh("awk '/^oom_kill /{print $2}' /proc/vmstat"))
    need(n == 0, f"{n} programs were killed: " + v.sh("journalctl -k -o cat | grep -i 'killed process' | head", False))


def scanned(v, lib):
    for _ in range(1800):
        s = v.call("GET", "/api/v1/media/libraries/status")
        mine = next(x for x in s["libraries"] if x["id"] == lib)
        if not s.get("scan") and not s["queued_scans"] and mine["files"] >= FILES:
            return
        time.sleep(1)
    need(False, f"the scan does not end: {s}")


def app(v):
    return next((a for a in v.call("GET", "/api/v1/apps")["apps"] if a.get("catalog") == "immich" or "immich" in a["id"]), None)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--admin", required=True)
    p.add_argument("--ssh", required=True)
    v = VM(p.parse_args())
    v.sh(f"useradd -m -G wheel anna; echo 'anna:{PW}' | chpasswd")
    v.login()
    disk = v.call("GET", "/api/v1/storage")["disks"][0]
    v.call("POST", "/api/v1/storage/pools", {"name": "tank", "goal": "max_space", "disks": [disk["id"]], "admin_password": PW})
    print("| | taken at most | compressed swap | media server | time |\n|---|---|---|---|---|", flush=True)
    time.sleep(60)
    with Watch(v, "at rest"):
        time.sleep(30)

    v.sh(f"""mkdir -p '{ROOT}'; cd '{ROOT}'; cp /var/tmp/clip.mkv ../.one; for i in $(seq {FILES}); do d=$((i / 200)); mkdir -p "$d"; f="$d/clip $i.mkv"
cp --reflink=always ../.one "$f"; echo "$i" >> "$f"; done; rm ../.one; chown -R --reference=/var/srv/media/tank .""")
    with Watch(v, f"{FILES} files are looked through"):
        v.call("POST", "/api/v1/media/libraries", {"name": "Домашні", "path": ROOT, "content": "personal"})
        lib = next(x["id"] for x in v.call("GET", "/api/v1/media/libraries/status")["libraries"] if x["name"] == "Домашні")
        scanned(v, lib)
    killed(v)
    ok(f"{FILES} files are in the library")

    with Watch(v, "Immich is installed"):
        v.call("POST", "/api/v1/apps", {"pool": "tank", "catalog": "immich", "folders": {}})
        for _ in range(900):
            a = app(v)
            if a and not a.get("phase"):
                break
            time.sleep(2)
        need(a and not a.get("error"), f"Immich: {a}")
        time.sleep(60)
    killed(v)
    with Watch(v, "Immich and everything again"):
        v.sh(f"find '{ROOT}' -name '*.mkv' -exec touch -d yesterday {{}} +; echo 3 > /proc/sys/vm/drop_caches")
        v.call("POST", "/api/v1/media/libraries/scan")
        time.sleep(5)
        scanned(v, lib)
    killed(v)
    print(v.sh("systemd-cgtop -b -n 1 -m --depth=3 2>/dev/null | head -14; free -m; podman stats --no-stream --format '{{.Name}} {{.MemUsage}}'", False))
    ok("nothing was killed")


if __name__ == "__main__":
    main()
