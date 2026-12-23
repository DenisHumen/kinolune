#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Prints the crash reports of an app on a macOS runner (BUG-225): why it
died and the thread that did it. `crash_reports.py <process name>`."""
import json
import pathlib
import sys
import time

REPORTS = pathlib.Path.home() / "Library/Logs/DiagnosticReports"


def summary(text):
    """The reason and the frames of the crashed thread of an .ips report."""
    body = json.loads(text.split("\n", 1)[1])
    images = body.get("usedImages", [])
    out = [f"exception: {json.dumps(body.get('exception', {}))}",
           f"termination: {json.dumps(body.get('termination', {}))}",
           f"application info: {json.dumps(body.get('asi', {}))}"]
    for thread in body.get("threads", []):
        if not thread.get("triggered"):
            continue
        out.append(f"thread: {thread.get('name') or thread.get('queue') or thread.get('id')}")
        for frame in thread.get("frames", []):
            index = frame.get("imageIndex", -1)
            image = images[index].get("name", "?") if 0 <= index < len(images) else "?"
            out.append(f"  {image}  {frame.get('symbol', hex(frame.get('imageOffset', 0)))}")
    return "\n".join(out)


def main(process):
    # The system writes the report a few seconds after the crash.
    found = []
    for _ in range(15):
        found = sorted(REPORTS.glob(f"{process}*.ips"))
        if found:
            break
        time.sleep(2)
    for path in found:
        print(f"== {path.name}")
        try:
            print(summary(path.read_text(errors="replace")))
        except (ValueError, IndexError) as error:
            print(f"unreadable: {error}")
    if not found:
        print(f"no crash report of {process}")


if __name__ == "__main__":
    main(sys.argv[1])
