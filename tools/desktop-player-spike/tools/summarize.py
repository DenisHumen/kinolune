#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Turns out/results.jsonl from bench-headless.sh into a Markdown table.

Also takes the app's own probe (ADR-0009, KINOLUNE_EMBED_PROBE): either
{"run": ..., "r": {...}} lines or raw `SPIKE_RESULT {...}` lines. For the app
the render column is Flutter's raster time per frame.
"""
import json
import sys

path = sys.argv[1] if len(sys.argv) > 1 else "out/results.jsonl"
print("| run | VO / context | hwdec | delivered fps | CPU, % of 1 core | render ms avg / max | RSS, MB |")
print("|---|---|---|---|---|---|---|")
for n, line in enumerate(open(path, encoding="utf-8"), 1):
    line = line.strip()
    if not line:
        continue
    if line.startswith("SPIKE_RESULT "):
        r = json.loads(line[len("SPIKE_RESULT "):])
        d = {"run": f'app-{r.get("session", "?")}-{n}', "r": r}
    else:
        d = json.loads(line)
    r = d["r"]
    window = r.get("window_s") or 0
    if r.get("embedder") == "media_kit":
        fps = f'{r.get("estimated-vf-fps", 0):.1f} (src {r.get("container-fps", 0):.0f}, drops {r.get("drops_in_window", 0):.0f})'
        render = f'{r.get("flutter_raster_ms_avg", 0):.1f} / {r.get("flutter_raster_ms_max", 0):.0f} (Flutter raster)'
    elif r.get("mode") == "texture" and window:
        fps = f'{r["populate_calls_in_window"] / window:.1f} (src {r.get("container-fps", 0):.0f})'
        render = f'{r["render_ms_avg"]:.1f} / {r["render_ms_max"]:.0f}'
    else:
        fps = f'n/a (src {r.get("container-fps", 0):.0f}, drops {r.get("frame-drop-count", 0):.0f})'
        render = "—"
    vo = r.get("current-vo", "?")
    if r.get("current-gpu-context"):
        vo += "/" + r["current-gpu-context"]
    cpu = r.get("cpu_percent_one_core") or 0
    print(f'| {d["run"]} | {vo} | {r.get("hwdec-current", "?")} | {fps} | {cpu:.1f} | {render} | {r.get("max_rss_kb", 0) / 1024:.0f} |')
