# SPDX-License-Identifier: MPL-2.0
"""Revision of sketches 1 and 4 after the review. Same building blocks as synth.py.
Run: python synth_final.py -> final/*.wav
"""
import numpy as np
from synth import (SR, HERE, WET, butter, k_weight, noise, rise, room, sosfilt, t_axis, tone, write_wav)

MOMENTARY = -26.0   # LUFS, the loudest 400 ms


def momentary_max(x):
    z = np.cumsum(np.pad((k_weight(x) ** 2).sum(0), (1, 0)))
    n = int(.4 * SR)
    return -0.691 + 10 * np.log10((z[n:] - z[:-n]).max() / n)


def finish(x, level=MOMENTARY):
    x = sosfilt(butter(2, 110, "highpass", fs=SR, output="sos"), x)
    x = sosfilt(butter(2, 7000, "lowpass", fs=SR, output="sos"), x)
    t, end = np.arange(x.shape[1]) / SR, x.shape[1] / SR
    x = x * rise(t, 0, .004) * (1 - rise(t, end * .5, end * .5 - .05))
    return x * 10 ** ((level - momentary_max(x)) / 20)


def glass_moon():
    t = t_axis(3.4)
    x = np.zeros((2, t.size))
    # The bed: the higher the note, the sooner it leaves.
    for f, a, tau, p in ((220.0, .20, .80, 0), (330.0, .28, .70, -.12), (440.0, .36, .62, .12)):
        x += tone(t, f, 0.0, 0.60, tau, a, p)
    # Glass: every partial is a close unequal pair, left and right of the middle: a slow shimmer.
    for r, a, tau, p in ((1, .24, .62, .12), (2.0, .035, .36, .3), (2.76, .015, .20, .3)):
        x += tone(t, 880.0 * r - .4, 0.35, 0.28, tau, a * .75, -p)
        x += tone(t, 880.0 * r + .4, 0.35, 0.28, tau, a * .25, p)
    return room(x, 1.6, WET, 11)


def felt_chord():
    """D4 A4 E5 A5, fifths without a third, brought in one after another, attacks of 60 ms.

    The notes sit on each other's overtones, so that nothing beats fast.
    """
    t = t_axis(3.5)
    x = np.zeros((2, t.size))
    B = 3e-4
    for f0, st, g, p in ((293.33, .000, .72, -.10), (440.00, .070, .60, .0), (660.00, .150, .40, .10), (880.70, .260, .26, .22)):
        for k in range(1, 9):
            f = f0 * k * np.sqrt(1 + B * k * k) / np.sqrt(1 + B)
            if f > 3500:
                break
            a = g * k ** -1.1 * np.exp(-f / 1000)
            tau = .75 / (1 + .35 * (k - 1)) * (300 / max(f0, 300)) ** .3
            x += tone(t, f, st, .060, tau * .35, a * .45, p)
            x += tone(t, f, st, .090, tau, a * .60, p)
    return room(x, 1.5, WET, 67)


FINAL = (("1-glass-moon", glass_moon, 0), ("1-glass-moon-quiet", glass_moon, -4), ("4-felt-chord", felt_chord, 0))
if __name__ == "__main__":
    (HERE / "final").mkdir(exist_ok=True)
    for name, fn, d in FINAL:
        write_wav(HERE / "final" / f"{name}.wav", finish(fn(), MOMENTARY + d))
