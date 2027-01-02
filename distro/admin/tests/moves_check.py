# SPDX-License-Identifier: MPL-2.0
"""Folders that change places under a running container (BUG-924, BUG-925, BUG-928).

After apps_check.py in apps-container.sh: a container writes a line with a number into
each of two folders all the time. The shared one is moved to the other pool, its pool is
put back to a version, the library is moved: after each the container runs again, writes
where the folder is now, and of what it wrote no number is missing.
"""
import json
import os
import socket
import time

from apps_lib import POOLS, app, ask, ok, settled, sh


def storage(op, **args):
    s = socket.socket(socket.AF_UNIX)
    s.settimeout(300)
    s.connect("/run/alpha-admin/storage.sock")
    s.sendall(json.dumps({"op": op, **args}).encode() + b"\n")
    data = b""
    while not data.endswith(b"\n") and (chunk := s.recv(65536)):
        data += chunk
    r = json.loads(data)
    ok(op, r.get("ok"), r)
    return r


def until(what, good, seconds=180):
    for _ in range(seconds * 2):
        if good():
            break
        time.sleep(0.5)
    ok(what, good(), sh("journalctl -n 60 --no-pager -o cat", check=False))


def numbers(folder):
    return [int(x) for x in open(f"{folder}/log").read().split()] if os.path.exists(f"{folder}/log") else []


def whole(what, folder):
    """It goes on there, and no number is missing since the start."""
    had = len(numbers(folder))
    until(f"{what}: the container writes in the new place", lambda: len(numbers(folder)) > had + 5)
    got = numbers(folder)
    ok(f"{what}: nothing it wrote is lost", got == list(range(1, len(got) + 1)), got[-30:])
    a = app(me)
    ok(f"{what}: it is given the folder", a["status"]["state"] == "running" and folder in [m.get("folder") for m in a["services"][0]["mounts"]], a)


docs = storage("folder_create", folder={"name": "Docs", "pool": "one", "everyone": "write", "trash": True, "versions": True})
ident = [f["id"] for f in docs["settings"]["folders"] if f["name"] == "Docs"][0]
shows = f"{POOLS}/one/media/Shows"
os.makedirs(shows)
sh(f"chgrp alpha-users {shows}; chmod 2775 {shows}")
for p in ("one", "two"):  # as the mount units of a pool do
    os.makedirs(f"/var/srv/media/{p}", exist_ok=True)
    sh(f"mount --bind {POOLS}/{p}/media /var/srv/media/{p}")
# The count goes on after a restart: it is in the container's own data.
loop = ("n=$(cat /data/n 2>/dev/null || echo 0); while :; do n=$((n+1)); echo $n >> /docs/log && echo $n >> /shows/log && echo $n > /data/n; sleep 0.1; done")
r = ask("app_install", app={"app": {"title": "Writer", "pool": "two", "services": [{
    "name": "main", "image": "busybox:1.36", "command": ["sh", "-c", loop],
    "mounts": [{"data": "own", "target": "/data", "write": True}, {"folder": f"{POOLS}/one/shares/Docs", "target": "/docs", "write": True},
               {"folder": shows, "target": "/shows", "write": True}]}]}})
ok("a container that writes is taken", r["ok"] and r.get("app"), r)
me = r["app"]["id"]
a = settled(me)
ok("it runs", not a.get("error") and a["status"]["state"] == "running", a)
whole("before", f"{POOLS}/one/shares/Docs")

# --- a shared folder goes to the other pool ---------------------------------------------
storage("folder_move", folder={"id": ident, "pool": "two"})
settings = lambda: [f for f in json.load(open("/var/lib/alpha/samba/settings.json"))["folders"] if f["id"] == ident][0]  # noqa: E731
until("the shared folder is moved", lambda: not settings().get("move_to") and not settings().get("carry") and not settings().get("was"))
ok("to the other pool", settings()["pool"] == "two", settings())
whole("after the move of a shared folder", f"{POOLS}/two/shares/Docs")

# --- all shared folders of the pool go back to a version --------------------------------
version = storage("snapshot_create", pool="two", subvolume="shares")["done"]
time.sleep(3)
then = len(numbers(f"{POOLS}/two/snapshots/shares/{version}/Docs"))
storage("snapshot_rollback", pool="two", subvolume="shares", snapshot=version, actor="anna", actor_password="Anna-pass-1")
now = f"{POOLS}/two/shares/Docs"
until("after the return to a version the container writes into the folder of now", lambda: len(numbers(now)) > then + 5)
ok("the state of before is there as a version", any(
    len(numbers(f"{POOLS}/two/snapshots/shares/{v}/Docs")) > then for v in os.listdir(f"{POOLS}/two/snapshots/shares")))

# --- the library ------------------------------------------------------------------------
storage("library_move_start", library={"library": 7, "title": "Shows", "by": "anna", "from": "one/Shows", "pool": "two"})
move = lambda: storage("library_move")["library_move"]  # noqa: E731
until("the library is copied", lambda: move()["phase"] != "copying")
m = move()
ok("whole", m["phase"] == "copied", m)
storage("library_move_switched", library=m)
until("the old folder of the library is cleaned", lambda: move()["phase"] != "cleaning")
m = move()
ok("the library is moved", m["phase"] == "done" and not os.path.exists(f"{shows}"), (m, sh(f"ls -la {shows}", check=False)))
new = f"{POOLS}/two/media/Shows"
had = len(numbers(new))
until("the container writes into the library in its new place", lambda: len(numbers(new)) > had + 5)
got = numbers(new)
ok("nothing it wrote into the library is lost, and nothing stayed behind", got == list(range(1, len(got) + 1)) and not m.get("left"), (m, got[-30:]))
ok("it is given it", new in [m.get("folder") for m in app(me)["services"][0]["mounts"]], app(me))

ask("app_remove", app={"id": me}, erase=True, actor_password="Anna-pass-1")
ok("the container is removed", settled(me) is None)
