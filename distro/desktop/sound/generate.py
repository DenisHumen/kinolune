#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""The start sound of Kinolune OS Desktop (DIST-045), made from nothing.

  python3 distro/desktop/sound/generate.py           write the file
  python3 distro/desktop/sound/generate.py --check   fail if it is not this sound

"Glass moon": a warm A3 E4 A4 comes up out of silence, and one soft glass tone
(A5) lights up in it. Only sines, seeded noise and filters: no samples, no
recordings, nobody else's sound. Needs numpy and scipy, only here: the image
carries the finished file. --check allows two steps of 16 bits, because the last
digit of a sine differs between processors.
"""

import io
import sys
import wave
from pathlib import Path

import numpy as np
from scipy.signal import butter, fftconvolve, lfilter, sosfilt

OUT = Path(__file__).resolve().parents[1] / "rootfs/usr/share/kinolune-os/start-sound.wav"
RATE = 48000
SECONDS = 3.4
# Loudness of the loudest 400 ms, LUFS (ITU-R BS.1770). Speech in a film is
# about -27: the sound is no louder than somebody talking.
LOUDNESS = -26.0
# More room than this cancels the steady tones and leaves holes in them.
ROOM = 0.09


def rise(t, start, length):
    """0..1 without a corner at either end, so without a click."""
    return 0.5 - 0.5 * np.cos(np.pi * np.clip((t - start) / length, 0, 1))


def tone(t, freq, start, attack, decay, amp, pan):
    d = np.maximum(t - start, 0)
    y = amp * rise(t, start, attack) * np.exp(-d / decay) * np.sin(2 * np.pi * freq * d)
    angle = (pan + 1) * np.pi / 4
    return np.stack([np.cos(angle) * y, np.sin(angle) * y])


def noise(seed):
    # RandomState is frozen by NumPy: the same numbers in every version.
    return np.random.RandomState(seed)


def room(x, seconds, seed):
    n = int(seconds * RATE)
    t = np.arange(n) / RATE
    env = rise(t, 0, 0.03) * np.exp(-6.9 * t / seconds)
    mid, left, right = (noise(seed + i).standard_normal(n) for i in range(3))
    sos = butter(2, [250, 3500], "bandpass", fs=RATE, output="sos")
    out = []
    for channel, side in zip(x, (left, right)):
        ir = sosfilt(sos, (0.8 * mid + 0.6 * side) * env)
        ir /= np.sqrt(np.sum(ir**2))
        out.append(channel + ROOM * fftconvolve(channel, ir)[: x.shape[1]])
    return np.stack(out)


def glass_moon(t):
    x = np.zeros((2, t.size))
    # The bed: the higher the note, the sooner it leaves.
    for freq, amp, decay, pan in ((220, 0.20, 0.80, 0), (330, 0.28, 0.70, -0.12), (440, 0.36, 0.62, 0.12)):
        x += tone(t, freq, 0, 0.60, decay, amp, pan)
    # Glass: every partial is a close unequal pair, so it shimmers slowly.
    for ratio, amp, decay, pan in ((1, 0.24, 0.62, 0.12), (2, 0.035, 0.36, 0.3), (2.76, 0.015, 0.20, 0.3)):
        x += tone(t, 880 * ratio - 0.4, 0.35, 0.28, decay, amp * 0.75, -pan)
        x += tone(t, 880 * ratio + 0.4, 0.35, 0.28, decay, amp * 0.25, pan)
    return room(x, 1.6, 11)


def loudest(x):
    """Momentary loudness, the maximum."""
    y = lfilter([1.53512485958697, -2.69169618940638, 1.19839281085285], [1, -1.69065929318241, 0.73248077421585], x)
    y = lfilter([1, -2, 1], [1, -1.99004745483398, 0.99007225036621], y)
    total = np.cumsum(np.pad((y**2).sum(0), (1, 0)))
    n = int(0.4 * RATE)
    return -0.691 + 10 * np.log10((total[n:] - total[:-n]).max() / n)


def samples():
    t = np.arange(int(round(SECONDS * RATE))) / RATE
    x = glass_moon(t)
    x = sosfilt(butter(2, 110, "highpass", fs=RATE, output="sos"), x)
    x = sosfilt(butter(2, 7000, "lowpass", fs=RATE, output="sos"), x)
    fade = rise(t, 0, 0.004) * (1 - rise(t, SECONDS / 2, SECONDS / 2 - 0.05))
    x = x * fade * 10 ** ((LOUDNESS - loudest(x * fade)) / 20)
    # Dither keeps the quiet end smooth in 16 bits; true silence stays zero.
    random = noise(97)
    dither = random.random_sample(x.shape) - random.random_sample(x.shape)
    return np.round(x * 32767 + dither * (fade > 0)).astype("<i2")


def main():
    pcm = samples()
    if sys.argv[1:] == ["--check"]:
        with wave.open(str(OUT)) as f:
            old = np.frombuffer(f.readframes(f.getnframes()), "<i2").reshape(-1, 2).T
        if old.shape != pcm.shape or np.abs(old.astype(int) - pcm).max() > 2:
            sys.exit(f"{OUT.name} is not what generate.py makes: run it without --check")
        print("ok: the start sound is up to date")
        return
    data = io.BytesIO()
    with wave.open(data, "wb") as f:
        f.setnchannels(2)
        f.setsampwidth(2)
        f.setframerate(RATE)
        f.writeframes(pcm.T.tobytes())
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_bytes(data.getvalue())


main()
