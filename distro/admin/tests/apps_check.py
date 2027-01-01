# SPDX-License-Identifier: MPL-2.0
"""Checks of apps-container.sh: asks the apps helper as the web daemon does."""
import json
import os
import socket
import subprocess
import time
import urllib.request

APPS = "/var/lib/alpha/apps"
POOLS = "/var/srv/pools"


def ask(op, **args):
    s = socket.socket(socket.AF_UNIX)
    s.settimeout(120)
    s.connect("/run/alpha-admin/apps.sock")
    s.sendall(json.dumps({"op": op, "actor": "anna", **args}).encode() + b"\n")
    data = b""
    while chunk := s.recv(65536):
        data += chunk
        if data.endswith(b"\n"):
            break
    return json.loads(data)


def sh(cmd, check=True):
    r = subprocess.run(cmd, shell=True, capture_output=True, text=True)
    if check and r.returncode:
        raise SystemExit(f"{cmd}: {r.returncode}\n{r.stdout}{r.stderr}")
    return r.stdout.strip()


def ok(what, good, more=""):
    if not good:
        print(f"FAILED: {what}\n{more}", flush=True)
        print(sh("systemctl --failed --no-legend; journalctl -n 400 --no-pager -o cat | grep -v 'pids.max\\|BTRFS\\|alpha-admin-apps@' | tail -45", check=False))
        raise SystemExit(1)
    print(f"ok: {what}", flush=True)


def app(ident):
    for a in ask("apps")["apps"]["apps"]:
        if a["id"] == ident:
            return a
    return None


def settled(ident, seconds=600):
    """Wait until the job of the app is over."""
    end = time.time() + seconds
    while time.time() < end:
        a = app(ident)
        if a is None or not a.get("phase"):
            return a
        time.sleep(1)
    raise SystemExit(f"{ident}: the job does not end\n{a}\n" + sh("journalctl -n 80 --no-pager -o cat", check=False))


def get(port, path="/"):
    for _ in range(60):
        try:
            with urllib.request.urlopen(f"http://127.0.0.1:{port}{path}", timeout=5) as r:
                return r.read().decode(errors="replace")
        except OSError as e:
            last = e
            time.sleep(1)
    return f"no answer: {last}"


def inside(unit, cmd, check=True):
    return sh(f"podman exec {unit} sh -c '{cmd}'", check)


films = f"{POOLS}/one/media/Films"
os.makedirs(films)
sh(f"chgrp alpha-users {films}; chmod 2775 {films}; echo film > {films}/a.mkv; chmod 640 {films}/a.mkv; chown petro:alpha-users {films}/a.mkv")
os.makedirs(f"{POOLS}/one/shares/Private")
sh(f"echo secret > {POOLS}/one/shares/Private/s; ln -s /etc {POOLS}/one/media/link")

# --- an own app -------------------------------------------------------------------------
env = [
    {"name": "TRICKY", "value": "a 'b' \"c\" #d $HOME %n \\x = e "},
    {"name": "PASSWORD", "value": "p#w$1", "secret": True},
]
web = {
    "title": "Своя", "pool": "one",
    "services": [
        {
            "name": "web", "image": "busybox:1.36", "env": env,
            # 1.35 is the version that does not start.
            "command": ["sh", "-c", "busybox | head -1 | grep -q v1.35 && exit 1; mkdir -p /data/www; echo \"it's $((40+2)) 100%\" > /data/www/index.html; exec httpd -f -p 80 -h /data/www"],
            "ports": [{"host": 8099, "container": 80}],
            "mounts": [
                {"data": "site", "target": "/data", "write": True},
                {"folder": films, "target": "/films", "write": True},
                {"folder": f"{POOLS}/one/shares/Private", "target": "/private"},
            ],
            "after": [{"name": "db"}], "memory": 256 << 20,
        },
        {"name": "db", "image": "busybox:1.36", "command": ["sleep", "infinity"], "health": {"test": ["CMD", "true"], "interval": 30}},
    ],
}
web["services"][1]["health"] = {"test": ["true"], "interval": 30}
bad = json.loads(json.dumps(web))
bad["services"][0]["mounts"][1]["folder"] = f"{POOLS}/one/media/link"
r = ask("app_install", app={"app": bad})
ok("a link in place of a folder is not taken", r.get("problems", [{}])[0].get("code") == "folder_gone", r)
r = ask("app_install", app={"app": web})
ok("the app is taken", r["ok"] and r.get("app"), r)
me = r["app"]["id"]
a = settled(me)
ok(f"it is installed as {me}", not a.get("error"), a)
ok("it runs", a["status"]["state"] == "running" and a["status"]["memory"] > 0, a["status"])
ok("its page answers, the command came through whole", get(8099).strip() == "it's 42 100%", get(8099))
W, D = f"kinolune-app-{me}.web", f"kinolune-app-{me}.db"
ok("the password is not shown", all(not e.get("value") for s in a["services"] for e in s.get("env") or [] if e.get("secret")), a)
got = subprocess.run(["podman", "exec", W, "printenv", "TRICKY"], capture_output=True, text=True).stdout
ok("a variable with quotes, spaces and signs is whole", got == env[0]["value"] + "\n", repr(got))
got = subprocess.run(["podman", "exec", W, "printenv", "PASSWORD"], capture_output=True, text=True).stdout
ok("and the password", got == "p#w$1\n", repr(got))

# --- what it may see --------------------------------------------------------------------
ok("it reads a film of a person", inside(W, "cat /films/a.mkv") == "film")
inside(W, "echo new > /films/new; mkdir /films/d; cp /bin/busybox /films/suid; chmod 4755 /films/suid; echo x > /data/x")
st = os.stat(f"{films}/suid")
ok("its files are of nobody here, for the group of people", st.st_uid == 1879048192 and st.st_gid == os.stat(films).st_gid, st)
ok("a person may change them", sh(f"setpriv --reuid petro --regid petro --init-groups sh -c 'echo more >> {films}/new && rm {films}/new && rmdir {films}/d && echo yes'") == "yes")
os.remove(f"{films}/suid")
ok("a folder given to read is not written", "Read-only" in sh(f"podman exec {W} touch /private/x 2>&1", check=False))
ok("root inside is nobody outside", int(sh(f"ps -o uid= -p $(podman inspect -f '{{{{.State.Pid}}}}' {W})")) > 1_879_100_000)
def numbers(c):
    return open(f"/proc/{sh(f'podman inspect -f {{{{.State.Pid}}}} {c}')}/uid_map").read().split()[1]


ok("two containers have different numbers", numbers(W) != numbers(D))
ok("records and passwords are root's only", oct(os.stat(f"{APPS}/{me}/web.env").st_mode)[-3:] == "600" and oct(os.stat(APPS).st_mode)[-3:] == "700")
ok("no password in the units", "p#w$1" not in sh("cat /etc/containers/systemd/kinolune/*/* /etc/systemd/system/kinolune-app-*"))

# --- the network ------------------------------------------------------------------------
sh("systemd-run -q --unit=host-page -p WorkingDirectory=/usr/share/alpha python3 -m http.server 8790; sleep 1")
gate = sh(f"podman inspect -f '{{{{range .NetworkSettings.Networks}}}}{{{{.Gateway}}}}{{{{end}}}}' {W}")
own = sh("ip -4 -o addr show eth0 | awk '{print $4}' | cut -d/ -f1")
for at in (gate, own):
    out = inside(W, f"wget -q -T 4 -O - http://{at}:8790/ || echo closed", check=False)
    ok(f"the app does not reach this computer at {at}", out.endswith("closed"), out)
ok("it reaches the internet by name", "closed" not in inside(W, "wget -q -T 15 -O /dev/null http://example.com/ && echo open || echo closed", check=False))
sh("ip netns add far; ip link add far0 type veth peer name far1 netns far; ip addr add 203.0.113.1/24 dev far0; ip link set far0 up;"
   "ip netns exec far ip addr add 203.0.113.9/24 dev far1; ip netns exec far ip link set far1 up; ip netns exec far ip route add default via 203.0.113.1")
ok("a stranger from outside does not reach the app", sh("ip netns exec far curl -s -m 4 http://203.0.113.1:8099/ || echo closed").endswith("closed"))
sh("ip addr add 192.168.77.1/24 dev far0; ip netns exec far ip addr flush dev far1; ip netns exec far ip addr add 192.168.77.9/24 dev far1")
ok("a neighbour at home does", "42" in sh("ip netns exec far curl -s -m 8 http://192.168.77.1:8099/ || echo closed"))

# --- other requests ---------------------------------------------------------------------
r = ask("app_install", app={"app": {**web, "title": "Second"}})
ok("the same port is not given twice", r["problems"][0]["code"] == "port_taken", r)
r = ask("app_secrets", app={"id": me}, actor_password="wrong")
ok("passwords are shown to an administrator only", not r["ok"] and r["error"] == "denied", r)
r = ask("app_secrets", app={"id": me}, actor_password="Anna-pass-1")
ok("with the password they are", r["secrets"] == {"web/PASSWORD": "p#w$1"}, r)
r = ask("app_power", app={"id": me, "on": False})
time.sleep(12)
ok("it stops", app(me)["status"]["state"] == "stopped" and not os.path.exists(f"/run/kinolune-apps/{me}"), app(me))
ask("app_power", app={"id": me, "on": True})
ok("and starts, with its data", get(8099).strip() == "it's 42 100%")
ok("its log is there", ask("app_logs", app={"id": me, "lines": 50})["ok"])


# --- an update --------------------------------------------------------------------------
def image(name):
    """The tag names another image now."""
    p = f"{APPS}/{me}.json"
    rec = json.load(open(p))
    for s in rec["services"]:
        s["image"] = name
    json.dump(rec, open(p, "w"))


old = app(me)["services"][0]["digest"]
image("busybox:1.37")
sh("/usr/libexec/alpha/alpha-admin-priv apps-newer")
ok("a newer version is seen", app(me).get("newer") is True, app(me))
ask("app_update", app={"id": me})
a = settled(me)
ok("it is updated", not a.get("error") and a["services"][0]["digest"] != old and "1.37" in inside(W, "busybox | head -1"), a)
inside(W, "echo after > /data/x")
ask("app_undo", app={"id": me})
a = settled(me)
ok("the update is undone, with the data of that time", not a.get("error") and a["services"][0]["digest"] == old and inside(W, "cat /data/x") == "x" and "1.36" in inside(W, "busybox | head -1"), a)
image("busybox:1.35")
r = ask("app_update", app={"id": me})
a = settled(me)
ok("a version that does not start goes back by itself", a.get("error") == "undone" and a["services"][0]["digest"] == old, (r, a, sh("journalctl -n 60 --no-pager -o cat", check=False)))
ok("and the app works", get(8099).strip() == "it's 42 100%")
image("busybox:1.36")
ok("nothing is left of it", sorted(os.listdir(f"{POOLS}/one/apps")) == [me], os.listdir(f"{POOLS}/one/apps"))
ok("images that nobody needs are gone", sh("podman images").count("library/busybox") == 1, sh("podman images"))

# --- a move and a restart ---------------------------------------------------------------
ask("app_move", app={"id": me, "pool": "two"})
a = settled(me)
ok("it moved", not a.get("error") and a["pool"] == "two" and os.listdir(f"{POOLS}/one/apps") == [], a)
ok("with the data and their owners", inside(W, "cat /data/x") == "x" and os.stat(f"{POOLS}/two/apps/{me}/site/x").st_uid == 1879048192)
sh("systemctl stop 'kinolune-app-*' alpha-apps-firewall.service; rm -r /run/kinolune-apps/* 2>/dev/null; systemctl daemon-reload; systemctl start alpha-apps.service multi-user.target; systemctl start kinolune-app-%s.target" % me)
ok("after a restart it runs again", get(8099).strip() == "it's 42 100%")
sh(f"umount -l {films}", check=False)

# --- the catalog ------------------------------------------------------------------------
made = subprocess.run(["/var/lab/make-app", "uptime-kuma", "two"], capture_output=True, text=True)
if made.returncode == 0:
    r = ask("app_install", app={"app": json.loads(made.stdout)})
    ok("an app of the catalog is taken", r["ok"] and r.get("app"), r)
    k = r["app"]["id"]
    a = settled(k)
    ok(f"{k} runs", not a.get("error") and a["status"]["state"] == "running", a)
    ok("its page opens", "<html" in get(a["web"]["port"]).lower(), get(a["web"]["port"])[:300])
    ask("app_remove", app={"id": k}, erase=True, actor_password="Anna-pass-1")
    ok("it is removed with its data", settled(k) is None and not os.path.exists(f"{POOLS}/two/apps/{k}"))
else:
    ok("the catalog", False, made.stderr)

# --- a removal --------------------------------------------------------------------------
r = ask("app_remove", app={"id": me}, erase=True, actor_password="wrong")
ok("erasing needs the password", not r["ok"] and r["error"] == "denied", r)
ask("app_remove", app={"id": me})
ok("it is removed", settled(me) is None)
ok("its data stays", open(f"{POOLS}/two/apps/{me}/site/x").read() == "x\n")
left = ask("apps")["apps"]["left"]
ok("and is offered again", [x["id"] for x in left] == [me], left)
ok("no units, networks, containers", sh("ls /etc/containers/systemd/kinolune; systemctl list-units --no-legend 'kinolune-app-*'; podman ps -aq; podman network ls -q | grep kinolune || true") == "")
ask("app_adopt", app={"id": me, "pool": "two"})
a = settled(me)
ok("it is back with its data", not a.get("error") and get(8099).strip() == "it's 42 100%" and inside(W, "cat /data/x") == "x", a)

# --- the history of tasks (DIST-066) ------------------------------------------------------
done = json.load(open("/var/lib/alpha/tasks/tasks.json"))
kinds = {t["kind"] for t in done}
ok("every job is in the history", {"app_install", "app_update", "app_move", "app_remove"} <= kinds, kinds)
ok("nothing runs for ever", not [t for t in done if t["state"] == "running"], done)
ok("the version that did not start is a failed task", any(t["kind"] == "app_update" and t["state"] == "failed" and t.get("error") for t in done), done)
ok("the history is for the daemon to read", sh("stat -c '%G' /var/lib/alpha/tasks/tasks.json").strip() == "alpha-admin")
