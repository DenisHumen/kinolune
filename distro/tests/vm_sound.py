#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""What a test VM plays and shows at the same time (DIST-045, run-vm.sh with VM_SOUND).

  vm_sound.py watch SOCKET CARD.wav OUT.npz SECONDS   the moon on the screen about ten times a second,
                                                 until the card plays, and the length of the recording, both with the time
  vm_sound.py step OUT.npz CARD.wav THEME START.wav   how often START.wav was played while OUT.npz was
                                                 taken, and how far it was from the light
  vm_sound.py tone OUT.npz CARD.wav HERTZ        whether a tone of this height was played then

CARD.wav is written by QEMU while the VM runs: it grows only while the card plays, so the time
of a sample comes from the length of the file at that time. The clock of the picture comes from
the picture itself: the moon in it is compared with the pictures of the Plymouth theme.
Needs numpy and Pillow.
"""

import json
import os
import re
import sys
import tempfile
import threading
import time

import numpy as np
from PIL import Image

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from vm_screen import Qmp  # noqa: E402

HEAD = 44  # bytes before the first sample
RATE = 48000
FRAME = 4  # bytes: two channels, 16 bits
SMALL = 64  # the moon is compared at this size
LOOP = 8.0
# When the sound may begin on the clock of the picture (LIGHTS of kinolune-start-sound-play):
# the light being born takes half a second and then rests, the other two are moments.
LIGHTS = ((0.40, 0.90), (3.55, 3.55), (4.00, 4.00))


def moon(path: str) -> np.ndarray:
    """The square of the moon, small, from a picture of the whole screen."""
    image = Image.open(path).convert("RGB")
    width, height = image.size
    scale = 2 if min(width, height) >= 1800 else 1
    x, y, half = width // 2, height * 500 // 1080, 128 * scale
    return np.asarray(image.crop((x - half, y - half, x + half, y + half)).resize((SMALL, SMALL), Image.BOX))


def watch(socket_path: str, card: str, out: str, seconds: float) -> None:
    start = time.monotonic()
    sizes: list[tuple[float, int]] = []
    done = threading.Event()

    def listen() -> None:
        while not done.is_set():
            sizes.append((time.monotonic(), os.path.getsize(card)))
            time.sleep(0.005)

    listener = threading.Thread(target=listen)
    listener.start()
    times, moons = [], []
    qmp = Qmp(socket_path)
    with tempfile.TemporaryDirectory(dir=os.path.dirname(socket_path)) as folder:
        os.chmod(folder, 0o755)
        path = os.path.join(folder, "frame.ppm")
        while time.monotonic() - start < seconds:
            # A screendump stops the virtual sound card for a moment and the recording gets holes:
            # no pictures while it plays. The clock of the picture is known from those before.
            if len(sizes) > 120 and sizes[-1][1] > sizes[-120][1]:
                time.sleep(0.05)
                continue
            before = time.monotonic()
            qmp("screendump", filename=path)
            times.append((before + time.monotonic()) / 2)
            moons.append(moon(path))
            time.sleep(max(0.0, 0.1 - (time.monotonic() - before)))
    done.set()
    listener.join()
    np.savez_compressed(out, times=times, moons=moons, sizes=np.array(sizes))


def recorded(data: dict, card: str) -> tuple[np.ndarray, int]:
    """Samples (left channel) played while the data was taken, and the number of the first."""
    first = max(0, int(data["sizes"][0, 1]) - HEAD) // FRAME
    last = max(0, int(data["sizes"][-1, 1]) - HEAD) // FRAME
    with open(card, "rb") as f:
        f.seek(HEAD + first * FRAME)
        raw = f.read((last - first) * FRAME)
    return np.frombuffer(raw[: len(raw) // 4 * 4], "<i2").reshape(-1, 2)[:, 0].astype(float), first


def when(data: dict, sample: float) -> float:
    """The time at which the card was at this sample of the recording."""
    sizes = data["sizes"]
    grown = np.flatnonzero(np.diff(sizes[:, 1]) > 0) + 1
    return float(np.interp(sample, (sizes[grown, 1] - HEAD) / FRAME, sizes[grown, 0]))


def picture_zero(data: dict, theme: str, until: float | None) -> tuple[float, float, int] | None:
    """When the loop of the picture began, how far the pictures disagree, how many were used.

    A busy start holds the picture up and it catches up: what counts is its clock in the two
    seconds before the sound (`until`).
    """
    with open(os.path.join(theme, "kinolune.script"), encoding="utf-8") as f:
        at = [float(v) for _, v in sorted((int(i), v) for i, v in re.findall(r"at\[(\d+)\] = ([\d.]+);", f.read()))]
    keys = [
        np.asarray(Image.open(os.path.join(theme, "1x", f"moon-{i:02d}.png")).convert("RGB").resize((SMALL, SMALL), Image.BOX)).astype(float)
        for i in range(len(at))
    ]
    clock = np.arange(0, LOOP, 0.02)
    models = []
    for t in clock:
        i = max(j for j, v in enumerate(at) if v <= t)
        end = at[i + 1] if i + 1 < len(at) else LOOP
        f = (t - at[i]) / (end - at[i])
        models.append(keys[i] * (1 - f) + keys[(i + 1) % len(keys)] * f)
    # Coming out of the dark: 1.4 s, the same curve as in kinolune.script.
    rise = np.arange(0.3, 1.4, 0.02)
    soft = (rise / 1.4) ** 2 * (3 - 2 * rise / 1.4)
    models += [models[round(t / 0.02)] * b for t, b in zip(rise, soft)]
    clock = np.concatenate([clock, rise])
    grid = np.array(models).reshape(len(clock), -1)
    zeros = []
    last = None
    for t, m in zip(data["times"], data["moons"].astype(float)):
        if last is not None and np.array_equal(m, last):
            continue  # a picture that stands still has no clock
        last = m
        error = ((grid - m.reshape(-1)) ** 2).mean(axis=1)
        best = int(error.argmin())
        if error[best] < 6 and m.max() > 25:  # else another picture, or none
            zeros.append((t, t - clock[best]))
    near = [z for z in zeros if until is not None and until - 2 < z[0] <= until + 0.1]
    zeros = near if len(near) >= 4 else zeros
    if len(zeros) < 4:
        return None
    # The same beginning for every loop.
    z = np.array([b for _, b in zeros])
    base = z[len(z) // 2]
    z = base + (z - base + LOOP / 2) % LOOP - LOOP / 2
    middle = float(np.median(z))
    good = z[abs(z - middle) < 0.3]
    return middle, float(np.percentile(abs(good - middle), 90)), len(good)


def matches(sound: np.ndarray, wanted: np.ndarray) -> list[tuple[int, float]]:
    """Where `wanted` is in `sound`: (sample, likeness 0..1), the clearest first."""
    step = 4
    if len(sound) < len(wanted):
        return []
    x, w = (np.convolve(v, np.ones(step) / step)[step - 1 :: step] for v in (sound, wanted))
    n = 1 << int(np.ceil(np.log2(len(x) + len(w))))
    dot = np.fft.irfft(np.fft.rfft(x, n) * np.conj(np.fft.rfft(w, n)), n)[: len(x) - len(w) + 1]
    power = np.cumsum(np.pad(x**2, (1, 0)))
    energy = power[len(w) :] - power[: -len(w)]
    like = dot / np.sqrt(np.maximum(energy, 1.0) * (w**2).sum())
    found = []
    while like.max() > 0.5 and len(found) < 5:
        i = int(like.argmax())
        found.append((i * step, float(like[i])))
        like[max(0, i - len(w)) : i + len(w)] = 0
    return found


def main() -> int:
    if len(sys.argv) < 5:
        sys.exit(__doc__)
    what, args = sys.argv[1], sys.argv[2:]
    if what == "watch":
        watch(args[0], args[1], args[2], float(args[3]))
        return 0
    data = dict(np.load(args[0]))
    sound, first = recorded(data, args[1])
    result: dict[str, object] = {"recorded_s": round(len(sound) / RATE, 2), "loudest": int(abs(sound).max()) if len(sound) else 0}
    if what == "tone":
        hertz, n = float(args[2]), RATE // 2
        share = 0.0
        for i in range(0, len(sound) - n, n):
            piece = sound[i : i + n] * np.hanning(n)
            power = abs(np.fft.rfft(piece)) ** 2
            near = abs(np.fft.rfftfreq(n, 1 / RATE) - hertz) < 10
            if abs(piece).max() > 20:
                share = max(share, float(power[near].sum() / power.sum()))
        result["tone"] = round(share, 3)
    else:
        with open(args[3], "rb") as f:
            wanted = np.frombuffer(f.read()[HEAD:], "<i2").reshape(-1, 2)[:, 0].astype(float)
        found = matches(sound, wanted)
        result["played"] = len(found)
        begin_at = when(data, first + found[0][0]) if found else None
        zero = picture_zero(data, args[2], begin_at)
        if zero:
            result["picture_jitter_ms"], result["pictures"] = round(zero[1] * 1000), zero[2]
        if found:
            result["likeness"] = round(found[0][1], 3)
            if zero:
                begin = (begin_at - zero[0]) % LOOP
                light = min((min(max(begin, a), b) for a, b in LIGHTS), key=lambda v: abs(begin - v))
                result["begins_at_s"] = round(begin, 2)
                result["light_s"] = round(light, 2)
                result["offset_ms"] = round((begin - light) * 1000)
    print(json.dumps(result))
    return 0


if __name__ == "__main__":
    sys.exit(main())
