# SPDX-License-Identifier: MPL-2.0
"""Checks of vm-home-e2e.sh: notices that go out (DIST-073), a person and the shared folders (DIST-075),
a power cut with a made-up UPS on a serial line (DIST-076)."""

import argparse
import shlex
import socket
import subprocess
import threading
import time

from vm_disks_check import PW, VM, need, ok, refused

BORIS = "boris horse staple"
NTFY = r'''
import http.server
class H(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        self.rfile.read(int(self.headers["Content-Length"]))
        open("/root/got", "a").write(self.path + " " + self.headers["Title"] + " " + self.headers["Priority"] + "\n")
        self.send_response(200); self.end_headers()
    def log_message(self, *a): pass
http.server.HTTPServer(("127.0.0.1", 8123), H).serve_forever()
'''
UPS_CONF = """[lab]
\tdriver = nutdrv_qx
\tport = /dev/ttyS1
\tprotocol = megatec
\tpollinterval = 1
\tdefault.battery.voltage.high = 13.6
\tdefault.battery.voltage.low = 10.4
"""


class Ups:
    """Megatec, what cheap UPSes speak, on the other end of the serial line of the VM."""

    def __init__(self, path):
        self.s = socket.socket(socket.AF_UNIX)
        self.s.connect(path)
        self.volts, self.dark, self.said, self.gone = 13.6, False, [], False
        threading.Thread(target=self.talk, daemon=True).start()

    def talk(self):
        buf = b""
        while True:
            try:
                more = self.s.recv(100)
            except OSError:
                more = b""
            if not more:
                self.gone = True  # the machine is off
                return
            buf += more
            while b"\r" in buf:
                cmd, buf = buf.split(b"\r", 1)
                cmd = cmd.decode("ascii", "replace").strip("\n\0")
                if cmd not in ("Q1", "F", "I"):
                    self.said.append(cmd)
                answer = {
                    "Q1": f"({0 if self.dark else 230:05.1f} 230.0 230.0 017 50.0 {self.volts:04.1f} 25.0 {self.dark:d}0001001",
                    "F": "#230.0 004 12.00 50.0",
                    "I": f"#{'KINOLUNE':15} {'LAB950':10} {'V1.0':10}",
                }.get(cmd)
                if answer:
                    self.s.sendall(answer.encode() + b"\r")


def until(what, check, seconds=60):
    end = time.time() + seconds
    while time.time() < end:
        got = check()
        if got:
            return got
        time.sleep(1)
    need(False, what() if callable(what) else what)
    return None


def notices(v):
    return [n["code"] for n in v.call("GET", "/api/v1/notices")["notices"]]


def outside(v):
    """DIST-073: the address of the owner, a test notice."""
    v.sh(f"cat > /root/ntfy.py <<'EOF'\n{NTFY}\nEOF\nsystemd-run -q --unit=ntfy python3 -I /root/ntfy.py")
    until("the stand-in for ntfy does not listen", lambda: v.sh("(: < /dev/tcp/127.0.0.1/8123) 2>/dev/null && echo yes", False))
    want = {"ntfy_url": "http://127.0.0.1:8123/home"}
    got = v.call("POST", "/api/v1/notify/test", {"by": "ntfy", "settings": want})
    need(not got.get("error") and v.sh("wc -l < /root/got") == "1", f"the test notice: {got}")
    v.call("PUT", "/api/v1/notify", want)
    need(v.call("GET", "/api/v1/notify")["settings"]["ntfy_url"] == want["ntfy_url"], "the address is not kept")
    ok("a test notice goes out, the address is kept")


def people(v, smb):
    """DIST-075: folders from the first minute, a closed folder, out on every device."""
    disk = v.call("GET", "/api/v1/storage")["disks"][0]
    v.call("POST", "/api/v1/storage/pools", {"name": "tank", "goal": "max_space", "disks": [disk["id"]], "admin_password": PW})
    ids = {}
    for name in ("Photos", "Papers"):
        v.call("POST", "/api/v1/sharing/folders", {"name": name, "everyone": "none", "pool": "tank"})
        ids[name] = next(x["folder"]["id"] for x in v.call("GET", "/api/v1/sharing")["shares"] if x["name"] == name)
    v.call("POST", "/api/v1/users", {"username": "boris", "full_name": "Boris", "password": BORIS, "admin_password": PW,
                                     "folders": {ids["Photos"]: "write", ids["Papers"]: "read"}})

    def once(share, cmd):
        r = subprocess.run([*smb, "-m", "SMB3", "-U", f"boris%{BORIS}", f"//127.0.0.1/{share}", "-c", cmd],
                           capture_output=True, text=True, check=False, timeout=60)
        return r.returncode == 0 and "NT_STATUS" not in r.stdout + r.stderr

    need(once("Photos", "mkdir summer"), "boris does not write into Photos")
    need(once("Papers", "ls") and not once("Papers", "mkdir mine"), "Papers is not read-only for boris")
    ok("a new person has the folders at once, one to write and one to read")

    def computers():
        return v.call("GET", "/api/v1/users/boris/computers")["computers"]

    def stay(share):
        p = subprocess.Popen([*smb, "-m", "SMB3", "-U", f"boris%{BORIS}", f"//127.0.0.1/{share}"],
                             stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, text=True)
        p.stdin.write("ls\n")
        p.stdin.flush()
        until(f"the computer of boris is not seen in {share}", lambda: any(share in c["folders"] for c in computers()))
        return p

    open_now = [stay("Photos"), stay("Papers")]
    v.call("PUT", "/api/v1/users/boris/folders", {"folders": {ids["Papers"]: "none"}})
    # All connections of this person end; computers come back by themselves, each folder under the new rules.
    until("the closed folder is open still", lambda: not computers())
    need(not once("Papers", "ls") and once("Photos", "ls"), "after the folder was closed")
    ok("a closed folder ends in the middle of a connection, the other one opens again")
    open_now.append(stay("Photos"))
    v.call("POST", "/api/v1/users/boris/sign-out")
    until("boris is connected still", lambda: not computers())
    for p in open_now:
        p.kill()
    ok("sign out everywhere ends what is open")


def status(v):
    return v.call("GET", "/api/v1/ups")["ups"] or {}


def first(v, a):
    v.sh(f"useradd -m -G wheel anna; echo 'anna:{PW}' | chpasswd")
    v.login()
    outside(v)
    people(v, shlex.split(a.smb))

    need(not status(v), f"a UPS that is not there: {status(v)}")
    ups = Ups(a.ups)
    v.sh(f"mkdir -p /etc/kinolune && cat > /etc/kinolune/ups.conf <<'EOF'\n{UPS_CONF}EOF\nsystemctl restart kinolune-ups.service")
    until(lambda: "the UPS is not seen: " + v.sh("journalctl --no-pager -u kinolune-ups | tail -20", False), lambda: status(v).get("state") == "online")
    v.call("PUT", "/api/v1/ups", {"shutdown_charge": 40})
    need(v.call("GET", "/api/v1/ups")["settings"]["shutdown_charge"] == 40, "the charge is not kept")
    st = status(v)
    need(st["charge"] > 95 and st["load"] == 17, f"{st}")
    ok(f"the UPS is seen: {st['model']}, {st['charge']} %")

    ups.dark, ups.volts = True, 13.0
    until("no news of the cut", lambda: "ups_on_battery" in notices(v))
    until("the news of the cut has not gone out", lambda: int(v.sh("wc -l < /root/got")) >= 2)
    ups.dark = False
    until("no news of the light", lambda: "ups_power_back" in notices(v) and status(v)["state"] == "online")
    ok("a short cut: the server works on, the owner is told outside")

    refused(v, None)  # the log of this start; `second` looks at the other
    ups.dark, ups.volts = True, 11.0
    for _ in range(240):
        if ups.gone:
            break
        time.sleep(1)
    need(ups.gone, f"the server has not turned itself off, the UPS heard {ups.said}")
    need(any(x.startswith("S") and "R" in x for x in ups.said), f"the UPS was not told to cut the load and come back: {ups.said}")
    ok(f"the battery runs low: the server is off, the UPS cuts the load and will give it back ({ups.said[-1]})")


def second(v, a):
    Ups(a.ups)
    v.login()
    until(lambda: f"after the start: {status(v)}", lambda: status(v).get("state") == "online", 120)
    need("ups_shutdown" in notices(v), f"nobody says why the server was off: {notices(v)}")
    need("summer" in v.sh("ls /var/srv/pools/tank/shares/*"), "the folder is not there")
    ok("the server is back and says why it was off")
    # Of the shutdown too: the log of every start.
    out = v.sh("journalctl --no-pager -o short-iso _TRANSPORT=audit | grep 'avc: *denied' | grep 'permissive=0' | grep -v 'comm=\"chcon\"' | sort -u | head", False)
    need(not out, f"SELinux denials: {out}")
    refused(v, None)


def main():
    p = argparse.ArgumentParser()
    for x in ("--admin", "--ssh", "--smb", "--ups"):
        p.add_argument(x, required=True)
    p.add_argument("step", choices=("first", "second"))
    a = p.parse_args()
    {"first": first, "second": second}[a.step](VM(a), a)


if __name__ == "__main__":
    main()
