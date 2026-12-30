#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Publishing a finished, tested installer ISO to Cloudflare R2 (DIST-044, part of DIST-024).

  publish-iso.py prepare --iso X.iso --edition server --version 45.20261225.1644 \
      --results results-0.json --results results-1.json \
      --packages X-packages.tsv --sources SOURCES --out DIR
  publish-iso.py sign    --out DIR --secret-key FILE      # minisign, the key is the owner's
  publish-iso.py upload  --out DIR [--dry-run]
  publish-iso.py verify  --out DIR                        # downloads everything again

What ends up in the bucket, by names that never change their content:
  os/<edition>/<version>/kinolune-os-<edition>-<version>-x86_64.iso (.sha256 .minisig .torrent)
  os/<edition>/<version>/sources.json  the source packages of everything inside, with addresses
  os/sources/<file>             those packages, shared by all versions, never deleted
  os/index.json (.minisig)      the list for the site, written last, newest first

prepare refuses an ISO without a clean result of distro/tests/vm-iso-update.py for the same
file, and one without the sources of every package inside (collect-sources.py, BUG-388). upload goes on after a break (parts that are already there are not sent again), compares
the file through its public address and only then writes the index and deletes the versions
beyond the last KEEP ones. Standard library only.

Env of upload: R2_ENDPOINT (https://<account>.r2.cloudflarestorage.com), R2_BUCKET,
R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY; or R2_KEY_FILE, a file with these lines made by
tools/release/r2-key.py. The key is never printed.
Env of every step: PUBLIC_BASE, the public address of the bucket (publish-iso.yml has it).
"""
import argparse, datetime, hashlib, hmac, json, os, re, shutil, subprocess, sys, time
import urllib.error, urllib.parse, urllib.request
import xml.etree.ElementTree as ET

PUBLIC = os.environ.get("PUBLIC_BASE", "").rstrip("/")
PART = 64 << 20  # up to 10 000 equal parts: 625 GB, far above any ISO
TRACKERS = ["udp://tracker.opentrackr.org:1337/announce", "udp://open.stealth.si:80/announce"]
VERSION = re.compile(r"[0-9][0-9A-Za-z.-]{0,60}")
EDITIONS = ("server", "desktop")
# The checks of vm-iso-update.py without which nothing is published.
MUST = ["install from the ISO to an empty 32 GB disk, no network needed",
        "the second disk with files is byte for byte the same after the install",
        "the automatic update goes forward, not back", "normal update",
        "power cut in the middle of the download: the old version starts",
        "a broken update goes back by itself, files kept", "rollback by hand",
        "a version that failed is not installed again by itself",
        "six updates in a row, none lost (BUG-310)"]


def die(msg):
    sys.exit(f"publish-iso: {msg}")


def hashes(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while b := f.read(1 << 22):
            h.update(b)
    return h.hexdigest()


# --- S3, only what is needed ------------------------------------------------------------------
class S3Error(Exception):
    def __init__(self, status, code):
        super().__init__(f"HTTP {status} {code}")
        self.status, self.code = status, code


class S3:
    """AWS signature v4 over urllib. Errors carry the status and the S3 code, never headers."""

    def __init__(self, endpoint, bucket, key_id, secret, region="auto"):
        self.endpoint, self.bucket = endpoint.rstrip("/"), bucket
        self._id, self._secret, self.region = key_id, secret, region

    @classmethod
    def from_env(cls):
        env = dict(os.environ)
        if f := env.get("R2_KEY_FILE"):
            with open(f, encoding="utf-8") as fh:
                env.update(l.strip().split("=", 1) for l in fh if "=" in l and not l.startswith("#"))
        names = ("R2_ENDPOINT", "R2_BUCKET", "R2_ACCESS_KEY_ID", "R2_SECRET_ACCESS_KEY")
        if missing := [n for n in names if not env.get(n)]:
            die("not set: " + ", ".join(missing))
        return cls(*(env[n] for n in names))

    def call(self, method, key="", query=None, body=b"", headers=None, bucket=True, tries=5):
        q = "&".join(f"{urllib.parse.quote(k, safe='')}={urllib.parse.quote(str(v), safe='')}" for k, v in sorted((query or {}).items()))
        path = "/" + (self.bucket + "/" if bucket else "") + urllib.parse.quote(key, safe="/-_.~")
        host = urllib.parse.urlsplit(self.endpoint).netloc
        digest = hashlib.sha256(body).hexdigest()
        for attempt in range(tries):
            now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
            h = {"host": host, "x-amz-content-sha256": digest, "x-amz-date": now}
            h.update({k.lower(): v for k, v in (headers or {}).items()})
            signed = ";".join(sorted(h))
            canon = "\n".join([method, path, q, "".join(f"{k}:{h[k]}\n" for k in sorted(h)), signed, digest])
            scope = f"{now[:8]}/{self.region}/s3/aws4_request"
            to_sign = f"AWS4-HMAC-SHA256\n{now}\n{scope}\n{hashlib.sha256(canon.encode()).hexdigest()}"
            k = ("AWS4" + self._secret).encode()
            for part in (now[:8], self.region, "s3", "aws4_request", to_sign):
                k = hmac.new(k, part.encode(), hashlib.sha256).digest()
            h["authorization"] = f"AWS4-HMAC-SHA256 Credential={self._id}/{scope}, SignedHeaders={signed}, Signature={k.hex()}"
            del h["host"]
            req = urllib.request.Request(self.endpoint + path + ("?" + q if q else ""), method=method, headers=h,
                                         data=body if method in ("PUT", "POST") else None)
            err = None
            try:
                with urllib.request.urlopen(req, timeout=300) as r:
                    return r.read(), {k.lower(): v for k, v in r.headers.items()}
            except urllib.error.HTTPError as e:
                m = re.search(rb"<Code>(\w+)</Code>", e.read() or b"")
                err = S3Error(e.code, m.group(1).decode() if m else "")
                if e.code < 500 and e.code != 429:
                    raise err from None
            except (urllib.error.URLError, OSError) as e:
                err = S3Error(0, type(e).__name__)
            if attempt == tries - 1:
                raise err from None
            time.sleep(2 ** attempt)

    def head(self, key):
        try:
            return self.call("HEAD", key)[1]
        except S3Error as e:
            if e.status == 404:
                return None
            raise

    @staticmethod
    def _all(xml, tag):
        return [e for e in ET.fromstring(xml).iter() if e.tag.split("}")[-1] == tag]

    @staticmethod
    def _field(e, tag):
        return next((c.text for c in e if c.tag.split("}")[-1] == tag), None)

    def upload(self, key, path, ctype, cache, sha):
        """Multipart; a broken upload of the same key goes on from the parts that arrived."""
        size, uid, have = os.path.getsize(path), None, {}
        xml, _ = self.call("GET", query={"uploads": "", "prefix": key})
        ids = [self._field(u, "UploadId") for u in self._all(xml, "Upload") if self._field(u, "Key") == key]
        if ids:
            uid = ids[-1]
            marker = None
            while True:
                q = {"uploadId": uid} | ({"part-number-marker": marker} if marker else {})
                xml, _ = self.call("GET", key, q)
                for p in self._all(xml, "Part"):
                    have[int(self._field(p, "PartNumber"))] = self._field(p, "ETag").strip('"')
                nxt = self._all(xml, "NextPartNumberMarker")
                if [t.text for t in self._all(xml, "IsTruncated")] != ["true"] or not nxt:
                    break
                marker = nxt[0].text
            print(f"  going on with an unfinished upload, {len(have)} parts are there")
        else:
            xml, _ = self.call("POST", key, {"uploads": ""},
                               headers={"Content-Type": ctype, "Cache-Control": cache, "x-amz-meta-sha256": sha})
            uid = self._all(xml, "UploadId")[0].text
        tags, sent = [], 0
        with open(path, "rb") as f:
            for n in range(1, (size + PART - 1) // PART + 1):
                b = f.read(PART)
                md5 = hashlib.md5(b).hexdigest()
                if have.get(n) != md5:
                    _, h = self.call("PUT", key, {"partNumber": n, "uploadId": uid}, b)
                    if h.get("etag", "").strip('"') != md5:
                        raise S3Error(0, f"part {n} arrived damaged")
                    sent += 1
                tags.append(md5)
        body = "<CompleteMultipartUpload>" + "".join(
            f"<Part><PartNumber>{i}</PartNumber><ETag>\"{t}\"</ETag></Part>" for i, t in enumerate(tags, 1)) + "</CompleteMultipartUpload>"
        out, _ = self.call("POST", key, {"uploadId": uid}, body.encode())
        if b"<Error>" in out:
            raise S3Error(200, "CompleteMultipartUpload failed")
        print(f"  {key}: {len(tags)} parts, {sent} sent now")


# --- the files --------------------------------------------------------------------------------
def bencode(x):
    if isinstance(x, int):
        return b"i%de" % x
    if isinstance(x, str):
        x = x.encode()
    if isinstance(x, bytes):
        return b"%d:%s" % (len(x), x)
    if isinstance(x, list):
        return b"l" + b"".join(map(bencode, x)) + b"e"
    return b"d" + b"".join(bencode(k) + bencode(x[k]) for k in sorted(x)) + b"e"


def torrent(path, url, when):
    """One file, version 1, with the public address as a web seed (BEP 19)."""
    size = os.path.getsize(path)
    plen, pieces = 4 << 20, []
    with open(path, "rb") as f:
        while b := f.read(plen):
            pieces.append(hashlib.sha1(b).digest())
    return bencode({"announce": TRACKERS[0], "announce-list": [[t] for t in TRACKERS], "creation date": when,
                    "url-list": [url], "info": {"name": os.path.basename(path), "length": size, "piece length": plen,
                                                "pieces": b"".join(pieces)}})


def fetch(url, sink=None):
    """GET through the public address, past the caches; returns bytes or the SHA-256."""
    req = urllib.request.Request(url, headers={"Cache-Control": "no-cache", "User-Agent": "kinolune-publish"})
    with urllib.request.urlopen(req, timeout=120) as r:
        if sink is None:
            return r.read()
        while b := r.read(1 << 22):
            sink.update(b)
        return sink.hexdigest()


def checked_results(files, sha):
    """The run of vm-iso-update.py must be about this very file, complete and clean."""
    seen, bad = set(), []
    for f in files:
        with open(f, encoding="utf-8") as fh:
            rows = json.load(fh)
        if not any(r["check"] == "fact: iso sha256" and r["detail"] == sha for r in rows):
            die(f"{f} is about another ISO")
        seen |= {r["check"] for r in rows}
        bad += [f"{r['check']}: {r['detail'][:120]}" for r in rows if r["ok"] is False]
    if missing := [m for m in MUST if m not in seen]:
        die("not tested: " + "; ".join(missing))
    if bad:
        die("failed checks, not publishing:\n  " + "\n  ".join(bad))


def checked_sources(a):
    """Every source package of the list that came with the ISO is in the folder."""
    with open(a.packages, encoding="utf-8") as f:
        head, *rows = f.read().splitlines()
    if head.split("\t")[:1] != ["source"] or not rows:
        die(f"{a.packages} is not a package list")
    with open(f"{a.sources}/sources.json", encoding="utf-8") as f:
        have = {e["file"]: e for e in json.load(f)["files"]}
    if missing := sorted({r.split("\t")[0] for r in rows} - have.keys()):
        die(f"no sources of {len(missing)} packages: " + ", ".join(missing[:5]))
    if not any(n.startswith("ffmpeg-") and not n.endswith(".src.rpm") for n in have) and a.edition == "server":
        die("no sources of the FFmpeg of the media server")
    for n, e in have.items():
        if "/" in n or "\\" in n or n.startswith(".") or not os.path.exists(f"{a.sources}/{n}") or os.path.getsize(f"{a.sources}/{n}") != e["size"]:
            die(f"{n} is not whole in {a.sources}")
    return sorted(have.values(), key=lambda e: e["file"])


def read_index():
    try:
        return json.loads(fetch(f"{PUBLIC}/os/index.json"))
    except urllib.error.HTTPError as e:
        if e.code == 404:
            return {"schema": 1, "releases": []}
        raise


def prepare(a):
    if not VERSION.fullmatch(a.version) or ".." in a.version:
        die(f"bad version {a.version!r}")
    # The installer and the installed system call themselves what the build put inside
    # (BUG-428: alpha.1 went out with 0.0.0-ci.131 in it). build-iso.sh writes it into the name.
    inside = re.fullmatch(r"kinolune-os-(.+?)(?:_[0-9a-z.]+)?-x86_64\.iso", os.path.basename(a.iso))
    if not inside or inside[1] != a.version:
        die(f"the system in {os.path.basename(a.iso)} is version {inside[1] if inside else 'unknown'}, not {a.version}: "
            "put the version into distro/version.txt and build the ISO again")
    os.makedirs(a.out, exist_ok=True)
    sha = hashes(a.iso)
    checked_results(a.results, sha)
    sources = checked_sources(a)
    name = f"kinolune-os-{a.edition}-{a.version}-x86_64.iso"
    base = f"os/{a.edition}/{a.version}"
    iso, url, now = f"{a.out}/{name}", f"{PUBLIC}/{base}/{name}", int(time.time())
    if not os.path.exists(iso):
        try:
            os.link(a.iso, iso)
        except OSError:
            shutil.copyfile(a.iso, iso)
    with open(iso + ".sha256", "w", newline="\n") as f:
        f.write(f"{sha}  {name}\n")
    with open(iso + ".torrent", "wb") as f:
        f.write(torrent(iso, url, now))
    index = {"schema": 1, "releases": []} if a.first else read_index()
    old = index["releases"]
    if any(r["edition"] == a.edition and r["version"] == a.version and r["sha256"] != sha for r in old):
        die(f"{a.edition} {a.version} is already published with other content: give a new version")
    entry = {"edition": a.edition, "version": a.version, "channel": a.channel, "arch": "x86_64",
             "date": datetime.datetime.fromtimestamp(now, datetime.timezone.utc).strftime("%Y-%m-%d"),
             "file": name, "size": os.path.getsize(iso), "sha256": sha, "url": url,
             "sha256_url": url + ".sha256", "minisig_url": url + ".minisig", "torrent_url": url + ".torrent",
             "sources_url": f"{PUBLIC}/{base}/sources.json"}
    with open(f"{a.out}/sources.json", "w", newline="\n", encoding="utf-8") as f:
        json.dump({"schema": 1, "edition": a.edition, "version": a.version,
                   "files": [{**e, "url": f"{PUBLIC}/os/sources/{urllib.parse.quote(e['file'])}"} for e in sources]}, f, indent=1, ensure_ascii=False)
        f.write("\n")
    rest = [r for r in old if (r["edition"], r["version"]) != (a.edition, a.version)]
    mine = [r for r in rest if r["edition"] == a.edition][:a.keep - 1]
    index["releases"] = [entry] + [r for r in rest if r["edition"] != a.edition or r in mine]
    gone = [r for r in rest if r["edition"] == a.edition and r not in mine]
    with open(f"{a.out}/index.json", "w", newline="\n", encoding="utf-8") as f:
        json.dump(index, f, indent=2, ensure_ascii=False)
        f.write("\n")
    with open(f"{a.out}/plan.json", "w", newline="\n") as f:
        json.dump({"file": name, "prefix": base, "sha256": sha, "sources": os.path.abspath(a.sources),
                   "delete": [f"os/{r['edition']}/{r['version']}/{r['file']}{s}" for r in gone for s in ("", ".sha256", ".minisig", ".torrent")]
                   + [f"os/{r['edition']}/{r['version']}/sources.json" for r in gone if "sources_url" in r]}, f, indent=2)
    print(f"{name}: {entry['size']} bytes, sha256 {sha}; {len(gone)} old versions will go")


def plan(a):
    with open(f"{a.out}/plan.json") as f:
        return json.load(f)


def sign(a):
    p = plan(a)
    for n in (p["file"], "index.json"):
        subprocess.run(["minisign", "-S", "-s", a.secret_key, "-m", f"{a.out}/{n}", "-t", f"file:{n}"], check=True)
    check_signatures(a, p)


def check_signatures(a, p):
    if not os.path.exists(a.public_key):
        die(f"no public key {a.public_key}: the owner makes the key pair first (docs/dev/os-iso-publishing.md)")
    for n in (p["file"], "index.json"):
        if not os.path.exists(f"{a.out}/{n}.minisig"):
            die(f"{n} is not signed")
        if subprocess.run(["minisign", "-V", "-q", "-p", a.public_key, "-m", f"{a.out}/{n}"]).returncode:
            die(f"the signature of {n} is wrong")


def upload(a):
    p = plan(a)
    iso = f"{a.out}/{p['file']}"
    if hashes(iso) != p["sha256"]:
        die("the ISO changed since prepare")
    check_signatures(a, p)
    small = [(f"{p['prefix']}/{p['file']}{s}", iso + s, t) for s, t in
             ((".sha256", "text/plain"), (".minisig", "text/plain"), (".torrent", "application/x-bittorrent"))]
    if a.dry_run:
        print("dry run, would write:", p["prefix"] + "/" + p["file"], *[k for k, _, _ in small], "os/index.json", "os/index.json.minisig")
        with open(f"{a.out}/sources.json", encoding="utf-8") as f:
            files = json.load(f)["files"]
        print(f"and {len(files)} source packages, {sum(e['size'] for e in files) / 1e9:.2f} GB, those not there yet")
        print("would delete:", *(p["delete"] or ["nothing"]))
        return
    s3 = S3.from_env()
    key, forever = f"{p['prefix']}/{p['file']}", "public, max-age=31536000, immutable"
    there = s3.head(key)
    if there and there.get("x-amz-meta-sha256") != p["sha256"]:
        die(f"{key} exists with other content")
    if not there:
        s3.upload(key, iso, "application/x-iso9660-image", forever, p["sha256"])
    for k, path, ctype in small:
        with open(path, "rb") as f:
            s3.call("PUT", k, body=f.read(), headers={"Content-Type": ctype, "Cache-Control": forever})
    put_sources(s3, p, a.out, forever)
    check_public(p, a.out)
    for n, ctype in (("index.json.minisig", "text/plain"), ("index.json", "application/json")):
        with open(f"{a.out}/{n}", "rb") as f:
            s3.call("PUT", f"os/{n}", body=f.read(), headers={"Content-Type": ctype, "Cache-Control": "public, max-age=60"})
    for k in p["delete"]:
        if not re.fullmatch(r"os/(server|desktop)/[^/]+/(kinolune-os-[^/]+|sources\.json)", k) or k.startswith(p["prefix"] + "/"):
            die(f"refusing to delete {k}")
        s3.call("DELETE", k)
        print("  deleted", k)
    print("published:", f"{PUBLIC}/{key}")


def put_sources(s3, p, out, cache):
    """Before the index: a version is never on the site without its sources."""
    with open(f"{out}/sources.json", "rb") as f:
        body = f.read()
    sent = 0
    for e in json.loads(body)["files"]:
        key = f"os/sources/{e['file']}"
        there = s3.head(key)
        if there and there.get("x-amz-meta-sha256") == e["sha256"]:
            continue
        if there:
            die(f"{key} exists with other content")
        if hashes(f"{p['sources']}/{e['file']}") != e["sha256"]:
            die(f"{e['file']} changed since it was collected")
        s3.upload(key, f"{p['sources']}/{e['file']}", "application/octet-stream", cache, e["sha256"])
        sent += 1
    s3.call("PUT", f"{p['prefix']}/sources.json", body=body, headers={"Content-Type": "application/json", "Cache-Control": cache})
    if fetch(f"{PUBLIC}/{p['prefix']}/sources.json") != body:
        die("sources.json differs at the public address")
    print(f"  source packages: {sent} sent now")


def check_public(p, out):
    url = f"{PUBLIC}/{p['prefix']}/{p['file']}"
    if fetch(url, hashlib.sha256()) != p["sha256"]:
        die(f"{url} gives another file: the index is not touched")
    req = urllib.request.Request(url, headers={"Range": "bytes=1048576-1048579", "User-Agent": "kinolune-publish"})
    with urllib.request.urlopen(req, timeout=60) as r, open(f"{out}/{p['file']}", "rb") as f:
        f.seek(1 << 20)
        if r.status != 206 or r.read() != f.read(4):
            die("no ranges at the public address: resuming and the torrent would not work")
    for s in (".sha256", ".minisig", ".torrent"):
        with open(f"{out}/{p['file']}{s}", "rb") as f:
            if fetch(url + s) != f.read():
                die(f"{url}{s} differs")
    print("  downloaded again: the same bytes, ranges work")


def verify(a):
    p = plan(a)
    check_public(p, a.out)
    with open(f"{a.out}/index.json", "rb") as f:
        if fetch(f"{PUBLIC}/os/index.json") != f.read():
            die("the public index is not the one of this release")
    print("ok")


def main(argv=None):
    ap = argparse.ArgumentParser(description="Publish a tested installer ISO to R2")
    sub = ap.add_subparsers(dest="cmd", required=True)
    c = {n: sub.add_parser(n) for n in ("prepare", "sign", "upload", "verify")}
    for p in c.values():
        p.add_argument("--out", required=True)
        p.add_argument("--public-key", default=os.path.join(os.path.dirname(__file__), "../keys/iso.pub"))
    p = c["prepare"]
    p.add_argument("--iso", required=True)
    p.add_argument("--edition", choices=EDITIONS, required=True)
    p.add_argument("--version", required=True)
    p.add_argument("--channel", choices=("alpha", "beta", "stable"), default="alpha")
    p.add_argument("--results", action="append", required=True)
    p.add_argument("--packages", required=True, help="the -packages.tsv of the ISO build")
    p.add_argument("--sources", required=True, help="folder of collect-sources.py")
    p.add_argument("--keep", type=int, default=3)
    p.add_argument("--first", action="store_true", help="there is no index yet")
    c["sign"].add_argument("--secret-key", required=True)
    c["upload"].add_argument("--dry-run", action="store_true")
    a = ap.parse_args(argv)
    if not PUBLIC.startswith(("https://", "http://127.0.0.1:")):
        die("PUBLIC_BASE is not set: the public address of the bucket")
    if a.cmd == "prepare" and a.keep < 1:
        die("--keep must be at least 1")
    {"prepare": prepare, "sign": sign, "upload": upload, "verify": verify}[a.cmd](a)


if __name__ == "__main__":
    main()
