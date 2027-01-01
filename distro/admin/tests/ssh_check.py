#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""A key that the helper added opens the real sshd, a removed one does not (inside ssh-container.sh)."""

import json
import os
import socket
import subprocess
import sys

HELPER = "/usr/libexec/alpha/alpha-admin-priv"
PW = "correct horse 1"


def sh(*cmd, text=None):
    return subprocess.run(cmd, input=text, capture_output=True, text=True, check=False)


def ok(what, good, seen=""):
    print(("OK " if good else "FAIL ") + what + ("" if good else f": {seen}"), flush=True)
    if not good:
        sys.exit(1)


def ask(op, **req):
    """One request over a socket, as systemd starts the helper."""
    ours, theirs = socket.socketpair()
    p = subprocess.Popen([HELPER], stdin=theirs, stdout=theirs, stderr=subprocess.PIPE, text=True)
    theirs.close()
    ours.sendall((json.dumps({"op": op, **req}) + "\n").encode())
    data = b""
    while not data.endswith(b"\n"):
        more = ours.recv(65536)
        if not more:
            break
        data += more
    ours.close()
    err = p.communicate()[1]
    return json.loads(data) if data else {"ok": False, "error": "silent", "message": err}


def key(name, *args):
    sh("ssh-keygen", "-q", "-N", "", "-C", f"{name}@laptop", "-f", f"/lab/{name}", *args)
    with open(f"/lab/{name}.pub", encoding="ascii") as f:
        return f.read().strip()


def enters(name, user="anna"):
    r = sh("ssh", "-i", f"/lab/{name}", "-p", "2222", "-o", "IdentitiesOnly=yes", "-o", "BatchMode=yes",
           "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null", f"{user}@127.0.0.1", "id -un")
    return r.stdout.strip() == user


for user, groups in (("anna", "wheel"), ("boris", "")):
    sh("useradd", "-m", "-b", "/var/home", "-s", "/bin/bash", *(["-G", groups] if groups else []), user)
    sh("chpasswd", text=f"{user}:{PW}\n")
me = {"actor": "anna", "actor_password": PW}

first, old = key("first", "-t", "ed25519"), key("old", "-t", "rsa", "-b", "3072")
ok("nobody enters without a key", not enters("first"))
r = ask("ssh_key_add", user="anna", key=first, actor="anna", actor_password="wrong password")
ok("a wrong password adds nothing", r.get("error") == "denied" and not enters("first"), r)
r = ask("ssh_key_add", user="anna", key=first, **me)
ok("a key is added", r["ok"] and r["ssh"]["keys"][0]["comment"] == "first@laptop", r)
fingerprint = sh("ssh-keygen", "-l", "-f", "/lab/first.pub").stdout.split()[1]
ok("its fingerprint is the one of ssh-keygen", r["ssh"]["keys"][0]["id"] == fingerprint, r)
ok("it opens the command line", enters("first"), sh("ls", "-laR", "/var/home/anna/.ssh").stdout)
r = ask("ssh_key_add", user="anna", key=old, **me)
ok("an RSA key beside it", r["ok"] and r["ssh"]["keys"][1]["bits"] == 3072 and enters("old") and enters("first"), r)
st = os.stat("/var/home/anna/.ssh/authorized_keys")
ok("the file is the person's alone", st.st_uid == os.stat("/var/home/anna").st_uid and st.st_mode & 0o777 == 0o600, st)
r = ask("ssh_key_remove", user="anna", key=fingerprint, **me)
ok("a removed key does not open it, the other does", r["ok"] and not enters("first") and enters("old"), r)
r = ask("ssh_key_add", user="boris", key=first, **me)
ok("not for who is no administrator", r.get("message") == "not_admin" and not enters("first", "boris"), r)
for name, args, why in (("dsa", ("-t", "ecdsa", "-b", "521"), None), ("short", ("-t", "rsa", "-b", "1024"), "weak_key")):
    r = ask("ssh_key_add", user="anna", key=key(name, *args), **me)
    ok(f"{args[1]} {args[3]}: {why or 'added'}", r["ok"] if why is None else r.get("message") == why, r)
with open("/lab/first", encoding="ascii") as f:
    r = ask("ssh_key_add", user="anna", key=f.read(), **me)
ok("a private key is refused", r.get("message") == "private_key", r)
