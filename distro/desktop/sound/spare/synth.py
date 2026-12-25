# SPDX-License-Identifier: MPL-2.0
"""Kinolune OS start sound: four sketches, synthesised from nothing.

No samples, no recordings, no presets: only sines, seeded noise and filters.
Run: python synth.py   -> wav/*.wav (48 kHz, stereo, 24 bit)
"""
import os
os.environ.setdefault("OMP_NUM_THREADS", "1")
os.environ.setdefault("OPENBLAS_NUM_THREADS", "1")
import wave
from pathlib import Path
import numpy as np
from scipy.signal import butter, sosfilt, sosfiltfilt, fftconvolve, lfilter

SR = 48000
TARGET_LUFS = -28.0
# Share of the room for tones. More than this and the random phase of the room
# cancels a steady tone: at .30 the glass tone had a 16 dB hole after its attack.
WET = .09
HERE = Path(__file__).resolve().parent


def t_axis(sec):
    return np.arange(int(round(sec * SR))) / SR


def rise(t, start, length):
    """Raised cosine 0..1: no corner at either end, so no click."""
    x = np.clip((t - start) / length, 0, 1)
    return 0.5 - 0.5 * np.cos(np.pi * x)


def tone(t, f, start, attack, tau, amp=1.0, pan=0.0, phase=0.0):
    """One decaying partial, constant power pan (-1..1)."""
    d = np.maximum(t - start, 0)
    y = amp * rise(t, start, attack) * np.exp(-d / tau) * np.sin(2 * np.pi * f * d + phase)
    a = (pan + 1) * np.pi / 4
    return np.stack([np.cos(a) * y, np.sin(a) * y])


def noise(n, seed):
    # RandomState is frozen by NumPy: the same stream in every version.
    return np.random.RandomState(seed).standard_normal(n)


def room(x, seconds, wet, seed, lo=250, hi=3500):
    """Small soft room: decaying noise, a shared part keeps it solid in mono."""
    n = int(seconds * SR)
    t = np.arange(n) / SR
    env = rise(t, 0.0, 0.03) * np.exp(-6.9 * t / seconds)
    mid, l, r = (noise(n, seed + i) for i in range(3))
    sos = butter(2, [lo, hi], "bandpass", fs=SR, output="sos")
    out = []
    for ch, side in zip(x, (l, r)):
        ir = sosfilt(sos, (0.8 * mid + 0.6 * side) * env)
        ir /= np.sqrt(np.sum(ir ** 2))
        out.append(ch + wet * fftconvolve(ch, ir)[: x.shape[1]])
    return np.stack(out)


# ---------------------------------------------------------------- sketches

def glass_moon():
    """A5 glass tone over a warm A3/E4 bed."""
    t = t_axis(3.4)
    x = np.zeros((2, t.size))
    for f, a, p in ((220.0, .26, 0), (330.0, .30, -.12), (440.0, .27, .12)):
        x += tone(t, f, 0.0, 0.60, 0.72, a, p)
    # Glass: free-bar-like partials, the upper ones quiet and short.
    for r, a, tau, p in ((1, .34, .62, .0), (2.0, .05, .36, -.3), (2.76, .022, .20, .3)):
        x += tone(t, 880.0 * r, 0.40, 0.11, tau, a, p)
    return room(x, 1.6, WET, 11)


def first_light():
    """Two notes, D5 then A5: the second is higher, softer and wider."""
    t = t_axis(2.8)
    x = np.zeros((2, t.size))
    for f0, st, att, tau, g, w in ((587.33, .0, .065, .42, 1.0, .10), (880.0, .36, .10, .55, .80, .28)):
        for k, a in ((1, 1), (2, .16), (3, .035)):
            x += tone(t, f0 * k, st, att * (1 + .5 * (k - 1)), tau / k ** .6, g * a, w * (-1) ** k)
        x += tone(t, f0 / 2, st, att * 2, tau * .9, g * .38, 0)
    return room(x, 1.4, WET, 23)


def breath():
    """Air rises and settles; one bell partial (E6) appears at its top."""
    t = t_axis(3.2)
    n = t.size
    mid, l, r = noise(n, 41), noise(n, 42), noise(n, 43)
    env = rise(t, 0, .95) * np.exp(-np.maximum(t - .85, 0) / .38)
    lowair = butter(2, [260, 900], "bandpass", fs=SR, output="sos")
    topair = butter(3, [900, 2000], "bandpass", fs=SR, output="sos")
    bright = rise(t, .2, .8) * np.exp(-np.maximum(t - .9, 0) / .22)
    x = []
    for side in (l, r):
        s = .85 * mid + .53 * side
        x.append(1.5 * sosfilt(lowair, s) * env + .42 * sosfilt(topair, s) * env * bright)
    air = room(np.stack(x), 1.5, .30, 47)
    bell = tone(t, 1318.51, .80, .06, .48, .27) + tone(t, 659.26, .78, .16, .50, .17)
    return air + room(bell, 1.5, WET, 53)


def felt_chord():
    """Felt piano like: G3 D4 B4 A5, slightly rolled, dark hammer.

    D4 and B4 are tuned to the overtones of G3, so that nothing beats.
    """
    t = t_axis(3.5)
    x = np.zeros((2, t.size))
    B = 3e-4  # string stiffness: partials a little sharp, as on a real string
    notes = ((196.00, .000, .66, -.12), (294.20, .035, .72, -.08), (492.00, .075, .78, .10), (880.0, .120, .48, .22))
    for f0, st, g, p in notes:
        for k in range(1, 9):
            f = f0 * k * np.sqrt(1 + B * k * k) / np.sqrt(1 + B)
            if f > 3500:
                break
            a = g * k ** -1.1 * np.exp(-f / 1000)          # felt: highs die in the hammer
            tau = .75 / (1 + .35 * (k - 1)) * (300 / max(f0, 300)) ** .3
            x += tone(t, f, st, .022, tau * .35, a * .6, p)   # prompt sound
            x += tone(t, f, st, .030, tau, a * .5, p)         # after sound
    # Felt touching the string: a very quiet dark thump of air.
    th = sosfilt(butter(2, [180, 600], "bandpass", fs=SR, output="sos"), noise(t.size, 61))
    x += .10 * th * rise(t, 0, .012) * np.exp(-t / .035)
    return room(x, 1.5, WET, 67)


SKETCHES = (("1-glass-moon", glass_moon), ("2-first-light", first_light),
            ("3-breath", breath), ("4-felt-chord", felt_chord))


# ---------------------------------------------------------------- loudness

def k_weight(x):
    """ITU-R BS.1770-4 K-weighting, 48 kHz coefficients."""
    y = lfilter([1.53512485958697, -2.69169618940638, 1.19839281085285],
                [1, -1.69065929318241, 0.73248077421585], x)
    return lfilter([1, -2, 1], [1, -1.99004745483398, 0.99007225036621], y)


def lufs(x):
    """Integrated loudness with the two gates."""
    z = k_weight(np.atleast_2d(x)) ** 2
    n, hop = int(.4 * SR), int(.1 * SR)
    p = np.array([z[:, i:i + n].mean(axis=1).sum() for i in range(0, z.shape[1] - n + 1, hop)])
    L = -0.691 + 10 * np.log10(p + 1e-20)
    keep = L > -70
    rel = -0.691 + 10 * np.log10(p[keep].mean()) - 10
    return -0.691 + 10 * np.log10(p[keep & (L > rel)].mean())


def finish(x):
    """Rumble off, long fade to digital zero, level."""
    n = x.shape[1]
    x = sosfilt(butter(2, 110, "highpass", fs=SR, output="sos"), x)
    x = sosfilt(butter(2, 7000, "lowpass", fs=SR, output="sos"), x)
    t = np.arange(n) / SR
    end = n / SR
    x = x * rise(t, 0, .004) * (1 - rise(t, end * .5, end * .5 - .05))
    for _ in range(4):  # the gate moves with the level
        x = x * 10 ** ((TARGET_LUFS - lufs(x)) / 20)
    return x


def write_wav(path, x):
    v = np.round(np.clip(x, -1, 1) * (2 ** 23 - 1)).astype("<i4").T.reshape(-1)
    raw = v.view(np.uint8).reshape(-1, 4)[:, :3].tobytes()
    with wave.open(str(path), "wb") as w:
        w.setnchannels(2); w.setsampwidth(3); w.setframerate(SR)
        w.writeframes(raw)


if __name__ == "__main__":
    (HERE / "wav").mkdir(exist_ok=True)
    for name, fn in SKETCHES:
        write_wav(HERE / "wav" / f"kinolune-start-{name}.wav", finish(fn()))
        print(name)
