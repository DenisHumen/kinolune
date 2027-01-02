# SPDX-License-Identifier: MPL-2.0
"""DOC-010: Kinolune against Jellyfin on the same made-up files, one command.

    python tools/recognition-eval/external/baselines/versus.py

What it does: makes a tree of tiny video files with the names of corpus v0
(inside a Docker volume, with the ffmpeg of the Jellyfin image), starts the
official Jellyfin image, sets it up over its HTTP API the way its own page
does, waits for the scan, reads what it decided, runs Kinolune's recognition
on the same names and writes docs/qa/recognition-versus.{md,json}. Containers
and the volume are removed afterwards, also after a failure.

Needs Python 3.9+, Docker with access to the network and cargo (or PA_EVAL).
No key is needed: Jellyfin has its own for TMDB. With TMDB_API_KEY in the
environment Kinolune asks the real TMDB too; its answers stay in the
git-ignored .tmdb-tapes/. Without a key it searches the synthetic TMDB of the
corpus, and the report says so.

    --runs ru,en,ru+mixed,ru+anidb
                            languages of Jellyfin's metadata; `+mixed`: folders
                            that hold films and series are libraries of mixed
                            content, not of series; `+anidb`: the official AniDB
                            plugin too. The first run is the main one
    --limit N               N cases instead of all: the smallest SHA-256 of the id
    --offline               no Docker: score the recorded answers again
    --extra "Plex=F.jsonl"  a system measured by hand, in the recorded format
                            (with --offline --limit N if only a part was)

Answers are recorded in baselines/versus/ (corpus paths, ids and episode
numbers only), so the report can be rebuilt without Docker.
"""

import argparse
import datetime
import hashlib
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import jellyfin  # noqa: E402
import versus_report  # noqa: E402

EVAL = os.path.normpath(os.path.join(HERE, "..", ".."))
ROOT = os.path.normpath(os.path.join(EVAL, "..", ".."))
V0 = os.path.join(EVAL, "baselines", "v0")
RECORDS = os.path.join(EVAL, "baselines", "versus")
CACHE = os.path.join(EVAL, "external", ".cache")
SPLITS = ("train", "dev", "test")

IMAGE = "jellyfin/jellyfin:12.4"
SERVER = "kinolune-versus-jellyfin"
STUBS = "kinolune-versus-stubs"
VOLUME = "kinolune-versus-media"
FFMPEG = "/usr/lib/jellyfin-ffmpeg/ffmpeg"
# Kinolune on the real TMDB (META-028, corpus/gen/real-tmdb.sh): the committed
# reports of the last recording. Films and series, auto threshold 0.92.
REAL = {"date": "2026-12-24", "reports": {"test": "tmdb-real-test-t092.md",
                                          "train+dev": "tmdb-real-t092.md"}}
# Below this share of anime series with an AniDB id the plugin was blocked by
# AniDB (it says nothing about it), and the run is not a measurement.
ANIDB_MIN_SHARE = 0.5
# More failed requests than this, and Jellyfin decided without the answers of
# its providers: its errors would be those of the network.
MAX_FAILED = 50


def log(text):
    print(f"[{time.strftime('%H:%M:%S')}] {text}", file=sys.stderr, flush=True)


# --- corpus -----------------------------------------------------------------

def choose(cases, limit):
    """The whole corpus, or `limit` cases by a rule nobody can tune."""
    if not limit or limit >= len(cases):
        return cases
    order = sorted(cases, key=lambda c: hashlib.sha256(c["id"].encode()).hexdigest())
    keep = {c["id"] for c in order[:limit]}
    return [c for c in cases if c["id"] in keep]


def load_corpus(limit, work):
    """Chosen cases, {case: split}, the corpus file of those cases, its
    SHA-256 and that of the whole corpus."""
    cases, split_of = [], {}
    for split in SPLITS:
        for case in jellyfin.read_cases([os.path.join(EVAL, "corpus", "v0", f"{split}.jsonl")]):
            cases.append(case)
            split_of[case["id"]] = split
    path, digests = os.path.join(work, "corpus.jsonl"), []
    for part in (cases, choose(cases, limit)):
        text = "".join(json.dumps(case, ensure_ascii=False) + "\n" for case in part).encode()
        digests.insert(0, hashlib.sha256(text).hexdigest())
    with open(path, "wb") as f:
        f.write(text)
    return part, split_of, path, digests


def folder_kind(case):
    """movies, tvshows or, when the case has both, mixed."""
    films = {jellyfin.is_film(w) for w in case["labels"]["works"]}
    return "mixed" if len(films) == 2 else jellyfin.library_type(case)


# --- Jellyfin ---------------------------------------------------------------

def docker(*args, check=True, **kw):
    r = subprocess.run(["docker", *args], capture_output=True, encoding="utf-8",
                       errors="replace", **kw)
    if check and r.returncode:
        raise SystemExit(f"docker {' '.join(args[:3])}: {r.stderr.strip()}")
    return r.stdout.strip()


def stub_scripts(jobs, workers):
    """Shell scripts that make the files in /media: one per worker. Files of
    the same kind, length and languages are made once and copied."""
    groups = {}
    for rel, file, ext in jobs:
        key = ""
        if ext in jellyfin.VIDEO_EXT and ext in jellyfin.MUXER:
            key = json.dumps([ext, round((file.get("duration_ms") or 60000) / 1000),
                              file.get("audio_langs"), file.get("sub_langs")])
        groups.setdefault(key, []).append((rel, file, ext))
    dirs = sorted({os.path.dirname(rel) for rel, _, _ in jobs})
    first = ["set -e", "printf '1\\n00:00:00,000 --> 00:00:01,000\\n.\\n' > /tmp/stub.srt"]
    first += [f"mkdir -p {shlex.quote('/media/' + d)}" for d in dirs]
    first += [f": > {shlex.quote('/media/' + rel)}" for rel, _, _ in groups.pop("", [])]
    lanes = [["set -e"] for _ in range(workers)]
    for n, (_, files) in enumerate(sorted(groups.items())):
        rel, file, ext = files[0]
        dest = "/media/" + rel
        cmd = jellyfin.ffmpeg_cmd(dest, file, ext, "/tmp/stub.srt")
        lane = lanes[n % workers]
        lane.append(shlex.join([FFMPEG, *cmd[1:]]))
        lane += [shlex.join(["cp", dest, "/media/" + other]) for other, _, _ in files[1:]]
    run = ["set -e", "bash /work/first.sh", "pids="]
    run += [f"bash /work/lane{n}.sh & pids=\"$pids $!\"" for n in range(workers)]
    run += ["for p in $pids; do wait \"$p\"; done"]
    scripts = {"first.sh": first, "run.sh": run}
    scripts.update({f"lane{n}.sh": lane for n, lane in enumerate(lanes)})
    return {name: "\n".join(lines) + "\n" for name, lines in scripts.items()}


def make_stubs(jobs, work, workers):
    folder = os.path.join(work, "stubs")
    os.makedirs(folder, exist_ok=True)
    for name, text in stub_scripts(jobs, workers).items():
        with open(os.path.join(folder, name), "w", encoding="utf-8", newline="\n") as f:
            f.write(text)
    docker("volume", "create", VOLUME)
    docker("create", "--name", STUBS, "--cpus", str(workers), "-v", f"{VOLUME}:/media",
           "--entrypoint", "bash", IMAGE, "/work/run.sh")
    docker("cp", folder, f"{STUBS}:/work")
    docker("start", "-a", STUBS)
    docker("rm", "-f", "-v", STUBS)


def clean_up(volume=True):
    docker("rm", "-f", "-v", SERVER, STUBS, check=False)
    if volume:
        docker("volume", "rm", "-f", VOLUME, check=False)


def wait_ready(seconds=180):
    """The API of the started server; its port changes with every start."""
    end = time.time() + seconds
    while time.time() < end:
        port = docker("port", SERVER, "8096/tcp", check=False).splitlines()
        if port:
            api = jellyfin.Api(f"http://{port[0]}")
            try:
                api.call("GET", "/System/Info/Public")
                api.call("GET", "/Branding/Configuration")
                return api
            except (OSError, ValueError):
                pass
        time.sleep(2)
    raise SystemExit("Jellyfin did not start; see: docker logs " + SERVER)


def sign_in(api, language):
    """The first-run wizard, then a session. The user lives in the container."""
    who = {"Name": "eval", "Password": hashlib.sha256(os.urandom(16)).hexdigest()}
    region = {"ru": "RU", "en": "US"}.get(language, language.upper())
    api.call("POST", "/Startup/Configuration", {
        "UICulture": "en-US", "MetadataCountryCode": region,
        "PreferredMetadataLanguage": language})
    api.call("GET", "/Startup/User")
    api.call("POST", "/Startup/User", who)
    api.call("POST", "/Startup/RemoteAccess", {"EnableRemoteAccess": False})
    api.call("POST", "/Startup/Complete")
    auth = api.call("POST", "/Users/AuthenticateByName",
                    {"Username": who["Name"], "Pw": who["Password"]})
    api.token = auth["AccessToken"]
    return auth["User"]["Id"], region


def library_options(available, language, region, path, first=None):
    """What the "Add library" page sends when nothing is changed there, but
    without pictures: they do not take part in recognition."""
    types = []
    for t in available["TypeOptions"]:
        on = [f["Name"] for f in t["MetadataFetchers"] if f["DefaultEnabled"]]
        order = [f["Name"] for f in t["MetadataFetchers"]]
        if first and first in order:
            on = [first] + [n for n in on if n != first]
            order = [first] + [n for n in order if n != first]
        types.append({"Type": t["Type"], "MetadataFetchers": on, "MetadataFetcherOrder": order,
                      "ImageFetchers": [],
                      "ImageFetcherOrder": [f["Name"] for f in t["ImageFetchers"]]})
    return {"EnableRealtimeMonitor": False, "PreferredMetadataLanguage": language,
            "MetadataCountryCode": region, "PathInfos": [{"Path": path}], "TypeOptions": types}


def is_anime(lib):
    root = lib["path"].rsplit("/", 1)[-1].casefold()
    return "anime" in root or "аниме" in root


def add_libraries(api, manifest, language, region, extras):
    fetchers = {}
    for kind in ("movies", "tvshows", "mixed"):
        fetchers[kind] = api.call("GET", "/Libraries/AvailableOptions", query={
            "libraryContentType": kind, "isNewLibrary": "true"})
    used = {}
    for lib in manifest["libraries"]:
        kind = lib["type"]
        if kind == "mixed" and "mixed" not in extras:
            kind = "tvshows"
        first = "AniDB" if "anidb" in extras and is_anime(lib) else None
        options = library_options(fetchers[kind], language, region,
                                  f"/media/{lib['path']}", first)
        api.call("POST", "/Library/VirtualFolders", {"LibraryOptions": options}, {
            "name": lib["name"], "collectionType": kind, "refreshLibrary": "false"})
        for t in options["TypeOptions"]:
            key = f"{kind}{' (anime)' if first else ''}: {t['Type']}"
            used[key] = t["MetadataFetchers"]
    return used


def wait_scan(api, minutes):
    """Runs the library scan and waits until the server reports it done."""
    def task():
        return next(t for t in api.call("GET", "/ScheduledTasks") if t["Key"] == "RefreshLibrary")

    before = (task().get("LastExecutionResult") or {}).get("EndTimeUtc")
    api.call("POST", "/Library/Refresh")
    end, said = time.time() + minutes * 60, 0
    while time.time() < end:
        time.sleep(5)
        now = task()
        result = now.get("LastExecutionResult") or {}
        if now["State"] == "Idle" and result.get("EndTimeUtc") != before:
            if result.get("Status") != "Completed":
                raise SystemExit(f"Jellyfin's scan ended as {result.get('Status')}")
            return
        if time.time() - said > 60:
            said = time.time()
            log(f"  scan {now.get('CurrentProgressPercentage') or 0:.0f} %")
    raise SystemExit(f"Jellyfin's scan took more than {minutes} minutes; use --limit")


def install_anidb(api):
    """The plugin from Jellyfin's own catalog; it works after a restart."""
    api.call("POST", "/Packages/Installed/AniDB")
    for _ in range(60):
        time.sleep(2)
        if any(p["Name"] == "AniDB" for p in api.call("GET", "/Plugins")):
            break
        if docker("exec", SERVER, "sh", "-c", "ls -d /config/plugins/AniDB*", check=False):
            break
    else:
        raise SystemExit("the AniDB plugin was not installed")
    token = api.token
    docker("restart", SERVER)
    api = wait_ready()
    api.token = token
    plugin = next((p for p in api.call("GET", "/Plugins") if p["Name"] == "AniDB"), None)
    if not plugin or plugin.get("Status") != "Active":
        raise SystemExit(f"the AniDB plugin does not run: {plugin}")
    return api, plugin["Version"]


def provider_errors(logs):
    """Failed requests to the providers: lost answers would be unfair to it."""
    words = re.compile(r"TooManyRequests|HttpRequestException|TaskCanceledException|"
                       r"RequestLimitExceeded|Banned", re.I)
    return sum(bool(words.search(line)) for line in logs.splitlines())


def is_measurement(info):
    named, series = info.get("anidb_series", (1, 1))
    return (info["provider_errors"] <= MAX_FAILED and series > 0
            and named / series >= ANIDB_MIN_SHARE)


def measure_jellyfin(run, manifest, corpus, records, minutes):
    language, *extras = run.split("+")
    plugin = "anidb" in extras
    log(f"Jellyfin, {run}: starting")
    docker("rm", "-f", "-v", SERVER, check=False)
    docker("run", "-d", "--name", SERVER, "--memory", "4g", "--cpus", "4",
           "-p", "127.0.0.1::8096", "-v", f"{VOLUME}:/media:ro", IMAGE)
    api = wait_ready()
    for attempt in range(30):  # the wizard answers a little later than the rest
        try:
            api.call("GET", "/Startup/Configuration")
            break
        except urllib.error.HTTPError:
            time.sleep(2)
    user, region = sign_in(api, language)
    info = {"run": run, "image": IMAGE, "language": f"{language}-{region}",
            "version": api.call("GET", "/System/Info/Public")["Version"],
            "digest": docker("image", "inspect", IMAGE, "--format",
                             "{{index .RepoDigests 0}}").partition("@")[2],
            "date": datetime.date.today().isoformat()}
    if plugin:
        api, info["anidb_plugin"] = install_anidb(api)
    info["fetchers"] = add_libraries(api, manifest, language, region, extras)
    started = time.time()
    wait_scan(api, minutes)
    info["scan_minutes"] = round((time.time() - started) / 60, 1)
    items = jellyfin.dump_items(api, user)
    logs = subprocess.run(["docker", "logs", SERVER], stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, encoding="utf-8", errors="replace").stdout
    info["provider_errors"] = provider_errors(logs)
    info["libraries"] = len(manifest["libraries"])
    if plugin:
        # Path is /media/L0/tvshows/Anime/...: the libraries the plugin serves.
        series = [i for i in items if i["Type"] == "Series" and
                  is_anime({"path": "/".join(i.get("Path", "").split("/")[:5])})]
        named = sum(any(k.casefold() == "anidb" for k in i.get("ProviderIds") or {})
                    for i in series)
        info["anidb_series"] = [named, len(series)]
    docker("rm", "-f", "-v", SERVER)
    dump = {"media_root": "/media", "items": items}
    os.makedirs(records, exist_ok=True)
    jellyfin.write_predictions(record_path(records, run), [corpus], manifest, dump)
    log(f"Jellyfin, {run}: {len(items)} items in {info['scan_minutes']} min, "
        f"{info['provider_errors']} failed requests")
    return info


def record_path(records, run):
    return os.path.join(records, f"jellyfin-{run.replace('+', '-')}.predictions.jsonl")


# --- Kinolune ---------------------------------------------------------------

def cargo(*args):
    subprocess.run(["cargo", *args, "--manifest-path", os.path.join(ROOT, "Cargo.toml")],
                   check=True)


def target_binary(name):
    target = os.environ.get("CARGO_TARGET_DIR") or os.path.join(ROOT, "target")
    return os.path.join(target, "release", name + (".exe" if os.name == "nt" else ""))


def pa_eval():
    if os.environ.get("PA_EVAL"):
        return os.environ["PA_EVAL"]
    log("building pa-eval")
    cargo("build", "--quiet", "--release", "--locked", "-p", "pa-eval")
    return target_binary("pa-eval")


def anime_bundle():
    """The anime database the app ships: AOD_BUNDLE, the one built already, or
    the pinned release (the same steps as tools/anime-mappings/build.sh, which
    needs a shell Windows does not have)."""
    if os.environ.get("AOD_BUNDLE"):
        return os.environ["AOD_BUNDLE"]
    with open(os.path.join(ROOT, "tools", "anime-mappings", "upstream.env"), encoding="utf-8") as f:
        pin = dict(re.findall(r'^(AOD_\w+)="?([^"\n]+)"?$', f.read(), re.M))
    tag = pin["AOD_TAG"]
    for done in (os.path.join(ROOT, "tools", "anime-mappings", "dist", "anime-offline-ids.jsonl"),
                 os.path.join(CACHE, f"anime-offline-ids-{tag}.jsonl")):
        if os.path.exists(done):
            return done
    log(f"anime-offline-database {tag}")
    with urllib.request.urlopen(pin["AOD_URL"].replace("${AOD_TAG}", tag), timeout=300) as r:
        data = r.read()
    if hashlib.sha256(data).hexdigest() != pin["AOD_SHA256"]:
        raise SystemExit("anime-offline-database: wrong SHA-256")
    os.makedirs(CACHE, exist_ok=True)
    source = os.path.join(CACHE, "anime-offline-database.jsonl")
    with open(source, "wb") as f:
        f.write(data)
    cargo("build", "--quiet", "--release", "--locked", "-p", "pa-anime-mappings",
          "--bin", "anime-mappings-build")
    subprocess.run([target_binary("anime-mappings-build"), source, done, tag], check=True)
    os.remove(source)
    return done


def score(binary, corpus, work, name, *args):
    """One `pa-eval run`; the outcome of every file."""
    out = os.path.join(work, "report.json")
    subprocess.run([binary, "run", *args, "--json", out, "--md", os.path.join(work, "report.md"),
                    "--anime-lists", os.path.join(V0, "anime-lists-synthetic.xml"), corpus],
                   check=True, stderr=subprocess.DEVNULL)
    with open(out, encoding="utf-8") as f:
        items = json.load(f)["items"]
    log(f"{name}: {len(items)} files scored")
    return items


def measure_kinolune(binary, corpus, work, corpus_hash):
    """The library matcher of the app at its auto threshold."""
    threshold = "0.92"
    tape = os.path.join(EVAL, ".tmdb-tapes", f"versus-{corpus_hash[:12]}.tape.jsonl")
    if os.path.exists(tape):
        source, tmdb = ["--tape", tape], "real"
    elif os.environ.get("TMDB_API_KEY"):
        os.makedirs(os.path.dirname(tape), exist_ok=True)
        source, tmdb = ["--record-tmdb", tape], "real"
    else:
        source, tmdb = [], "synthetic"
        for name in ("title-catalog.jsonl", "tmdb-anime-catalog.jsonl"):
            source += ["--synthetic-tmdb", os.path.join(V0, name)]
    items = score(binary, corpus, work, "Kinolune", "--recognizer", "tmdb", *source,
                  "--anime", anime_bundle(), "--threshold", threshold)
    commit = subprocess.run(["git", "-C", ROOT, "log", "-1", "--format=%h"],
                            capture_output=True, encoding="utf-8").stdout.strip()
    return items, {"commit": commit, "tmdb": tmdb, "language": "ru-RU",
                   "threshold": float(threshold), "date": datetime.date.today().isoformat()}


# --- all together -----------------------------------------------------------

def read_runs(records):
    path = os.path.join(records, "runs.json")
    if not os.path.exists(path):
        return {}
    with open(path, encoding="utf-8") as f:
        return {r["run"]: r for r in json.load(f)}


def write_json(path, value):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        json.dump(value, f, ensure_ascii=False, indent=1, sort_keys=True)
        f.write("\n")


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--runs", default="ru")
    ap.add_argument("--limit", type=int, default=0)
    ap.add_argument("--offline", action="store_true")
    ap.add_argument("--extra", action="append", default=[], metavar="NAME=FILE")
    ap.add_argument("--workers", type=int, default=4, help="ffmpeg processes at once")
    ap.add_argument("--scan-minutes", type=int, default=40)
    ap.add_argument("--out", default=os.path.join(ROOT, "docs", "qa", "recognition-versus"),
                    help="the report without its extension")
    args = ap.parse_args(argv)
    runs = [r.strip() for r in args.runs.split(",") if r.strip()]
    for run in runs:
        if not re.fullmatch(r"[a-z]{2}(\+mixed)?(\+anidb)?", run):
            ap.error(f"--runs: {run}")
    if not args.offline and not shutil.which("docker"):
        ap.error("Docker is needed (or --offline)")

    with tempfile.TemporaryDirectory(prefix="kinolune-versus-") as work:
        cases, split_of, corpus, digests = load_corpus(args.limit, work)
        corpus_hash = digests[0]
        # A scan of a part must not replace the committed one of everything;
        # the committed one holds every part.
        records = RECORDS
        if args.limit and not args.offline:
            records = os.path.join(CACHE, f"versus-{args.limit}")
        known = read_runs(records)
        if not args.offline:
            manifest, jobs = jellyfin.plan_stubs(cases, folder_kind)
            clean_up()
            try:
                docker("pull", "-q", IMAGE)
                log(f"{len(jobs)} files in {len(manifest['libraries'])} libraries")
                make_stubs(jobs, work, args.workers)
                for run in runs:
                    known[run] = measure_jellyfin(
                        run, manifest, corpus, records, args.scan_minutes)
                    known[run]["corpus_sha256"] = corpus_hash
                    write_json(os.path.join(records, "runs.json"),
                               [known[r] for r in sorted(known)])
            finally:
                clean_up()
        # Every recording of this very corpus goes into the report.
        for info in known.values():
            info["valid"] = is_measurement(info)
        if not known.get(runs[0], {}).get("valid", True):
            raise SystemExit(f"{runs[0]} is not a measurement: put another run first")
        names = runs + sorted(r for r in known if r not in runs)
        binary = pa_eval()
        kinolune, about = measure_kinolune(binary, corpus, work, corpus_hash)
        others = []
        for run in names:
            info = known.get(run)
            if not info or info["corpus_sha256"] not in digests:
                if run in runs:
                    raise SystemExit(f"no recording of {run} for this corpus: run without --offline")
                continue
            items = score(binary, corpus, work, f"Jellyfin, {run}", "--recognizer", "recorded",
                          "--predictions", record_path(records, run), "--threshold", "0.5")
            others.append((info, items))
        extra = {}
        for spec in args.extra:
            name, _, path = spec.partition("=")
            extra[name] = score(binary, corpus, work, name, "--recognizer", "recorded",
                                "--predictions", path, "--threshold", "0.5")
        with open(os.path.join(EVAL, "schema", "taxonomy.v1.json"), encoding="utf-8") as f:
            taxonomy = json.load(f)
        real = {"date": REAL["date"], "groups": {
            split: versus_report.read_real(os.path.join(V0, name))
            for split, name in REAL["reports"].items()}}
        report = versus_report.build(
            cases=cases, split_of=split_of, taxonomy=taxonomy, kinolune=(about, kinolune),
            jellyfin=others, extra=extra, real=None if args.limit else real,
            corpus={"sha256": corpus_hash, "limit": args.limit})
        write_json(args.out + ".json", report)
        with open(args.out + ".md", "w", encoding="utf-8", newline="\n") as f:
            f.write(versus_report.markdown(report))
    log(f"report: {args.out}.md")


if __name__ == "__main__":
    main()
