# SPDX-License-Identifier: MPL-2.0
"""SCENE=faults of live-wallpaper-test.sh (DIST-059): what goes wrong around the film, and what hundreds of turns leave behind.

The films are made here from the first one of /films. TURNS: how often a film of one second turns (300).
"""

import os
import re
import subprocess
import sys
import time
from pathlib import Path

import desk
import numpy as np
from desk import decoders, lines, memory, moon, ok, plasma, ready, wait, wallpaper

ONE, TWO = "Virtual-0", "Virtual-1"
FILMS = Path("/usr/share/kinolune-os/live-wallpaper")
failures = []


def pixels(screen):
    return np.asarray(moon(screen), dtype=np.int16)


def differ(a, b):
    return float(np.abs(a - b).mean())


def must(good, text):
    if good:
        ok(text)
    else:
        failures.append(text)
        print(f"FAIL: {text}")
        for i in range(2):
            desk.grab().save(desk.OUT / f"fail-{len(failures)}-{i}.png")
            time.sleep(0.5)


def moves(screen):
    """Anything at all in a second and a half: the film is calm, and a still picture differs by nothing."""
    a, most = pixels(screen), 0.0
    for _ in range(10):
        time.sleep(0.15)
        most = max(most, differ(a, pixels(screen)))
    return most > 0.05


def threads():
    return len(list(Path(f"/proc/{desk.PLASMA}/task").iterdir()))


def files():
    return len(list(Path(f"/proc/{desk.PLASMA}/fd").iterdir()))


def both(**values):
    for screen in (0, 1):
        wallpaper(screen, WithoutCard=True, **values)


ready()
time.sleep(3)
plain = pixels(ONE)
empty = memory(), files()

# One film on two screens, then another colour on the second: nothing of the first may come through.
both(Film="graphite", Moving=True, Speed=100)
wait("^play", 15)
time.sleep(3)
must(decoders() == 1 and differ(pixels(ONE), pixels(TWO)) < 2, "two screens share one film")
at = len(lines())
# At half speed: then two films that quarrel over one screen cannot hide behind each other.
wallpaper(1, WithoutCard=True, Film="violet", Moving=True, Speed=50)
wait("^play violet|^play 20-violet", 15, at)
time.sleep(2)
tints = []
for _ in range(25):
    picture = pixels(TWO)
    tints.append(float(picture[..., 2].mean() - picture[..., 1].mean()))
first = pixels(ONE)
other = float(first[..., 2].mean() - first[..., 1].mean())
must(min(tints) > other + 0.5 * (max(tints) - other), f"the second screen shows its own colour only (blue over green {min(tints):.2f} to {max(tints):.2f}, the first screen {other:.2f})")
must(decoders() == 2, "two colours, two films")
at = len(lines())
wallpaper(1, WithoutCard=True, Film="violet", Moving=False, Speed=100)
time.sleep(3)
must(not moves(TWO), "a screen that was told to stand still stands, while the other moves")
must(moves(ONE), "the other still moves")

# Broken films: the still picture, or the small film, and never black.
for name, seen in (("nofile", False), ("garbage", False), ("empty", False), ("cut", None), ("nostill", True), ("badbig", True)):
    at = len(lines())
    wallpaper(0, WithoutCard=True, Film=name, Moving=True)
    time.sleep(6)
    light, moving = pixels(ONE).max(), moves(ONE)
    if name == "cut":  # past the place where it breaks off, and round again
        light = min([pixels(ONE).max() for _ in range(150)] + [light])
    must(light > 20, f"{name}: a picture is there (brightest point {light})")
    if seen is not None:
        must(moving == seen, f"{name}: {'moves' if seen else 'stands still'}")
    print("     ", "; ".join(line[:120] for line in lines()[at:] if "does not play" in line) or "no complaint")
both(Film="graphite", Moving=True, Speed=100)
time.sleep(4)
must(moves(ONE), "a good film plays after the broken ones")

# Back to the picture of Plasma, and again to the film.
for turn in range(2):
    plasma("for (const d of desktops()) { d.wallpaperPlugin = 'org.kde.image'; d.reloadConfig(); }")
    time.sleep(4)
    must(decoders() == 0 and not moves(ONE), "back to the picture wallpaper: nothing is open, nothing moves")
    print(f"      the picture differs from the one at the start by {differ(pixels(ONE), plain):.1f}")
    print(f"      {memory()} MB, {files()} files; before the first film {empty[0]} MB, {empty[1]} files")
    at = len(lines())
    both(Film="graphite", Moving=True)
    wait("^play", 15, at)
    time.sleep(2)
    must(moves(ONE) and moves(TWO) and decoders() == 1, "and to the film again")

# On and off forty times.
before = None
for turn in range(40):
    both(Film="graphite", Moving=False)
    time.sleep(0.4)
    both(Film="graphite", Moving=True)
    time.sleep(1.2)
    if turn in (9, 24, 39):
        now = memory(), files(), threads()
        print(f"      after {turn + 1} times: {now[0]} MB, {now[1]} files, {now[2]} threads")
        before = before or now
must(now[0] - before[0] < 40 and now[1] - before[1] < 10 and now[2] - before[2] < 5, "opened and closed 40 times: nothing piles up")

# Hundreds of turns.
at = len(lines())
both(Film="second", Moving=True)
wait("^play", 15, at)
turns, rows, began = int(os.environ.get("TURNS", 300)), [], time.time()
time.sleep(20)
while time.time() - began < turns:
    rows.append((time.time() - began, memory(), files(), threads()))
    time.sleep(20)
print("      " + "; ".join(f"{t:.0f} s {m} MB {f} files {n} threads" for t, m, f, n in rows))
half = rows[len(rows) // 3 :]
slope = np.polyfit([r[0] for r in half], [r[1] for r in half], 1)[0] * 3600
must(half[-1][1] - half[0][1] < 15 and half[-1][2] - half[0][2] < 5, f"{turns} turns of the film: memory stays ({half[0][1]} to {half[-1][1]} MB, slope {slope:.0f} MB an hour)")
must(moves(ONE) and moves(TWO), "it still moves after that")

# A screen is taken away and comes back; Plasma may number the screens anew, so this comes late.
both(Film="graphite", Moving=True)
time.sleep(4)
for act, good in (("disable", lambda: moves(ONE)), ("enable", lambda: moves(ONE) and moves(TWO))):
    subprocess.run(["kscreen-doctor", f"output.{TWO}.{act}"], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(6)
    must(good() and decoders() == 1, f"screen 2 {act}d: the film goes on with one decoder")

# Plasma is started again, in the middle of the film and with the decoder open.
both(Film="violet", Moving=True)
time.sleep(4)
os.kill(desk.PLASMA, 9)
time.sleep(1)
with desk.LOG.open("a") as log:
    shell = subprocess.Popen(["plasmashell", "--no-respawn"], stdout=log, stderr=log)
desk.PLASMA = shell.pid
at = len(lines())
ready()
wait("^play", 30, at)
time.sleep(3)
must(moves(ONE) and moves(TWO) and decoders() == 1, "after a crash of Plasma the film is back on both screens, by itself")
conf = Path.home() / ".config/plasma-org.kde.plasma.desktop-appletsrc"
must(len(re.findall(r"^Film=violet", conf.read_text(), re.M)) == 2, "the settings are in the file of Plasma")
print(f"{len(failures)} failed")
Path("/tmp/work/shell").write_text(str(shell.pid))
sys.exit(1 if failures else 0)
