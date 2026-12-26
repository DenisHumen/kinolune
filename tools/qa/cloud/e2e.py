#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""SUB-012 live: the app's client code against a running Kinolune+ backend.

Each device is its own process (clients/flutter/app/test/live/
cloud_device.dart: the real core, account and cloud sync code) with its own
data folder, behind its own small proxy here. The proxy counts requests, can
cut the network and keeps what went over the wire, so the run also proves
that no title, profile name, login or token leaves a device in clear.

    tools/qa/cloud/e2e.py --stand <stand.sh of the backend> [--work DIR]
                          [--server <alpha-media>] [--say <chat_say>]
                          [--before <backend>] [--only NAME,…] [--keep]

The backend comes from its own (private) repository: a test stand with a
fake sign-in on 127.0.0.1 and throwaway keys. `stand.sh` is asked for gift
codes and bans. On Windows run it from Git Bash. See README.md.
"""

import argparse
import base64
import http.client
import http.server
import json
import os
import re
import shutil
import signal
import socket
import ssl
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
APP = ROOT / "clients/flutter/app"


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


class Proxy:
    """Loopback HTTP proxy of one device: counts, records, cuts."""

    def __init__(self, backend: str):
        self.port, self.up = free_port(), True
        self.refuse: str | None = None  # paths with this answer 503
        self.log: list[tuple[float, str, str, int]] = []
        self.wire = bytearray()
        self.session = ""  # what the device signs its account requests with
        target = urllib.parse.urlsplit(backend)
        proxy = self

        class Handler(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *_):
                pass

            def payload(self) -> bytes:
                if self.headers.get("transfer-encoding", "").lower() != "chunked":
                    return self.rfile.read(int(self.headers.get("content-length") or 0))
                body = b""
                while size := int(self.rfile.readline().split(b";")[0], 16):
                    body += self.rfile.read(size)
                    self.rfile.readline()
                self.rfile.readline()
                return body

            def relay(self):
                body = self.payload()
                if not proxy.up:
                    self.close_connection = True
                    self.connection.close()
                    return
                if proxy.refuse and proxy.refuse in self.path:
                    proxy.log.append((time.time(), self.command, self.path, 0))
                    self.send_response(503)
                    self.send_header("content-length", "0")
                    self.end_headers()
                    return
                proxy.wire += self.path.encode() + b"\n" + body + b"\n"
                if self.path == "/v1/account":
                    proxy.session = self.headers.get("authorization", "")
                up = http.client.HTTPConnection(target.hostname, target.port, timeout=90)
                skip = {"host", "connection", "content-length", "transfer-encoding"}
                up.putrequest(self.command, self.path, skip_host=False, skip_accept_encoding=True)
                for k, v in self.headers.items():
                    if k.lower() not in skip:
                        up.putheader(k, v)
                up.putheader("content-length", str(len(body)))
                up.endheaders(body)
                # Only there: a request that is over may be half closed early.
                if self.path.startswith("/v1/sync/events"):
                    threading.Thread(target=self.gone, args=(up.sock,), daemon=True).start()
                r = up.getresponse()
                proxy.log.append((time.time(), self.command, self.path, r.status))
                self.send_response(r.status)
                for k, v in r.getheaders():
                    if k.lower() not in skip:
                        self.send_header(k, v)
                self.send_header("connection", "close")
                self.end_headers()
                self.close_connection = True
                try:
                    while proxy.up and (piece := r.read1(65536)):
                        proxy.wire += piece
                        self.wfile.write(piece)
                        self.wfile.flush()
                except (OSError, http.client.HTTPException):
                    pass
                finally:
                    up.close()

            def gone(self, up: socket.socket):
                """The app closed the event stream: so does this side, at once,
                as the server in front of the real backend does."""
                try:
                    if not self.connection.recv(1):
                        up.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass

            do_GET = do_POST = do_PUT = do_DELETE = relay

        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", self.port), Handler)
        self.server.daemon_threads = True
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def count(self, part: str = "", since: float = 0) -> int:
        return sum(1 for t, _, p, _ in self.log if part in p and t >= since)


class Wire:
    """A TCP path to a home server that can be cut (the device left home)."""

    def __init__(self, port: int):
        self.up, self.target = True, port
        self.open: set[socket.socket] = set()
        self.listener = socket.create_server(("127.0.0.1", 0))
        self.port = self.listener.getsockname()[1]
        threading.Thread(target=self.accept, daemon=True).start()

    def accept(self):
        while True:
            c, _ = self.listener.accept()
            if not self.up:
                c.close()
                continue
            s = socket.create_connection(("127.0.0.1", self.target))
            self.open |= {c, s}
            for pair in ((c, s), (s, c)):
                threading.Thread(target=self.pump, args=pair, daemon=True).start()

    def pump(self, a, b):
        try:
            while data := a.recv(65536):
                b.sendall(data)
        except OSError:
            pass
        for s in (a, b):
            try:
                s.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass

    def cut(self):
        self.up = False
        for s in self.open:
            try:
                s.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass


class HomeServer:
    """The free media server at somebody's home, set to use our relay."""

    PASSWORD = "a long home password for the test"  # gitleaks:allow

    def __init__(self, run: "Run"):
        self.port, data = free_port(), run.work / "home-data"
        media = run.work / "home-media/Movies"
        media.mkdir(parents=True)
        data.mkdir()
        (media / "Home Film 2001.mkv").write_bytes(os.urandom(200_000))
        config = run.work / "home.toml"
        config.write_text(
            f'listen = "127.0.0.1:{self.port}"\ndata_dir = "{data}"\n'
            "[metadata]\nenabled = false\n[updates]\ncompat_check = false\n"
            f'[remote]\nenabled = true\nrelay = "kinolune-plus"\nplus_relay_url = "{run.relay}"\ndirect = false\n'
            f'[[libraries]]\nname = "Movies"\npath = "{media}"\n'
        )
        self.log = open(run.work / "home.log", "wb")
        self.process = subprocess.Popen(
            [run.server], env=dict(os.environ, ALPHA_MEDIA_CONFIG=str(config), ALPHA_MEDIA_MDNS="off"),
            stdout=self.log, stderr=self.log,
        )
        code = data / "setup-code.txt"
        end = time.time() + 30
        while time.time() < end and not (code.exists() and code.read_text().strip()):
            time.sleep(0.2)
        body = {"name": "Owner", "password": self.PASSWORD, "setup_code": code.read_text().strip()}
        subprocess.run(
            ["curl", "-sk", "--fail", "-o", "/dev/null", "-H", "Content-Type: application/json", "--data-binary", "@-",
             f"https://127.0.0.1:{self.port}/api/v1/auth/setup"],
            input=json.dumps(body).encode(), check=True, timeout=30,
        )
        self.wire = Wire(self.port)

    def stop(self):
        self.process.terminate()
        self.process.wait(30)


class Device:
    def __init__(self, run: "Run", name: str, backend: str | None = None):
        self.run, self.name = run, name
        self.dir = run.work / name
        self.proxy = Proxy(backend or run.backend)
        self.process: subprocess.Popen | None = None
        self.every = 300

    def start(self) -> "Device":
        self.port = free_port()
        self.log = open(self.run.work / f"{self.name}.log", "ab")
        env = dict(
            os.environ,
            PA_CLOUD_DIR=str(self.dir),
            PA_CLOUD_NAME=self.name,
            PA_CLOUD_BACKEND=f"http://127.0.0.1:{self.proxy.port}",
            PA_CLOUD_PORT=str(self.port),
            PA_CLOUD_EVERY=str(self.every),
            # Nothing of the desktop session; the secrets are in the device's
            # folder (test/support/file_keystore.dart).
            DBUS_SESSION_BUS_ADDRESS="disabled:",
        )
        self.process = subprocess.Popen(
            [shutil.which("flutter") or "flutter", "test", "--no-pub", "test/live/cloud_device.dart"],
            cwd=APP, env=env, stdout=self.log, stderr=self.log, start_new_session=True,
        )
        end = time.time() + 900  # the first start builds the core
        while time.time() < end:
            if self.process.poll() is not None:
                raise SystemExit(f"{self.name} did not start, see {self.log.name}")
            try:
                self("state")
                return self
            except (OSError, http.client.HTTPException):
                time.sleep(0.5)
        raise SystemExit(f"{self.name}: no answer, see {self.log.name}")

    def stop(self) -> None:
        if not self.process:
            return
        try:
            self("quit")
            self.process.wait(30)
        except Exception:  # noqa: BLE001 - the group is killed next
            pass
        if os.name == "nt":
            subprocess.run(["taskkill", "/F", "/T", "/PID", str(self.process.pid)], capture_output=True)
        else:
            try:
                os.killpg(self.process.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
        self.process = None

    def __call__(self, op: str, **args):
        req = urllib.request.Request(
            f"http://127.0.0.1:{self.port}/", json.dumps({"op": op, **args}).encode(), method="POST"
        )
        with urllib.request.urlopen(req, timeout=180) as r:
            a = json.load(r)
        if "failed" in a:
            raise RuntimeError(f"{self.name} {op}: {a['failed']}\n{a.get('stack', '')}")
        return a.get("ok")

    def sign_in(self, login: str) -> dict:
        """The account's sign-in with the browser's part done here."""
        page = self("sign_in")
        browser_sign_in(page["url"], page["code"], login)
        s = self("sign_in_done")
        check(f"{self.name}: signed in", s["ok"] and s["phase"] == "signedIn", s)
        return s


class OwnServer:
    """A Kinolune server of the owner's home, driven by its API (SUB-044)."""

    PASSWORD = "a long home password for the test"  # gitleaks:allow

    def __init__(self, run: "Run", name: str):
        self.name, self.port = name, free_port()
        home = run.work / f"server-{name}"
        home.mkdir(parents=True)
        config = home / "server.toml"
        config.write_text(
            f'listen = "127.0.0.1:{self.port}"\ndata_dir = "{home / "data"}"\n'
            f'[account]\nurl = "{run.backend}"\n[metadata]\nenabled = false\n[updates]\ncompat_check = false\n'
        )
        (home / "data").mkdir()
        self.log_path, self.token, self.code = home / "server.log", "", home / "data/setup-code.txt"
        # A certificate of its own, on this machine.
        self.tls = ssl.create_default_context()
        self.tls.check_hostname, self.tls.verify_mode = False, ssl.CERT_NONE
        self.command = ([run.server], dict(os.environ, ALPHA_MEDIA_CONFIG=str(config), ALPHA_MEDIA_MDNS="off"))
        self.start()
        until(f"{name}: its setup code", lambda: self.code.exists() and self.code.read_text().strip(), 30)
        body = {"name": "Owner", "password": self.PASSWORD, "setup_code": self.code.read_text().strip()}
        self.token = self("POST", "auth/setup", body)["tokens"]["access_token"]

    def start(self) -> None:
        with open(self.log_path, "ab") as log:
            self.process = subprocess.Popen(self.command[0], env=self.command[1], stdout=log, stderr=log)

    def stop(self) -> None:
        self.process.terminate()
        self.process.wait(30)

    def __call__(self, method: str, path: str, body: dict | None = None) -> dict:
        req = urllib.request.Request(
            f"https://127.0.0.1:{self.port}/api/v1/{path}",
            None if body is None else json.dumps(body).encode(), method=method,
            headers={"Content-Type": "application/json", **({"Authorization": f"Bearer {self.token}"} if self.token else {})},
        )
        with urllib.request.urlopen(req, timeout=60, context=self.tls) as r:
            return json.loads(r.read() or b"{}")

    def sign_in(self, login: str) -> None:
        page = self("POST", "system/account/sign-in", {"provider": "google"})["page"]
        browser_sign_in(page["url"], page["user_code"], login)
        until(f"{self.name}: signed in", lambda: "provider" in self("GET", "system/account"), 30, 0.5)

    def state(self) -> str:
        return self("GET", "system/account")["state"]

    def devices(self) -> list[str]:
        return sorted(d["name"] for d in self("GET", "devices")["devices"] if not d.get("revoked_ms"))


def browser_sign_in(url: str, code: str, login: str) -> None:
    """What a person does on the sign-in page: the code, then the test login."""

    class NoRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, *_):
            return None

    opener = urllib.request.build_opener(NoRedirect)
    urllib.request.urlopen(url, timeout=20).read()
    try:
        opener.open(url, urllib.parse.urlencode({"code": code}).encode(), timeout=20)
        raise AssertionError("the code did not lead to the provider")
    except urllib.error.HTTPError as e:
        if e.code != 303:
            raise
        fake = e.headers["location"]
    page = urllib.request.urlopen(fake, timeout=20).read().decode()
    action = re.search(r'<form[^>]*action="([^"]+)"', page).group(1)
    state = re.search(r'name="state" value="([^"]+)"', page).group(1)
    q = urllib.parse.urlencode({"state": state, "code": f"fake:{login}"})
    urllib.request.urlopen(f"{action}?{q}", timeout=20).read()


FAILED: list[str] = []


def check(what: str, ok, seen=None) -> None:
    print(("  ok    " if ok else "  FAIL  ") + what + ("" if ok else f"\n        saw: {seen}"), flush=True)
    if not ok:
        FAILED.append(what)


def until(what: str, ok, secs: float = 20, every: float = 0.1) -> float:
    """Waits for [ok]; the seconds it took."""
    began = time.time()
    seen = None
    while time.time() - began < secs:
        seen = ok()
        if seen:
            took = time.time() - began
            check(f"{what} ({took:.1f} s)", True)
            return took
        time.sleep(every)
    check(f"{what} (waited {secs:.0f} s)", False, seen)
    return secs


class Run:
    def __init__(self, a):
        self.stand_script = a.stand
        self.backend = a.backend
        self.push = a.push
        self.relay = a.relay
        self.server = a.server
        self.say = a.say
        self.before = a.before
        self.home: HomeServer | None = None
        self.servers: list[OwnServer] = []
        self.work = Path(a.work)
        self.login = f"e2e-{int(time.time())}"
        self.devices: dict[str, Device] = {}
        self.banned = (0.0, 0.0)

    def stand(self, *args: str) -> str:
        # Windows has another `bash` in its system folder, so the one of PATH.
        shell = [shutil.which("bash") or "bash"] if os.name == "nt" else []
        r = subprocess.run([*shell, self.stand_script, *args], capture_output=True, text=True, timeout=120)
        if r.returncode:
            raise RuntimeError(f"stand {args}: {r.stderr}")
        return r.stdout.strip()

    def device(self, name: str, backend: str | None = None) -> Device:
        if name not in self.devices:
            self.devices[name] = Device(self, name, backend)
        d = self.devices[name]
        return d if d.process else d.start()

    def close(self):
        for d in self.devices.values():
            d.stop()
        if self.home:
            self.home.stop()
        for s in self.servers:
            if s.process.poll() is None:
                s.stop()


# --- scenarios, in order: each goes on from the one before -----------------------


def accounts(r: Run) -> None:
    """Sign-in, no Kinolune+, gift code, entitlement on both devices."""
    phone, tv = r.device("Phone"), r.device("TV")
    for d in (phone, tv):
        s = d.sign_in(r.login)
        check(f"{d.name}: its key is registered", s["device"] and not s["device_error"], s)
        check(f"{d.name}: no Kinolune+ yet", s["plan"] is None and s["features"] == [], s)
    check("one account, two devices", phone("state")["account"] == tv("state")["account"])
    check("no service token without Kinolune+", phone("relay_token") == {"error": "plus_required"})
    for code, want in (("nonsense", "gift_code_invalid"), ("AAAA-AAAA-AAAA-AAAA", "gift_code_unknown")):
        got = phone("redeem", code=code)
        check(f"gift code {code}: {want}", got == {"error": want}, got)
    code = r.stand("gift", "1")
    got = phone("redeem", code=code.lower())
    check("gift code accepted", "until" in got, got)
    check("the same code twice: used", tv("redeem", code=code) == {"error": "gift_code_used"})
    s = phone("state")
    check("Kinolune+ at once on the device that redeemed", "cloud_sync" in s["features"], s)
    s = tv("refresh")
    check("Kinolune+ on the other device after a refresh", "cloud_sync" in s["features"], s)


def family(r: Run) -> None:
    """The account's two devices become a family by themselves (SUB-051)."""
    phone, tv = r.device("Phone"), r.device("TV")
    # Watched before there was any sync: must reach the others too.
    phone("watch", film=1, ms=1111000)
    for d in (phone, tv):
        until(f"{d.name}: the account lets devices in", lambda d=d: d("step")["keys"], 30)
    s = phone("cloud", on=True)
    check("cloud sync has its key", s["cloud"]["error"] is None, s)
    until("the phone knows the TV", lambda: phone("round") and len(phone("family")) == 2, 30, 1)
    check("one family", sorted(tv("family")) == ["Phone", "TV"], tv("family"))


def sync_both_ways(r: Run) -> None:
    """Through the cloud only: the other device is off while one writes."""
    phone, tv = r.device("Phone"), r.device("TV")
    tv.stop()
    phone("profile_add", name="Телевизорная Анна")
    phone("watch", film=0, ms=2471200)
    s = phone("round")
    check("round ran", s["cloud"]["error"] is None and s["cloud"]["last"], s)
    phone.stop()
    tv = r.device("TV")
    tv("cloud", on=True)
    s = tv("round")
    check("TV reads the cloud", s["cloud"]["error"] is None and s["cloud"]["devices"] == 1, s)
    check("the profile is on the TV", "Телевизорная Анна" in tv("profiles"), tv("profiles"))
    check("the position is on the TV", tv("progress", film=0) == 2471200, tv("progress", film=0))
    check("what was watched before sync too", tv("progress", film=1) == 1111000, tv("progress", film=1))
    tv("watch", film=0, ms=3000000)
    tv("round")
    tv.stop()
    phone = r.device("Phone")
    phone("round")
    check("and back", phone("progress", film=0) == 3000000, phone("progress", film=0))


PAIR = {
    "v": 1, "access_token": "e2eaccesstoken00000000000000", "refresh_token": "e2erefreshtoken0000000000000",
    "expires_at": 4102444800, "scopes": ["user:read:follows"], "user_id": "141981764",
    "login": "e2e_streamfan", "obtained_at": 1765000000,
}  # gitleaks:allow (made up)


def twitch(r: Run) -> None:
    """The Twitch sign-in arrives on the second device (BUG-128)."""
    phone = r.device("Phone")
    phone("twitch_open", pair=PAIR)
    phone("round")
    phone.stop()
    tv = r.device("TV")
    tv("twitch_open")
    tv("round")
    until("the TV is signed in to Twitch", lambda: (tv("twitch") or {}).get("here"))
    got = json.loads(tv("twitch_pair", user_id=PAIR["user_id"]) or "{}")
    check("with the same pair", got.get("refresh_token") == PAIR["refresh_token"], list(got))


def restore(r: Run) -> None:
    """A clean device: signs in, joins the family, gets everything."""
    phone, new = r.device("Phone"), r.device("New")
    phone.stop()
    new.sign_in(r.login)
    until("it joined by itself", lambda: new("step")["keys"], 30)
    s = new("cloud", on=True)
    check("the new device reads the cloud", s["cloud"]["error"] is None, s)
    check("profiles restored", "Телевизорная Анна" in new("profiles"), new("profiles"))
    got = [new("progress", film=n) for n in (0, 1)]
    check("positions restored", got == [3000000, 1111000], got)
    new("twitch_open")
    until("Twitch restored", lambda: (new("twitch") or {}).get("here"))


def three(r: Run) -> None:
    """Three devices, each with changes of its own, end up the same.

    The TV has never met the new one: only the phone let it in."""
    devices = [r.device(n) for n in ("Phone", "TV", "New")]
    for d in devices:
        d("profile_add", name=f"Профиль {d.name}")
    devices[2]("watch", film=0, ms=3500000)
    devices[1]("watch", film=1, ms=1500000)
    want = {f"Профиль {d.name}" for d in devices}

    def same() -> bool:
        return all(
            want <= set(d("profiles")) and d("progress", film=0) == 3500000 and d("progress", film=1) == 1500000
            for d in devices
        )

    until("all three have everything", same, 20)
    for d in devices:
        check(f"{d.name} knows the family", sorted(d("family")) == ["New", "Phone", "TV"], d("family"))


ME = ("700900100", "e2e_streamfan")
CHAT = [  # as it is synced: id, channel, author, name, text; all made up
    {"i": "e2emsg-0001-asked", "ci": "700900200", "c": "e2e_channel", "ui": "700900301", "u": "e2e_viewer_kestrel",
     "n": "E2E_Viewer_Kestrel", "m": "секретная фраза пустельга which game is it"},
    {"i": "e2emsg-0002-answer", "ci": "700900200", "c": "e2e_channel", "ui": ME[0], "u": ME[1], "n": ME[1],
     "m": "ответ про зимородка kingfisher", "r": "e2emsg-0001-asked", "ri": "700900301", "ru": "e2e_viewer_kestrel",
     "rn": "E2E_Viewer_Kestrel", "rm": "секретная фраза пустельга which game is it"},
    {"i": "e2emsg-0003-other", "ci": "700900200", "c": "e2e_channel", "ui": "700900302", "u": "e2e_viewer_osprey",
     "n": "E2E_Viewer_Osprey", "m": f"@{ME[1]} скопа osprey says hello"},
]
CHAT_SECRETS = [
    "e2emsg-", ME[0], "7009002", "7009003", "e2e_channel", "e2e_viewer", "E2E_Viewer", "пустельга", "which game", "зимородка",
    "kingfisher", "скопа", "says hello",
]
STATE = ".kinolune/state"


def cloud_files(d: Device) -> dict[str, dict]:
    """The files of the account that [d] is signed in to, by name."""
    got = d("cloud_get", path=f"v1/sync/files?dir={urllib.parse.quote(STATE, safe='')}")
    if got.get("status") != 200:
        raise RuntimeError(f"files: {got}")
    return {f["path"].rsplit("/", 1)[-1]: f for f in json.loads(base64.b64decode(got["body"]))["files"]}


def cloud_read(d: Device, name: str) -> tuple[int, bytes]:
    path = urllib.parse.quote(f"{STATE}/{name}", safe="")
    got = d("cloud_get", path=f"v1/sync/file?path={path}&start=0&len=262144")
    return got.get("status", 0), base64.b64decode(got.get("body", ""))


def say(r: Run, d: Device, lines: list[dict]) -> None:
    """The stopped device [d] saw [lines] in a chat a minute ago."""
    began = int(time.time() * 1000) - 60_000
    text = "".join(json.dumps(dict(l, t=began + n)) + "\n" for n, l in enumerate(lines))
    subprocess.run([r.say, str(d.dir / "library.db"), *ME], input=text.encode(), check=True, timeout=60)


def pages(d: Device) -> dict[str, dict]:
    return {n: f for n, f in cloud_files(d).items() if n.endswith(".pages")}


def chat(r: Run) -> None:
    """TWI-053: conversations of Twitch chat in the cloud, and out of it."""
    if not r.say:
        print("  skip  no --say (cargo build -p pa-catalog --example chat_say)")
        return
    phone, tv = r.device("Phone"), r.device("TV")
    phone("chat_sync", on=True)
    tv("chat_sync", on=True)
    tv.stop()
    phone.stop()
    say(r, phone, CHAT)
    local = b"".join(f.read_bytes() for f in phone.dir.glob("library.db*"))
    seen = readable(local, CHAT_SECRETS)
    check("on the phone itself the search for readable text finds it", len(seen) == len(CHAT_SECRETS), seen)
    phone = r.device("Phone")
    people = ["e2e_viewer_kestrel", "e2e_viewer_osprey"]
    got = phone("chat", query="зимородка")
    check("the phone has the conversation", got["lines"] == 3 and got["found"] == ["e2emsg-0002-answer"], got)
    phone("round")
    files = pages(phone)
    check("the backend takes the file of the phone", len(files) == 1, files)
    phone.stop()

    tv = r.device("TV")
    tv("round")
    got = tv("chat", query="пустельга")
    check("it comes to the TV through the cloud alone", got["lines"] == 3 and sorted(got["people"]) == people, got)
    # The answer quotes the words that are looked for.
    check("and is found there by a word", "e2emsg-0001-asked" in got["found"], got)
    # Its own file is for what no other file has: random text, so that its
    # size tells whether it is there.
    tv.stop()
    long = f"@{ME[1]} walrus-e2e " + os.urandom(700).hex()
    say(r, tv, [dict(CHAT[0], i="e2emsg-0004-tv", m=long)])
    tv = r.device("TV")
    tv("round")
    check("the TV saw one more line", tv("chat")["lines"] == 4, tv("chat"))
    files = pages(tv)
    check("the TV has a file of its own", len(files) == 2, files)
    tvs = max(files, key=lambda n: files[n]["updated_ms"])
    ours = set(cloud_files(tv))
    for name in files:
        status, body = cloud_read(tv, name)
        sealed = [json.loads(l) for l in body.splitlines()[1:]]
        check(f"{len(body)} bytes: sealed pages only", status == 200 and sealed and all(
            list(p) == ["sealed"] and p["sealed"].startswith("sb1.") for p in sealed), (status, body[:200]))

    # The same account while new devices do not join by themselves (SUB-051
    # switched off): the browser's sign-in is not enough.
    tv("say", what="keys", on=False)
    until("the account has no key", lambda: not tv("step")["keys"], 30)
    bare = r.device("Keyless")
    bare.sign_in(r.login)
    bare("chat_sync", on=True)
    bare("cloud", on=True)
    bare("round")
    got = bare("chat", query="пустельга")
    check("the account without the family key has nothing", got["lines"] == 0 and not got["people"], got)
    seen = b"".join(cloud_read(bare, n)[1] for n in files)
    check("and what it can load is not readable", seen and not readable(seen, CHAT_SECRETS), readable(seen, CHAT_SECRETS))
    bare.stop()
    tv("say", what="keys", on=True)
    until("the account has the key again", lambda: tv("step")["keys"], 30)

    # Another account, with Kinolune+ and a family of its own.
    other = r.device("Outsider")
    other.sign_in(f"{r.login}-other")
    other("redeem", code=r.stand("gift", "1"))
    other("chat_sync", on=True)
    other("cloud", on=True)
    other("round")
    check("another account sees none of these files", not ours & set(cloud_files(other)), cloud_files(other))
    for name in files:
        status, body = cloud_read(other, name)
        check("nor reads one by its name", status == 404, (status, body[:80]))
    got = other("chat", query="пустельга")
    check("and has no conversations", got["lines"] == 0, got)
    other.stop()

    # One conversation is deleted while the TV is off.
    tv.stop()
    phone = r.device("Phone")
    before = pages(phone)
    phone("chat_forget", scope="person", login="e2e_viewer_kestrel")
    phone("round")
    got = phone("chat")
    check("deleted on the phone and in the cloud", got["people"] == ["e2e_viewer_osprey"] and not got["deleting"], got)
    after = pages(phone)
    check("the line is out of the file of the TV, which is off", before[tvs]["size"] - after[tvs]["size"] >= 700
          and after[tvs]["updated_ms"] > before[tvs]["updated_ms"], (before, after))
    phone.stop()
    tv = r.device("TV")
    tv("round")
    got = tv("chat", query="пустельга")
    check("the TV deletes it when it is back", got["people"] == ["e2e_viewer_osprey"] and not got["found"], got)
    tv.stop()
    phone = r.device("Phone")
    phone("round")
    check("and does not bring it back", phone("chat")["people"] == ["e2e_viewer_osprey"], phone("chat"))

    # Everything, as the button in the settings does, with both open: the TV
    # hears of it by itself.
    tv = r.device("TV")
    time.sleep(3)
    check("the TV still has the other conversation", tv("chat")["people"] == ["e2e_viewer_osprey"], tv("chat"))
    phone("chat_forget", scope="all")
    until("the whole history is gone on the open TV", lambda: tv("chat")["lines"] == 0, 30)
    phone("round")
    tv("round")
    for d in (phone, tv):
        got = d("chat")
        check(f"{d.name}: nothing is left, here or in the cloud", got["lines"] == 0 and not got["deleting"], got)
    left = [f["size"] for f in pages(phone).values()]
    check(f"in the cloud only sealed notes of the deletion are left: {left} bytes", max(left) <= 1024, left)
    phone.stop()
    fresh = r.device("Fresh")
    fresh.sign_in(r.login)
    fresh("chat_sync", on=True)
    until("it joined by itself", lambda: fresh("step")["keys"], 30)
    fresh("cloud", on=True)
    fresh("round")
    got = fresh("chat")
    check("a new device of the family gets none of it", got["lines"] == 0 and not got["people"], got)
    fresh.stop()


def live(r: Run) -> None:
    """SYNC-022: both open, a change is there within 3 s, cheaply."""
    phone, tv = r.device("Phone"), r.device("TV")
    time.sleep(3)
    times, began = [], time.time()
    for n in range(5):
        want = 4000000 + n
        phone("watch", film=0, ms=want)
        times.append(until("TV has the new position", lambda: tv("progress", film=0) == want, 10))
        tv("watch", film=1, ms=want)
        times.append(until("Phone has the new position", lambda: phone("progress", film=1) == want, 10))
    check(f"every change within 3 s (worst {max(times):.1f} s)", max(times) <= 3)
    # SYNC-025: the event names the changed files, the folder is not listed.
    for d in (phone, tv):
        lists = d.proxy.count("/v1/sync/files?", began)
        check(f"{d.name}: the events name the files", b"changed: {" in d.proxy.wire)
        check(f"{d.name}: {lists} listings, {d.proxy.count(since=began)} requests for 10 changes", lists <= 2)
    time.sleep(3)
    since = time.time()
    for n in range(100):
        phone("watch", film=0, ms=5000000 + n)
    until("100 changes in a row arrived", lambda: tv("progress", film=0) == 5000099, 10)
    time.sleep(2)
    for d in (phone, tv):
        asked = d.proxy.count(since=since)
        check(f"{d.name}: 100 changes, {asked} requests", asked <= 16)
    since = time.time()
    time.sleep(30)
    idle = [d.proxy.count(since=since) for d in (phone, tv)]
    check(f"idle for 30 s: {idle} requests", max(idle) <= 1)


def polling(r: Run) -> None:
    """Without the signal everything still arrives, by the fallback rounds."""
    phone, tv = r.device("Phone"), r.device("TV")
    tv.stop()
    tv.proxy.refuse, tv.every = "/v1/sync/events", 5
    tv = r.device("TV")
    for n in range(3):
        phone("watch", film=1, ms=5500000 + n)
        until("arrived by polling", lambda: tv("progress", film=1) == 5500000 + n, 15)
    tv.stop()
    tv.proxy.refuse, tv.every = None, 300


def offline(r: Run) -> None:
    """The network goes away: changes wait, then arrive by themselves."""
    phone, tv = r.device("Phone"), r.device("TV")
    phone.proxy.up = False
    phone("watch", film=1, ms=6000000)
    time.sleep(4)
    s = phone("state")
    check("the app goes on without the network", s["phase"] == "signedIn", s)
    check("nothing arrived meanwhile", tv("progress", film=1) != 6000000)
    phone.proxy.up = True
    until("after the network is back the change arrives", lambda: tv("progress", film=1) == 6000000, 90)


def push(r: Run) -> None:
    """A sealed push reaches the account's other device (fake push server)."""
    phone, tv = r.device("Phone"), r.device("TV")
    box = f"tv-{r.login}"
    got = phone("push_register", url="http://push:8443/x")
    check("plain http address refused", "error" in got, got)
    got = tv("push_register", url=f"https://push:8443/{box}")
    check("the TV's address is registered", got == {"ok": True}, got)
    text = json.dumps({"v": 1, "kind": "download", "title": "Загрузка готова: Секретный фильм"})
    got = phone("push_send", text=text)
    check("delivered to one device", json.loads(got.get("body", "{}")).get("delivered") == 1, got)
    with urllib.request.urlopen(f"{r.push}/{box}", timeout=10) as q:
        queue = json.load(q)
    check("the push server sees ciphertext", len(queue) == 1 and queue[0].startswith("sb1."), queue)
    check("the TV opens it", tv("push_open", sealed=queue[0]) == text)



def relay(r: Run) -> None:
    """SUB-011: away from home the own server is reached through our relay."""
    if not r.server:
        print("  skip  no --server (the media server's binary)")
        return
    phone = r.device("Phone")
    r.home = HomeServer(r)
    got = phone("home_add", address=f"https://127.0.0.1:{r.home.wire.port}", password=r.home.PASSWORD)
    check("at home: straight, and our relay is learned", got["transport"] == "lan" and got["mode"] == "kinolune-plus", got)
    r.home.wire.cut()
    got = phone("home_list", dir="Movies", moved=True)
    check("away without a grant: no way in", "error" in got, got)
    got = phone("home_grant")
    check("the grant for the app and its server", got.get("servers") == 1 and got.get("url") == r.relay, got)
    # The server asks our relay again within a minute.
    seen: dict = {}

    def there() -> bool:
        seen.update(phone("home_list", dir="Movies", moved=True))
        return bool(seen.get("names"))

    until("away: the server's files through our relay", there, 90, 2)
    check("the traffic is relayed", seen.get("relayed") and seen["transport"] == "our_relay", seen)
    check("with the film on it", "Home Film 2001.mkv" in seen.get("names", []), seen)


REMOTE_TITLE = "Ночной поезд"


def remote(r: Run) -> None:
    """SUB-039: the remote reaches the TV through the account's mailbox."""
    # Started again without mDNS they do not find each other: not at home.
    for name in ("Phone", "TV"):
        r.device(name).stop()
    phone, tv = r.device("Phone"), r.device("TV")

    def sees(d: Device, other: str, away: bool) -> bool:
        s = d("devices").get(other)
        return s is not None and not s["online"] and s["away"] is away

    until("the phone sees the TV away from home", lambda: sees(phone, "TV", True), 20)
    until("the TV sees the phone", lambda: sees(tv, "Phone", True), 20)
    tv("remote_got")
    times = []
    for n in range(5):
        began = time.time()
        check("a command leaves the phone", phone("remote_send", kind="command", to="TV", body=f'{{"v":1,"do":"walrus-e2e","n":{n}}}'))
        got: list = []
        while not got and time.time() - began < 10:
            got = tv("remote_got")
            time.sleep(0.02)
        times.append(time.time() - began)
        check("the TV gets it as it was", got == [{"kind": "command", "from": "Phone", "body": f'{{"v":1,"do":"walrus-e2e","n":{n}}}'}], got)
    check(f"each within 1 s (worst {max(times):.2f} s)", max(times) <= 1)
    state = json.dumps({"v": 1, "title": REMOTE_TITLE, "playing": True}, ensure_ascii=False)
    check("the TV tells what plays", tv("remote_send", kind="state", body=state))
    got = []
    until("the phone knows what plays", lambda: got.extend(phone("remote_got")) or got, 10)
    check("and every word of it", got == [{"kind": "state", "from": "TV", "body": state}], got)
    time.sleep(2)
    again = tv("remote_got") + phone("remote_got")
    check("nothing comes twice", again == [], again)
    # The database that keeps the frames is what `ciphertext` reads.
    since = time.time()
    tv.stop()
    until("the TV closed: the phone knows", lambda: sees(phone, "TV", False), 20)
    phone("remote_send", kind="command", to="TV", body='{"v":1,"do":"late"}')
    time.sleep(1)
    check("nothing is sent to a closed app", phone.proxy.count("/v1/sync/remote", since) == 0)
    tv = r.device("TV")
    until("the TV is back", lambda: sees(phone, "TV", True), 20)
    time.sleep(2)
    late = tv("remote_got")
    check("and gets nothing late", late == [], late)


def ban(r: Run) -> None:
    """A ban stops the cloud, not the app."""
    phone, tv = r.device("Phone"), r.device("TV")
    r.banned = (time.time(), float("inf"))
    r.stand("ban", r.login, "e2e reason")
    until("the gate closes", lambda: tv("round")["cloud"]["blocked"] or tv("state")["cloud"]["error"], 40, 1)
    s = phone("refresh")
    check("the app says why", s["ban"] == "e2e reason", s)
    check("cloud features are off", s["features"] == [], s)
    until("the banned phone reaches nobody away from home", lambda: not phone("devices")["TV"]["away"], 40, 1)
    check("still signed in (to see the reason)", s["phase"] == "signedIn", s)
    phone("watch", film=0, ms=7000000)
    check("local features go on", phone("progress", film=0) == 7000000)
    time.sleep(2)
    since = time.time()
    phone("watch", film=0, ms=7000001)
    time.sleep(6)
    check("no sync requests while banned", phone.proxy.count("/v1/s", since) == 0, phone.proxy.log[-3:])
    r.stand("unban", r.login)
    r.banned = (r.banned[0], time.time())
    s = phone("refresh")
    check("after the ban everything is back", "cloud_sync" in s["features"] and s["ban"] is None, s)
    # As when the app comes to the front: one that saw the ban asks again.
    for d in (tv, *(x for x in r.devices.values() if x.process and x not in (phone, tv))):
        d("refresh")
    until("and the change made meanwhile arrives", lambda: tv("progress", film=0) == 7000001, 45)


def removed(r: Run) -> None:
    """A device removed from the family reads nothing written after that."""
    phone, tv, new = r.device("Phone"), r.device("TV"), r.device("New")
    phone("unpair", name="New")
    phone("profile_add", name="После удаления")
    phone("round")
    # Never on one network: the new key comes through the cloud, too.
    until("the TV reads on with the new key", lambda: "После удаления" in tv("profiles"), 20)
    # Its stream may be waiting for its next try, a minute at most (retryMax).
    until("the removed device leaves the family", lambda: new("family") == [], 75)
    check("and has nothing new", "После удаления" not in new("profiles"), new("profiles"))
    tv("watch", film=1, ms=8000000)
    until("the two left go on", lambda: phone("progress", film=1) == 8000000, 10)


def no_plus(r: Run) -> None:
    """Signed in without Kinolune+: not one sync request."""
    free = r.device("Free")
    free.sign_in(f"{r.login}-free")
    since = time.time()
    free("cloud", on=True)
    free("watch", film=0, ms=10)
    free("round")
    time.sleep(6)
    # The account itself may be read: its photo is looked for after a sign-in.
    asked = [x for x in free.proxy.log if x[0] >= since
             and not (x[1] == "GET" and (x[2] == "/v1/account" or x[2].startswith("/v1/account/avatar/")))]
    check("no requests without the subscription", not asked, asked)
    check("and it says what is missing", free("state")["cloud"]["blocked"] == "plus_required", free("state"))


def patched(r: Run) -> None:
    """A client whose own checks always say yes gets nothing paid (SUB-033)."""
    free = r.device("Free")
    got = free("patched")
    check("the patched app believes it has everything", "cloud_sync" in got["features"], got)
    for service, answer in got["services"].items():
        check(f"{service}: refused", answer == "plus_required", answer)
    check("the forged token opens nothing", got["forged"] == 401, got["forged"])


def readable(data: bytes, secrets: list[str]) -> list[str]:
    """Those of [secrets] that [data] holds: as they are, in JSON, in base64."""

    def forms(s: str):
        raw = s.encode()
        yield raw
        yield json.dumps(s)[1:-1].encode()
        for skip in range(3):  # wherever it begins in a group of three
            whole = base64.b64encode(b"\0" * skip + raw)
            inner = whole[4 if skip else 0 : len(whole) - 4]
            if len(inner) >= 8:
                yield inner
                yield inner.replace(b"+", b"-").replace(b"/", b"_")

    return [s for s in secrets if any(f in data for f in forms(s))]


def ciphertext(r: Run) -> None:
    """Nothing readable went over the wire or into the server's database."""
    secrets = ["Анна", "First Film", "Second Film", "First", PAIR["login"], PAIR["access_token"],
               PAIR["refresh_token"], "Секретный", REMOTE_TITLE, *CHAT_SECRETS, "walrus-e2e"]
    dump = r.work / "server"
    shutil.rmtree(dump, ignore_errors=True)
    dump.mkdir()
    r.stand("dump", str(dump))
    places = {f"wire of {d.name}": bytes(d.proxy.wire) for d in r.devices.values()}
    places |= {f"server {f.name}": f.read_bytes() for f in dump.iterdir()}
    for where, data in places.items():
        hits = readable(data, secrets)
        check(f"{where}: {len(data)} bytes, nothing readable", data and not hits, hits)
    check("the server does hold journals", any(b'{"sealed":"sb1.' in d for w, d in places.items() if w.startswith("server")))


def rates(r: Run) -> None:
    """No request of the whole run was refused for its rate or proof."""
    for d in r.devices.values():
        if d.name == "Free":
            continue  # `patched` is refused on purpose
        # A ban ends the tokens given before it: refusals then are right.
        began, ended = r.banned
        bad = [
            (m, p.split("?")[0], s) for t, m, p, s in d.proxy.log
            if (s in (401, 429) or s >= 500) and not began <= t <= ended + 60
        ]
        check(f"{d.name}: {len(d.proxy.log)} requests, none refused", not bad, bad)


def picture(path: Path, above: tuple, below: tuple, w: int = 2400, h: int = 1600) -> Path:
    """A lying PNG of many megabytes: [above] and [below] in the square in
    its middle, violet beside it, with noise that hardly compresses."""

    def chunk(kind: bytes, data: bytes) -> bytes:
        return len(data).to_bytes(4, "big") + kind + data + zlib.crc32(kind + data).to_bytes(4, "big")

    side, rows = (w - h) // 2 * 3, bytearray()
    for y in range(h):
        colour = bytes(above if y < h // 2 else below) * h
        row = bytes((200, 0, 200)) * (side // 3) + colour + bytes((200, 0, 200)) * (w - h - side // 3)
        noise = int.from_bytes(os.urandom(len(row)), "big") & int.from_bytes(b"\x1f" * len(row), "big")
        rows += b"\0" + (int.from_bytes(row, "big") ^ noise).to_bytes(len(row), "big")
    header = w.to_bytes(4, "big") + h.to_bytes(4, "big") + bytes((8, 2, 0, 0, 0))
    path.write_bytes(
        b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(bytes(rows), 1)) + chunk(b"IEND", b"")
    )
    return path


def shows(photo: dict, *colours: tuple) -> bool:
    """The device has the backend's drawing of these colours; none: no photo."""
    if not colours:
        return photo["supported"] and not photo["exists"] and not photo["middle"]
    near = [abs(a - b) < 40 for seen, want in zip(photo["middle"], colours) for a, b in zip(seen, want)]
    return photo["jpeg"] and photo["size"] == "384x384" and len(near) == 6 and all(near)


GOOGLE = (40, 90, 200), (240, 200, 40)  # the photo of the stand's fake Google
FIRST = (200, 64, 64), (64, 160, 64)
SECOND = (32, 160, 160), (224, 224, 224)


def avatar(r: Run) -> None:
    """The photo of the account (SUB-042): from Google, one's own, nobody else's."""
    login = f"{r.login}-photo"
    first, second, stranger = r.device("Photo"), r.device("Photo2"), r.device("Stranger")
    keys = lambda d: [p.rsplit("/", 1)[1] for _, m, p, s in d.proxy.log if m == "GET" and "/account/avatar/" in p and s == 200]

    s = first.sign_in(login)
    check("the first sign-in does not wait for the photo", not s["error"] and shows(first("photo")), first("photo"))
    until("the photo of Google came by itself", lambda: shows(first("photo"), *GOOGLE))

    files = [picture(r.work / f"photo{n}.png", *c) for n, c in enumerate((FIRST, SECOND))]
    size = files[0].stat().st_size
    got = first("photo_set", file=str(files[0]))
    check(f"a photo of {size / 1e6:.1f} MB is taken", size > 5e6 and got == {"saved": True}, got)
    until("the middle of it is shown, drawn by the backend", lambda: shows(first("photo"), *FIRST))
    sent = [p for _, m, p, s in first.proxy.log if m == "PUT" and s == 200]
    check("sent once", sent == ["/v1/account/avatar"], sent)

    second.sign_in(login)
    until("a second device sees it", lambda: shows(second("photo"), *FIRST))
    time.sleep(6)  # the photo of Google would have come by now
    second("photo_page")
    time.sleep(1)
    check("its sign-in did not bring Google's back", shows(second("photo"), *FIRST), second("photo"))
    old = keys(second)[-1]
    second("photo_set", file=str(files[1]))
    first("photo_page")
    until("a change is seen on the first one when its page opens", lambda: shows(first("photo"), *SECOND))
    key = keys(first)[-1]
    check("each photo has a key of its own", len({old, key, *keys(first)}) >= 3, keys(first))

    stranger.sign_in(f"{r.login}-other")
    until("the stranger has a photo too", lambda: shows(stranger("photo"), *GOOGLE))

    def ask(key: str, session: str, method: str = "GET") -> tuple[int, bytes]:
        q = urllib.request.Request(f"{r.backend}/v1/account/avatar/{key}", method=method)
        if session:
            q.add_header("authorization", session)
        try:
            with urllib.request.urlopen(q, timeout=20) as a:
                return a.status, a.read()
        except urllib.error.HTTPError as e:
            return e.code, e.read()

    mine, theirs = first.proxy.session, stranger.proxy.session
    check("the owner reads it by its key", ask(key, mine)[0] == 200 and ask(key, mine)[1][:3] == b"\xff\xd8\xff")
    made_up = base64.urlsafe_b64encode(os.urandom(32)).rstrip(b"=").decode()
    answers = {ask(k, theirs) for k in (key, old, made_up, key[:-1], key + "A", "%00", "..%2f" + key, "x")}
    check("a stranger with the key gets what a made-up key gets", len(answers) == 1 and min(answers)[0] == 404, answers)
    check("HEAD tells no more", {ask(k, theirs, "HEAD") for k in (key, made_up)} == {(404, b"")})
    check("the key alone opens nothing", {ask(k, "")[0] for k in (key, made_up)} == {401})
    check("nor does a made-up session", ask(key, "Bearer " + made_up)[0] == 401)
    check("an old key is gone for its owner as well", ask(old, mine)[0] == 404)

    text = r.work / "not-a-picture.png"
    text.write_text("<svg xmlns='http://www.w3.org/2000/svg'/>")
    huge = r.work / "huge.png"
    huge.write_bytes(files[0].read_bytes()[:1000] + bytes(31_000_000))
    puts = first.proxy.count("/v1/account/avatar")
    got = [first("photo_set", file=str(f)) for f in (text, huge)]
    check("no picture, and a file too large: said so", got == [{"problem": "unreadable"}, {"problem": "tooLarge"}], got)
    check("neither was sent, the photo stays", first.proxy.count("/v1/account/avatar") == puts and shows(first("photo"), *SECOND))

    export = first("export")["avatar"]
    held = base64.b64decode(export["image"].split(",", 1)[1])
    check("the export has the photo", export["source"] == "own" and held == ask(key, mine)[1], export["source"])

    r.stand("ban", login, "photo")
    try:
        if first("refresh")["phase"] != "signedIn":
            first.sign_in(login)
        until("banned: the photo is still shown", lambda: shows(first("photo"), *SECOND))
        got = first("photo_set", file=str(files[0]))
        check("banned: no new one", got == {"error": "account_banned"}, got)
    finally:
        r.stand("unban", login)
    if first("refresh")["phase"] != "signedIn":
        first.sign_in(login)

    check("removed", first("photo_remove") == {"removed": True} and shows(first("photo")), first("photo"))
    first("sign_out")
    check("nothing of it stays after signing out", not first("photo")["supported"])
    first.sign_in(login)
    time.sleep(14)  # both questions after a sign-in
    first("photo_page")
    time.sleep(1)
    check("removed stays removed after the next sign-in", shows(first("photo")), first("photo"))

    first("photo_set", file=str(files[0]))
    until("a new one after that", lambda: shows(first("photo"), *FIRST))
    key, mine = keys(first)[-1], first.proxy.session
    s = first("delete_account")
    check("the account is deleted", s["ok"] and s["phase"] == "signedOut" and not first("photo")["exists"], s)
    check("its key opens nothing", (ask(key, mine)[0], ask(key, theirs)[0]) == (401, 404))
    s = second("refresh")
    check("the second device is signed out with it", s["phase"] == "signedOut" and not second("photo")["exists"], s)
    check("the stranger's photo is untouched", shows(stranger("photo"), *GOOGLE) and ask(keys(stranger)[-1], theirs)[0] == 200)


def before(r: Run) -> None:
    """A backend from before the photo (`--before`): no photo and no error."""
    if not r.before:
        print("  skipped, needs --before")
        return
    d = r.device("Before", r.before)
    s = d.sign_in(f"{r.login}-before")
    check("signed in without an error", not s["error"] and not s["device_error"], s)
    time.sleep(5)
    d("photo_page")
    check("no photo is offered", d("photo") == {"supported": False, "exists": False, "jpeg": False, "size": "", "middle": []})
    asked = [p for _, _, p, _ in d.proxy.log if "avatar" in p]
    check("and none was asked for", not asked, asked)
    s = d("refresh")
    check("the account works", s["phase"] == "signedIn" and not s["error"], s)


def account_key(r: Run) -> None:
    """Signed in on a new device while all the others are off: everything is there (SUB-051)."""
    login, secret = f"{r.login}-key", "e2e-nas-password"  # gitleaks:allow (made up)
    # Every open device holds about 1 GB; those of the other scenarios are done.
    for d in r.devices.values():
        d.stop()
    pc, phone, tablet = r.device("KeyPC"), r.device("KeyPhone"), r.device("KeyTablet")

    def step(d: Device, want: str, secs: float = 30) -> None:
        until(f"{d.name}: {want}", lambda: d("step")["step"] == want, secs)

    # The first device of the account makes room for the others by itself.
    pc.sign_in(login)
    check("without Kinolune+ nothing is asked", pc("step")["step"] is None and not pc.proxy.count("/v1/sync/key"))
    pc("profile_add", name="Ключевая Анна")
    pc("watch", film=0, ms=2471200)
    pc("nas_add", password=secret)
    check("Kinolune+", "until" in pc("redeem", code=r.stand("gift", "1")))
    until("the keys lie at the backend", lambda: pc("step")["keys"], 30)
    until("cloud sync is on by itself", lambda: pc("step")["on"], 30)
    s = pc("round")
    check("everything is written", s["cloud"]["error"] is None and s["cloud"]["last"], s)
    hits = readable(bytes(pc.proxy.wire), [secret, "nas.invalid", "Ключевая"])
    check("neither the password nor a name can be read on the way", not hits, hits)
    pc.stop()

    # Nobody else is on: no code, nothing to confirm.
    began = time.time()
    phone.sign_in(login)
    until("the phone joined", lambda: phone("step")["step"] in ("joined", "ready"), 30)
    until("the profile is on the phone", lambda: "Ключевая Анна" in phone("profiles"), 30)
    until("the position too", lambda: phone("progress", film=0) == 2471200, 30)
    until("the folder with its password", lambda: phone("nas") == [{"name": "NAS", "user": "anna", "password": True}], 30)
    print(f"  everything there {time.time() - began:.1f} s after the sign-in began")
    check("one family", sorted(phone("family")) == ["KeyPC", "KeyPhone"], phone("family"))
    phone("watch", film=1, ms=1111000)
    phone("round")

    # A third one, the first is still off: it and the second know each other.
    tv = r.device("KeyTV")
    tv.sign_in(login)
    until("the TV has what was watched on the phone", lambda: tv("progress", film=1) == 1111000, 40)
    until("the TV knows both", lambda: sorted(tv("family")) == ["KeyPC", "KeyPhone", "KeyTV"], 30)
    until("the phone knows the TV", lambda: phone("round") and "KeyTV" in phone("family"), 40, 1)
    tv("watch", film=0, ms=2600000)
    until("and hears from it", lambda: phone("progress", film=0) == 2600000, 40)
    tv.stop()
    phone.stop()

    # And back, still never on one network.
    pc = r.device("KeyPC")
    until("the computer knows the phone", lambda: pc("round") and "KeyPhone" in pc("family"), 30, 1)
    until("and has what was watched there", lambda: pc("progress", film=1) == 1111000, 30)

    # Off: the keys go at once, the next device has to be let in by another.
    s = pc("say", what="keys", on=False)
    check("switched off", s["step"] == "off" and not s["keys"] and not s["failed"], s)
    tablet.sign_in(login)
    step(tablet, "off")
    check("a new device gets nothing by itself", "Ключевая Анна" not in tablet("profiles"), tablet("profiles"))
    phone = r.device("KeyPhone")
    pc("watch", film=0, ms=3000000)
    pc("round")
    until("the two go on", lambda: phone("round") and phone("progress", film=0) == 3000000, 40, 1)

    # On again: the tablet has everything as well.
    s = pc("say", what="keys", on=True)
    check("switched on", s["keys"] and not s["failed"], s)
    tablet("say", what="look")
    until("the tablet has the profile", lambda: "Ключевая Анна" in tablet("profiles"), 40)

    # Removed: out, and not back by itself.
    pc("round")
    until("the computer knows the tablet", lambda: pc("round") and "KeyTablet" in pc("family"), 30, 1)
    pc("unpair", name="KeyTablet")
    pc("profile_add", name="После планшета")
    pc("round")
    until("the tablet is out", lambda: tablet("round") and tablet("family") == [], 40, 1)
    tablet.stop()
    tablet = r.device("KeyTablet")
    step(tablet, "removed")
    check("and reads nothing new", "После планшета" not in tablet("profiles"), tablet("profiles"))


def server_account(r: Run) -> None:
    """The owner's own server signs in to the account: nobody types its address (SUB-044)."""
    if not r.server:
        print("  skipped: no --server")
        return
    login = f"{r.login}-server"
    phone = r.device("ServerPhone")
    phone.sign_in(login)
    server = OwnServer(r, "first")
    r.servers.append(server)
    server.sign_in(login)
    until("without Kinolune+ it says so", lambda: server.state() == "plus_required", 30, 1)
    check("and the phone is not on it", len(server.devices()) == 1, server.devices())
    phone("redeem", code=r.stand("gift", "1"))
    until("the phone has the key", lambda: phone("step")["keys"], 30)
    server("PUT", "system/account", {})
    until("with Kinolune+ the server is in", lambda: server.state() == "ready", 40, 1)
    until("the server knows the phone", lambda: "ServerPhone" in server.devices(), 40, 1)
    until("the phone knows the server", lambda: phone("step") and len(phone("family")) == 2, 40, 1)
    check("the account is no device", len(server.devices()) == 2, server.devices())

    # A second one, while the first is off: it is told after its start.
    server.stop()
    second = OwnServer(r, "second")
    r.servers.append(second)
    second.sign_in(login)
    until("a second server is in", lambda: second.state() == "ready", 40, 1)
    server.start()
    until("the first one answers again", lambda: answers(server), 30, 1)
    until("both servers know each other", lambda: len(server.devices()) == len(second.devices()) == 3, 60, 1)

    # Out: what is connected stays.
    server("DELETE", "system/account")
    check("signed out", server.state() == "signed_out", server.state())
    check("its devices stay", len(server.devices()) == 3, server.devices())
    for one in (server, second):
        said = one.log_path.read_text(errors="replace")
        check(f"{one.name}: nothing of the sign-in in its log", not re.search(r"request_id|session=|Bearer", said))


def answers(server: OwnServer) -> bool:
    try:
        return bool(server.state())
    except OSError:
        return False


SCENARIOS = [
    accounts, family, sync_both_ways, twitch, restore, three, chat, live, polling, offline, push, relay, remote, ban,
    removed, no_plus, patched, ciphertext, rates, avatar, before, account_key,
    server_account,
]


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--stand", required=True, help="stand.sh of the backend repository")
    p.add_argument("--backend", default="http://127.0.0.1:8660")
    p.add_argument("--push", default="http://127.0.0.1:8662", help="where the fake push server is read")
    p.add_argument("--relay", default="http://127.0.0.1:8661", help="the stand's relay")
    p.add_argument("--server", help="alpha-media binary for the relay scenario (cargo build -p pa-server)")
    p.add_argument("--say", help="chat_say for the chat scenario (cargo build -p pa-catalog --example chat_say)")
    p.add_argument("--before", help="a backend without the account photo, for the before scenario")
    p.add_argument("--work", default=str(ROOT / "build/cloud-e2e"))
    p.add_argument("--only", help="comma-separated scenarios")
    p.add_argument("--keep", action="store_true", help="keep the devices' data")
    a = p.parse_args()
    work = Path(a.work)
    shutil.rmtree(work, ignore_errors=True)
    work.mkdir(parents=True)
    run = Run(a)
    # Stopped from outside: the devices stop too.
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(1))
    only = set(a.only.split(",")) if a.only else None
    try:
        for s in SCENARIOS:
            if only and s.__name__ not in only:
                continue
            print(f"\n{s.__name__}: {s.__doc__.strip().splitlines()[0]}", flush=True)
            try:
                s(run)
            except Exception as e:  # noqa: BLE001 - the other scenarios still tell something
                check(f"{s.__name__} ran to its end", False, e)
    finally:
        run.close()
        if not a.keep:
            for d in run.devices.values():
                shutil.rmtree(d.dir, ignore_errors=True)
    print(f"\n{'FAILED: ' + '; '.join(FAILED) if FAILED else 'all checks passed'}")
    return bool(FAILED)


if __name__ == "__main__":
    sys.exit(main())
