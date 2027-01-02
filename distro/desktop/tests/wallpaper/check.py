# SPDX-License-Identifier: MPL-2.0
"""The scene of live-wallpaper-test.sh (DIST-059): what a person and a battery notice."""

import subprocess
import sys
import time
from pathlib import Path

import numpy as np
from desk import OUT, call, change, cpu, decoders, grab, lines, memory, moon, ok, prop, ready, wait, wallpaper, window

ONE, TWO = "Virtual-0", "Virtual-1"
UPOWER = ("org.freedesktop.UPower", "/org/freedesktop/UPower", "org.freedesktop.UPower")
PROFILES = ("org.freedesktop.UPower.PowerProfiles", "/org/freedesktop/UPower/PowerProfiles", "org.freedesktop.UPower.PowerProfiles")
failures = []
skipped = []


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


def moves(screen):
    a = pixels(screen)
    time.sleep(1)
    return differ(a, pixels(screen)) > 0.15


def rests(what, why, undo, hidden=False):
    """WHAT makes the film rest for the reason WHY; UNDO lets it go on from the same picture."""
    at = len(lines())
    what()
    wait(f"rests: {why}", 8, at)
    at = wait("^pause", 8, at)
    time.sleep(0.5)
    if not hidden:
        must(not moves(ONE) and not moves(TWO), f"rests: {why}")
        before = pixels(ONE)
    undo()
    wait("^play", 12, at)
    if not hidden:
        must(differ(before, pixels(ONE)) < 3, f"goes on from the same picture after: {why}")
    time.sleep(2)
    must(moves(ONE), f"moves again after: {why}")


ready()
time.sleep(3)
# Without a graphics card, as in a usual container, it is a still picture and nothing is opened.
wallpaper(0)
at = wait("no graphics card:", 15)
card = "no graphics card: false" in lines()[at - 1]
if card:
    print("     a graphics card draws")
    wallpaper(0, Moving=False)
    wait("rests: still", 10)
else:
    wait("rests: nocard", 10)
time.sleep(1.5)
still = pixels(ONE)
must(still.max() > 60, "the still picture is there")
must(card or not any(line.startswith("open") for line in lines()), "no film without a graphics card")
must(decoders() == 0, "nothing is open behind a still picture")

# From the still picture to the film: never dark in between.
at = len(lines())
wallpaper(0, WithoutCard=True, Moving=True)
seen = []
while len(seen) < 25:
    seen.append(pixels(ONE))
wait("^play", 10, at)
must(min(s.mean() for s in seen) > 0.8 * still.mean(), "no dark moment when the film starts")
must(differ(seen[0], still) < 2, "the still picture is the first of the film")
wallpaper(1, WithoutCard=True)
time.sleep(3)
must(decoders() == 1, "two screens, one open film")
must(moves(ONE) and moves(TWO), "both screens move")
pair = grab()
half = pair.size[0] // 2
left, right = (np.asarray(pair.crop((x, 100, x + half, 900)), dtype=np.int16) for x in (0, half))
must(differ(left, right) < 2, "both screens show the same picture")
pair.save(OUT / "two-screens.png")

# More than two turns of the film: no dark picture, no jump, no stop. A fault of the seam comes at
# every turn, so in every round; a busy machine stops now and then, and a later round is clean.
for turn in range(3):
    frames, times, end = [], [], time.time() + 20
    while time.time() < end:
        frames.append(pixels(TWO))
        times.append(time.time())
    steps = [differ(a, b) for a, b in zip(frames, frames[1:])]
    light = [f.mean() for f in frames]
    stop, last = 0.0, times[0]
    for t, step in zip(times[1:], steps):
        if step > 0.02:
            stop, last = max(stop, t - last), t
    print(f"     {len(frames)} pictures, light {min(light):.1f} to {max(light):.1f}; change between two: {np.median(steps):.2f}, at most {max(steps):.2f}; longest stop {stop * 1000:.0f} ms")
    if min(light) <= 0.7 * max(light):
        break
    if max(steps) < 8 * max(np.median(steps), 0.3) and stop < 0.25:
        break
must(min(light) > 0.7 * max(light), "no dark picture in two turns of the film")
smooth = max(steps) < 8 * max(np.median(steps), 0.3) and stop < 0.25
busy = float(Path("/proc/pressure/cpu").read_text().split("avg60=")[1].split()[0])
if not smooth and busy > 8:
    # Programs of this machine wait for a processor: a stop says nothing about the film.
    skipped.append("the seam")
    print(f"NOT CHECKED: the seam, the machine is busy (processor pressure {busy:.0f} %)")
else:
    must(smooth, "no jump and no stop at the seam")
print(f"     plasmashell: {cpu(5):.0f} % of a core, {memory()} MB")

rests(lambda: prop(*UPOWER, "OnBattery", True), "battery", lambda: prop(*UPOWER, "OnBattery", False))
rests(lambda: prop(*PROFILES, "ActiveProfile", "power-saver"), "saving", lambda: prop(*PROFILES, "ActiveProfile", "balanced"))


def motion(value):
    subprocess.run(["kwriteconfig6", "--notify", "--file", "kdeglobals", "--group", "KDE", "--key", "AnimationDurationFactor", value], check=True)


rests(lambda: motion("0"), "motion", lambda: motion("1"))

# A window over one screen: the other goes on. Over both: nothing moves. Full screen on one: nothing moves.
a = window("one", "w.frameGeometry = {x: 100, y: 100, width: 700, height: 500}")
time.sleep(1)
must(moves(TWO) and "pause" not in lines()[-1], "a small window changes nothing")
at = len(lines())
change("one", "w.setMaximize(true, true)")
wait(f"screen {ONE} rests: covered", 8, at)
must(moves(TWO), "one covered screen: the other moves")
b = window("two", "workspace.sendClientToScreen(w, workspace.screens[1]); w.setMaximize(true, true)")
at = wait("^pause", 8, at)
ok("both screens covered: rests")
b.terminate()
at = wait("^play", 12, at)
ok("one is free again: moves")
change("one", "w.setMaximize(false, false); w.fullScreen = true")
at = wait("^pause", 8, at)
ok("full screen on one: nothing moves anywhere")
a.terminate()
at = wait("^play", 12, at)
halves = [window(f"half{i}", f"w.frameGeometry = {{x: {960 * i}, y: 0, width: 960, height: 1030}}") for i in range(2)]
wait(f"screen {ONE} rests: covered", 8, at)
ok("windows side by side count as covering")
for w in halves:
    w.terminate()
time.sleep(2)

# The screens are off.
def power(mode):
    # Until KWin itself says so: on a busy machine the tool may leave before it is heard.
    for _ in range(10):
        subprocess.run(["kscreen-doctor", "--dpms", mode], check=True, stdout=subprocess.DEVNULL)
        time.sleep(0.5)
        said = subprocess.run(["kscreen-doctor", "--dpms", "show"], capture_output=True, text=True).stdout
        if said.count(f": {mode}") == 2:
            return
    sys.exit(f"FAIL: KWin does not turn the screens {mode}: {said}")


rests(lambda: power("off"), "off", lambda: power("on"), hidden=True)

# A long rest gives the decoder back; the picture stays.
at, full = len(lines()), memory()
prop(*UPOWER, "OnBattery", True)
at = wait("^pause", 8, at)
time.sleep(1)
before = pixels(ONE), pixels(TWO)
at = wait("^release", 30, at)
time.sleep(2)
must(decoders() == 0, f"the decoder is given back after a while: {full} MB, then {memory()} MB")
must(differ(before[0], pixels(ONE)) < 0.5 and differ(before[1], pixels(TWO)) < 0.5, "the last picture stays without a decoder")
print(f"     plasmashell at rest: {cpu(5):.1f} % of a core")
prop(*UPOWER, "OnBattery", False)
seen, end = [], time.time() + 4
while time.time() < end:
    seen.append(pixels(ONE))
wait("^play", 12, at)
must(min(s.mean() for s in seen) > 0.8 * before[0].mean(), "no dark moment when it is opened again")
must(differ(seen[0], before[0]) < 1 and max(differ(x, y) for x, y in zip(seen, seen[1:])) < 8, "it is opened at the same place")

# Its settings, by the same call the views of the desktop use.
at = len(lines())
wallpaper(0, Film="violet")
at = wait("^open 20-violet", 10, at)
wallpaper(1, Film="violet", Speed=50)
wait("^open 20-violet@50", 10, at)
ok("colour and speed change at once")
wallpaper(0, Moving=False)
wallpaper(1, Moving=False)
time.sleep(3)
must(decoders() == 0 and not moves(ONE), "still by choice: nothing is open")
wallpaper(0, Film="violet", Moving=True, Speed=100)
wallpaper(1, Film="violet", Moving=True, Speed=100)
time.sleep(4)

# The lock screen of the system.
at = len(lines())
call("org.freedesktop.ScreenSaver", "/ScreenSaver", "org.freedesktop.ScreenSaver", "Lock")
wait("rests: locked", 15, at)
wait("^pause", 8, at)
ok("locked: rests")

print("\n".join(line for line in lines() if "does not play" in line))
print(f"{len(failures)} failed, not checked: {', '.join(skipped) or 'nothing'}")
sys.exit(1 if failures else 0)
