#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""pa-corpus-dump: file names of a video library, for the recognition corpus.

    python3 pa_corpus_dump.py LIBRARY_DIR OUT.jsonl [--mask WORD]... [--keep WORD]...

Writes one JSON line per movie or series folder: relative paths, sizes and,
when ffprobe is installed, durations, resolution, track languages and a few
container tags, plus the OpenSubtitles hash. No contents, no other files, and
nothing is sent anywhere: read OUT.jsonl before you share it.

The account name, the computer name, the names in the account's full name,
e-mail addresses and phone numbers are replaced. Add your own with --mask;
--keep leaves a word alone (a user called Max would otherwise lose Mad Max).

Python 3.9+, standard library only.
"""

import argparse
import collections
import concurrent.futures
import getpass
import hashlib
import json
import os
import re
import shutil
import socket
import struct
import subprocess
import sys

VIDEO = set("mkv mp4 m4v avi mov wmv mpg mpeg ts m2ts mts vob ifo webm flv ogm rmvb iso divx 3gp".split())
SIDECAR = set("srt ass ssa sub idx sup vtt nfo jpg jpeg png webp".split())
# Folders that belong to the movie or series above them.
INNER = re.compile(
    r"^(season|сезон|staffel|series|s|disc|disk|cd|dvd|part|vol(ume)?)[ ._-]*\d{1,4}\b.*$"
    r"|^\d{1,2}[ ._-]*(season|сезон|й сезон)\b.*$"
    r"|^(specials?|extras?|bonus(es)?|featurettes?|trailers?|samples?|subs?|subtitles?|субтитры|"
    r"sounds?|audio|rus sounds?|rus subs?|fonts?|scans?|sps?|ovas?|ncop|nced|menus?|behind the scenes|"
    r"deleted scenes|interviews?|scenes|shorts|other|bdmv|stream|playlist|clipinf|backup|certificate|"
    r"video_ts|audio_ts|metadata|artwork|\.actors|extrafanart)$",
    re.IGNORECASE,
)
SKIP_DIRS = {"$recycle.bin", "system volume information", "@eadir", "lost+found", "dcim", "node_modules"}
# Account and folder names that say nothing about a person.
GENERIC = set(
    "root user users home admin administrator guest ubuntu debian pi nas server media video videos "
    "movie movies film films kino anime tv shows series plex jellyfin kodi emby localhost local pc "
    "desktop laptop linux windows mac macbook the and".split()
)
TAGS = {"title", "show", "season_number", "episode_sort", "episode_id", "season", "episode",
        "imdb", "tmdb", "tvdb", "tvsh", "tves", "tvsn"}
# ISO 639-1 and 639-2/T codes to the bibliographic code of the corpus.
LANGS = {
    "en": "eng", "ru": "rus", "uk": "ukr", "ja": "jpn", "de": "ger", "deu": "ger", "fr": "fre",
    "fra": "fre", "es": "spa", "it": "ita", "pt": "por", "pl": "pol", "zh": "chi", "zho": "chi",
    "ko": "kor", "cs": "cze", "ces": "cze", "nl": "dut", "nld": "dut", "sv": "swe", "tr": "tur",
    "ro": "rum", "ron": "rum", "sk": "slo", "slk": "slo", "el": "gre", "ell": "gre", "hu": "hun",
    "fi": "fin", "da": "dan", "no": "nor", "ar": "ara", "he": "heb", "hi": "hin", "bg": "bul",
    "be": "bel", "kk": "kaz", "ka": "geo", "kat": "geo", "fas": "per", "isl": "ice", "sqi": "alb",
    "hye": "arm", "eus": "baq", "mkd": "mac", "msa": "may", "mya": "bur", "cym": "wel",
}
EMAIL = re.compile(r"[\w.+-]+@[\w-]+(\.[\w-]+)+")
PHONE = re.compile(r"\+\d[\d ()-]{8,16}\d")
MAX_CASE_FILES = 60


def ext(name):
    return name.rsplit(".", 1)[-1].lower() if "." in name else ""


def personal_words():
    """Names of the person and the computer, as this machine knows them."""
    words = {os.path.basename(os.path.expanduser("~"))}
    try:
        words.add(getpass.getuser())
    except (OSError, KeyError, ImportError):
        pass
    words.add(socket.gethostname().split(".")[0])
    try:
        import pwd

        words.update(re.split(r"[\s,]+", pwd.getpwuid(os.getuid()).pw_gecos))
    except (ImportError, KeyError, AttributeError):
        pass  # Windows, or no such entry
    return {w for w in words if len(w) > 1 and w.lower() not in GENERIC}


class Masker:
    """Replaces personal words and counts what it replaced."""

    def __init__(self, words):
        self.hits = collections.Counter()
        words = sorted((w for w in words if w), key=lambda w: (-len(w), w))
        self.pattern = (
            re.compile(r"(?<![^\W_])(" + "|".join(map(re.escape, words)) + r")(?![^\W_])", re.IGNORECASE)
            if words else None
        )

    def _sub(self, pattern, new, text):
        def put(match):
            self.hits[match.group(0)] += 1
            return new

        return pattern.sub(put, text)

    def __call__(self, text):
        text = self._sub(EMAIL, "mail", text)
        text = self._sub(PHONE, "phone", text)
        if self.pattern:
            text = self._sub(self.pattern, "user", text)
        return text.replace("@", "_").replace("\\", "_")


def oshash(path, size):
    """The OpenSubtitles hash, as pa-catalog computes it."""
    chunk = min(size, 65536)
    value = size
    with open(path, "rb") as f:
        for offset in (0, size - chunk):
            f.seek(offset)
            data = f.read(chunk)
            if len(data) != chunk:
                raise OSError("file changed while reading")
            data += b"\0" * (-len(data) % 8)
            value += sum(struct.unpack(f"<{len(data) // 8}Q", data))
    return f"{value & 0xFFFFFFFFFFFFFFFF:016x}"


def lang(stream):
    code = str((stream.get("tags") or {}).get("language", "")).lower()
    code = LANGS.get(code, code)
    return code if re.fullmatch(r"[a-z]{3}", code) else "und"


def hdr(stream):
    for side in stream.get("side_data_list") or []:
        if "DOVI" in str(side.get("side_data_type", "")):
            return "dolby_vision"
    return {"smpte2084": "hdr10", "arib-std-b67": "hlg"}.get(stream.get("color_transfer"), "sdr")


def from_probe(data, mask):
    """The corpus fields of one ffprobe answer."""
    out = {}
    fmt = data.get("format") or {}
    streams = data.get("streams") or []
    try:
        out["duration_ms"] = int(float(fmt["duration"]) * 1000)
    except (KeyError, ValueError):
        pass
    if fmt.get("format_name"):
        out["container"] = fmt["format_name"].split(",")[0]
    pictures = [s for s in streams if s.get("codec_type") == "video"
                and not (s.get("disposition") or {}).get("attached_pic")]
    if pictures:
        s = pictures[0]
        video = {k: s[k] for k in ("width", "height") if isinstance(s.get(k), int) and s[k] > 0}
        if s.get("codec_name"):
            video["codec"] = s["codec_name"]
        video["hdr"] = hdr(s)
        out["video"] = video
    out["audio_langs"] = [lang(s) for s in streams if s.get("codec_type") == "audio"]
    out["sub_langs"] = [lang(s) for s in streams if s.get("codec_type") == "subtitle"]
    tags = {k: mask(str(v)) for k, v in (fmt.get("tags") or {}).items() if k.lower() in TAGS}
    if tags:
        out["embedded_tags"] = tags
    return out


def probe(ffprobe, path, mask):
    try:
        run = subprocess.run(
            [ffprobe, "-v", "error", "-of", "json", "-show_format", "-show_streams", "file:" + path],
            capture_output=True, timeout=60, check=True, stdin=subprocess.DEVNULL,
        )
        return from_probe(json.loads(run.stdout), mask)
    except (OSError, ValueError, subprocess.SubprocessError):
        return {}


def walk(root):
    """Video files and their sidecars, as sorted paths relative to `root`."""
    found = []
    for folder, dirs, files in os.walk(root):
        dirs[:] = sorted(d for d in dirs if d.lower() not in SKIP_DIRS
                         and (not d.startswith(".") or d.lower() == ".actors"))
        names = [f for f in sorted(files) if not f.startswith(".")]
        inner = INNER.match(os.path.basename(folder)) is not None
        if not inner and not any(ext(f) in VIDEO for f in names):
            continue  # a folder of photos or papers
        for name in names:
            path = os.path.join(folder, name)
            if ext(name) in VIDEO | SIDECAR and os.path.isfile(path) and not os.path.islink(path):
                found.append(os.path.relpath(path, root).replace(os.sep, "/"))
    return found


def case_root(path):
    """The movie or series folder a file belongs to; "" is the library itself."""
    parts = path.split("/")[:-1]
    while parts and INNER.match(parts[-1]):
        parts.pop()
    return "/".join(parts)


def group(paths):
    """Cases of at most MAX_CASE_FILES files; a case without video is dropped."""
    cases = collections.OrderedDict()
    for path in paths:
        cases.setdefault(case_root(path), []).append(path)
    for root, files in cases.items():
        for i in range(0, len(files), MAX_CASE_FILES):
            part = files[i:i + MAX_CASE_FILES]
            if any(ext(p) in VIDEO for p in part):
                yield root, part


def dump(library, out, mask, ffprobe, volunteer, with_hash=True):
    library = os.path.realpath(library)
    top = os.path.basename(library)
    if library == os.path.realpath(os.path.expanduser("~")) or top.lower() in ("home", "users", "root"):
        top = ""  # the name of a home folder is the name of a person
    top = mask(top) + "/" if top else ""

    def entry(path):
        full = os.path.join(library, path)
        record = {"path": top + mask(path)}
        try:
            record["size"] = os.path.getsize(full)
            if ext(path) in VIDEO:
                if ffprobe:
                    record.update(probe(ffprobe, full, mask))
                if with_hash:
                    record["oshash"] = oshash(full, record["size"])
        except OSError as e:
            print(f"cannot read a file, only its name is kept: {e.strerror}", file=sys.stderr)
        return record

    cases = files = 0
    with concurrent.futures.ThreadPoolExecutor(4) as pool:
        for _, paths in group(walk(library)):
            entries = list(pool.map(entry, paths))
            seen = collections.Counter()
            for e in entries:  # masking can make two names equal
                seen[e["path"]] += 1
                if seen[e["path"]] > 1:
                    stem, dot, suffix = e["path"].rpartition(".")
                    e["path"] = f"{stem} {seen[e['path']]}{dot}{suffix}"
            key = hashlib.sha256("\n".join(e["path"] for e in entries).encode()).hexdigest()[:16]
            record = {
                "id": f"v1-{volunteer}-{key}",
                "source": {"kind": "volunteer_library", "license": "CC0-1.0", "origin": volunteer},
                "input": {"files": entries},
            }
            out.write(json.dumps(record, ensure_ascii=False, separators=(",", ":")) + "\n")
            cases += 1
            files += len(entries)
    return cases, files


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("library")
    ap.add_argument("out")
    ap.add_argument("--volunteer", default="volunteer", help="your pseudonym, a-z, 0-9 and -")
    ap.add_argument("--mask", action="append", default=[], metavar="WORD", help="also replace this word")
    ap.add_argument("--keep", action="append", default=[], metavar="WORD", help="do not replace this word")
    ap.add_argument("--no-probe", action="store_true", help="names and sizes only, without ffprobe")
    ap.add_argument("--no-hash", action="store_true", help="without the OpenSubtitles hash")
    args = ap.parse_args()
    if not os.path.isdir(args.library):
        ap.error(f"{args.library}: not a folder")
    if not re.fullmatch(r"[a-z0-9][a-z0-9-]{1,31}", args.volunteer):
        ap.error("--volunteer: 2 to 32 characters of a-z, 0-9 and -")
    keep = {w.lower() for w in args.keep}
    mask = Masker({w for w in personal_words() | set(args.mask) if w.lower() not in keep})
    ffprobe = None if args.no_probe else shutil.which("ffprobe")
    if not ffprobe and not args.no_probe:
        print("ffprobe is not installed: names, sizes and hashes only", file=sys.stderr)
    with open(args.out, "w", encoding="utf-8") as out:
        cases, files = dump(args.library, out, mask, ffprobe, args.volunteer, not args.no_hash)
    print(f"{cases} folders, {files} files -> {args.out}")
    for word, n in sorted(mask.hits.items(), key=lambda kv: -kv[1]):
        print(f"  replaced {n} times: {word}")
    print("Nothing was sent. Read the file before you share it.")
    return 0 if cases else 1


if __name__ == "__main__":
    sys.exit(main())
