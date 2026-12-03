# SPDX-License-Identifier: MPL-2.0
"""META-004: runs guessit (LGPL-3.0) over corpus paths.

Run only inside the throwaway venv of `guessit.sh`; guessit is never
imported by the product or vendored. Writes one fixture line per case
(`{"case", "files"}`), in corpus order: `python3 guessit_parses.py CORPUS.jsonl... > parses.jsonl`.
"""

import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from convert import case_line  # noqa: E402
from guessit import guessit  # noqa: E402


def main(paths):
    for corpus in paths:
        with open(corpus, encoding="utf-8") as f:
            for raw in f:
                if not raw.strip():
                    continue
                case = json.loads(raw)
                files = []
                for file in case["input"]["files"]:
                    path = file["path"]
                    try:
                        props = dict(guessit(path))
                    except Exception as e:  # a crash is a failed parse, not a stop
                        print(f"guessit failed on {path}: {e}", file=sys.stderr)
                        props = {}
                    files.append((path, props))
                print(case_line(case["id"], files))


if __name__ == "__main__":
    main(sys.argv[1:])
