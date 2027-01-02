# SPDX-License-Identifier: MPL-2.0
"""From the rendered light to the picture: ground, soft glow, shoulder, dither.

python finish.py DIR --look graphite --still 390 --png out.png      one picture, 8 bit
python finish.py DIR --look graphite --frames 390:1110 | ffmpeg …      raw 16 bit RGB (rgb48le)

Runs in the Python of Blender (numpy and OpenImageIO are in it).
"""

import argparse
import math
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import numpy as np  # noqa: E402
import OpenImageIO as oiio  # noqa: E402

import looks  # noqa: E402

CAM = 7.0


def load(path):
    f = oiio.ImageInput.open(path)
    if not f:
        raise SystemExit(f"{path}: {oiio.geterror()}")
    px = np.asarray(f.read_image(format="float")).reshape(f.spec().height, f.spec().width, -1)
    f.close()
    return px


def blur(img, sigma):
    """Gaussian by FFT; the edge is black, which is what stands around the mark."""
    h, w = img.shape[:2]
    fy, fx = np.fft.fftfreq(h)[:, None], np.fft.rfftfreq(w)[None]
    k = np.exp(-2 * (math.pi * sigma) ** 2 * (fx * fx + fy * fy)).astype(np.float32)
    return np.fft.irfft2(np.fft.rfft2(img, axes=(0, 1)) * k[..., None], s=(h, w), axes=(0, 1)).astype(np.float32)


def ground(h, w, state):
    """What ground.osl draws, seen by the camera past the glass."""
    unit = 1 / (looks.RADIUS * h) * (CAM - looks.GROUND_Z) / CAM
    x = (np.arange(w) + 0.5 - looks.PLACE[0] * w) * unit
    y = -(np.arange(h) + 0.5 - looks.PLACE[1] * h) * unit
    g = state["ground"]
    r2 = ((x - g["GlowAt"][0])[None] ** 2 + (y - g["GlowAt"][1])[:, None] ** 2) / g["GlowSize"] ** 2
    return np.array(g["Base"], np.float32) + np.exp(-r2)[..., None].astype(np.float32) * np.array(g["Glow"], np.float32)


def grow(img, h, w):
    """Smooth enlargement (cubic B-spline): the rays are soft and come in a small size."""
    for axis, n in ((0, h), (1, w)):
        img = np.moveaxis(img, axis, 0)
        m = len(img)
        at = (np.arange(n) + 0.5) * m / n - 0.5
        i = np.floor(at).astype(int)
        f = (at - i).astype(np.float32).reshape(-1, *[1] * (img.ndim - 1))
        ws = ((1 - f) ** 3, 3 * f**3 - 6 * f**2 + 4, -3 * f**3 + 3 * f**2 + 3 * f + 1, f**3)
        img = sum(g / 6 * img[np.clip(i + k - 1, 0, m - 1)] for k, g in enumerate(ws))
        img = np.moveaxis(img, 0, axis)
    return img


def rays(folder, f, step, h, w):
    """The pass of scene.py --rays; it may hold every step-th frame, the rest is between."""
    a, part = f // step * step, f % step / step
    img = load(os.path.join(folder, f"{a:04d}.exr"))[..., :3]
    if part:
        img = img * (1 - part) + load(os.path.join(folder, f"{(a + step) % looks.FRAMES:04d}.exr"))[..., :3] * part
    return grow(img, h, w)


def picture(px, thrown, look, t):
    """Display values 0…1 (sRGB curve), not yet rounded."""
    h, w = px.shape[:2]
    state = looks.at(look, t)
    glass, alpha = px[..., :3], px[..., 3:4]
    lit = np.minimum(glass, 6.0)
    glow = 0.05 * blur(lit, h * 0.006) + 0.035 * blur(lit, h * 0.03) + 0.02 * blur(lit, h * 0.09)
    light = glass + np.maximum(glow, 0.0)
    light = 1.0 - np.exp(-1.25 * light)
    under = ground(h, w, state)
    if thrown is not None:
        under = under + thrown * np.array(looks.LOOKS[look]["rays"], np.float32)
    out = under * (1 - alpha) + light
    out = np.clip(out, 0, 1)
    return np.where(out <= 0.0031308, 12.92 * out, 1.055 * np.maximum(out, 1e-9) ** (1 / 2.4) - 0.055)


def dither(img, levels):
    """Triangular noise of one step: no bands in the dark slopes. The same in every frame:
    it does not boil, and the film spends nothing on it."""
    rng = np.random.default_rng(59)
    n = rng.random(img.shape[:2] + (1,), np.float32) - rng.random(img.shape[:2] + (1,), np.float32)
    return np.clip(np.rint(img * levels + n), 0, levels)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("dir")
    ap.add_argument("--look", required=True, choices=looks.LOOKS)
    ap.add_argument("--still", type=int)
    ap.add_argument("--png")
    ap.add_argument("--frames", help="first:end, past the last frame it goes on from 0")
    ap.add_argument("--bits", type=int, default=8, help="depth of the screen the noise is made for; the film has 10 all the same")
    ap.add_argument("--rays", help="directory of the pass of the rays")
    ap.add_argument("--rays-step", type=int, default=1)
    a = ap.parse_args()

    def frame(f):
        px = load(os.path.join(a.dir, f"{f:04d}.exr"))
        thrown = rays(a.rays, f, a.rays_step, *px.shape[:2]) if a.rays else None
        out = picture(px, thrown, a.look, f / looks.FRAMES)
        # Behind the clock of the lock screen nothing is brighter than #2a2a2d (os-v3, 6).
        h, w = px.shape[:2]
        top = out[int(0.04 * h) : int(0.36 * h), int(0.25 * w) : int(0.75 * w)].max() * 255
        print(f"frame {f}: brightest behind the clock {top:.0f} of 42", file=sys.stderr)
        return out

    if a.still is not None:
        out = dither(frame(a.still), 255).astype(np.uint8)
        f = oiio.ImageOutput.create(a.png)
        f.open(a.png, oiio.ImageSpec(out.shape[1], out.shape[0], 3, "uint8"))
        f.write_image(out)
        f.close()
        return
    for f in range(*map(int, a.frames.split(":"))):
        f %= looks.FRAMES
        # Most screens show 8 bits, so the noise is one step of 8 (219 steps in limited range).
        levels = 219 * 2 ** (a.bits - 8)
        out = dither(frame(f), levels) * (65535 / levels)
        sys.stdout.buffer.write(np.rint(out).astype("<u2").tobytes())


if __name__ == "__main__":
    main()
