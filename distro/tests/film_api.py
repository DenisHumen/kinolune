# SPDX-License-Identifier: MPL-2.0
"""What the app does with films on the media server of this computer (SRV-030).

    python3 film_api.py add | scan | films | trash
    python3 film_api.py place      # the folder of films Kinolune OS made itself (BUG-850)
    python3 film_api.py delete <title> <true: for good>
    python3 film_api.py restore|purge <path of an entry of the trash>
    python3 film_api.py send <path in the library> <file>    # SRV-037, in two pieces

The owner is made at the first use, unless FILM_NAME and FILM_PASSWORD are an
administrator of Kinolune OS (DIST-048). For film-keeper.sh and vm-install.sh.
"""

import json, os, ssl, sys, time, urllib.error, urllib.parse as up, urllib.request as u
tls = ssl._create_unverified_context()
def call(method, path, body=None, key=None):
    r = u.Request("https://127.0.0.1:8487" + path, method=method, data=None if body is None else json.dumps(body).encode())
    r.add_header("Content-Type", "application/json")
    if key: r.add_header("Authorization", "Bearer " + key)
    try:
        with u.urlopen(r, context=tls, timeout=60) as a:
            raw = a.read()
            return a.status, json.loads(raw) if raw[:1] in (b"{", b"[") else raw
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode()
who = {"name": os.environ.get("FILM_NAME", "Anna"), "password": os.environ.get("FILM_PASSWORD", "lab only password")}
code, j = call("POST", "/api/v1/auth/login", who)
if code != 200:
    code, j = call("POST", "/api/v1/auth/setup", who)
    assert code == 201, (code, j)
key = (j.get("tokens") or j)["access_token"]
def idle():
    for _ in range(120):
        s = call("GET", "/api/v1/libraries/status", key=key)[1]
        if not s["scan"] and not s["queued_scans"]: return
        time.sleep(0.5)
    sys.exit("the scan does not end")
def films(): return {m["title"]: m["id"] for m in call("GET", "/api/v1/items?kind=movie&limit=500", key=key)[1]["items"]}
what, args = sys.argv[1], sys.argv[2:]
if what == "add":
    print(call("POST", "/api/v1/libraries", {"name": "Media", "path": "/var/srv/media"}, key)[0]); idle()
elif what == "place":
    for _ in range(90):
        made = call("GET", "/api/v1/libraries/status", key=key)[1]["libraries"]
        if made: break
        time.sleep(2)
    else: sys.exit("the server made no library of films")
    print(made[0]["path"])
elif what == "scan":
    call("POST", "/api/v1/libraries/scan", key=key); time.sleep(1); idle()
elif what == "films":
    print(*sorted(films()))
elif what == "delete":
    print(*call("POST", "/api/v1/deletions", {"items": [films()[args[0]]], "permanent": args[1] == "true"}, key))
elif what == "send":
    data = open(args[1], "rb").read()
    lib = call("GET", "/api/v1/libraries", key=key)[1]["libraries"][0]["id"]
    url = f"https://127.0.0.1:8487/api/v1/libraries/{lib}/uploads/{'a' * 32}?path={up.quote(args[0], safe='')}&size={len(data)}"
    half = len(data) // 2
    for at, piece in ((0, data[:half]), (half, data[half:])):
        r = u.Request(f"{url}&offset={at}", method="PUT", data=piece, headers={"Authorization": "Bearer " + key, "Content-Type": "application/octet-stream"})
        try:
            with u.urlopen(r, context=tls, timeout=60) as a: print(a.status, a.read().decode())
        except urllib.error.HTTPError as e: sys.exit(f"{e.code} {e.read().decode()}")
elif what == "trash":
    print(*sorted(i["path"] for i in call("GET", "/api/v1/deletions", key=key)[1]), sep="|")
else:
    i = next(i for i in call("GET", "/api/v1/deletions", key=key)[1] if i["path"] == args[0])
    path = f"/api/v1/deletions/{i['library_id']}/{i['id']}"
    print(call("POST", path + "/restore", key=key)[0] if what == "restore" else call("DELETE", path, key=key)[0])
