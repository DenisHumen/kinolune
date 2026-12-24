# SPDX-License-Identifier: MPL-2.0
"""Steps of address-container.sh, see there. Runs as root in the container."""

import glob
import http.client
import json
import os
import socket
import struct
import subprocess
import sys
import threading
import time

ROUTER, OFFERED = "10.9.0.1", "10.9.0.77"


class Failed(Exception):
    pass


def sh(cmd, check=True):
    r = subprocess.run(["bash", "-c", cmd], capture_output=True, text=True)
    if check and r.returncode:
        raise Failed(f"{cmd}: {r.stderr or r.stdout}")
    return r.stdout.strip()


# --- the router ------------------------------------------------------------------------

def dns(s):
    """Every name is 192.0.2.7."""
    while True:
        d, peer = s.recvfrom(2000)
        i = 12
        while d[i]:
            i += d[i] + 1
        s.sendto(d[:2] + struct.pack(">HHHHH", 0x8180, 1, 1, 0, 0) + d[12:i + 5] + b"\xc0\x0c" + struct.pack(">HHIH", 1, 1, 60, 4)
                 + bytes([192, 0, 2, 7]), peer)


def dhcp(s):
    """One address for whoever asks."""
    ip = socket.inet_aton
    while True:
        d, _ = s.recvfrom(2000)
        opts, i = {}, 240
        while i < len(d) and d[i] != 255:
            if d[i]:
                opts[d[i]] = d[i + 2:i + 2 + d[i + 1]]
                i += 2 + d[i + 1]
            else:
                i += 1
        kind = {1: 2, 3: 5}.get(opts.get(53, b"\0")[0])  # discover: offer, request: ack
        if not kind:
            continue
        head = bytes([2, 1, 6, 0]) + d[4:8] + struct.pack(">HH", 0, 0x8000) + bytes(4) + ip(OFFERED) + ip(ROUTER) + bytes(4) + d[28:44] + bytes(192)
        body = bytes([53, 1, kind, 54, 4]) + ip(ROUTER) + bytes([51, 4]) + struct.pack(">I", 3600) + bytes([1, 4]) + ip("255.255.255.0") \
            + bytes([3, 4]) + ip(ROUTER) + bytes([6, 4]) + ip(ROUTER) + b"\xff"
        s.sendto(head + b"\x63\x82\x53\x63" + body, ("255.255.255.255", 68))


def router():
    """lan0 is a port of the server; its other end has 10.9.0.1."""
    sh("ip netns add router; for n in 0 1; do ip link add lan$n type veth peer name r$n; ip link set r$n netns router;"
       " ip -n router link set r$n up; ip link set lan$n up; done; ip -n router addr add 10.9.0.1/24 dev r0; ip -n router link set lo up")

    def run():
        with open("/run/netns/router", encoding="ascii") as ns:
            os.setns(ns.fileno(), os.CLONE_NEWNET)  # this thread only
        a = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        a.bind((ROUTER, 53))
        b = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        b.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
        b.setsockopt(socket.SOL_SOCKET, socket.SO_BINDTODEVICE, b"r0\0")
        b.bind(("", 67))
        for f, s in ((dns, a), (dhcp, b)):
            threading.Thread(target=f, args=(s,), daemon=True).start()
    t = threading.Thread(target=run)
    t.start()
    t.join()


# --- the API ---------------------------------------------------------------------------

class API:
    def __init__(self):
        self.head = {"Content-Type": "application/json"}
        code, body, head = self.call("POST", "/session", {"username": "anna", "password": "Address-pass-1"}, True)
        if code != 200:
            raise Failed(f"log-in: {code} {body}")
        self.head["Cookie"] = head["Set-Cookie"].split(";")[0]
        self.head["X-CSRF-Token"] = body["csrf_token"]

    def call(self, method, path, body=None, headers=False):
        c = http.client.HTTPConnection("localhost", timeout=30)
        c.sock = socket.socket(socket.AF_UNIX)
        c.sock.connect("/run/alpha-admin/console.sock")
        c.request(method, "/api/v1" + path, None if body is None else json.dumps(body), self.head)
        r = c.getresponse()
        out = json.loads(r.read() or b"{}")
        return (r.status, out, r.headers) if headers else (r.status, out)

    def net(self, name):
        return next(x for x in self.call("GET", "/network/connections")[1]["connections"] if x["id"] == name)

    def change(self):
        return self.call("GET", "/network")[1].get("address_change") or {}

    def start(self, name, ipv4, ipv6=None):
        path = f"/network/connections/{self.net(name)['uuid']}/address"
        body = {"ipv4": ipv4} | ({"ipv6": ipv6} if ipv6 else {})
        code, r = self.call("PUT", path, body)
        if code == 409 and r["error"] == "confirmation_required":
            code, r = self.call("PUT", path, body | {"confirm": r["confirm_token"]})
        if code != 202:
            raise Failed(f"{code} {r}")

    def until(self, what, ok, timeout=30):
        end = time.monotonic() + timeout
        while time.monotonic() < end:
            c = self.change()
            if ok(c):
                return c
            time.sleep(0.3)
        raise Failed(f"not {what}: {self.change()}\n" + sh("journalctl -u alpha-admin -n 20 --no-pager; nmcli device; ip addr show lan0"))

    def checks(self, **want):
        def ok(c):
            return c.get("ready") and {x["what"]: x["state"] for x in c.get("checks", [])} == want
        return self.until(f"checked as {want}", ok)

    def end(self, method, path, state):
        code, r = self.call(method, path)
        if code != 200 or r["address_change"]["state"] != state:
            raise Failed(f"{method} {path}: {code} {r}")

    def keep(self):
        self.end("POST", "/network/address-change/confirm", "kept")

    def revert(self):
        self.end("DELETE", "/network/address-change", "returned")


def manual(addr, prefix=24, gateway=ROUTER, names=(ROUTER,)):
    return {"method": "manual", "address": addr, "prefix": prefix, "gateway": gateway, "dns": list(names)}


def same(what, got, want):
    if got != want:
        raise Failed(f"{what}: {got!r}, want {want!r}")


def saved(field, name="lan"):
    return sh(f"nmcli -g {field} connection show {name}").replace(" ", "")


def on_port():
    return sorted(x.split()[3] for x in sh("ip -4 -o addr show lan0").splitlines())


def on_disk(name):
    """The file as NetworkManager wrote it."""
    for p in glob.glob("/etc/NetworkManager/system-connections/*"):
        with open(p, encoding="utf-8") as f:
            s = f.read()
        if f"id={name}\n" in s:
            return s
    return ""


def main():
    router()
    # The road of the container itself stays out of it.
    sh("nmcli connection add type ethernet ifname lan0 con-name lan ipv4.route-metric 5 ipv6.method auto && nmcli -w 40 connection up lan")
    same("DHCP", on_port(), [OFFERED + "/24"])
    a = API()
    same("editable", a.net("lan")["address_editable"], True)

    # From DHCP to a fixed address and back, with a router and names that work.
    a.start("lan", manual("10.9.0.30"))
    c = a.checks(router="ok", names="ok")
    same("addresses", (c["address"], c["previous"]), ("10.9.0.30", OFFERED))
    if "10.9.0.30" in on_disk("lan"):
        raise Failed("on the disk before the confirmation")
    a.keep()
    same("on the port", on_port(), ["10.9.0.30/24"])
    if "address1=10.9.0.30/24" not in on_disk("lan"):
        raise Failed("not on the disk: " + on_disk("lan"))
    a.start("lan", {"method": "auto"})
    same("DHCP again", a.checks(router="ok", names="ok")["address"], OFFERED)
    a.keep()
    same("on the port", on_port(), [OFFERED + "/24"])
    same("nothing of the fixed one is left", (saved("ipv4.addresses"), saved("ipv4.gateway"), saved("ipv4.dns")), ("", "", ""))
    print("OK from DHCP to a fixed address and back", flush=True)

    # Settings that a port takes and that are of no use.
    a.start("lan", manual("10.9.0.30", gateway="10.9.0.99"))
    a.checks(router="silent", names="ok")
    a.revert()
    a.start("lan", manual("10.9.0.30", names=["10.9.0.99"]))
    a.checks(router="ok", names="silent")
    a.revert()
    a.start("lan", manual("10.9.0.30", prefix=30, gateway="10.9.0.29"))
    a.checks(router="silent", names="silent")
    a.revert()
    a.start("lan", manual("10.9.0.30", gateway="", names=[]))
    a.checks(router="none")
    a.keep()  # allowed: a network without internet
    a.start("lan", {"method": "auto"})
    a.checks(router="ok", names="ok")
    a.keep()
    print("OK a silent router, silent name servers, a wrong prefix, no router: told", flush=True)

    # Own name servers of a DHCP network, when only IPv6 changes.
    sh("nmcli connection modify lan ipv4.dns 10.9.0.1,9.9.9.9 ipv4.ignore-auto-dns yes +ipv4.addresses 10.9.0.8/24 ipv4.dns-search home.example"
       " && nmcli -w 40 connection up lan")
    own = a.net("lan")["ipv4"]
    same("shown", (own["dns"], own["extra"]), (["10.9.0.1", "9.9.9.9"], ["10.9.0.8/24"]))
    a.start("lan", {"method": "auto"}, "disabled")
    same("the address of the router", a.checks(router="ok", names="ok")["address"], OFFERED)
    a.keep()
    kept = lambda: (saved("ipv4.dns"), saved("ipv4.ignore-auto-dns"), saved("ipv4.addresses"), saved("ipv4.dns-search"))
    same("own settings", kept(), ("10.9.0.1,9.9.9.9", "yes", "10.9.0.8/24", "home.example"))
    same("IPv6", saved("ipv6.method"), "disabled")
    print("OK a DHCP network keeps its own name servers and address", flush=True)

    # Two fixed addresses, when the name servers and then the first one change.
    sh("nmcli connection modify lan ipv4.method manual ipv4.addresses 10.9.0.5/24,10.9.0.6/24 ipv4.gateway 10.9.0.1 ipv4.dns 10.9.0.1"
       " && nmcli -w 40 connection up lan")
    a.start("lan", manual("10.9.0.5", names=[ROUTER, "9.9.9.9"]))
    a.checks(router="ok", names="ok")
    a.keep()
    same("on the port", on_port(), ["10.9.0.5/24", "10.9.0.6/24"])
    a.start("lan", manual("10.9.0.30"))
    a.checks(router="ok", names="ok")
    a.keep()
    same("on the port", on_port(), ["10.9.0.30/24", "10.9.0.6/24"])
    same("saved", saved("ipv4.addresses"), "10.9.0.30/24,10.9.0.6/24")
    sh("nmcli -w 40 connection up lan")
    same("after connecting again", on_port(), ["10.9.0.30/24", "10.9.0.6/24"])
    print("OK the second address stays", flush=True)

    # A port of a bridge has no address of its own; the bridge has.
    sh("nmcli connection add type bridge ifname br9 con-name bridge9 bridge.stp no ipv4.method manual ipv4.addresses 10.8.0.5/24 ipv6.method disabled"
       " && nmcli connection add type ethernet ifname lan1 con-name port9 controller br9 && nmcli -w 40 connection up port9; nmcli -w 40 connection up bridge9")
    p, b = a.net("port9"), a.net("bridge9")
    same("the port", (p["active"], p["address_editable"], p["controller"]), (True, False, "br9"))
    same("the bridge", (b["active"], b["address_editable"], b.get("controller")), (True, True, None))
    code, r = a.call("PUT", f"/network/connections/{p['uuid']}/address", {"ipv4": manual("10.8.0.30", gateway="", names=[])})
    same("the port is refused", (code, r["error"]), (409, "address_of_port"))
    a.start("bridge9", manual("10.8.0.30", gateway="", names=[]))
    a.checks(router="none")
    a.keep()
    print("OK a port of a bridge is not offered, the bridge is", flush=True)

    # Nobody confirms.
    a.start("lan", manual("10.9.0.40"))
    a.until("ready", lambda c: c.get("ready"))
    a.until("returned", lambda c: c.get("state") == "returned", 90)
    sh("nm-online -q -t 20; sleep 1")  # it connects again with the old ones
    same("on the port", on_port(), ["10.9.0.30/24", "10.9.0.6/24"])
    print("OK the old settings are back by themselves", flush=True)


if __name__ == "__main__":
    try:
        main()
    except Failed as e:
        sys.exit(f"FAILED: {e}")
