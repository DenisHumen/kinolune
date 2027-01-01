#!/usr/bin/python3
# SPDX-License-Identifier: MPL-2.0
"""Files in the browser (DIST-049), inside files-container.sh: the real daemon
over HTTPS, compared with smbclient and the disks (python3 stdlib only)."""

import hashlib
import http.client
import io
import json
import os
import shutil
import socket
import ssl
import subprocess
import sys
import time
import zipfile
from urllib.parse import quote, urlencode

PRIV, STORAGE, FILES = (f"/run/alpha-admin/{n}.sock" for n in ("priv", "storage", "files"))
PW = {"anna": "Anna-pass-1", "boris": "Boris-pass-1", "carl": "Carl-pass-1"}
ADMIN = {"actor": "anna", "actor_password": PW["anna"]}
NAME = "Сімейні фото"
TLS = ssl.create_default_context()
TLS.check_hostname, TLS.verify_mode = False, ssl.CERT_NONE  # its own certificate, made just now


def ok(msg):
    print(f"OK {msg}", flush=True)


def fail(msg):
    print(f"FAIL {msg}", flush=True)
    print(sh("journalctl -b --no-pager -n 60 -u 'alpha-admin*'")[1], flush=True)
    sys.exit(1)


def sh(cmd):
    r = subprocess.run(cmd, shell=isinstance(cmd, str), capture_output=True, text=True, check=False)
    return r.returncode, (r.stdout + r.stderr).strip()


def ask(sock, op, **req):
    with socket.socket(socket.AF_UNIX) as s:
        s.settimeout(200)
        s.connect(sock)
        s.sendall(json.dumps({"op": op, **req}).encode() + b"\n")
        return json.loads(s.makefile("rb").readline())


def good(r, what):
    if not r.get("ok"):
        fail(f"{what}: {r}")
    return r


def smb(user, cmd, share=NAME):
    code, out = sh(["smbclient", f"//127.0.0.1/{share}", "-U", f"{user}%{PW[user]}", "-m", "SMB3", "-c", cmd])
    return code == 0 and "NT_STATUS" not in out, out


class Browser:
    def __init__(self, user):
        self.head = {}
        code, body, h = self.call("POST", "/api/v1/session", {"username": user, "password": PW[user], "files": True})
        if code != 200:
            fail(f"{user} cannot log in: {code} {body}")
        self.role = json.loads(body)["role"]
        self.head = {"Cookie": h["Set-Cookie"].split(";")[0], "X-CSRF-Token": json.loads(body)["csrf_token"]}

    def call(self, method, path, body=None, head=None):
        c = http.client.HTTPSConnection("127.0.0.1", 443, context=TLS, timeout=300)
        if isinstance(body, dict):
            body, head = json.dumps(body), {"Content-Type": "application/json", **(head or {})}
        c.request(method, path, body, {**self.head, **(head or {})})
        r = c.getresponse()
        out = r.status, r.read(), r.headers
        c.close()
        return out

    def json(self, method, path, body=None, want=200):
        code, data, _ = self.call(method, path, body)
        if code != want:
            fail(f"{method} {path}: {code} {data[:300]}, want {want}")
        return json.loads(data) if data else {}

    def do(self, place, action, paths, **more):
        """Does it and waits for the end."""
        r = json.loads(self.call("POST", f"/api/v1/files/{place}/do/{action}", {"paths": paths, **more})[1])
        while "ended" not in r:
            if "id" not in r:
                fail(f"{action}: {r}")
            time.sleep(0.3)
            r = next(t for t in self.json("GET", "/api/v1/file-tasks")["tasks"] if t["id"] == r["id"])
        return [(f["path"], f["error"]) for f in r["failed"]]

    def names(self, place, path="", **q):
        return sorted(e["name"] for e in self.json("GET", f"/api/v1/files/{place}/list?" + urlencode({"path": path, **q}))["entries"] or [])

    def put(self, place, path, data):
        q = urlencode({"path": path, "size": len(data), "offset": 0})
        return self.json("PUT", f"/api/v1/files/{place}/upload?{q}", data)

    def get(self, place, path, **head):
        return self.call("GET", f"/api/v1/files/{place}/file?path=" + quote(path), head=head)


def upload_cut_off(b, place, path, big, size):
    """Sends a file in parts as the page does; the connection dies in the middle."""
    q = {"path": path, "size": size, "time": 1767225600000}
    part = 64 << 20
    with open(big, "rb") as f:
        # Dies without a word after 100 MB of a part that says it is 200 MB.
        s = TLS.wrap_socket(socket.create_connection(("127.0.0.1", 443)))
        head = "".join(f"{k}: {v}\r\n" for k, v in b.head.items())
        s.sendall(f"PUT /api/v1/files/{place}/upload?{urlencode({**q, 'offset': 0})} HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: {200 << 20}\r\n{head}\r\n".encode())
        for _ in range(100):
            s.sendall(f.read(1 << 20))
        s.close()
        time.sleep(2)
        have = b.json("GET", f"/api/v1/files/{place}/upload?{urlencode(q)}")["have"]
        if not 50 << 20 < have <= 100 << 20:
            fail(f"after the cut {have} bytes are here")
        if b.names(place) != []:
            fail(f"half a file is seen: {b.names(place)}")
        done = False
        while not done:
            f.seek(have)
            r = b.json("PUT", f"/api/v1/files/{place}/upload?{urlencode({**q, 'offset': have})}", f.read(part))
            have, done = r["have"], r["done"]
    return r["path"]


def main():
    for u in ("boris", "carl"):
        good(ask(PRIV, "user_create", user=u, password=PW[u], admin=False, **ADMIN), f"create {u}")
    good(ask(PRIV, "samba_sync", user="anna", password=PW["anna"]), "anna's password")
    for name, pool, who in ((NAME, "one", {"boris": "write", "anna": "none"}), ("Docs", "two", {"carl": "none", "boris": "write"})):
        spec = {"name": name, "pool": pool, "everyone": "read", "people": who, "trash": True, "versions": True}
        good(ask(STORAGE, "folder_create", folder=spec), "folder_create")
    # The installer puts the owner into wheel only (BUG-749).
    if "alpha-users" in sh("id -nG anna")[1].split():
        fail("anna is the owner as the installer makes them")
    for _ in range(50):
        if sh("curl -sk https://127.0.0.1/health")[0] == 0:
            break
        time.sleep(0.2)

    # --- who sees what -------------------------------------------------------------------------
    anna, boris, carl = Browser("anna"), Browser("boris"), Browser("carl")
    if (anna.role, boris.role) != ("admin", "user"):
        fail(f"roles {anna.role} {boris.role}")
    places = {u: {p.get("name") or p["id"]: p for p in b.json("GET", "/api/v1/files")["places"]} for u, b in (("anna", anna), ("boris", boris), ("carl", carl))}
    if [sorted(places[u]) for u in ("anna", "boris", "carl")] != [["Docs", "home", "media"], ["Docs", "home", "media", NAME], ["home", "media", NAME]]:
        fail(f"places {places}")
    photos, docs = places["boris"][NAME]["id"], places["boris"]["Docs"]["id"]
    for path in ("/api/v1/users", "/api/v1/storage", "/api/v1/system", "/api/v1/backups"):
        boris.json("GET", path, want=403)
    ok("three people log in, each sees the folders Samba gives them; the system stays closed to those who are no administrators")

    # --- a big file, cut off ---------------------------------------------------------------------
    os.chdir("/var/lab")
    size = 1500 << 20
    sh(f"head -c {size} /dev/urandom > big")
    want = sh("sha256sum < big")[1]
    start = time.time()
    at = upload_cut_off(boris, photos, "Фільм 1.mkv", "big", size)
    took = time.time() - start
    top = f"/var/srv/pools/one/shares/{NAME}"
    if at != "Фільм 1.mkv" or sh(f"sha256sum < '{top}/{at}'")[1] != want:
        fail(f"{at} differs")
    st = os.stat(f"{top}/{at}")
    gid = int(sh("getent group alpha-users | cut -d: -f3")[1])
    if (st.st_mode & 0o777, st.st_gid, st.st_uid, int(st.st_mtime)) != (0o660, gid, int(sh("id -u boris")[1]), 1767225600):
        fail(f"{oct(st.st_mode)} {st.st_gid} {st.st_uid} {st.st_mtime}")
    _, out = smb("carl", 'allinfo "Фільм 1.mkv"')
    # smbclient ends with an error when a file has no earlier versions yet.
    if f"{size} bytes" not in out:
        fail(f"carl does not see it over Samba: {out}")
    code, part, h = carl.get(photos, at, Range="bytes=734003200-734003299")
    with open("big", "rb") as f:
        f.seek(734003200)
        if code != 206 or part != f.read(100) or h["Content-Type"] != "video/x-matroska":
            fail(f"a part of the film: {code} {h}")
    ok(f"1.5 GB go on after a cut, are whole, belong to boris and the family, play from the middle ({size / took / 1e6:.0f} MB/s)")

    # --- the rights, and no way out ---------------------------------------------------------------
    carl.json("PUT", f"/api/v1/files/{photos}/upload?path=evil&size=1&offset=0", b"x", want=403)
    if carl.do(photos, "delete", [at]) != [(at, "read_only")]:
        fail("carl deletes")
    if smb("carl", f'del "{at}"')[0]:
        fail("carl deletes over Samba")
    for b, place in ((anna, photos), (carl, docs)):
        b.json("GET", f"/api/v1/files/{place}/list?path=", want=404)
    boris.put("home", "private.txt", b"mine")
    boris.put(photos, "x.html", b"<script>alert(1)</script>")
    for link, to in (("out", "/etc"), ("up", "../../.."), ("carls", "/var/srv/users/carl"), ("root", "/")):
        os.symlink(to, f"{top}/{link}")
    bad = ["../Docs", "/etc/shadow", "out/passwd", "up/media", "carls", "root/etc/passwd", "a/../../x", ".trash/boris", "x\0y", "out"]
    for path in bad:
        if (code := boris.get(photos, path)[0]) not in (400, 404):
            fail(f"{path!r} opens: {code}")
        # "/etc/shadow" is a path inside the folder: new folders are made for an upload there.
        boris.json("PUT", f"/api/v1/files/{photos}/upload?" + urlencode({"path": path + "/evil", "size": 1, "offset": 0}), b"x",
                   want=200 if path == "/etc/shadow" else 404)
    shutil.rmtree(f"{top}/etc")
    if sh("find / /var/srv/pools/one /var/srv/pools/two -xdev -name 'evil*' 2>/dev/null")[1]:
        fail("something got out")
    _, _, h = boris.get(photos, "x.html")
    if h["Content-Type"] != "application/octet-stream" or "attachment" not in h["Content-Disposition"] or "sandbox" not in h["Content-Security-Policy"]:
        fail(f"a page of a user would run: {h}")
    ok("the rights are those of Samba; .., links and foreign folders lead nowhere; HTML is only saved")

    # --- the helper itself -----------------------------------------------------------------------------
    user = ["setpriv", "--reuid=alpha-admin", "--regid=alpha-admin", "--clear-groups", "python3", "-c",
            f"import socket,sys; s=socket.socket(socket.AF_UNIX); s.connect('{FILES}'); s.sendall(sys.argv[1].encode()+b'\\n'); print(s.makefile().readline())"]
    for ticket in ("", "e30.x", "eyJ1IjoiYW5uYSIsImkiOjEwMDAsInQiOjk5OTk5OTk5OTl9.AAAA"):
        out = sh([*user, json.dumps({"op": "list", "place": "home", "ticket": ticket})])[1]
        if '"unauthorized"' not in out:
            fail(f"a daemon without a log-in gets {out}")
    if sh(["setpriv", "--reuid=boris", "--clear-groups", "--regid=boris", "python3", "-c", f"import socket; socket.socket(socket.AF_UNIX).connect('{FILES}')"])[0] == 0:
        fail("a person reaches the helper")
    if sh(["setpriv", "--reuid=alpha-admin", "--regid=alpha-admin", "--clear-groups", "cat", "/run/kinolune-login/key"])[0] == 0:
        fail("the daemon reads the key of the tickets")
    ok("without a log-in the daemon itself gets no files; the key is root's")

    # --- trash, versions, disks ---------------------------------------------------------------------
    for f in ("a.txt", "дім/b.txt"):
        boris.put(docs, f, b"first")
    if boris.do(docs, "delete", ["a.txt", "дім"]) or boris.names(docs) != [] or boris.names(docs, trash=1) != ["a.txt", "дім"]:
        fail(f"trash: {boris.names(docs)} {boris.names(docs, trash=1)}")
    if anna.names(docs, trash=1):
        fail("anna sees the trash of boris")
    with open("small", "w") as f:
        f.write("by samba")
    done, out = smb("boris", "put small smb.txt; del smb.txt", "Docs")
    if not done:
        fail(f"Samba cannot delete: {out}")
    if "smb.txt" not in boris.names(docs, trash=1):
        fail(f"what Samba deleted is not in the trash of the page: {boris.names(docs, trash=1)}")
    if boris.do(docs, "restore", ["a.txt", "дім"]) or boris.names(docs) != ["a.txt", "дім"] or boris.names(docs, "дім") != ["b.txt"]:
        fail("restore")
    if boris.do(docs, "erase", [""]) or boris.names(docs, trash=1):
        fail("the trash is not empty")
    code, out = sh("/usr/libexec/alpha/alpha-admin-priv snapshots")
    if code:
        fail(f"snapshots: {out}")
    time.sleep(1.1)
    if boris.do(docs, "delete", ["a.txt"]):
        fail("delete")
    boris.put(docs, "a.txt", b"second version")
    vs = boris.json("GET", f"/api/v1/files/{docs}/versions?path=a.txt")["versions"]
    if not vs or boris.call("GET", f"/api/v1/files/{docs}/file?path=a.txt&version={quote(vs[0]['id'])}")[1] != b"first":
        fail(f"versions {vs}")
    if boris.do(docs, "revert", ["a.txt"], version=vs[0]["id"]) or boris.get(docs, "a.txt")[1] != b"first":
        fail("revert")
    ok("the trash is one's own and the same as Samba's; an older version comes back")

    want = hashlib.sha256(open(f"{top}/{at}", "rb").read()).hexdigest()
    if boris.do(photos, "move", [at], to=docs, dir="дім"):
        fail("move to another disk")
    if hashlib.sha256(open("/var/srv/pools/two/shares/Docs/дім/" + at, "rb").read()).hexdigest() != want or at in boris.names(photos):
        fail("the moved film differs")
    if boris.do(docs, "move", ["дім/" + at], to="media", dir="Films") == []:
        fail("a film went into a folder that is not there")
    if (code := boris.call("POST", "/api/v1/files/media/folder", {"path": "", "name": "Films"})[0]) not in (200, 201, 204):
        fail(f"a folder in the library: {code}")
    if bad := boris.do(docs, "move", ["дім/" + at], to="media", dir="Films", name="Film (2020).mkv"):
        fail(f"move into the library: {bad}")
    st = os.stat("/var/srv/media/Films/Film (2020).mkv")
    if (st.st_mode & 0o777, st.st_gid) != (0o664, gid):
        fail(f"a film the media server cannot read: {oct(st.st_mode)} {st.st_gid}")
    if boris.do(docs, "move", ["дім"], to=docs, dir="дім") != [("дім", "inside")]:
        fail("into itself")
    code, data, _ = boris.call("GET", f"/api/v1/files/{docs}/zip?" + urlencode([("path", ""), ("name", "дім"), ("name", "a.txt")]))
    z = zipfile.ZipFile(io.BytesIO(data))
    if code != 200 or z.testzip() or z.read("дім/b.txt") != b"first":
        fail(f"zip {z.namelist()}")
    if boris.do(photos, "delete", ["out", "carls"]) or not os.path.exists("/etc/passwd") or not os.path.isdir("/var/srv/users/carl"):
        fail("deleting a link")
    ok("a film goes to another disk and into the library, readable for the media server; a folder is saved as one archive")

    # --- who is in the family now -------------------------------------------------------------------
    good(ask(PRIV, "user_delete", user="carl", **ADMIN), "delete carl")
    carl.json("GET", "/api/v1/files", want=401)
    if log := sh("journalctl -b --no-pager -u 'alpha-admin-files*' -p warning -q | grep -v 'Failed to read pids.max'")[1]:  # systemd in a container
        fail(f"complaints in the log: {log[:2000]}")
    ok("a deleted person is out at once; nothing in the log")


main()
