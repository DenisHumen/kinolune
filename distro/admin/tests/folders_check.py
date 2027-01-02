#!/usr/bin/python3
# SPDX-License-Identifier: MPL-2.0
"""Shared folders on the pools (DIST-047), inside folders-container.sh.

Asks alpha-admin-priv over its sockets like the web daemon and checks each
effect with smbclient and on the disks (python3 stdlib only).
"""

import glob
import json
import os
import socket
import subprocess
import sys
import time

PRIV, STORAGE = "/run/alpha-admin/priv.sock", "/run/alpha-admin/storage.sock"
PW = {"anna": "Anna-pass-1", "boris": "Boris-pass-1", "carl": "Carl-pass-1"}
ADMIN = {"actor": "anna", "actor_password": PW["anna"]}
NAME = "Сімейні фото"


def ok(msg):
    print(f"OK {msg}", flush=True)


def fail(msg):
    print(f"FAIL {msg}", flush=True)
    print(sh("journalctl -b --no-pager -n 60 -t alpha-admin-priv")[1], flush=True)
    sys.exit(1)


def sh(cmd):
    r = subprocess.run(cmd, shell=isinstance(cmd, str), capture_output=True, text=True, check=False)
    return r.returncode, (r.stdout + r.stderr).strip()


def ask(sock, op, **req):
    s = socket.socket(socket.AF_UNIX)
    s.settimeout(200)
    s.connect(sock)
    s.sendall(json.dumps({"op": op, **req}).encode() + b"\n")
    data = b""
    while not data.endswith(b"\n"):
        chunk = s.recv(65536)
        if not chunk:
            break
        data += chunk
    s.close()
    return json.loads(data)


def good(r, what):
    if not r.get("ok"):
        fail(f"{what}: {r}")
    return r


def smb(user, cmd, share=NAME):
    code, out = sh(["smbclient", f"//127.0.0.1/{share}", "-U", f"{user}%{PW[user]}", "-m", "SMB3", "-c", cmd])
    return code == 0 and "NT_STATUS" not in out, out


def may(user, cmd, what, share=NAME):
    done, out = smb(user, cmd, share)
    if not done:
        fail(f"{what}: {out}")
    return out


def may_not(user, cmd, what, share=NAME):
    done, out = smb(user, cmd, share)
    if done:
        fail(f"{what}: {out}")


def sharing():
    return good(ask(PRIV, "sharing_get"), "sharing_get")


def folder(name=NAME):
    r = sharing()
    f = next(x for x in r["settings"]["folders"] if x["name"] == name)
    return f, r["folder_states"][f["id"]]


def testparm():
    code, out = sh("testparm -s")
    bad = [x for x in out.splitlines() if any(w in x.lower() for w in ("unknown", "ignoring", "error", "warning", "invalid"))
           and "=" not in x and "rlimit" not in x]
    if code != 0 or bad:
        fail(f"testparm: {bad or out}")


def settle(what):
    for _ in range(240):
        f, _ = folder()
        if not f.get("move_to"):
            return f
        time.sleep(0.5)
    fail(f"{what}: the move does not end")


def main():
    for u in ("boris", "carl"):
        good(ask(PRIV, "user_create", user=u, password=PW[u], admin=False, **ADMIN), f"create {u}")
    good(ask(PRIV, "samba_sync", user="anna", password=PW["anna"]), "anna's password")

    # --- made on a pool of an earlier version: no subvolume for shared folders yet ------------
    if os.path.exists("/var/srv/pools/one/shares"):
        fail("the pool has shares already")
    spec = {"name": NAME, "pool": "one", "everyone": "read", "people": {"boris": "write", "anna": "none"}, "trash": True, "versions": True}
    if ask(PRIV, "folder_create", folder=spec).get("ok"):
        fail("the accounts helper made a folder")
    good(ask(STORAGE, "folder_create", folder=spec), "folder_create")
    testparm()
    if sh("btrfs subvolume show /var/srv/pools/one/shares")[0] != 0:
        fail("shares is no subvolume")
    for bad in ({"name": "a]b"}, {"name": "Media"}, {"name": NAME.upper()}, {"pool": "../one"}, {"people": {"root": "write"}}):
        if ask(STORAGE, "folder_create", folder={**spec, "name": "Other", **bad}).get("ok"):
            fail(f"accepted: {bad}")
    ok("a folder is made on an old pool; testparm is clean; wrong names, pools and users are refused")

    # --- the rights ----------------------------------------------------------------------------
    os.chdir("/var/lab")
    open("v1", "w").write("first version")
    open("v2", "w").write("second, longer version")
    sh("head -c 600M /dev/urandom > big")
    want = sh("sha256sum < big")[1]
    may("boris", "mkdir docs; put v1 docs/report.txt; put big big; put v1 gone.txt", "boris cannot write")
    may("carl", "get docs/report.txt got", "carl cannot read")
    may_not("carl", "put v1 evil.txt", "carl wrote")
    may_not("carl", "del docs/report.txt", "carl deleted")
    may_not("anna", "ls", "anna came in")
    if sh(f"smbclient -N '//127.0.0.1/{NAME}' -m SMB3 -c ls")[0] == 0:
        fail("a guest came in")
    top = f"/var/srv/pools/one/shares/{NAME}"
    st, dst = os.stat(f"{top}/docs/report.txt"), os.stat(f"{top}/docs")
    gid = int(sh("getent group alpha-users | cut -d: -f3")[1])
    if (st.st_mode & 0o777, st.st_gid, dst.st_mode & 0o7777) != (0o660, gid, 0o2770):
        fail(f"modes {oct(st.st_mode)} {oct(dst.st_mode)} group {st.st_gid}")
    ok("boris writes, carl only reads, anna and guests stay out")

    # --- trash and versions ---------------------------------------------------------------------
    may("boris", "del gone.txt", "delete")
    if open(f"{top}/.trash/boris/gone.txt").read() != "first version":
        fail("not in the trash")
    may("boris", "get .trash/boris/gone.txt got", "boris's trash")
    may_not("carl", "get .trash/boris/gone.txt got", "carl reads boris's trash")
    if time.time() - os.stat(f"{top}/.trash/boris/gone.txt").st_atime > 60:
        fail("the trash does not know when the file was deleted")
    ver = good(ask(STORAGE, "snapshot_create", pool="one", subvolume="shares"), "snapshot_create")["done"]
    gmt = f"@GMT-{ver[:4]}.{ver[4:6]}.{ver[6:8]}-{ver[9:11]}.{ver[11:13]}.{ver[13:15]}"
    may("boris", "put v2 docs/report.txt", "write again")
    if gmt not in may("carl", "allinfo docs/report.txt", "allinfo"):
        fail(f"no previous version {gmt}: {smb('carl', 'allinfo docs/report.txt')}")
    may("carl", f"get {gmt}/docs/report.txt old", "get the version")
    if open("old").read() != "first version":
        fail("another version came back")
    may_not("boris", f"put v2 {gmt}/docs/evil.txt", "wrote into a version")
    if gmt not in may("carl", "allinfo big", "allinfo of a file in the root"):
        fail("no versions in the root of the folder")
    ok("a deleted file is in its owner's trash; a previous version comes back")

    # --- other rights ------------------------------------------------------------------------------
    f, state = folder()
    if state.get("away"):
        fail(f"state: {state}")
    good(ask(STORAGE, "folder_set", folder={**f, "everyone": "write", "people": {"boris": "read"}}), "folder_set")
    may("carl", "put v1 carl.txt", "carl may write now")
    may_not("boris", "put v1 evil.txt", "boris still writes")
    good(ask(STORAGE, "folder_set", folder={**f, "everyone": "none", "people": {}}), "folder_set")
    for u in PW:
        may_not(u, "ls", f"{u} came into a folder for nobody")
    good(ask(PRIV, "sharing_set", settings={"media_guest_read": True}), "sharing_set")
    if folder()[0]["everyone"] != "none":
        fail("the switches lost the folder")
    good(ask(STORAGE, "folder_set", folder=f), "folder_set back")
    testparm()
    ok("changed rights hold at once; 'nobody' lets nobody in")

    # --- the move, killed half way first --------------------------------------------------------
    unit = f"kinolune-folder-{f['id']}.service"
    ls = lambda d: sh(f"cd '{d}' && find . -printf '%p %U:%G %m %T@ %s\\n' | sort")[1]  # noqa: E731
    # Versions of other days on both pools (DIST-072): "one" has the folder as it was
    # yesterday and two days ago, "two" has a version of yesterday evening without it.
    dated = lambda days, clock: time.strftime("%Y%m%d", time.gmtime(time.time() - 86400 * days)) + f"T{clock}Z"  # noqa: E731
    snaps = "/var/srv/pools/{}/snapshots/shares"
    def version(pool, name):
        made = good(ask(STORAGE, "snapshot_create", pool=pool, subvolume="shares"), "snapshot_create")["done"]
        os.rename(f"{snaps.format(pool)}/{made}", f"{snaps.format(pool)}/{name}")
        return name
    may("boris", "put v1 story.txt", "a file with a past")
    d2 = version("one", dated(2, "100000"))
    may("boris", "put v2 story.txt; rename big moved-big", "the next day")
    d1 = version("one", dated(1, "100000"))
    may("boris", "rename moved-big big; del story.txt", "today")
    if not os.path.exists("/var/srv/pools/two/shares"):  # a pool of before DIST-047
        sh("btrfs subvolume create /var/srv/pools/two/shares")
    os.mkdir("/var/srv/pools/two/shares/neighbour")
    open("/var/srv/pools/two/shares/neighbour/n.txt", "w").write("neighbour")
    n1 = version("two", dated(1, "200000"))
    os.remove("/var/srv/pools/two/shares/neighbour/n.txt")
    os.rmdir("/var/srv/pools/two/shares/neighbour")
    bare = lambda text: [x for x in text.splitlines() if not x.startswith((". ", "./late.txt "))]  # noqa: E731
    before = ls(top)
    good(ask(STORAGE, "folder_move", folder={"id": f["id"], "pool": "two"}), "folder_move")
    may("boris", "put v1 late.txt", "write during the move")
    # A version by the clock of the new pool, while only a part of the files is there.
    mid = good(ask(STORAGE, "snapshot_create", pool="two", subvolume="shares"), "a version during the move")["done"]
    may("carl", "get docs/report.txt got", "read during the move")
    for op, extra in (("folder_set", f), ("folder_delete", {"id": f["id"]})):
        if ask(STORAGE, op, folder=extra).get("ok"):
            fail(f"{op} during the move")
    sh(f"systemctl kill -s KILL {unit}")
    time.sleep(1)
    for _ in range(120):  # a busy host: the hourly run leaves a unit alone that is still going down
        if sh(f"systemctl show --property=ActiveState --value {unit}")[1] == "inactive":
            break
        time.sleep(0.5)
    g, _ = folder()
    killed = g.get("move_to") == "two"
    if killed:
        may("carl", "get docs/report.txt got", "read after the kill")
        code, out = sh("/usr/libexec/alpha/alpha-admin-priv snapshots")
        if code != 0:
            fail(f"the hourly run: {out}")
    g = settle("move")
    new = f"/var/srv/pools/two/shares/{NAME}"
    if g["pool"] != "two" or g.get("move_error") or bare(ls(new)) != bare(before) or open(f"{new}/late.txt").read() != "first version" or sh(f"sha256sum < '{new}/big'")[1] != want:
        fail(f"moved: {g}\n{before}\n---\n{ls(new)}")
    for _ in range(60):
        if not glob.glob("/var/srv/pools/one/shares/*") and not glob.glob("/var/srv/pools/one/shares/.*"):
            break
        time.sleep(0.5)
    else:
        fail(f"left on the old pool: {os.listdir('/var/srv/pools/one/shares')}")
    may("boris", "put v1 later.txt", "write after the move")
    for _ in range(240):
        if not folder()[0].get("carry"):
            break
        time.sleep(0.5)
    else:
        fail(f"the versions do not come: {folder()}")
    have = os.listdir(snaps.format("two"))
    at = lambda v, p: f"{snaps.format('two')}/{v}/{p}"  # noqa: E731
    read = lambda p: open(p).read() if os.path.exists(p) else None  # noqa: E731
    if read(at(d2, f"{NAME}/story.txt")) != "first version" or read(at(d1, f"{NAME}/story.txt")) in (None, "first version"):
        fail(f"versions of the folder: {have}")
    if read(at(n1, f"{NAME}/story.txt")) != read(at(d1, f"{NAME}/story.txt")) or read(at(n1, "neighbour/n.txt")) != "neighbour":
        fail(f"a version of the new pool did not get the folder, or lost what it had: {have}")
    if mid in have:
        # It has the folder as of the last version before the move, and all of it.
        if sh(f"sha256sum < '{at(mid, NAME + '/big')}'")[1] != want or read(at(mid, f"{NAME}/docs/report.txt")) is None:
            fail(f"a version made during the move has a part of the folder: {os.listdir(at(mid, NAME))}")
    if sh(f"sha256sum < '{at(d1, NAME + '/moved-big')}'")[1] != want:
        fail("a big file of a version")
    if [x for x in have if x.startswith(".")] or sh(f"touch '{at(d1, 'x')}'")[0] == 0 or sh(f"touch '{at(n1, 'x')}'")[0] == 0:
        fail(f"left over, or writable: {have}")
    used = int(sh(f"btrfs filesystem du -s --raw '{at(d1, NAME)}' | tail -1")[1].split()[1])
    if used > 1 << 20:
        fail(f"the version takes {used} bytes of its own: its files are not shared")
    gmt = f"@GMT-{d2[:4]}.{d2[4:6]}.{d2[6:8]}-{d2[9:11]}.{d2[11:13]}.{d2[13:15]}"
    may("carl", f"get {gmt}/story.txt old", "a version from before the move")
    if open("old").read() != "first version":
        fail("another version came back after the move")
    code, out = sh("/usr/libexec/alpha/alpha-admin-priv snapshots")
    if code != 0 or "mass" in sh("cat /var/lib/alpha/backup/snapshots.json")[1].lower() or '"paused"' in sh("cat /var/lib/alpha/backup/snapshots.json")[1]:
        fail(f"the hourly run after the move: {out}")
    ok("previous versions came along, into versions of the new pool and as their own, and share their files")
    may_not("carl", "put v1 evil.txt", "carl writes after the move")
    testparm()
    ok("moved to the other pool with owners, rights, times and the trash" + (", after a kill half way" if killed else " (the kill came late)"))

    # --- no room --------------------------------------------------------------------------------
    v = os.statvfs("/var/srv/pools/one")
    code, out = sh(f"fallocate -l {v.f_bavail * v.f_frsize - (1200 << 20)} /var/srv/pools/one/fill && sync")
    if code != 0:
        fail(f"filling the pool: {out}")
    good(ask(STORAGE, "folder_move", folder={"id": f["id"], "pool": "one"}), "folder_move")
    g = settle("move without room")
    if g["pool"] != "two" or g.get("move_error") != "no_room":
        fail(f"no room: {g}")
    may("boris", "put v1 still.txt", "write after a refused move")
    os.remove("/var/srv/pools/one/fill")
    ok("a pool with too little room is refused, the folder works on")

    # --- the whole subvolume put back -------------------------------------------------------------
    ver = good(ask(STORAGE, "snapshot_create", pool="two", subvolume="shares"), "snapshot_create")["done"]
    may("boris", "del still.txt; put v2 after.txt", "change")
    good(ask(STORAGE, "snapshot_rollback", pool="two", subvolume="shares", snapshot=ver, **ADMIN), "rollback")
    for _ in range(40):
        if smb("carl", "ls")[0]:
            break
        time.sleep(0.5)
    may("carl", "get still.txt got", "the version is not back")
    may_not("carl", "get after.txt got", "the later file stayed")
    ok("all shared folders of a pool go back to a version")

    # --- removal ---------------------------------------------------------------------------------
    good(ask(STORAGE, "folder_delete", folder={"id": f["id"]}), "remove, keep the files")
    may_not("boris", "ls", "the share is still there")
    if sh(f"sha256sum < '{new}/big'")[1] != want:
        fail("the files went too")
    again = {**spec, "pool": "two"}
    r = ask(STORAGE, "folder_create", folder=again)
    if r.get("ok") or "files_there" not in json.dumps(r):
        fail(f"files of before were taken without a word: {r}")
    good(ask(STORAGE, "folder_create", folder=again, adopt=True), "adopt")
    may("carl", "get docs/report.txt got", "the files are not back")
    f, _ = folder()
    if ask(STORAGE, "folder_delete", folder={"id": f["id"]}, erase=True).get("ok"):
        fail("erased without a password")
    if ask(STORAGE, "folder_delete", folder={"id": f["id"]}, erase=True, actor="anna", actor_password="guess").get("ok"):
        fail("erased with a wrong password")
    good(ask(STORAGE, "folder_delete", folder={"id": f["id"]}, erase=True, **ADMIN), "erase")
    for _ in range(60):
        if not os.listdir("/var/srv/pools/two/shares"):
            break
        time.sleep(0.5)
    else:
        fail(f"not erased: {os.listdir('/var/srv/pools/two/shares')}")
    testparm()
    ok("removal keeps the files, a new folder can take them; with the password they are erased")

    # --- the page of a person (DIST-075) ------------------------------------------------------------
    PW["dina"] = "Dina-pass-1"
    for name in ("Albums", "Papers"):
        good(ask(STORAGE, "folder_create", folder={**spec, "name": name, "everyone": "none", "people": {"carl": "read"}}), name)
    albums, papers = folder("Albums")[0]["id"], folder("Papers")[0]["id"]
    good(ask(PRIV, "user_create", user="dina", password=PW["dina"], admin=False, access={albums: "write"}, **ADMIN), "create dina")
    may("dina", "put v1 album.txt", "a folder given with the account", "Albums")
    may_not("dina", "ls", "a folder that was not given", "Papers")
    # A folder that is open on a computer: smbclient stays connected.
    def stays(user, share):
        p = subprocess.Popen(["smbclient", f"//127.0.0.1/{share}", "-U", f"{user}%{PW[user]}", "-m", "SMB3"],
                             stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        p.stdin.write("ls\n")
        p.stdin.flush()
        time.sleep(1.5)
        return p

    def goes_on(p, cmd):
        try:
            out = p.communicate(cmd + "\nexit\n", timeout=20)[0]
        except BrokenPipeError:
            return ""
        return out

    dina, carl = stays("dina", "Albums"), stays("carl", "Albums")
    r = good(ask(PRIV, "user_smb", user="dina"), "user_smb")
    if len(r["smb"]) != 1 or r["smb"][0]["folders"] != ["Albums"] or r["smb"][0]["addr"] != "127.0.0.1" or not r["smb"][0].get("since"):
        fail(f"the computers of dina: {r}")
    good(ask(PRIV, "user_folders", user="dina", access={albums: "none", papers: "read"}), "user_folders")
    out = goes_on(dina, "get album.txt got-late")
    if os.path.exists("got-late"):
        fail(f"a folder that was open still gives its files: {out}")
    out = goes_on(carl, "ls")
    if "NT_STATUS" in out or "blocks" not in out:
        fail(f"carl was disconnected too: {out}")
    may_not("dina", "ls", "a folder that was taken away", "Albums")
    may("dina", "ls", "a folder that was given", "Papers")
    may_not("dina", "put v1 evil.txt", "only reading", "Papers")
    if ask(PRIV, "user_folders", user="dina", access={papers: "write", "0123456789ab": "read"}).get("error") != "not_found" or folder("Papers")[0]["people"].get("dina") != "read":
        fail("half of a wrong request was done")
    dina = stays("dina", "Papers")
    good(ask(PRIV, "user_smb_end", user="dina"), "user_smb_end")
    if ask(PRIV, "user_smb", user="dina").get("smb"):
        fail("dina is still connected")
    goes_on(dina, "ls")
    # A new password ends what was opened with the old one.
    dina, before = stays("dina", "Papers"), PW["dina"]
    PW["dina"] = "Dina-pass-2"
    good(ask(PRIV, "user_password", user="dina", password=PW["dina"], **ADMIN), "user_password")
    if ask(PRIV, "user_smb", user="dina").get("smb"):
        fail("the connection of the old password goes on")
    goes_on(dina, "ls")
    may("dina", "ls", "the new password", "Papers")
    PW["dina"] = before
    may_not("dina", "ls", "the old password", "Papers")
    ok("a new person has their folders at once; access taken away ends what is open, for nobody else")

    # --- a deleted user ----------------------------------------------------------------------------
    good(ask(STORAGE, "folder_create", folder={**spec, "everyone": "none", "people": {"boris": "write"}}), "one more")
    good(ask(PRIV, "user_delete", user="boris", **ADMIN), "delete boris")
    if "boris" in open("/etc/samba/smb.conf.d/kinolune.conf").read():
        fail("a deleted user is still named")
    may_not("carl", "ls", "carl came in after boris was deleted")
    ok("a deleted user leaves the folders, and they do not open to others")


main()
