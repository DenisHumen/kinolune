# SPDX-License-Identifier: MPL-2.0
"""META-004: Jellyfin as a baseline (research 03 §6.3, item 3).

Jellyfin (GPL-2.0) runs only in its own Docker container on a tree of stub
files; nothing of it enters the repository or the product. Three steps:

  stubs    corpus -> tree of tiny media files with the corpus paths, the
           duration and the audio/subtitle languages of each file (ffmpeg),
           plus manifest.json (stub path -> case, corpus path, library);
  scan     drive a running Jellyfin over its HTTP API: first-run wizard,
           one library per (layer, type) with TMDB as the only metadata
           provider (optionally also AniDB), full scan, dump of items;
  convert  items dump + manifest -> recorded predictions, the fixture for
           `pa-eval run --recognizer recorded --predictions`.

Layout. Paths repeat across corpus cases, so cases are spread over layers
`L<n>` where no two cases share a path. A case goes to the `tvshows`
library if any of its works is a show or an anime, else to `movies` (the
library type a user would pick; mixed folders are a real Jellyfin
weakness and are kept). The library root is the first path component
(`Anime/`, `TV/`, `Downloads/`…) — the share a user would add.

Only `convert` is offline. See README.md for the full procedure.
"""

import argparse
import json
import os
import subprocess
import sys
import time
import urllib.parse
import urllib.request

VIDEO_EXT = {"mkv", "avi", "mp4", "m2ts", "vob", "mov", "ts", "m4v", "wmv"}
SUB_EXT = {"srt", "ass"}
# ffmpeg muxer per extension; anything else is created empty (BDMV/VIDEO_TS
# metadata, .nfo, images, .iso): Jellyfin sees the names, not the content.
MUXER = {"mkv": "matroska", "avi": "avi", "mp4": "mp4", "mov": "mov", "m4v": "mp4",
         "m2ts": "mpegts", "ts": "mpegts", "vob": "vob", "wmv": "asf"}


def read_cases(paths):
    for corpus in paths:
        with open(corpus, encoding="utf-8") as f:
            for raw in f:
                if raw.strip():
                    yield json.loads(raw)


def library_type(case):
    kinds = {w.get("kind") for w in case["labels"]["works"]}
    return "tvshows" if kinds & {"show", "anime"} else "movies"


def layout(cases):
    """(case, layer, type) with no two cases of a layer sharing a path."""
    layers = []  # list of sets of "type/path"
    out = []
    for case in cases:
        lib = library_type(case)
        keys = {f"{lib}/{f['path']}" for f in case["input"]["files"]}
        for n, used in enumerate(layers):
            if not (used & keys):
                used |= keys
                break
        else:
            layers.append(set(keys))
            n = len(layers) - 1
        out.append((case, n, lib))
    return out


def ffmpeg_cmd(dest, file, ext, srt):
    """Black video + one silent track per audio language (+ subtitle tracks
    from `srt` in Matroska), the corpus duration, tagged languages."""
    secs = max(1, round((file.get("duration_ms") or 60000) / 1000))
    audio = file.get("audio_langs") or ["und"]
    subs = (file.get("sub_langs") or []) if MUXER[ext] == "matroska" else []
    cmd = ["ffmpeg", "-nostdin", "-loglevel", "error", "-y",
           "-f", "lavfi", "-i", f"color=c=black:s=64x36:r=1:d={secs}"]
    for _ in audio:
        # One second of silence is enough: the container takes the video length.
        cmd += ["-f", "lavfi", "-i", "anullsrc=r=8000:cl=mono:d=1"]
    for _ in subs:
        cmd += ["-i", srt]
    cmd += ["-map", "0:v"]
    cmd += [x for i in range(len(audio)) for x in ("-map", f"{i + 1}:a")]
    cmd += [x for i in range(len(subs)) for x in ("-map", f"{len(audio) + i + 1}:s")]
    for i, lang in enumerate(audio):
        cmd += [f"-metadata:s:a:{i}", f"language={lang}"]
    for i, lang in enumerate(subs):
        cmd += [f"-metadata:s:s:{i}", f"language={lang}"]
    cmd += ["-c:v", "libx264", "-preset", "ultrafast", "-c:a", "aac", "-b:a", "8k"]
    if subs:
        cmd += ["-c:s", "srt"]
    cmd += ["-f", MUXER[ext], dest]
    return cmd


def cmd_stubs(args):
    rows = layout(read_cases(args.corpus))
    manifest = {"files": {}, "libraries": set()}
    jobs = []
    for case, n, lib in rows:
        for file in case["input"]["files"]:
            rel = f"L{n}/{lib}/{file['path']}"
            manifest["files"][rel] = {"case": case["id"], "path": file["path"]}
            manifest["libraries"].add((f"L{n}", lib, file["path"].split("/", 1)[0]))
            dest = os.path.join(args.out, rel)
            ext = file["path"].rsplit(".", 1)[-1].lower() if "." in file["path"] else ""
            jobs.append((dest, file, ext))
    manifest["libraries"] = [
        {"name": f"{layer}-{lib}-{root}", "type": lib, "path": f"{layer}/{lib}/{root}"}
        for layer, lib, root in sorted(manifest["libraries"])
    ]
    os.makedirs(args.out, exist_ok=True)
    with open(os.path.join(args.out, "manifest.json"), "w", encoding="utf-8") as f:
        json.dump(manifest, f, ensure_ascii=False, indent=1, sort_keys=True)
    srt = os.path.join(args.out, "stub.srt")
    with open(srt, "w", encoding="utf-8") as f:
        f.write("1\n00:00:00,000 --> 00:00:01,000\n.\n")
    made = 0
    for dest, file, ext in jobs:
        if args.dry_run or os.path.exists(dest):
            continue
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        if ext in VIDEO_EXT and ext in MUXER:
            subprocess.run(ffmpeg_cmd(dest, file, ext, srt), check=True)
        else:
            open(dest, "wb").close()
        made += 1
    print(f"{len(jobs)} files in {len(manifest['libraries'])} libraries, {made} created",
          file=sys.stderr)


class Api:
    def __init__(self, url, token=None):
        self.url = url.rstrip("/")
        self.token = token

    def call(self, method, path, body=None, query=None):
        url = self.url + path
        if query:
            url += "?" + urllib.parse.urlencode(query, doseq=True)
        auth = 'MediaBrowser Client="kinolune-eval", Device="eval", DeviceId="meta004", Version="1"'
        if self.token:
            auth += f', Token="{self.token}"'
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(url, data=data, method=method, headers={
            "Authorization": auth, "Content-Type": "application/json"})
        with urllib.request.urlopen(req, timeout=120) as r:
            text = r.read()
        return json.loads(text) if text.strip() else None


def cmd_scan(args):
    with open(os.path.join(args.stubs, "manifest.json"), encoding="utf-8") as f:
        manifest = json.load(f)
    # A local throwaway instance: the user exists only inside the container.
    user, password = "eval", os.environ.get("JELLYFIN_EVAL_PASSWORD", "eval-local-only")
    api = Api(args.url)
    if not api.call("GET", "/System/Info/Public").get("StartupWizardCompleted"):
        api.call("POST", "/Startup/Configuration", {
            "UICulture": "en-US", "MetadataCountryCode": "US", "PreferredMetadataLanguage": "en"})
        api.call("GET", "/Startup/User")
        api.call("POST", "/Startup/User", {"Name": user, "Password": password})
        api.call("POST", "/Startup/RemoteAccess", {"EnableRemoteAccess": False})
        api.call("POST", "/Startup/Complete")
    auth = api.call("POST", "/Users/AuthenticateByName", {"Username": user, "Pw": password})
    api.token = auth["AccessToken"]
    fetchers = ["TheMovieDb"] + (["AniDB"] if args.anidb else [])
    existing = {v["Name"] for v in api.call("GET", "/Library/VirtualFolders")}
    for lib in manifest["libraries"]:
        if lib["name"] in existing:
            continue
        item_type = "Series" if lib["type"] == "tvshows" else "Movie"
        options = {"EnableRealtimeMonitor": False, "EnableChapterImageExtraction": False,
                   "PathInfos": [{"Path": f"{args.media_root}/{lib['path']}"}],
                   "TypeOptions": [{"Type": item_type, "MetadataFetchers": fetchers,
                                    "MetadataFetcherOrder": fetchers, "ImageFetchers": []}]}
        api.call("POST", "/Library/VirtualFolders", {"LibraryOptions": options}, {
            "name": lib["name"], "collectionType": lib["type"], "refreshLibrary": "false"})
    api.call("POST", "/Library/Refresh")
    time.sleep(10)
    while any(t.get("State") == "Running" for t in api.call("GET", "/ScheduledTasks")
              if t.get("Key") == "RefreshLibrary"):
        time.sleep(15)
    fields = "Path,ProviderIds,ParentIndexNumber,IndexNumber,IndexNumberEnd,SeriesId"
    items = api.call("GET", "/Items", query={
        "Recursive": "true", "Fields": fields,
        "IncludeItemTypes": "Movie,Episode,Video,Series"})["Items"]
    with open(args.out, "w", encoding="utf-8") as f:
        json.dump({"media_root": args.media_root, "items": items}, f, ensure_ascii=False)
    print(f"{len(items)} items -> {args.out}", file=sys.stderr)


def work_ids(provider_ids, kind):
    p = {k.lower(): v for k, v in (provider_ids or {}).items() if v}
    ids = {}
    if "tmdb" in p:
        ids["tmdb"] = f"{'tv' if kind == 'show' else 'movie'}:{p['tmdb']}"
    if "tvdb" in p:
        ids["tvdb"] = str(p["tvdb"])
    if "imdb" in p:
        ids["imdb"] = p["imdb"]
    if "anidb" in p and str(p["anidb"]).isdigit():
        ids["anidb"] = int(p["anidb"])
    return ids


def predict(item, series):
    """FilePrediction fields for one Jellyfin item (without `path`)."""
    if item.get("Type") == "Movie":
        ids = work_ids(item.get("ProviderIds"), "movie")
        return {"work": {"kind": "movie", "ids": ids}, "confidence": 1.0} if ids else {}
    if item.get("Type") != "Episode":
        return {}
    parent = series.get(item.get("SeriesId"), {})
    ids = work_ids(parent.get("ProviderIds"), "show")
    if not ids:
        return {}
    out = {"work": {"kind": "show", "ids": ids}, "confidence": 1.0}
    season, first = item.get("ParentIndexNumber"), item.get("IndexNumber")
    if first is not None:
        last = item.get("IndexNumberEnd") or first
        eps = []
        for n in range(first, last + 1):
            if "tmdb" in ids and season is not None:
                eps.append({"tmdb": {"season": season, "episode": n}})
            elif "anidb" in ids:
                eps.append({"anidb": {"type": "regular", "number": n}})
        if eps:
            out["episodes"] = eps
    return out


def convert(manifest, dump):
    root = dump["media_root"].rstrip("/") + "/"
    series = {i["Id"]: i for i in dump["items"] if i.get("Type") == "Series"}
    by_rel = {}
    for item in dump["items"]:
        path = item.get("Path") or ""
        if path.startswith(root):
            by_rel[path[len(root):]] = item
    cases = {}
    for rel, where in sorted(manifest["files"].items()):
        pred = {"path": where["path"]}
        item = by_rel.get(rel)
        if item:
            pred.update(predict(item, series))
        cases.setdefault(where["case"], []).append(pred)
    return cases


def cmd_convert(args):
    with open(args.manifest, encoding="utf-8") as f:
        manifest = json.load(f)
    with open(args.items, encoding="utf-8") as f:
        dump = json.load(f)
    cases = convert(manifest, dump)
    # Restore corpus order of files inside each case.
    order = {}
    for case in read_cases(args.corpus):
        order[case["id"]] = [f["path"] for f in case["input"]["files"]]
    with open(args.out, "w", encoding="utf-8") as f:
        for case_id, paths in order.items():
            preds = {p["path"]: p for p in cases.get(case_id, [])}
            files = [preds.get(p, {"path": p}) for p in paths]
            f.write(json.dumps({"case": case_id, "files": files},
                               ensure_ascii=False, sort_keys=True) + "\n")


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("stubs")
    s.add_argument("--out", required=True)
    s.add_argument("--dry-run", action="store_true")
    s.add_argument("corpus", nargs="+")
    s.set_defaults(fn=cmd_stubs)
    s = sub.add_parser("scan")
    s.add_argument("--url", default="http://127.0.0.1:8096")
    s.add_argument("--stubs", required=True, help="host stub dir with manifest.json")
    s.add_argument("--media-root", default="/media", help="the stub dir inside the container")
    s.add_argument("--anidb", action="store_true", help="also the AniDB plugin")
    s.add_argument("--out", required=True)
    s.set_defaults(fn=cmd_scan)
    s = sub.add_parser("convert")
    s.add_argument("--manifest", required=True)
    s.add_argument("--items", required=True)
    s.add_argument("--out", required=True)
    s.add_argument("corpus", nargs="+")
    s.set_defaults(fn=cmd_convert)
    args = ap.parse_args(argv)
    args.fn(args)


if __name__ == "__main__":
    main()
