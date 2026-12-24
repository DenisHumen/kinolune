#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""The labelling tool of the recognition corpus: a page on this computer.

    python3 label_server.py --annotator NAME --out NAME.jsonl CASES.jsonl...
        [--prelabels PRELABELS.jsonl] [--second-pass 10] [--validator PATH] [--port 8765]

CASES are dumps of pa_corpus_dump.py (or corpus records: their labels are not
shown, so a second person stays blind). Every saved case is checked by
corpus-validate, the validator CI runs, before it reaches NAME.jsonl.

--second-pass 10 offers only a fixed 10 % of the cases: the same ones on every
computer, for the double labelling that agreement.py compares.
"""

import argparse
import hashlib
import http.server
import json
import os
import re
import subprocess
import sys
import tempfile
import threading
import urllib.parse

HERE = os.path.dirname(os.path.abspath(__file__))
MAX_BODY = 8 << 20


def read_jsonl(path):
    with open(path, encoding="utf-8") as f:
        return [json.loads(line) for line in f if line.strip()]


def in_second_pass(case_id, percent):
    return int(hashlib.sha256(f"second:{case_id}".encode()).hexdigest(), 16) % 100 < percent


class Store:
    """The cases to label and the labels of one annotator."""

    def __init__(self, cases, prelabels, out, annotator, validator):
        self.cases = {c["id"]: c for c in cases}
        self.prelabels = prelabels
        self.out = out
        self.annotator = annotator
        self.validator = validator
        self.lock = threading.Lock()
        self.done = {r["id"]: r for r in read_jsonl(out)} if os.path.exists(out) else {}

    def state(self):
        return {
            "annotator": self.annotator,
            "cases": [
                {
                    "id": i,
                    "name": os.path.commonpath([f["path"] for f in c["input"]["files"]]),
                    "files": len(c["input"]["files"]),
                    "status": self.done[i]["review"]["status"] if i in self.done else None,
                }
                for i, c in self.cases.items()
            ],
        }

    def case(self, case_id):
        c = self.cases[case_id]
        return {
            "id": case_id,
            "files": c["input"]["files"],
            "parses": self.prelabels.get(case_id, {}),
            "saved": self.done.get(case_id),
        }

    def record(self, answer):
        """A corpus record from the labels of the page; the input stays ours."""
        c = self.cases[answer["id"]]
        review = {"status": answer["status"], "annotators": [self.annotator]}
        if answer.get("notes"):
            review["notes"] = answer["notes"]
        return {
            "schema_version": 1,
            "id": c["id"],
            "categories": answer["categories"],
            "split": "train",  # agreement.py --merge decides
            "source": c.get("source") or {"kind": "manual", "license": "MPL-2.0"},
            "input": c["input"],
            "labels": answer["labels"],
            "review": review,
        }

    def save(self, answer):
        """Problems found by corpus-validate; saved only without errors."""
        record = self.record(answer)
        problems = validate(self.validator, record)
        if any(p.startswith("error") for p in problems):
            return {"saved": False, "problems": problems}
        with self.lock:
            self.done[record["id"]] = record
            write_jsonl(self.out, self.done.values())
        return {"saved": True, "problems": problems}


def write_jsonl(path, records):
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        for r in records:
            f.write(json.dumps(r, ensure_ascii=False, separators=(",", ":")) + "\n")
    os.replace(tmp, path)


def validate(validator, record):
    """Lines "error: ..." and "warning: ..." of corpus-validate about one record."""
    with tempfile.TemporaryDirectory() as folder:
        path = os.path.join(folder, "case.jsonl")
        write_jsonl(path, [record])
        args = [validator] + (["--strict"] if record["review"]["status"] == "verified" else []) + [path]
        run = subprocess.run(args, capture_output=True, text=True, timeout=60)
    if run.returncode not in (0, 1):
        return ["error: corpus-validate: " + (run.stderr.strip() or f"exit code {run.returncode}")]
    found = re.finditer(r"^.*?:\d+: (error|warning)(?: \[[^\]]*\])?: (.*)$", run.stdout, re.MULTILINE)
    problems = [f"{m.group(1)}: {m.group(2)}" for m in found]
    if run.returncode == 1 and not any(p.startswith("error") for p in problems):
        problems.insert(0, "error: a verified case may not have warnings; save a draft instead")
    return problems


def handler(store, port):
    hosts = {f"127.0.0.1:{port}", f"localhost:{port}"}

    class Handler(http.server.BaseHTTPRequestHandler):
        def answer(self, code, body, kind="application/json"):
            data = body if isinstance(body, bytes) else json.dumps(body, ensure_ascii=False).encode()
            self.send_response(code)
            self.send_header("Content-Type", kind + "; charset=utf-8")
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Security-Policy",
                             "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'")
            self.end_headers()
            self.wfile.write(data)

        def ours(self):
            """A page of another site must not reach this server (DNS rebinding)."""
            if self.headers.get("Host") in hosts:
                return True
            self.answer(403, {"error": "wrong host"})
            return False

        def do_GET(self):
            if not self.ours():
                return
            url = urllib.parse.urlsplit(self.path)
            static = {"/": ("label.html", "text/html"), "/label.js": ("label.js", "text/javascript"),
                      "/label.css": ("label.css", "text/css")}
            if url.path in static:
                name, kind = static[url.path]
                with open(os.path.join(HERE, name), "rb") as f:
                    self.answer(200, f.read(), kind)
            elif url.path == "/api/state":
                self.answer(200, store.state())
            elif url.path == "/api/case":
                case_id = urllib.parse.parse_qs(url.query).get("id", [""])[0]
                if case_id in store.cases:
                    self.answer(200, store.case(case_id))
                else:
                    self.answer(404, {"error": "no such case"})
            else:
                self.answer(404, {"error": "not found"})

        def do_POST(self):
            if not self.ours():
                return
            size = int(self.headers.get("Content-Length") or 0)
            # A form of another site cannot send this type without asking first.
            if self.headers.get("Content-Type") != "application/json" or not 0 < size <= MAX_BODY:
                self.answer(400, {"error": "bad request"})
                return
            try:
                answer = json.loads(self.rfile.read(size))
                if answer["id"] not in store.cases:
                    raise KeyError("id")
                self.answer(200, store.save(answer))
            except (KeyError, TypeError, ValueError) as e:
                self.answer(400, {"error": f"bad answer: {e}"})

        def log_message(self, *_):
            pass

    return Handler


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("cases", nargs="+")
    ap.add_argument("--annotator", required=True, help="your pseudonym, never a real name")
    ap.add_argument("--out", required=True)
    ap.add_argument("--prelabels", help="output of pa-eval prelabel")
    ap.add_argument("--second-pass", type=int, metavar="PERCENT")
    ap.add_argument("--validator", default="corpus-validate")
    ap.add_argument("--port", type=int, default=8765)
    args = ap.parse_args()
    if not re.fullmatch(r"[a-z0-9][a-z0-9_-]{1,31}", args.annotator):
        ap.error("--annotator: 2 to 32 characters of a-z, 0-9, _ and -")
    cases = [c for path in args.cases for c in read_jsonl(path)]
    if args.second_pass is not None:
        cases = [c for c in cases if in_second_pass(c["id"], args.second_pass)]
    prelabels = {p["id"]: p["parses"] for p in read_jsonl(args.prelabels)} if args.prelabels else {}
    store = Store(cases, prelabels, args.out, args.annotator, args.validator)
    server = http.server.ThreadingHTTPServer(("127.0.0.1", args.port), handler(store, args.port))
    print(f"{len(cases)} cases, {len(store.done)} done: http://127.0.0.1:{args.port}/ (Ctrl+C stops)")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
