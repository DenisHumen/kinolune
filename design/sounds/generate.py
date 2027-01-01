#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Interface sounds of Kinolune on TV (UI-065), synthesised from scratch.

Every sound is computed here from sines, a little FM, filtered noise and a
tiny reverb: nothing is recorded, sampled or copied from another product.
Only the Python standard library is used and the noise comes from a seeded
generator, so the output is byte-for-byte reproducible:

    python3 design/sounds/generate.py            # write all copies
    python3 design/sounds/generate.py --check    # fail if a copy differs

Copies (the same WAV files, 44.1 kHz, 16-bit, mono):
    design/sounds/generated/                     the tvOS app (project.yml)
    clients/flutter/packages/pa_ui_sounds/assets/sounds/   the Flutter app

Character: short, soft attacks (no clicks), warm low-passed tones, quiet
(focus about -22 dBFS peak, the rest about -18…-20 dBFS), a short tail.
"""

from __future__ import annotations

import argparse
import io
import math
import struct
import sys
import wave
from pathlib import Path

RATE = 44100
ROOT = Path(__file__).resolve().parents[2]
OUTPUTS = [
    ROOT / "design/sounds/generated",
    ROOT / "clients/flutter/packages/pa_ui_sounds/assets/sounds",
]


# --- building blocks --------------------------------------------------------


def silence(seconds: float) -> list[float]:
    return [0.0] * int(round(seconds * RATE))


def tone(
    out: list[float],
    *,
    start: float,
    freq: float,
    amp: float,
    attack: float,
    tau: float,
    glide_to: float | None = None,
    glide: float = 0.0,
    fm_ratio: float = 0.0,
    fm_index: float = 0.0,
    fm_tau: float = 0.01,
) -> None:
    """Adds a partial with a raised-cosine attack and an exponential decay.

    `glide_to` bends the pitch over `glide` seconds (a soft «down» or «up»);
    the FM pair adds a short, soft colour at the very start only.
    """
    phase = 0.0
    mod_phase = 0.0
    first = int(round(start * RATE))
    for i in range(first, len(out)):
        t = (i - first) / RATE
        if t < attack:
            env = 0.5 - 0.5 * math.cos(math.pi * t / attack)
        else:
            env = math.exp(-(t - attack) / tau)
        if env < 1e-5 and t > attack:
            break
        f = freq
        if glide_to is not None and glide > 0:
            k = min(t / glide, 1.0)
            # Ease-out: most of the bend happens early.
            k = 1 - (1 - k) ** 2
            f = freq + (glide_to - freq) * k
        mod = 0.0
        if fm_index:
            mod_phase += 2 * math.pi * f * fm_ratio / RATE
            mod = fm_index * math.exp(-t / fm_tau) * math.sin(mod_phase)
        phase += 2 * math.pi * f / RATE
        out[i] += amp * env * math.sin(phase + mod)


def noise_burst(
    out: list[float],
    *,
    start: float,
    amp: float,
    rise: float,
    fall: float,
    seed: int,
) -> None:
    """Adds white noise (seeded LCG) with a smooth rise and fall."""
    state = seed & 0xFFFFFFFF
    first = int(round(start * RATE))
    total = rise + fall
    for i in range(first, len(out)):
        t = (i - first) / RATE
        if t >= total:
            break
        if t < rise:
            env = math.sin(0.5 * math.pi * t / rise) ** 2
        else:
            env = math.cos(0.5 * math.pi * (t - rise) / fall) ** 2
        state = (1664525 * state + 1013904223) & 0xFFFFFFFF
        white = state / 0x7FFFFFFF - 1.0
        out[i] += amp * env * white


def lowpass(samples: list[float], cutoff: float) -> list[float]:
    """Two cascaded one-pole low-pass filters (12 dB/oct, no ringing)."""
    a = math.exp(-2 * math.pi * cutoff / RATE)
    for _ in range(2):
        y = 0.0
        res = []
        for x in samples:
            y = (1 - a) * x + a * y
            res.append(y)
        samples = res
    return samples


def highpass(samples: list[float], cutoff: float) -> list[float]:
    low = lowpass(samples, cutoff)
    return [x - y for x, y in zip(samples, low)]


def reverb(samples: list[float], wet: float) -> list[float]:
    """A tiny room: four damped feedback combs and two all-passes
    (Schroeder), short delays so the tail stays well under 100 ms."""
    combs = [(0.0113, 0.62), (0.0137, 0.60), (0.0151, 0.58), (0.0171, 0.56)]
    damp = 0.35
    wet_sig = [0.0] * len(samples)
    for delay_s, fb in combs:
        d = int(delay_s * RATE)
        buf = [0.0] * d
        idx = 0
        store = 0.0
        for i, x in enumerate(samples):
            y = buf[idx]
            store = y * (1 - damp) + store * damp
            buf[idx] = x + store * fb
            idx = (idx + 1) % d
            wet_sig[i] += y / len(combs)
    for delay_s, g in [(0.0051, 0.5), (0.0017, 0.5)]:
        d = int(delay_s * RATE)
        buf = [0.0] * d
        idx = 0
        res = []
        for x in wet_sig:
            b = buf[idx]
            y = -x + b
            buf[idx] = x + b * g
            idx = (idx + 1) % d
            res.append(y)
        wet_sig = res
    return [x + wet * w for x, w in zip(samples, wet_sig)]


def finish(samples: list[float], peak_dbfs: float) -> list[float]:
    """Fades out the last 15 ms and normalises the peak."""
    fade = int(0.015 * RATE)
    n = len(samples)
    for i in range(max(0, n - fade), n):
        k = (n - i) / fade
        samples[i] *= 0.5 - 0.5 * math.cos(math.pi * k)
    peak = max(abs(x) for x in samples) or 1.0
    gain = 10 ** (peak_dbfs / 20) / peak
    return [x * gain for x in samples]


def to_wav(samples: list[float]) -> bytes:
    buf = io.BytesIO()
    with wave.open(buf, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(
            b"".join(
                struct.pack("<h", max(-32767, min(32767, round(x * 32767))))
                for x in samples
            )
        )
    return buf.getvalue()


# --- the sounds -------------------------------------------------------------


def focus(detune: float) -> list[float]:
    """A very soft tick: a short sine with a hint of its octave and a warm
    body an octave below. Three slightly detuned copies are played in turn
    so a long run of moves does not sound mechanical."""
    s = silence(0.075)
    f = 1180.0 * detune
    tone(s, start=0, freq=f, amp=1.0, attack=0.0015, tau=0.011)
    tone(s, start=0, freq=f * 2, amp=0.12, attack=0.001, tau=0.005)
    tone(s, start=0, freq=f / 2, amp=0.35, attack=0.002, tau=0.009)
    s = lowpass(s, 4200)
    s = reverb(s, 0.10)
    return finish(s, -22)


def select() -> list[float]:
    """Confirm: a rounded pluck (A5 with its octave) with a soft FM onset."""
    s = silence(0.17)
    tone(
        s, start=0, freq=880, amp=1.0, attack=0.003, tau=0.040,
        fm_ratio=2.0, fm_index=1.1, fm_tau=0.008,
    )
    tone(s, start=0, freq=1760, amp=0.22, attack=0.002, tau=0.018)
    tone(s, start=0, freq=440, amp=0.25, attack=0.004, tau=0.030)
    s = lowpass(s, 5000)
    s = reverb(s, 0.14)
    return finish(s, -18)


def back() -> list[float]:
    """Back: a soft tone that bends down a fourth, a little quieter."""
    s = silence(0.15)
    tone(
        s, start=0, freq=740, amp=1.0, attack=0.004, tau=0.040,
        glide_to=554, glide=0.07,
    )
    tone(
        s, start=0, freq=370, amp=0.3, attack=0.004, tau=0.030,
        glide_to=277, glide=0.07,
    )
    s = lowpass(s, 3600)
    s = reverb(s, 0.12)
    return finish(s, -20)


def toggle(on: bool) -> list[float]:
    """Two quick soft notes: up a fifth for on, down a fifth for off."""
    s = silence(0.18)
    notes = (659.3, 987.8) if on else (880.0, 587.3)
    for k, f in enumerate(notes):
        tone(s, start=0.045 * k, freq=f, amp=1.0 - 0.15 * k, attack=0.003, tau=0.032)
        tone(s, start=0.045 * k, freq=f * 2, amp=0.12, attack=0.002, tau=0.012)
    s = lowpass(s, 4500)
    s = reverb(s, 0.12)
    return finish(s, -19)


def page() -> list[float]:
    """Tab or page change: a soft, low, rounded swish (owner 2026-12-04: the
    first airy-noise version was too sharp) — warm tones, no hiss."""
    s = silence(0.18)
    noise_burst(s, start=0, amp=0.35, rise=0.06, fall=0.10, seed=20261204)
    s = highpass(s, 180)
    s = lowpass(s, 900)
    peak = max(abs(x) for x in s) or 1.0
    s = [x / peak * 0.5 for x in s]
    tone(s, start=0.015, freq=587.3, amp=0.55, attack=0.030, tau=0.055)
    tone(s, start=0.040, freq=880.0, amp=0.25, attack=0.030, tau=0.045)
    s = lowpass(s, 1800)
    s = reverb(s, 0.10)
    return finish(s, -26)


def error() -> list[float]:
    """Unavailable: two low, round taps a semitone apart, never harsh."""
    s = silence(0.24)
    for k, f in enumerate((392.0, 370.0)):
        tone(s, start=0.09 * k, freq=f, amp=1.0, attack=0.005, tau=0.035)
        tone(s, start=0.09 * k, freq=f * 2, amp=0.18, attack=0.004, tau=0.015)
    s = lowpass(s, 2400)
    s = reverb(s, 0.12)
    return finish(s, -19)


def long_press() -> list[float]:
    """Long press (context menu): a short swell of a soft fifth."""
    s = silence(0.23)
    tone(s, start=0, freq=523.3, amp=1.0, attack=0.06, tau=0.06)
    tone(s, start=0.012, freq=784.0, amp=0.6, attack=0.06, tau=0.05)
    tone(s, start=0, freq=1046.5, amp=0.12, attack=0.05, tau=0.03)
    s = lowpass(s, 3800)
    s = reverb(s, 0.14)
    return finish(s, -20)


def unlock() -> list[float]:
    """An achievement (SUB-023), heard over a film: a light drop and a small
    round bell a fifth above it. Short, soft enough for a quiet scene."""
    s = silence(0.62)
    tone(
        s, start=0, freq=520, amp=0.55, attack=0.004, tau=0.035,
        glide_to=784, glide=0.05,
    )
    tone(
        s, start=0.075, freq=1174.7, amp=0.9, attack=0.004, tau=0.15,
        fm_ratio=2.0, fm_index=0.45, fm_tau=0.02,
    )
    tone(s, start=0.075, freq=587.3, amp=0.3, attack=0.006, tau=0.11)
    tone(s, start=0.080, freq=2349.3, amp=0.10, attack=0.003, tau=0.06)
    s = lowpass(s, 4600)
    s = reverb(s, 0.20)
    return finish(s, -19)


def lights(down: bool) -> list[float]:
    """The TV mode begins: a low soft sigh as the lights of a cinema go down.
    It ends: the same breath upwards, half as long."""
    length = 0.62 if down else 0.32
    s = silence(length)
    swell = 0.14 if down else 0.07
    noise_burst(
        s, start=0, amp=0.30, rise=swell, fall=length - swell - 0.02,
        seed=20261231,
    )
    s = lowpass(s, 420)
    peak = max(abs(x) for x in s) or 1.0
    s = [x / peak * 0.35 for x in s]
    root, to = (220.0, 146.8) if down else (174.6, 220.0)
    tail = 0.13 if down else 0.07
    tone(
        s, start=0, freq=root, amp=0.8, attack=swell, tau=tail,
        glide_to=to, glide=length * 0.7,
    )
    tone(
        s, start=0.01, freq=root * 1.5, amp=0.35, attack=swell, tau=tail * 0.8,
        glide_to=to * 1.5, glide=length * 0.7,
    )
    s = lowpass(s, 1200)
    s = reverb(s, 0.18)
    return finish(s, -22)


SOUNDS = {
    "focus.wav": lambda: focus(1.0),
    "focus_2.wav": lambda: focus(1.03),
    "focus_3.wav": lambda: focus(0.97),
    "select.wav": select,
    "back.wav": back,
    "toggle_on.wav": lambda: toggle(True),
    "toggle_off.wav": lambda: toggle(False),
    "page.wav": page,
    "error.wav": error,
    "long_press.wav": long_press,
    "unlock.wav": unlock,
    "lights_down.wav": lambda: lights(True),
    "lights_up.wav": lambda: lights(False),
}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument(
        "--check", action="store_true", help="fail if a written copy differs"
    )
    parser.add_argument(
        "--out", type=Path, action="append", help="write only to this folder"
    )
    args = parser.parse_args()
    outputs = args.out or OUTPUTS
    stale = []
    for name, make in SOUNDS.items():
        data = to_wav(make())
        for folder in outputs:
            path = folder / name
            if args.check:
                if not path.is_file() or path.read_bytes() != data:
                    stale.append(path)
            else:
                folder.mkdir(parents=True, exist_ok=True)
                path.write_bytes(data)
    if stale:
        for p in stale:
            print(f"out of date: {p.relative_to(ROOT) if p.is_relative_to(ROOT) else p}")
        print("run: python3 design/sounds/generate.py", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
