#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Source packages of a Kinolune OS image (BUG-388).

  collect-sources.py --image ghcr.io/denishumen/alpha-os:VERSION --out DIR
  collect-sources.py --list packages.tsv --out DIR        # the list of an image, already saved

Every image carries the list of its packages (/usr/share/kinolune-os/sources/packages.tsv).
This downloads each source package of that list, unchanged and in exactly that version, from
Fedora's build system, which keeps them after the mirrors have moved on, plus the FFmpeg we
build ourselves. All of them, not only those whose licence demands it: that saves deciding.
About 2.8 GB for Server; files that are there already are kept, so the next version costs
little. Ends with an error when anything is missing: then the image is not published.

DIR gets the files and sources.json: file, size, sha256, licences, packages. Standard library
only; ENGINE (docker or podman) for --image.
"""
import argparse, concurrent.futures, hashlib, json, os, pathlib, re, subprocess, sys, time
import urllib.error, urllib.request

KOJI = os.environ.get("KOJI_PACKAGES", "https://kojipkgs.fedoraproject.org/packages")
LIST = "/usr/share/kinolune-os/sources/packages.tsv"
NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._+~^-]*\.src\.rpm")
LEAD = b"\xed\xab\xee\xdb"  # every rpm file starts with it
ROOT = pathlib.Path(__file__).resolve().parents[2]


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while b := f.read(1 << 22):
            h.update(b)
    return h.hexdigest()


def parse(text):
    """packages.tsv -> {source rpm: {"packages": [...], "licences": [...]}}"""
    rows = text.splitlines()
    if not rows or rows[0].split("\t") != ["source", "package", "version", "licence"]:
        sys.exit("not a package list of an image")
    out = {}
    for r in rows[1:]:
        source, package, _, licence = r.split("\t")
        if not NAME.fullmatch(source) or ".." in source:
            sys.exit(f"strange source package name {source!r}")
        e = out.setdefault(source, {"packages": set(), "licences": set()})
        e["packages"].add(package)
        e["licences"].add(licence)
    return out


def koji_url(source):
    name, version, release = source.removesuffix(".src.rpm").rsplit("-", 2)
    return f"{KOJI}/{name}/{version}/{release}/src/{source}"


def download(url, path, tries=4):
    """To a temporary name first: a file under its own name is a whole file."""
    part = path.with_name(path.name + ".part")
    for n in range(tries):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "kinolune-os-sources"})
            with urllib.request.urlopen(req, timeout=120) as r, open(part, "wb") as f:
                size = int(r.headers.get("Content-Length") or -1)
                got = 0
                while b := r.read(1 << 20):
                    f.write(b)
                    got += len(b)
            if size >= 0 and got != size:
                raise OSError(f"{got} of {size} bytes")
            os.replace(part, path)
            return
        except (urllib.error.URLError, OSError) as e:
            if isinstance(e, urllib.error.HTTPError) and e.code == 404 or n == tries - 1:
                part.unlink(missing_ok=True)
                raise
            time.sleep(2 ** n)


def ffmpeg():
    """Version, address and checksum of the FFmpeg of the media server, from its recipe."""
    text = (ROOT / "tools/ffmpeg/versions.sh").read_text(encoding="utf-8")
    v = dict(re.findall(r'^(FFMPEG_[A-Z0-9_]+)="?([^"\n#]*?)"?\s*(?:#.*)?$', text, re.M))
    url = re.sub(r"\$\{?(FFMPEG_[A-Z0-9_]+)\}?", lambda m: v[m[1]], v["FFMPEG_URL"])
    return url, v["FFMPEG_SHA256"]


def main():
    ap = argparse.ArgumentParser(description="Collect the source packages of an OS image")
    g = ap.add_mutually_exclusive_group(required=True)
    g.add_argument("--image")
    g.add_argument("--list")
    ap.add_argument("--out", required=True)
    ap.add_argument("--only", default="", help="regular expression of source package names (for tests)")
    ap.add_argument("--no-ffmpeg", action="store_true", help="Desktop: no media server")
    a = ap.parse_args()
    if a.image:
        text = subprocess.run([os.environ.get("ENGINE", "docker"), "run", "--rm", "--network", "none", "--entrypoint", "cat", a.image, LIST],
                              check=True, capture_output=True, text=True, encoding="utf-8").stdout
    else:
        text = pathlib.Path(a.list).read_text(encoding="utf-8")
    want = {s: e for s, e in parse(text).items() if re.search(a.only, s)}
    out = pathlib.Path(a.out)
    out.mkdir(parents=True, exist_ok=True)

    def one(source):
        p = out / source
        try:
            if not p.exists():
                download(koji_url(source), p)
            with open(p, "rb") as f:
                if f.read(4) != LEAD:
                    raise OSError("not an rpm file")
            return {"file": source, "size": p.stat().st_size, "sha256": sha256(p),
                    "packages": sorted(want[source]["packages"]), "licences": sorted(want[source]["licences"])}
        except (urllib.error.URLError, OSError) as e:
            return f"{source}: {e}"

    with concurrent.futures.ThreadPoolExecutor(4) as pool:
        got = list(pool.map(one, sorted(want)))
    bad = [g for g in got if isinstance(g, str)]
    if not a.no_ffmpeg:
        url, digest = ffmpeg()
        p = out / url.rsplit("/", 1)[1]
        try:
            if not p.exists():
                download(url, p)
            if sha256(p) != digest:
                bad.append(f"{p.name}: another checksum than in tools/ffmpeg/versions.sh")
            else:
                got.append({"file": p.name, "size": p.stat().st_size, "sha256": digest,
                            "packages": ["FFmpeg of the media server"], "licences": ["LGPL-2.1-or-later"]})
        except (urllib.error.URLError, OSError) as e:
            bad.append(f"{p.name}: {e}")
    if bad:
        sys.exit("sources are missing, do not publish this image:\n  " + "\n  ".join(bad))
    with open(out / "sources.json", "w", encoding="utf-8", newline="\n") as f:
        json.dump({"schema": 1, "files": got}, f, indent=1, ensure_ascii=False)
        f.write("\n")
    print(f"{len(got)} files, {sum(g['size'] for g in got) / 1e9:.2f} GB, {out / 'sources.json'}")


if __name__ == "__main__":
    main()
