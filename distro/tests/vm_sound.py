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


def picture_zero(data: dict, theme: str, until: float) -> tuple[float, float, int] | None:
    """When the picture began, by the pictures of the last seconds before the sound (`until`).

    One beginning is looked for that explains all of them together: the moon that comes out of
    the dark as well as the light that moves over it. A busy start holds the picture up and it
    catches up later, so earlier pictures do not count. Also: how far apart the beginnings are that
    single pictures would give, and how many pictures there were.
    """
    with open(os.path.join(theme, "kinolune.script"), encoding="utf-8") as f:
        at = [float(v) for _, v in sorted((int(i), v) for i, v in re.findall(r"at\[(\d+)\] = ([\d.]+);", f.read()))]
    keys = [
        np.asarray(Image.open(os.path.join(theme, "1x", f"moon-{i:02d}.png")).convert("RGB").resize((SMALL, SMALL), Image.BOX)).astype(float)
        for i in range(len(at))
    ]
    tick = 0.02
    models = [np.zeros(SMALL * SMALL * 3)]  # before the first picture
    ages = np.arange(0, 2 * LOOP, tick)
    for age in ages:
        t = age % LOOP
        i = max(j for j, v in enumerate(at) if v <= t)
        end = at[i + 1] if i + 1 < len(at) else LOOP
        f = (t - at[i]) / (end - at[i])
        rise = min(1.0, age / 1.4)
        models.append(((keys[i] * (1 - f) + keys[(i + 1) % len(keys)] * f) * rise * rise * (3 - 2 * rise)).reshape(-1))
    grid = np.array(models)
    near = (data["times"] > until - 2) & (data["times"] <= until + 0.1)
    times, moons = data["times"][near], data["moons"][near].astype(float).reshape(near.sum(), -1)
    if (moons.max(axis=1) > 10).sum() < 2:
        return None
    # error[picture, model]; a wrong size of the screen or a logo of the firmware fits nothing.
    error = np.array([((grid - m) ** 2).mean(axis=1) for m in moons])
    zeros = np.arange(until - 12, until + 0.1, 0.01)
    model = np.clip(np.round((times[:, None] - zeros) / tick).astype(int) + 1, 0, len(ages))
    together = np.sqrt(error)[np.arange(len(times))[:, None], model].sum(axis=0)
    zero = float(zeros[together.argmin()])
    if together.min() / len(times) > 12:
        return None
    bright = moons.max(axis=1) > 10
    window = abs(np.arange(-0.6, 0.6, tick))
    alone = []
    for t, e in zip(times[bright], error[bright]):
        first = int(np.clip((t - zero - 0.6) / tick + 1, 0, len(ages)))
        piece = e[first : first + len(window)]
        alone.append(t - ages[max(0, first + int(piece.argmin()) - 1)] - zero)
    return zero, float(np.median(np.abs(alone))), int(bright.sum())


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
        if found:
            result["likeness"] = round(found[0][1], 3)
            begin_at = when(data, first + found[0][0])
            zero = picture_zero(data, args[2], begin_at)
            if zero:
                result["picture_jitter_ms"], result["pictures"] = round(zero[1] * 1000), zero[2]
                begin = (begin_at - zero[0]) % LOOP
                light = min((min(max(begin, a), b) for a, b in LIGHTS), key=lambda v: abs(begin - v))
                result["begins_at_s"] = round(begin, 2)
                result["light_s"] = round(light, 2)
                result["offset_ms"] = round((begin - light) * 1000)
    print(json.dumps(result))
    return 0


if __name__ == "__main__":
    sys.exit(main())
